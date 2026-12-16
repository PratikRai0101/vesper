//! Vesper's embedded P2P torrent engine.
//!
//! Exposes a small, panic-safe C-FFI surface around `librqbit`. All data
//! crosses the boundary as UTF-8 JSON; streaming video bytes never pass
//! through this FFI. Instead `librqbit` serves files over a localhost HTTP
//! Range endpoint (`http://127.0.0.1:<port>/torrents/<id>/stream/<file>`)
//! and Swift hands that URL to the video player.

mod engine;
mod models;

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;

use anyhow::{anyhow, bail, Context, Result};
use serde::Serialize;

pub use engine::VesperEngineHandle;
pub use models::{EngineConfig, TorrentFileDto, TorrentListDto, TorrentStatusDto};

fn clear_err(err_out: *mut *mut c_char) {
    if !err_out.is_null() {
        // SAFETY: caller passed a valid out-pointer for the error string.
        unsafe {
            *err_out = ptr::null_mut();
        }
    }
}

fn encode_c_string(value: impl AsRef<str>) -> *mut c_char {
    // Interior NUL bytes cannot be represented in a C string. Error messages
    // and JSON payloads are sanitized rather than panicking.
    let sanitized = value.as_ref().replace('\0', " ");
    CString::new(sanitized)
        .unwrap_or_else(|_| CString::new("invalid string").expect("static string has no NUL"))
        .into_raw()
}

fn set_err(err_out: *mut *mut c_char, message: impl AsRef<str>) {
    if err_out.is_null() {
        return;
    }
    let ptr = encode_c_string(message);
    // SAFETY: caller passed a valid out-pointer for the error string.
    unsafe {
        *err_out = ptr;
    }
}

fn panic_message(payload: Box<dyn std::any::Any + Send>) -> String {
    if let Some(message) = payload.downcast_ref::<&str>() {
        (*message).to_string()
    } else if let Some(message) = payload.downcast_ref::<String>() {
        message.clone()
    } else {
        "unknown panic payload".to_string()
    }
}

/// Runs an FFI body with null-safe error reporting and a panic firewall.
/// Panics never unwind across the C ABI.
fn ffi_guard<T>(err_out: *mut *mut c_char, fallback: T, body: impl FnOnce() -> Result<T>) -> T {
    clear_err(err_out);
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(Ok(value)) => value,
        Ok(Err(err)) => {
            set_err(err_out, format!("{err:#}"));
            fallback
        }
        Err(payload) => {
            set_err(err_out, format!("internal panic: {}", panic_message(payload)));
            fallback
        }
    }
}

fn json_ptr<T: Serialize>(value: &T) -> Result<*mut c_char> {
    let json = serde_json::to_string(value).context("failed to serialize response")?;
    Ok(encode_c_string(json))
}

/// # Safety
/// `ptr` may be null; otherwise must point to a valid NUL-terminated string.
unsafe fn str_from_ptr<'a>(ptr: *const c_char, field: &str) -> Result<&'a str> {
    if ptr.is_null() {
        bail!("{field} is null");
    }
    CStr::from_ptr(ptr)
        .to_str()
        .with_context(|| format!("{field} is not valid UTF-8"))
}

/// # Safety
/// `handle` must be null or a pointer previously returned by
/// `vesper_engine_start` and not yet stopped.
unsafe fn engine_ref<'a>(handle: *const VesperEngineHandle) -> Result<&'a VesperEngineHandle> {
    handle
        .as_ref()
        .ok_or_else(|| anyhow!("engine handle is null"))
}

/// Starts the embedded torrent engine and its localhost HTTP Range server.
///
/// `config_json` may be null or empty for defaults, or a JSON object matching
/// [`EngineConfig`]. On failure returns null and, when `err_out` is non-null,
/// writes an allocated error string that must be freed with
/// `vesper_string_free`.
///
/// # Safety
/// `config_json` must be null or a valid NUL-terminated UTF-8 string;
/// `err_out` must be null or a valid out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_start(
    config_json: *const c_char,
    err_out: *mut *mut c_char,
) -> *mut VesperEngineHandle {
    ffi_guard(err_out, ptr::null_mut(), || {
        let config = if config_json.is_null() {
            EngineConfig::default()
        } else {
            let raw = str_from_ptr(config_json, "config_json")?;
            if raw.trim().is_empty() {
                EngineConfig::default()
            } else {
                serde_json::from_str::<EngineConfig>(raw).context("invalid engine config JSON")?
            }
        };
        let handle = engine::start(config)?.into_handle();
        Ok(handle)
    })
}

/// Returns the ephemeral or configured localhost HTTP port, or 0 for a null
/// handle.
///
/// # Safety
/// `handle` must be null or a live engine handle.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_http_port(handle: *const VesperEngineHandle) -> u16 {
    match handle.as_ref() {
        Some(engine) => engine.http_port(),
        None => 0,
    }
}

/// Stops the engine and frees its handle. Safe to call with null.
///
/// # Safety
/// `handle` must be null or a pointer returned by `vesper_engine_start` that
/// has not already been stopped.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_stop(handle: *mut VesperEngineHandle) {
    if handle.is_null() {
        return;
    }
    // Drop runs the librqbit shutdown path; contain any panic at the FFI edge.
    let _ = catch_unwind(AssertUnwindSafe(|| {
        drop(Box::from_raw(handle));
    }));
}

/// Adds a magnet URI. Returns a JSON [`TorrentStatusDto`] on success.
///
/// # Safety
/// `handle` must be a live engine handle, `magnet_uri` a NUL-terminated UTF-8
/// string, `output_dir` null or a NUL-terminated UTF-8 string, and `err_out`
/// null or a valid out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_add_magnet(
    handle: *const VesperEngineHandle,
    magnet_uri: *const c_char,
    output_dir: *const c_char,
    paused: bool,
    err_out: *mut *mut c_char,
) -> *mut c_char {
    ffi_guard(err_out, ptr::null_mut(), || {
        let engine = engine_ref(handle)?;
        let magnet_uri = str_from_ptr(magnet_uri, "magnet_uri")?;
        let output_dir = optional_str(output_dir, "output_dir")?;
        let status = engine.add_magnet(magnet_uri, output_dir, paused)?;
        json_ptr(&status)
    })
}

/// Adds a `.torrent` file from raw bytes. Returns a JSON [`TorrentStatusDto`].
///
/// # Safety
/// `handle` must be a live engine handle, `data` must point to `len` readable
/// bytes, `output_dir` null or a NUL-terminated UTF-8 string, and `err_out`
/// null or a valid out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_add_torrent_bytes(
    handle: *const VesperEngineHandle,
    data: *const u8,
    len: usize,
    output_dir: *const c_char,
    paused: bool,
    err_out: *mut *mut c_char,
) -> *mut c_char {
    ffi_guard(err_out, ptr::null_mut(), || {
        let engine = engine_ref(handle)?;
        if data.is_null() {
            bail!("torrent data is null");
        }
        if len == 0 {
            bail!("torrent data is empty");
        }
        let bytes = std::slice::from_raw_parts(data, len).to_vec();
        let output_dir = optional_str(output_dir, "output_dir")?;
        let status = engine.add_torrent_bytes(bytes, output_dir, paused)?;
        json_ptr(&status)
    })
}

/// Returns the localhost HTTP Range URL for a torrent's file.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_stream_url(
    handle: *const VesperEngineHandle,
    torrent_id: usize,
    file_index: usize,
    err_out: *mut *mut c_char,
) -> *mut c_char {
    ffi_guard(err_out, ptr::null_mut(), || {
        let engine = engine_ref(handle)?;
        let url = engine.stream_url(torrent_id, file_index)?;
        Ok(encode_c_string(url))
    })
}

/// Restricts download selection to a single file within a torrent. Returns
/// true on success.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_select_only_file(
    handle: *const VesperEngineHandle,
    torrent_id: usize,
    file_index: usize,
    err_out: *mut *mut c_char,
) -> bool {
    ffi_guard(err_out, false, || {
        let engine = engine_ref(handle)?;
        engine.select_only_file(torrent_id, file_index)?;
        Ok(true)
    })
}

/// Returns a JSON [`TorrentStatusDto`] for one torrent.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_status(
    handle: *const VesperEngineHandle,
    torrent_id: usize,
    err_out: *mut *mut c_char,
) -> *mut c_char {
    ffi_guard(err_out, ptr::null_mut(), || {
        let engine = engine_ref(handle)?;
        let status = engine.status(torrent_id)?;
        json_ptr(&status)
    })
}

/// Returns a JSON [`TorrentListDto`] of all managed torrents.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_list(
    handle: *const VesperEngineHandle,
    err_out: *mut *mut c_char,
) -> *mut c_char {
    ffi_guard(err_out, ptr::null_mut(), || {
        let engine = engine_ref(handle)?;
        let list = engine.list()?;
        json_ptr(&list)
    })
}

/// Pauses a torrent. Returns true on success.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_pause(
    handle: *const VesperEngineHandle,
    torrent_id: usize,
    err_out: *mut *mut c_char,
) -> bool {
    ffi_guard(err_out, false, || {
        let engine = engine_ref(handle)?;
        engine.pause(torrent_id)?;
        Ok(true)
    })
}

/// Resumes a torrent. Returns true on success.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_resume(
    handle: *const VesperEngineHandle,
    torrent_id: usize,
    err_out: *mut *mut c_char,
) -> bool {
    ffi_guard(err_out, false, || {
        let engine = engine_ref(handle)?;
        engine.resume(torrent_id)?;
        Ok(true)
    })
}

/// Removes a torrent from the session, optionally deleting its files.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_remove(
    handle: *const VesperEngineHandle,
    torrent_id: usize,
    delete_files: bool,
    err_out: *mut *mut c_char,
) -> bool {
    ffi_guard(err_out, false, || {
        let engine = engine_ref(handle)?;
        engine.remove(torrent_id, delete_files)?;
        Ok(true)
    })
}

/// Frees a string allocated by this library. Safe to call with null.
///
/// # Safety
/// `ptr` must be null or a pointer returned by this library that has not
/// already been freed.
#[no_mangle]
pub unsafe extern "C" fn vesper_string_free(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    drop(CString::from_raw(ptr));
}

/// # Safety
/// `ptr` must be null or a valid NUL-terminated UTF-8 string.
unsafe fn optional_str<'a>(ptr: *const c_char, field: &str) -> Result<Option<String>> {
    if ptr.is_null() {
        return Ok(None);
    }
    let value = str_from_ptr(ptr, field)?;
    if value.trim().is_empty() {
        Ok(None)
    } else {
        Ok(Some(value.to_string()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::{SocketAddr, TcpStream};
    use std::path::PathBuf;
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    static TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    fn temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "vesper-torrent-test-{label}-{}-{nanos}",
            std::process::id()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    unsafe fn take_string(ptr: *mut c_char) -> String {
        assert!(!ptr.is_null(), "expected non-null string");
        let value = CStr::from_ptr(ptr).to_str().unwrap().to_string();
        vesper_string_free(ptr);
        value
    }

    unsafe fn take_error(err: *mut c_char) -> String {
        take_string(err)
    }

    fn start_engine(dir: &PathBuf) -> (*mut VesperEngineHandle, u16) {
        let config = serde_json::json!({
            "downloadDir": dir.to_string_lossy(),
            "bindPort": 0,
            "listenPort": 0,
            "disableDht": true,
            "disableTrackers": true,
            "ipv4Only": true,
            "concurrentInitLimit": 2,
        });
        let config_c = CString::new(config.to_string()).unwrap();
        let mut err: *mut c_char = ptr::null_mut();
        let handle = unsafe { vesper_engine_start(config_c.as_ptr(), &mut err) };
        assert!(handle.is_null() == false, "engine failed to start");
        assert!(err.is_null(), "unexpected start error");
        let port = unsafe { vesper_engine_http_port(handle) };
        (handle, port)
    }

    fn http_get(port: u16, path: &str, extra_headers: &str) -> (String, String) {
        let addr: SocketAddr = ([127, 0, 0, 1], port).into();
        let mut last_err = None;
        let mut stream = None;
        for _ in 0..40 {
            match TcpStream::connect_timeout(&addr, Duration::from_millis(500)) {
                Ok(s) => {
                    stream = Some(s);
                    break;
                }
                Err(e) => {
                    last_err = Some(e);
                    std::thread::sleep(Duration::from_millis(50));
                }
            }
        }
        let mut stream = stream.unwrap_or_else(|| panic!("HTTP connect failed: {last_err:?}"));
        stream
            .set_read_timeout(Some(Duration::from_secs(10)))
            .unwrap();
        let request = format!(
            "GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n{extra_headers}\r\n"
        );
        stream.write_all(request.as_bytes()).unwrap();

        // Read until headers plus Content-Length body arrive. The server may
        // keep the socket open even with Connection: close, so dont block on EOF.
        let deadline = std::time::Instant::now() + Duration::from_secs(20);
        let mut raw = Vec::new();
        let mut buf = [0u8; 4096];
        let mut expected_len: Option<usize> = None;
        loop {
            if let Some(header_end) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                let header_end = header_end + 4;
                if expected_len.is_none() {
                    let head = String::from_utf8_lossy(&raw[..header_end]).to_ascii_lowercase();
                    expected_len = Some(
                        head.lines()
                            .find_map(|line| {
                                line.strip_prefix("content-length:")
                                    .and_then(|v| v.trim().parse::<usize>().ok())
                            })
                            .unwrap_or(0),
                    );
                }
                if raw.len() >= header_end + expected_len.unwrap() {
                    break;
                }
            }
            if std::time::Instant::now() > deadline {
                panic!(
                    "HTTP read timeout after {} bytes; expected body {:?}",
                    raw.len(),
                    expected_len
                );
            }
            match stream.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => raw.extend_from_slice(&buf[..n]),
                Err(e)
                    if e.kind() == std::io::ErrorKind::WouldBlock
                        || e.kind() == std::io::ErrorKind::TimedOut =>
                {
                    continue;
                }
                Err(e) => panic!("HTTP read failed: {e}"),
            }
        }
        let text = String::from_utf8_lossy(&raw).into_owned();
        let (headers, body) = text
            .split_once("\r\n\r\n")
            .map(|(h, b)| (h.to_string(), b.to_string()))
            .unwrap_or_else(|| (text.clone(), String::new()));
        (headers, body)
    }

    fn test_lock() -> std::sync::MutexGuard<'static, ()> {
        TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner())
    }

    #[test]
    fn starts_with_ephemeral_localhost_http_port_and_stops() {
        let _guard = test_lock();
        let dir = temp_dir("start-stop");
        let (handle, port) = start_engine(&dir);
        assert_ne!(port, 0, "ephemeral HTTP port must be assigned");

        // The HTTP API must be reachable on 127.0.0.1 only.
        let (headers, body) = http_get(port, "/", "");
        assert!(headers.starts_with("HTTP/1.1 200"), "headers: {headers}");
        assert!(body.contains("\"server\":\"rqbit\""), "body: {body}");

        let (headers, body) = http_get(port, "/torrents", "");
        assert!(headers.starts_with("HTTP/1.1 200"), "headers: {headers}");
        assert!(body.contains("\"torrents\""), "body: {body}");

        unsafe {
            vesper_engine_stop(handle);
            // Stopping / freeing null handles must be safe.
            vesper_engine_stop(ptr::null_mut());
            vesper_engine_http_port(ptr::null());
            vesper_string_free(ptr::null_mut());
        }
    }

    #[test]
    fn invalid_magnet_and_invalid_inputs_return_errors_without_panicking() {
        let _guard = test_lock();
        let dir = temp_dir("invalid-magnet");
        let (handle, _) = start_engine(&dir);

        unsafe {
            let mut err: *mut c_char = ptr::null_mut();
            let magnet = CString::new("magnet:?xt=urn:btih:this-is-not-hex").unwrap();
            let result = vesper_engine_add_magnet(
                handle,
                magnet.as_ptr(),
                ptr::null(),
                true,
                &mut err,
            );
            assert!(result.is_null(), "invalid magnet must not return a status");
            assert!(!err.is_null(), "invalid magnet must set err_out");
            let message = take_error(err);
            assert!(!message.is_empty());

            // Null arguments are reported, not dereferenced.
            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_add_magnet(handle, ptr::null(), ptr::null(), false, &mut err)
                .is_null());
            assert!(!err.is_null());
            let _ = take_error(err);

            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_add_torrent_bytes(
                handle,
                ptr::null(),
                0,
                ptr::null(),
                false,
                &mut err
            )
            .is_null());
            assert!(!err.is_null());
            let _ = take_error(err);

            // Operations on missing torrent ids fail cleanly.
            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_pause(handle, 9999, &mut err) == false);
            assert!(!err.is_null());
            let _ = take_error(err);

            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_status(handle, 9999, &mut err).is_null());
            assert!(!err.is_null());
            let _ = take_error(err);

            // Null handles do not panic.
            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_list(ptr::null(), &mut err).is_null());
            assert!(!err.is_null());
            let _ = take_error(err);

            let mut err: *mut c_char = ptr::null_mut();
            let started = vesper_engine_start(ptr::null(), &mut err);
            assert!(!started.is_null());
            assert!(err.is_null());
            vesper_engine_stop(started);
        }
    }

    #[test]
    fn invalid_config_json_is_reported_without_panicking() {
        let config = CString::new("{not json}").unwrap();
        let mut err: *mut c_char = ptr::null_mut();
        let handle = unsafe { vesper_engine_start(config.as_ptr(), &mut err) };
        assert!(handle.is_null());
        assert!(!err.is_null());
        let message = unsafe { take_error(err) };
        assert!(message.contains("invalid engine config JSON"), "{message}");
    }

    #[test]
    fn added_torrent_is_listed_and_has_range_stream_endpoint() {
        let _guard = test_lock();
        let dir = temp_dir("stream");
        let (handle, port) = start_engine(&dir);

        // Build a tiny real torrent from a file on disk.
        let seed_dir = temp_dir("seed");
        let payload: Vec<u8> = (0..8192).map(|i| (i % 251) as u8).collect();
        std::fs::write(seed_dir.join("sample.bin"), &payload).unwrap();
        let created = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                librqbit::create_torrent(
                    &seed_dir.join("sample.bin"),
                    librqbit::CreateTorrentOptions {
                        piece_length: Some(16 * 1024),
                        ..Default::default()
                    },
                    &librqbit::spawn_utils::BlockingSpawner::new(1),
                )
                .await
            })
            .unwrap();
        let torrent_bytes = created.as_bytes().unwrap();

        unsafe {
            let mut err: *mut c_char = ptr::null_mut();
            let output_dir_c = CString::new(seed_dir.to_string_lossy().as_ref()).unwrap();
            let status_ptr = vesper_engine_add_torrent_bytes(
                handle,
                torrent_bytes.as_ptr(),
                torrent_bytes.len(),
                output_dir_c.as_ptr(),
                false,
                &mut err,
            );
            assert!(status_ptr.is_null() == false, "add failed");
            if !err.is_null() {
                panic!("add error: {}", take_error(err));
            }
            let status_json = take_string(status_ptr);
            let status: serde_json::Value = serde_json::from_str(&status_json).unwrap();
            let torrent_id = status["id"].as_u64().unwrap() as usize;
            assert_eq!(status["name"], "sample.bin");
            assert_eq!(status["files"].as_array().unwrap().len(), 1);

            let mut err: *mut c_char = ptr::null_mut();
            let list_json = take_string(vesper_engine_list(handle, &mut err));
            let list: TorrentListDto = serde_json::from_str(&list_json).unwrap();
            assert_eq!(list.torrents.len(), 1);
            assert_eq!(list.torrents[0].id, torrent_id);

            let mut err: *mut c_char = ptr::null_mut();
            let url_ptr = vesper_engine_stream_url(handle, torrent_id, 0, &mut err);
            assert!(url_ptr.is_null() == false, "stream url failed");
            assert!(err.is_null());
            let url = take_string(url_ptr);
            let expected_prefix = format!("http://127.0.0.1:{port}/torrents/{torrent_id}/stream/0");
            assert_eq!(url, expected_prefix);

            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_stream_url(handle, torrent_id, 3, &mut err).is_null());
            assert!(!err.is_null());
            let _ = take_error(err);

            // The stream URL must accept Range requests and serve the file.
            let (headers, body) = http_get(port, &format!("/torrents/{torrent_id}/stream/0"), "Range: bytes=0-15\r\n");
            assert!(headers.starts_with("HTTP/1.1 206"), "headers: {headers}");
            assert!(headers.to_ascii_lowercase().contains("accept-ranges: bytes"));
            assert_eq!(body.as_bytes(), &payload[..16]);
        }

        unsafe {
            vesper_engine_stop(handle);
        }
        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    #[test]
    fn select_only_file_focuses_one_file_and_rejects_invalid_inputs_without_panicking() {
        let _guard = test_lock();
        let dir = temp_dir("select-only");
        let (handle, _port) = start_engine(&dir);

        // Build a multi-file season-pack-like torrent from a directory.
        let seed_dir = temp_dir("select-only-seed");
        let season_dir = seed_dir.join("Show.S01");
        std::fs::create_dir_all(&season_dir).unwrap();
        std::fs::write(season_dir.join("episode1.mkv"), vec![1u8; 12 * 1024]).unwrap();
        std::fs::write(season_dir.join("episode2.mkv"), vec![2u8; 8 * 1024]).unwrap();
        std::fs::write(season_dir.join("readme.nfo"), b"notes").unwrap();

        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let created = runtime
            .block_on(async {
                librqbit::create_torrent(
                    &seed_dir,
                    librqbit::CreateTorrentOptions {
                        piece_length: Some(16 * 1024),
                        ..Default::default()
                    },
                    &librqbit::spawn_utils::BlockingSpawner::new(1),
                )
                .await
            })
            .unwrap();
        let torrent_bytes = created.as_bytes().unwrap();

        unsafe {
            let mut err: *mut c_char = ptr::null_mut();
            let output_dir_c = CString::new(dir.to_string_lossy().as_ref()).unwrap();
            let status_ptr = vesper_engine_add_torrent_bytes(
                handle,
                torrent_bytes.as_ptr(),
                torrent_bytes.len(),
                output_dir_c.as_ptr(),
                false,
                &mut err,
            );
            assert!(!status_ptr.is_null(), "add failed");
            if !err.is_null() {
                panic!("add error: {}", take_error(err));
            }
            let status: TorrentStatusDto =
                serde_json::from_str(&take_string(status_ptr)).unwrap();
            let torrent_id = status.id;
            assert_eq!(status.files.len(), 3);
            assert!(status.files.iter().all(|file| file.included));
            let episode2_index = status
                .files
                .iter()
                .find(|file| file.name.ends_with("episode2.mkv"))
                .expect("episode2.mkv must be present")
                .index;
            let other_index = status
                .files
                .iter()
                .find(|file| file.index != episode2_index)
                .unwrap()
                .index;

            // Selecting immediately after add must wait out librqbit's
            // initial check instead of failing with "can't update initializing
            // torrent".
            let mut err: *mut c_char = ptr::null_mut();
            let selected =
                vesper_engine_select_only_file(handle, torrent_id, episode2_index, &mut err);
            if !err.is_null() {
                panic!("select_only_file error: {}", take_error(err));
            }
            assert!(selected);
            assert!(err.is_null());

            let mut err: *mut c_char = ptr::null_mut();
            let refreshed_ptr = vesper_engine_status(handle, torrent_id, &mut err);
            assert!(err.is_null());
            let refreshed: TorrentStatusDto =
                serde_json::from_str(&take_string(refreshed_ptr)).unwrap();
            let included: Vec<usize> = refreshed
                .files
                .iter()
                .filter(|file| file.included)
                .map(|file| file.index)
                .collect();
            assert_eq!(included, vec![episode2_index]);
            assert!(refreshed.files[episode2_index]
                .name
                .ends_with("episode2.mkv"));

            // Re-selecting a different file replaces the previous selection.
            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_select_only_file(
                handle,
                torrent_id,
                other_index,
                &mut err
            ));
            assert!(err.is_null());
            let mut err: *mut c_char = ptr::null_mut();
            let refreshed_ptr = vesper_engine_status(handle, torrent_id, &mut err);
            assert!(err.is_null());
            let refreshed: TorrentStatusDto =
                serde_json::from_str(&take_string(refreshed_ptr)).unwrap();
            let included: Vec<usize> = refreshed
                .files
                .iter()
                .filter(|file| file.included)
                .map(|file| file.index)
                .collect();
            assert_eq!(included, vec![other_index]);

            // Invalid file index, missing torrent, and null handle all fail
            // cleanly with an error string.
            let mut err: *mut c_char = ptr::null_mut();
            assert!(!vesper_engine_select_only_file(handle, torrent_id, 99, &mut err));
            assert!(!err.is_null());
            let message = take_error(err);
            assert!(message.contains("out of range"), "{message}");

            let mut err: *mut c_char = ptr::null_mut();
            assert!(!vesper_engine_select_only_file(handle, 9999, 0, &mut err));
            assert!(!err.is_null());
            let _ = take_error(err);

            let mut err: *mut c_char = ptr::null_mut();
            assert!(!vesper_engine_select_only_file(ptr::null(), 0, 0, &mut err));
            assert!(!err.is_null());
            let _ = take_error(err);

            // A single-file torrent accepts file index 0.
            let single_seed = temp_dir("select-only-single");
            std::fs::write(single_seed.join("sample.bin"), vec![7u8; 4096]).unwrap();
            let single_created = runtime
                .block_on(async {
                    librqbit::create_torrent(
                        &single_seed.join("sample.bin"),
                        librqbit::CreateTorrentOptions {
                            piece_length: Some(16 * 1024),
                            ..Default::default()
                        },
                        &librqbit::spawn_utils::BlockingSpawner::new(1),
                    )
                    .await
                })
                .unwrap();
            let single_bytes = single_created.as_bytes().unwrap();
            let mut err: *mut c_char = ptr::null_mut();
            let single_ptr = vesper_engine_add_torrent_bytes(
                handle,
                single_bytes.as_ptr(),
                single_bytes.len(),
                output_dir_c.as_ptr(),
                true,
                &mut err,
            );
            assert!(!single_ptr.is_null());
            assert!(err.is_null(), "single add error: {}", take_error(err));
            let single_status: TorrentStatusDto =
                serde_json::from_str(&take_string(single_ptr)).unwrap();
            assert_eq!(single_status.files.len(), 1);

            let mut err: *mut c_char = ptr::null_mut();
            assert!(vesper_engine_select_only_file(
                handle,
                single_status.id,
                0,
                &mut err
            ));
            assert!(err.is_null());
            let mut err: *mut c_char = ptr::null_mut();
            let single_refreshed_ptr = vesper_engine_status(handle, single_status.id, &mut err);
            assert!(err.is_null());
            let single_refreshed: TorrentStatusDto =
                serde_json::from_str(&take_string(single_refreshed_ptr)).unwrap();
            assert_eq!(single_refreshed.files.len(), 1);
            assert!(single_refreshed.files[0].included);

            vesper_engine_stop(handle);
            let _ = std::fs::remove_dir_all(&single_seed);
        }
        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }
}
