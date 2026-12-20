//! Vesper's embedded P2P torrent engine.
//!
//! Exposes a small, panic-safe C-FFI surface around `librqbit`. All data
//! crosses the boundary as UTF-8 JSON; streaming video bytes never pass
//! through this FFI. Instead `librqbit` serves files over a localhost HTTP
//! Range endpoint (`http://127.0.0.1:<port>/torrents/<id>/stream/<file>`)
//! and Swift hands that URL to the video player.

mod engine;
mod models;
mod persistence;

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;

use anyhow::{anyhow, bail, Context, Result};
use serde::Serialize;

pub use engine::VesperEngineHandle;
pub use models::{CachedRangeDto, EngineConfig, TorrentFileDto, TorrentListDto, TorrentStatusDto};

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

/// Returns a JSON array of merged cached spans for one file, as 0...1
/// fractions of the file's length. Returns `[]` while the torrent initializes.
///
/// # Safety
/// `handle` must be a live engine handle and `err_out` null or a valid
/// out-pointer.
#[no_mangle]
pub unsafe extern "C" fn vesper_engine_cached_ranges(
    handle: *const VesperEngineHandle,
    torrent_id: usize,
    file_index: usize,
    err_out: *mut *mut c_char,
) -> *mut c_char {
    ffi_guard(err_out, ptr::null_mut(), || {
        let engine = engine_ref(handle)?;
        let ranges = engine.cached_ranges(torrent_id, file_index)?;
        json_ptr(&ranges)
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

    fn start_engine_with_config(config: serde_json::Value) -> *mut VesperEngineHandle {
        let config_c = CString::new(config.to_string()).unwrap();
        let mut err: *mut c_char = ptr::null_mut();
        let handle = unsafe { vesper_engine_start(config_c.as_ptr(), &mut err) };
        if !err.is_null() {
            panic!("engine start failed: {}", unsafe { take_error(err) });
        }
        assert!(handle.is_null() == false, "engine failed to start");
        handle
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
        let handle = start_engine_with_config(config);
        let port = unsafe { vesper_engine_http_port(handle) };
        (handle, port)
    }

    fn persisted_config(
        download_dir: &PathBuf,
        root: &PathBuf,
        initial_peers: Option<Vec<String>>,
    ) -> serde_json::Value {
        let session_dir = root
            .join("Library/Application Support/Vesper/TorrentEngine/session");
        let dht_file = root.join("Library/Application Support/Vesper/TorrentEngine/dht.json");
        let mut config = serde_json::json!({
            "downloadDir": download_dir.to_string_lossy(),
            "bindPort": 0,
            "listenPort": 0,
            "disableDht": true,
            "disableTrackers": true,
            "ipv4Only": true,
            "concurrentInitLimit": 2,
            "sessionDir": session_dir.to_string_lossy(),
            "dhtStateFile": dht_file.to_string_lossy(),
            "homeDir": root.to_string_lossy(),
        });
        if let Some(peers) = initial_peers {
            config["initialPeers"] = serde_json::json!(peers);
        }
        config
    }

    unsafe fn add_torrent_bytes_checked(
        handle: *const VesperEngineHandle,
        bytes: &[u8],
        output_dir: &PathBuf,
        paused: bool,
    ) -> TorrentStatusDto {
        let dir_c = CString::new(output_dir.to_string_lossy().as_ref()).unwrap();
        let mut err: *mut c_char = ptr::null_mut();
        let status_ptr = vesper_engine_add_torrent_bytes(
            handle,
            bytes.as_ptr(),
            bytes.len(),
            dir_c.as_ptr(),
            paused,
            &mut err,
        );
        if !err.is_null() {
            panic!("add_torrent_bytes failed: {}", take_error(err));
        }
        serde_json::from_str(&take_string(status_ptr)).unwrap()
    }

    unsafe fn add_magnet_checked(
        handle: *const VesperEngineHandle,
        magnet: &str,
        output_dir: &PathBuf,
        paused: bool,
    ) -> TorrentStatusDto {
        let magnet_c = CString::new(magnet).unwrap();
        let dir_c = CString::new(output_dir.to_string_lossy().as_ref()).unwrap();
        let mut err: *mut c_char = ptr::null_mut();
        let status_ptr =
            vesper_engine_add_magnet(handle, magnet_c.as_ptr(), dir_c.as_ptr(), paused, &mut err);
        if !err.is_null() {
            panic!("add_magnet failed: {}", take_error(err));
        }
        serde_json::from_str(&take_string(status_ptr)).unwrap()
    }

    unsafe fn status_checked(
        handle: *const VesperEngineHandle,
        torrent_id: usize,
    ) -> TorrentStatusDto {
        let mut err: *mut c_char = ptr::null_mut();
        let ptr = vesper_engine_status(handle, torrent_id, &mut err);
        if !err.is_null() {
            panic!("status failed: {}", take_error(err));
        }
        serde_json::from_str(&take_string(ptr)).unwrap()
    }

    unsafe fn list_checked(handle: *const VesperEngineHandle) -> TorrentListDto {
        let mut err: *mut c_char = ptr::null_mut();
        let ptr = vesper_engine_list(handle, &mut err);
        if !err.is_null() {
            panic!("list failed: {}", take_error(err));
        }
        serde_json::from_str(&take_string(ptr)).unwrap()
    }

    unsafe fn cached_ranges_checked(
        handle: *const VesperEngineHandle,
        torrent_id: usize,
        file_index: usize,
    ) -> Vec<CachedRangeDto> {
        let mut err: *mut c_char = ptr::null_mut();
        let ptr = vesper_engine_cached_ranges(handle, torrent_id, file_index, &mut err);
        if !err.is_null() {
            panic!("cached_ranges failed: {}", take_error(err));
        }
        serde_json::from_str(&take_string(ptr)).unwrap()
    }

    unsafe fn pause_checked(handle: *const VesperEngineHandle, torrent_id: usize) {
        let mut err: *mut c_char = ptr::null_mut();
        assert!(vesper_engine_pause(handle, torrent_id, &mut err));
        if !err.is_null() {
            panic!("pause failed: {}", take_error(err));
        }
    }

    unsafe fn resume_checked(handle: *const VesperEngineHandle, torrent_id: usize) {
        let mut err: *mut c_char = ptr::null_mut();
        assert!(vesper_engine_resume(handle, torrent_id, &mut err));
        if !err.is_null() {
            panic!("resume failed: {}", take_error(err));
        }
    }

    unsafe fn wait_until_initialized(
        handle: *const VesperEngineHandle,
        torrent_id: usize,
    ) -> TorrentStatusDto {
        let deadline = std::time::Instant::now() + Duration::from_secs(20);
        loop {
            let status = status_checked(handle, torrent_id);
            if status.state != "initializing" {
                return status;
            }
            assert!(std::time::Instant::now() < deadline, "torrent initialization timed out");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    unsafe fn wait_until_state(
        handle: *const VesperEngineHandle,
        torrent_id: usize,
        expected: &str,
    ) -> TorrentStatusDto {
        let deadline = std::time::Instant::now() + Duration::from_secs(25);
        loop {
            let status = status_checked(handle, torrent_id);
            if status.state == expected {
                return status;
            }
            assert!(
                std::time::Instant::now() < deadline,
                "torrent did not reach {expected}; last state {status:?}"
            );
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    fn pattern_bytes(len: usize) -> Vec<u8> {
        (0..len)
            .map(|index| ((index % 251) as u8).wrapping_add(1))
            .collect()
    }

    fn create_torrent_bytes(path: &PathBuf, piece_length: u32) -> Vec<u8> {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let created = runtime
            .block_on(async {
                librqbit::create_torrent(
                    path,
                    librqbit::CreateTorrentOptions {
                        piece_length: Some(piece_length),
                        ..Default::default()
                    },
                    &librqbit::spawn_utils::BlockingSpawner::new(1),
                )
                .await
            })
            .unwrap();
        created.as_bytes().unwrap().to_vec()
    }

    fn info_hash_of(torrent_bytes: &[u8]) -> String {
        librqbit::torrent_from_bytes(torrent_bytes)
            .unwrap()
            .info_hash
            .as_string()
    }

    fn write_single_file_with_pieces(
        dest: &PathBuf,
        original: &[u8],
        piece_length: usize,
        pieces: &[usize],
    ) {
        let mut data = vec![0u8; original.len()];
        for piece in pieces {
            let start = piece * piece_length;
            let end = ((piece + 1) * piece_length).min(original.len());
            if start < original.len() {
                data[start..end].copy_from_slice(&original[start..end]);
            }
        }
        std::fs::write(dest, data).unwrap();
    }

    fn assert_range_close(actual: &CachedRangeDto, start: f64, end: f64) {
        assert!(
            (actual.start - start).abs() < 1e-6 && (actual.end - end).abs() < 1e-6,
            "expected [{start}, {end}], got [{}, {}]",
            actual.start,
            actual.end
        );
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
    fn magnet_nobody_answers_fails_instead_of_waiting_forever() {
        let _guard = test_lock();
        let dir = temp_dir("silent-magnet");
        // A peer that accepts connections but never says anything.
        let peer = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let config = EngineConfig {
            download_dir: Some(dir.to_string_lossy().into_owned()),
            disable_dht: true,
            disable_trackers: true,
            initial_peers: Some(vec![peer.local_addr().unwrap().to_string()]),
            ..Default::default()
        };
        let config = CString::new(serde_json::to_string(&config).unwrap()).unwrap();
        unsafe {
            let mut err: *mut c_char = ptr::null_mut();
            let handle = vesper_engine_start(config.as_ptr(), &mut err);
            assert!(!handle.is_null());

            let magnet = CString::new(format!("magnet:?xt=urn:btih:{}", "ab".repeat(20))).unwrap();
            let started = std::time::Instant::now();
            let mut err: *mut c_char = ptr::null_mut();
            let result =
                vesper_engine_add_magnet(handle, magnet.as_ptr(), ptr::null(), false, &mut err);
            assert!(result.is_null());
            assert!(!err.is_null());
            let message = take_error(err);
            assert!(message.contains("no peers"), "{message}");
            assert!(started.elapsed() < Duration::from_secs(20));
            vesper_engine_stop(handle);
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

    #[test]
    fn cached_ranges_ffi_reports_empty_partial_complete_and_shared_pieces() {
        let _guard = test_lock();

        // Single-file torrent: 64 KiB, 16 KiB pieces.
        let payload = pattern_bytes(64 * 1024);
        let piece_len = 16 * 1024usize;
        let seed_dir = temp_dir("cached-single-seed");
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent_bytes = create_torrent_bytes(&seed_file, piece_len as u32);

        let run_single = |pieces: &[usize]| -> Vec<CachedRangeDto> {
            let root = temp_dir("cached-single");
            let out = root.join("out");
            std::fs::create_dir_all(&out).unwrap();
            let handle = start_engine_with_config(persisted_config(&root, &root, None));
            write_single_file_with_pieces(&out.join("movie.bin"), &payload, piece_len, pieces);
            let added = unsafe { add_torrent_bytes_checked(handle, &torrent_bytes, &out, true) };
            let initialized = unsafe { wait_until_initialized(handle, added.id) };
            assert_eq!(initialized.state, "paused", "initialized: {initialized:?}");
            let ranges = unsafe { cached_ranges_checked(handle, added.id, 0) };
            // Paused torrents still expose cached ranges.
            assert_eq!(
                unsafe { status_checked(handle, added.id) }.progress_bytes,
                (pieces.len() * piece_len) as u64
            );
            unsafe { vesper_engine_stop(handle) };
            let _ = std::fs::remove_dir_all(&root);
            ranges
        };

        // Empty.
        assert!(run_single(&[]).is_empty());

        // Partial: first and last pieces.
        let partial = run_single(&[0, 3]);
        assert_eq!(partial.len(), 2);
        assert_range_close(&partial[0], 0.0, 0.25);
        assert_range_close(&partial[1], 0.75, 1.0);

        // Complete.
        let complete = run_single(&[0, 1, 2, 3]);
        assert_eq!(complete.len(), 1);
        assert_range_close(&complete[0], 0.0, 1.0);

        // Multi-file torrent with shared boundary pieces:
        // Show.S01/a.mkv = 40 KiB (pieces 0, 1, first 8 KiB of piece 2)
        // Show.S01/b.mkv = 24 KiB (last 8 KiB of piece 2, plus piece 3)
        let show_seed = temp_dir("cached-show-seed");
        let show_dir = show_seed.join("Show.S01");
        std::fs::create_dir_all(&show_dir).unwrap();
        let a_payload: Vec<u8> = (0..40 * 1024)
            .map(|index| ((index % 239) as u8).wrapping_add(2))
            .collect();
        let b_payload: Vec<u8> = (0..24 * 1024)
            .map(|index| ((index % 233) as u8).wrapping_add(3))
            .collect();
        std::fs::write(show_dir.join("a.mkv"), &a_payload).unwrap();
        std::fs::write(show_dir.join("b.mkv"), &b_payload).unwrap();
        let show_torrent = create_torrent_bytes(&show_seed, 16 * 1024);

        let root = temp_dir("cached-show");
        let out = root.join("out");
        let out_show = out.join("Show.S01");
        std::fs::create_dir_all(&out_show).unwrap();
        // Full-length zero files, with only shared piece 2 (bytes 32..48 KiB of
        // the torrent) copied from the original files.
        let mut a_out = vec![0u8; a_payload.len()];
        a_out[32 * 1024..40 * 1024].copy_from_slice(&a_payload[32 * 1024..40 * 1024]);
        std::fs::write(out_show.join("a.mkv"), a_out).unwrap();
        let mut b_out = vec![0u8; b_payload.len()];
        b_out[0..8 * 1024].copy_from_slice(&b_payload[0..8 * 1024]);
        std::fs::write(out_show.join("b.mkv"), b_out).unwrap();

        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let added = unsafe { add_torrent_bytes_checked(handle, &show_torrent, &out, true) };
        let initialized = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(initialized.files.len(), 2);
        let a_index = initialized
            .files
            .iter()
            .find(|file| file.name.ends_with("a.mkv"))
            .unwrap()
            .index;
        let b_index = initialized
            .files
            .iter()
            .find(|file| file.name.ends_with("b.mkv"))
            .unwrap()
            .index;
        let a_ranges = unsafe { cached_ranges_checked(handle, added.id, a_index) };
        assert_eq!(a_ranges.len(), 1);
        assert_range_close(&a_ranges[0], 0.8, 1.0);
        let b_ranges = unsafe { cached_ranges_checked(handle, added.id, b_index) };
        assert_eq!(b_ranges.len(), 1);
        assert_range_close(&b_ranges[0], 0.0, 8192.0 / 24576.0);
        // Out-of-range file fails cleanly.
        let mut err: *mut c_char = ptr::null_mut();
        assert!(unsafe { vesper_engine_cached_ranges(handle, added.id, 99, &mut err) }.is_null());
        assert!(!err.is_null());
        let message = unsafe { take_error(err) };
        assert!(message.contains("out of range"), "{message}");
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&show_seed);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    #[test]
    fn reopen_same_run_and_after_restart_skip_full_check_and_stay_paused() {
        let _guard = test_lock();
        let payload = pattern_bytes(256 * 1024);
        let piece_len = 16 * 1024usize;
        let seed_dir = temp_dir("reopen-seed");
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent_bytes = create_torrent_bytes(&seed_file, piece_len as u32);
        let info_hash = info_hash_of(&torrent_bytes);

        let root = temp_dir("reopen-root");
        let out_dir = root
            .join("Library/Application Support/Vesper/StreamCache")
            .join(&info_hash);
        std::fs::create_dir_all(&out_dir).unwrap();
        write_single_file_with_pieces(&out_dir.join("movie.bin"), &payload, piece_len, &[0, 1]);
        let config = persisted_config(&root, &root, None);

        let handle = start_engine_with_config(config.clone());
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent_bytes, &out_dir, true) };
        let initialized = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(initialized.state, "paused");
        assert_eq!(initialized.progress_bytes, (2 * piece_len) as u64);

        // While stopped, all bytes are now valid on disk. A full check would
        // mark all 16 pieces, so smaller progress proves no full recheck.
        std::fs::write(out_dir.join("movie.bin"), &payload).unwrap();

        unsafe { resume_checked(handle, added.id) };
        let resumed = unsafe { status_checked(handle, added.id) };
        assert_eq!(resumed.state, "live");
        assert_eq!(resumed.progress_bytes, (2 * piece_len) as u64);
        let ranges = unsafe { cached_ranges_checked(handle, added.id, 0) };
        assert_eq!(ranges.len(), 1);
        assert_range_close(&ranges[0], 0.0, 2.0 / 16.0);
        unsafe { pause_checked(handle, added.id) };
        let paused = unsafe { status_checked(handle, added.id) };
        assert_eq!(paused.state, "paused");
        assert_eq!(paused.progress_bytes, (2 * piece_len) as u64);
        unsafe { vesper_engine_stop(handle) };

        // Restart from persistence: restored paused, fastresume keeps the
        // trusted snapshot instead of hashing the full file.
        let handle2 = start_engine_with_config(config.clone());
        let listed = unsafe { list_checked(handle2) };
        assert_eq!(listed.torrents.len(), 1);
        let restored = &listed.torrents[0];
        assert_eq!(restored.info_hash, info_hash);
        assert!(restored.paused, "restored torrent must be paused");
        assert_eq!(restored.output_folder, out_dir.to_string_lossy());
        let initialized2 = unsafe { wait_until_initialized(handle2, restored.id) };
        assert_eq!(initialized2.state, "paused");
        assert!(initialized2.paused);
        assert_eq!(initialized2.progress_bytes, (2 * piece_len) as u64);
        assert_eq!(initialized2.live_peers, 0);
        std::thread::sleep(Duration::from_millis(200));
        let still_paused = unsafe { status_checked(handle2, restored.id) };
        assert_eq!(still_paused.live_peers, 0);
        assert_eq!(still_paused.uploaded_bytes, 0);
        let ranges2 = unsafe { cached_ranges_checked(handle2, restored.id, 0) };
        assert_eq!(ranges2.len(), 1);
        assert_range_close(&ranges2[0], 0.0, 2.0 / 16.0);
        unsafe { resume_checked(handle2, restored.id) };
        assert_eq!(unsafe { status_checked(handle2, restored.id) }.state, "live");
        unsafe { vesper_engine_stop(handle2) };

        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    #[test]
    fn moved_container_path_remaps_output_folder_and_keeps_fastresume() {
        let _guard = test_lock();
        let payload = pattern_bytes(256 * 1024);
        let piece_len = 16 * 1024usize;
        let seed_dir = temp_dir("move-seed");
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent_bytes = create_torrent_bytes(&seed_file, piece_len as u32);
        let info_hash = info_hash_of(&torrent_bytes);

        let old_root = temp_dir("move-old");
        let old_out = old_root
            .join("Library/Application Support/Vesper/StreamCache")
            .join(&info_hash);
        std::fs::create_dir_all(&old_out).unwrap();
        write_single_file_with_pieces(&old_out.join("movie.bin"), &payload, piece_len, &[0]);
        let old_config = persisted_config(&old_root, &old_root, None);
        let handle = start_engine_with_config(old_config);
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent_bytes, &old_out, true) };
        let initialized = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(initialized.progress_bytes, piece_len as u64);
        unsafe { vesper_engine_stop(handle) };

        let new_root = temp_dir("move-new-parent").join("moved-container");
        std::fs::rename(&old_root, &new_root).unwrap();
        let new_out = new_root
            .join("Library/Application Support/Vesper/StreamCache")
            .join(&info_hash);
        // Full valid data at the new path; only fastresume keeps progress at 1 piece.
        std::fs::write(new_out.join("movie.bin"), &payload).unwrap();

        let handle2 = start_engine_with_config(persisted_config(&new_root, &new_root, None));
        let listed = unsafe { list_checked(handle2) };
        assert_eq!(listed.torrents.len(), 1);
        let restored = &listed.torrents[0];
        assert_eq!(
            restored.output_folder,
            new_out.to_string_lossy(),
            "stale container output folder must be remapped"
        );
        let initialized2 = unsafe { wait_until_initialized(handle2, restored.id) };
        assert!(initialized2.paused);
        assert_eq!(initialized2.progress_bytes, piece_len as u64);
        assert_eq!(initialized2.output_folder, new_out.to_string_lossy());
        unsafe { vesper_engine_stop(handle2) };

        let _ = std::fs::remove_dir_all(new_root.parent().unwrap());
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    fn setup_persisted_fixture(label: &str) -> (PathBuf, PathBuf, Vec<u8>, Vec<u8>, String) {
        let payload = pattern_bytes(256 * 1024);
        let piece_len = 16 * 1024usize;
        let seed_dir = temp_dir(&format!("{label}-seed"));
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent_bytes = create_torrent_bytes(&seed_file, piece_len as u32);
        let info_hash = info_hash_of(&torrent_bytes);
        let root = temp_dir(label);
        let out_dir = root
            .join("Library/Application Support/Vesper/StreamCache")
            .join(&info_hash);
        std::fs::create_dir_all(&out_dir).unwrap();
        write_single_file_with_pieces(&out_dir.join("movie.bin"), &payload, piece_len, &[0, 1]);
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent_bytes, &out_dir, true) };
        let initialized = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(initialized.progress_bytes, 32 * 1024);
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&seed_dir);
        (root, out_dir, torrent_bytes, payload, info_hash)
    }

    #[test]
    fn corrupt_or_missing_persistence_falls_back_to_full_check() {
        let _guard = test_lock();
        let piece_len = 16 * 1024usize;
        let total = 256 * 1024u64;
        let session_rel = "Library/Application Support/Vesper/TorrentEngine/session";

        // Corrupt session.json: engine starts, ignores it, and a fresh add does
        // a full check (all 16 pieces are valid on disk).
        let (root, out_dir, torrent, payload, _hash) = setup_persisted_fixture("corrupt-session");
        std::fs::write(out_dir.join("movie.bin"), &payload).unwrap();
        std::fs::write(root.join(session_rel).join("session.json"), b"{not valid json").unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        assert!(unsafe { list_checked(handle) }.torrents.is_empty());
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent, &out_dir, true) };
        let initialized = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(initialized.progress_bytes, total, "full check expected");
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);

        // Missing session.json.
        let (root, out_dir, torrent, payload, _hash) = setup_persisted_fixture("missing-session");
        std::fs::write(out_dir.join("movie.bin"), &payload).unwrap();
        std::fs::remove_file(root.join(session_rel).join("session.json")).unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        assert!(unsafe { list_checked(handle) }.torrents.is_empty());
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent, &out_dir, true) };
        let initialized = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(initialized.progress_bytes, total, "full check expected");
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);

        // Corrupt fastresume manifest: restored torrent exists but its bitv is
        // discarded, so the sampled fastresume cannot be trusted and the full
        // check marks every valid piece.
        let (root, out_dir, _torrent, payload, hash) = setup_persisted_fixture("corrupt-manifest");
        std::fs::write(out_dir.join("movie.bin"), &payload).unwrap();
        std::fs::write(
            root.join(session_rel).join("fastresume_manifest.json"),
            b"not-json",
        )
        .unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let listed = unsafe { list_checked(handle) };
        assert_eq!(listed.torrents.len(), 1);
        let initialized = unsafe { wait_until_initialized(handle, listed.torrents[0].id) };
        assert_eq!(initialized.progress_bytes, total, "full check expected");
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);
        let _ = hash;

        // Corrupt canonical .bitv (torn write): the trusted snapshot replaces
        // it, so no garbage bits are ever trusted.
        let (root, out_dir, _torrent, payload, hash) = setup_persisted_fixture("corrupt-bitv");
        std::fs::write(out_dir.join("movie.bin"), &payload).unwrap();
        let bitv_path = root.join(session_rel).join(format!("{hash}.bitv"));
        let bitv_len = std::fs::metadata(&bitv_path).map(|m| m.len()).unwrap_or(2);
        std::fs::write(&bitv_path, vec![0xFFu8; bitv_len.max(2) as usize]).unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let listed = unsafe { list_checked(handle) };
        assert_eq!(listed.torrents.len(), 1);
        let initialized = unsafe { wait_until_initialized(handle, listed.torrents[0].id) };
        assert!(initialized.paused);
        assert_eq!(initialized.progress_bytes, 32 * 1024);
        let ranges = unsafe { cached_ranges_checked(handle, listed.torrents[0].id, 0) };
        assert_eq!(ranges.len(), 1);
        assert_range_close(&ranges[0], 0.0, 2.0 / 16.0);
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);

        // Corrupt trusted snapshot (.fr): checksum mismatch discards it and the
        // canonical bitv, falling back to the full check.
        let (root, out_dir, _torrent, payload, _hash) = setup_persisted_fixture("corrupt-snapshot");
        std::fs::write(out_dir.join("movie.bin"), &payload).unwrap();
        let session_dir = root.join(session_rel);
        let snapshot = std::fs::read_dir(&session_dir)
            .unwrap()
            .flatten()
            .map(|entry| entry.path())
            .find(|path| path.extension().and_then(|e| e.to_str()) == Some("fr"))
            .expect("fixture should have written a trusted snapshot");
        let mut bytes = std::fs::read(&snapshot).unwrap();
        bytes[0] ^= 0xFF;
        std::fs::write(&snapshot, bytes).unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let listed = unsafe { list_checked(handle) };
        assert_eq!(listed.torrents.len(), 1);
        let initialized = unsafe { wait_until_initialized(handle, listed.torrents[0].id) };
        assert!(initialized.paused);
        assert_eq!(initialized.progress_bytes, total, "full check expected");
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);

        let _ = piece_len;
    }

    #[test]
    fn live_torrent_restored_from_disk_stays_paused_with_no_announce() {
        let _guard = test_lock();
        let payload = pattern_bytes(64 * 1024);
        let seed_dir = temp_dir("restore-paused-seed");
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent_bytes = create_torrent_bytes(&seed_file, 16 * 1024);
        let info_hash = info_hash_of(&torrent_bytes);
        let root = temp_dir("restore-paused-root");
        let out_dir = root
            .join("Library/Application Support/Vesper/StreamCache")
            .join(&info_hash);
        std::fs::create_dir_all(&out_dir).unwrap();
        std::fs::write(out_dir.join("movie.bin"), &payload).unwrap();
        let config = persisted_config(&root, &root, None);

        let handle = start_engine_with_config(config.clone());
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent_bytes, &out_dir, false) };
        let live = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(live.state, "live");
        // Stop the engine while the torrent is live (simulates process exit).
        unsafe { vesper_engine_stop(handle) };

        let handle2 = start_engine_with_config(config);
        let listed = unsafe { list_checked(handle2) };
        assert_eq!(listed.torrents.len(), 1);
        assert!(listed.torrents[0].paused);
        let restored = unsafe { wait_until_initialized(handle2, listed.torrents[0].id) };
        assert_eq!(restored.state, "paused");
        assert!(restored.paused);
        std::thread::sleep(Duration::from_millis(250));
        let later = unsafe { status_checked(handle2, listed.torrents[0].id) };
        assert_eq!(later.live_peers, 0);
        assert_eq!(later.uploaded_bytes, 0);
        let session_json: serde_json::Value = serde_json::from_slice(
            &std::fs::read(
                root.join("Library/Application Support/Vesper/TorrentEngine/session/session.json"),
            )
            .unwrap(),
        )
        .unwrap();
        for (_, entry) in session_json["torrents"].as_object().unwrap() {
            assert_eq!(entry["is_paused"].as_bool(), Some(true));
        }
        unsafe { vesper_engine_stop(handle2) };
        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    #[test]
    fn local_seeder_streams_and_survives_pause_resume_and_restart() {
        let _guard = test_lock();
        let payload: Vec<u8> = std::iter::repeat_with(|| b"vesper-local-seeder-payload-0123456789".iter().copied())
            .flatten()
            .take(128 * 1024)
            .collect();
        let seed_dir = temp_dir("seeder-seed");
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent_bytes = create_torrent_bytes(&seed_file, 16 * 1024);
        let info_hash = info_hash_of(&torrent_bytes);

        let seeder_rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .unwrap();
        let (seeder_session, listen_addr) = seeder_rt.block_on(async {
            let session = librqbit::Session::new_with_opts(
                seed_dir.clone(),
                librqbit::SessionOptions {
                    dht: None,
                    disable_trackers: true,
                    listen: Some(librqbit::ListenerOptions {
                        mode: librqbit::ListenerMode::TcpOnly,
                        listen_addr: SocketAddr::from(([127, 0, 0, 1], 0)),
                        ipv4_only: true,
                        ..Default::default()
                    }),
                    ipv4_only: true,
                    ..Default::default()
                },
            )
            .await
            .unwrap();
            let addr = session.listen_addr().unwrap();
            let handle = session
                .add_torrent(
                    librqbit::AddTorrent::from_bytes(torrent_bytes.clone()),
                    Some(librqbit::AddTorrentOptions {
                        paused: false,
                        output_folder: Some(seed_dir.to_string_lossy().into_owned()),
                        overwrite: true,
                        ..Default::default()
                    }),
                )
                .await
                .unwrap()
                .into_handle()
                .unwrap();
            handle.wait_until_initialized().await.unwrap();
            let deadline = std::time::Instant::now() + Duration::from_secs(20);
            while !handle.stats().finished {
                assert!(std::time::Instant::now() < deadline, "seeder did not finish check");
                tokio::time::sleep(Duration::from_millis(25)).await;
            }
            (session, addr)
        });

        let root = temp_dir("seeder-client");
        let out_dir = root
            .join("Library/Application Support/Vesper/StreamCache")
            .join(&info_hash);
        std::fs::create_dir_all(&out_dir).unwrap();
        let config = persisted_config(&root, &root, Some(vec![listen_addr.to_string()]));
        let magnet = format!("magnet:?xt=urn:btih:{info_hash}");

        let handle = start_engine_with_config(config.clone());
        let port = unsafe { vesper_engine_http_port(handle) };
        let added = unsafe { add_magnet_checked(handle, &magnet, &out_dir, false) };
        let url = unsafe {
            let mut err: *mut c_char = ptr::null_mut();
            let ptr = vesper_engine_stream_url(handle, added.id, 0, &mut err);
            assert!(err.is_null());
            take_string(ptr)
        };
        let path = format!("/torrents/{}/stream/0", added.id);
        assert!(url.contains(&path));
        let (headers, body) = http_get(port, &path, "Range: bytes=0-15\r\n");
        assert!(headers.starts_with("HTTP/1.1 206"), "headers: {headers}");
        assert_eq!(body.as_bytes(), &payload[..16]);

        unsafe { pause_checked(handle, added.id) };
        let paused = unsafe { status_checked(handle, added.id) };
        assert_eq!(paused.state, "paused");
        assert_eq!(paused.live_peers, 0);
        assert_eq!(paused.upload_speed_bps, 0);
        assert!(!unsafe { cached_ranges_checked(handle, added.id, 0) }.is_empty());
        unsafe { resume_checked(handle, added.id) };
        let (headers, body) = http_get(port, &path, "Range: bytes=0-1023\r\n");
        assert!(headers.starts_with("HTTP/1.1 206"), "headers: {headers}");
        assert_eq!(body.as_bytes(), &payload[..1024]);
        unsafe { pause_checked(handle, added.id) };
        unsafe { vesper_engine_stop(handle) };

        // Restart: restored paused, resume serves cached bytes.
        let handle2 = start_engine_with_config(config);
        let listed = unsafe { list_checked(handle2) };
        assert_eq!(listed.torrents.len(), 1);
        assert!(listed.torrents[0].paused);
        let restored = listed.torrents[0].id;
        let initialized = unsafe { wait_until_initialized(handle2, restored) };
        assert!(initialized.paused);
        unsafe { resume_checked(handle2, restored) };
        let port2 = unsafe { vesper_engine_http_port(handle2) };
        let (headers, body) = http_get(
            port2,
            &format!("/torrents/{restored}/stream/0"),
            "Range: bytes=0-15\r\n",
        );
        assert!(headers.starts_with("HTTP/1.1 206"), "headers: {headers}");
        assert_eq!(body.as_bytes(), &payload[..16]);
        unsafe { vesper_engine_stop(handle2) };

        drop(seeder_session);
        drop(seeder_rt);
        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    #[test]
    fn dht_state_file_is_written_and_corrupt_state_does_not_block_start() {
        let _guard = test_lock();
        let dir = temp_dir("dht-state");
        let dht_file = dir.join("dht.json");
        let config = serde_json::json!({
            "downloadDir": dir.to_string_lossy(),
            "bindPort": 0,
            "listenPort": 0,
            "disableDht": false,
            "disableTrackers": true,
            "ipv4Only": true,
            "dhtStateFile": dht_file.to_string_lossy(),
            "dhtDumpIntervalSecs": 1,
        });
        let handle = start_engine_with_config(config.clone());
        let deadline = std::time::Instant::now() + Duration::from_secs(8);
        while !dht_file.exists() {
            assert!(std::time::Instant::now() < deadline, "DHT state was not dumped");
            std::thread::sleep(Duration::from_millis(50));
        }
        unsafe { vesper_engine_stop(handle) };

        std::fs::write(&dht_file, b"{broken dht state").unwrap();
        let handle2 = start_engine_with_config(config);
        let listed = unsafe { list_checked(handle2) };
        assert!(listed.torrents.is_empty());
        unsafe { vesper_engine_stop(handle2) };
        let _ = std::fs::remove_dir_all(&dir);
    }
    #[test]
    fn resume_while_initializing_is_applied_and_pause_remove_or_reopen_cancel_it() {
        let _guard = test_lock();
        let piece_len = 32 * 1024usize;
        let total = 128 * 1024 * 1024u64;
        let seed_dir = temp_dir("init-resume-seed");
        let seed_file = seed_dir.join("big.bin");
        {
            let file = std::fs::File::create(&seed_file).unwrap();
            file.set_len(total).unwrap();
        }
        let torrent = create_torrent_bytes(&seed_file, piece_len as u32);

        // 1. Resume issued while the initial check is running must take effect.
        let root = temp_dir("init-resume-a");
        let out = root.join("out");
        std::fs::create_dir_all(&out).unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent, &out, true) };
        let initial = unsafe { status_checked(handle, added.id) };
        assert_eq!(initial.state, "initializing", "expected initializing, got {initial:?}");
        let ranges = unsafe { cached_ranges_checked(handle, added.id, 0) };
        assert!(ranges.is_empty(), "cachedRanges must be empty while initializing: {ranges:?}");
        unsafe { resume_checked(handle, added.id) };
        let live = unsafe { wait_until_state(handle, added.id, "live") };
        assert!(!live.paused);
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);

        // 2. Pause right after a pending resume cancels it.
        let root = temp_dir("init-resume-b");
        let out = root.join("out");
        std::fs::create_dir_all(&out).unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent, &out, true) };
        assert_eq!(unsafe { status_checked(handle, added.id) }.state, "initializing");
        unsafe { resume_checked(handle, added.id) };
        unsafe { pause_checked(handle, added.id) };
        let paused = unsafe { wait_until_state(handle, added.id, "paused") };
        assert!(paused.paused);
        std::thread::sleep(Duration::from_millis(250));
        let still = unsafe { status_checked(handle, added.id) };
        assert_eq!(still.state, "paused", "cancelled resume must stay paused");
        assert_eq!(still.live_peers, 0);
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);

        // 3. Remove right after a pending resume must end the wait at once.
        let root = temp_dir("init-resume-c");
        let out = root.join("out");
        std::fs::create_dir_all(&out).unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent, &out, true) };
        assert_eq!(unsafe { status_checked(handle, added.id) }.state, "initializing");
        unsafe { resume_checked(handle, added.id) };
        let started = std::time::Instant::now();
        let mut err: *mut c_char = ptr::null_mut();
        assert!(unsafe { vesper_engine_remove(handle, added.id, false, &mut err) });
        if !err.is_null() {
            panic!("remove failed: {}", unsafe { take_error(err) });
        }
        assert!(
            started.elapsed() < Duration::from_secs(3),
            "remove waited too long: {:?}",
            started.elapsed()
        );
        assert!(unsafe { list_checked(handle) }.torrents.is_empty());
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);

        // 4. Pausing a live-intent check and resuming it must not wedge in
        //    librqbit's initializing state.
        let root = temp_dir("init-resume-d");
        let out = root.join("out");
        std::fs::create_dir_all(&out).unwrap();
        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent, &out, false) };
        let initial = unsafe { status_checked(handle, added.id) };
        if initial.state == "initializing" {
            unsafe { pause_checked(handle, added.id) };
            let paused = unsafe { status_checked(handle, added.id) };
            assert!(paused.paused);
            assert_eq!(unsafe { cached_ranges_checked(handle, added.id, 0) }.len(), 0);
            unsafe { resume_checked(handle, added.id) };
            let live = unsafe { wait_until_state(handle, added.id, "live") };
            assert!(!live.paused);
        }
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    #[test]
    fn adding_same_info_hash_in_different_folder_uses_requested_folder() {
        let _guard = test_lock();
        let payload = pattern_bytes(64 * 1024);
        let piece_len = 16 * 1024usize;
        let seed_dir = temp_dir("folder-switch-seed");
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent = create_torrent_bytes(&seed_file, piece_len as u32);

        let root = temp_dir("folder-switch");
        let out_a = root.join("cache-folder");
        let out_b = root.join("download-folder");
        std::fs::create_dir_all(&out_a).unwrap();
        std::fs::create_dir_all(&out_b).unwrap();
        write_single_file_with_pieces(&out_a.join("movie.bin"), &payload, piece_len, &[0, 1]);
        std::fs::write(out_b.join("movie.bin"), &payload).unwrap();

        let handle = start_engine_with_config(persisted_config(&root, &root, None));
        let added_a = unsafe { add_torrent_bytes_checked(handle, &torrent, &out_a, true) };
        let init_a = unsafe { wait_until_initialized(handle, added_a.id) };
        assert_eq!(init_a.progress_bytes, (2 * piece_len) as u64);
        assert_eq!(init_a.output_folder, out_a.to_string_lossy());

        let added_b = unsafe { add_torrent_bytes_checked(handle, &torrent, &out_b, true) };
        let init_b = unsafe { wait_until_initialized(handle, added_b.id) };
        assert_eq!(init_b.output_folder, out_b.to_string_lossy());
        assert_eq!(init_b.progress_bytes, (4 * piece_len) as u64);
        let listed = unsafe { list_checked(handle) };
        assert_eq!(listed.torrents.len(), 1, "same info hash must exist once");
        assert_eq!(listed.torrents[0].output_folder, out_b.to_string_lossy());
        // Old folder's bytes are left untouched.
        assert!(out_a.join("movie.bin").exists());

        // Re-adding in the same folder reuses the existing torrent.
        let added_b_again = unsafe { add_torrent_bytes_checked(handle, &torrent, &out_b, true) };
        assert_eq!(added_b_again.id, added_b.id);
        assert_eq!(unsafe { list_checked(handle) }.torrents.len(), 1);

        // Switching folders back moves the active torrent to the requested folder.
        let added_a2 = unsafe { add_torrent_bytes_checked(handle, &torrent, &out_a, true) };
        let init_a2 = unsafe { wait_until_initialized(handle, added_a2.id) };
        assert_eq!(init_a2.output_folder, out_a.to_string_lossy());
        assert_eq!(init_a2.progress_bytes, (2 * piece_len) as u64);

        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

    #[test]
    fn data_saved_by_previous_build_without_session_state_loads_and_streams() {
        let _guard = test_lock();
        let payload = pattern_bytes(96 * 1024);
        let piece_len = 16 * 1024usize;
        let seed_dir = temp_dir("legacy-seed");
        let seed_file = seed_dir.join("movie.bin");
        std::fs::write(&seed_file, &payload).unwrap();
        let torrent = create_torrent_bytes(&seed_file, piece_len as u32);

        let root = temp_dir("legacy-root");
        let out = root.join("StreamCache").join(info_hash_of(&torrent));
        std::fs::create_dir_all(&out).unwrap();
        std::fs::write(out.join("movie.bin"), &payload).unwrap();

        // The shipped build started without sessionDir / dhtStateFile.
        let config = serde_json::json!({
            "downloadDir": root.to_string_lossy(),
            "bindPort": 0,
            "listenPort": 0,
            "disableDht": true,
            "disableTrackers": true,
            "ipv4Only": true,
            "concurrentInitLimit": 2,
        });
        let handle = start_engine_with_config(config);
        let port = unsafe { vesper_engine_http_port(handle) };
        let added = unsafe { add_torrent_bytes_checked(handle, &torrent, &out, true) };
        let initialized = unsafe { wait_until_initialized(handle, added.id) };
        assert_eq!(initialized.progress_bytes, payload.len() as u64);
        let ranges = unsafe { cached_ranges_checked(handle, added.id, 0) };
        assert_eq!(ranges.len(), 1);
        assert_range_close(&ranges[0], 0.0, 1.0);

        unsafe { resume_checked(handle, added.id) };
        let (headers, body) = http_get(
            port,
            &format!("/torrents/{}/stream/0", added.id),
            "Range: bytes=0-31\r\n",
        );
        assert!(headers.starts_with("HTTP/1.1 206"), "headers: {headers}");
        assert_eq!(body.as_bytes(), &payload[..32]);
        unsafe { vesper_engine_stop(handle) };
        let _ = std::fs::remove_dir_all(&root);
        let _ = std::fs::remove_dir_all(&seed_dir);
    }

}
