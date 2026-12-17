use std::ffi::{CStr, CString};
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use librqbit::{
    AddTorrent, AddTorrentOptions, ListenerMode, ListenerOptions, Session, SessionOptions,
};
use vesper_torrent::{
    vesper_engine_add_magnet, vesper_engine_cached_ranges, vesper_engine_http_port,
    vesper_engine_list, vesper_engine_pause, vesper_engine_remove, vesper_engine_resume,
    vesper_engine_start, vesper_engine_status, vesper_engine_stop, vesper_engine_stream_url,
    vesper_string_free, VesperEngineHandle,
};

struct Engine {
    handle: *mut VesperEngineHandle,
    port: u16,
}

impl Engine {
    fn start(config: serde_json::Value) -> Self {
        let config_c = CString::new(config.to_string()).unwrap();
        let mut err: *mut c_char = std::ptr::null_mut();
        let handle = unsafe { vesper_engine_start(config_c.as_ptr(), &mut err) };
        if !err.is_null() {
            let msg = unsafe { take_string(err) };
            panic!("engine start failed: {msg}");
        }
        assert!(!handle.is_null());
        let port = unsafe { vesper_engine_http_port(handle) };
        Self { handle, port }
    }

    fn add_magnet(&self, magnet: &str, dir: &Path, paused: bool) -> Result<usize, String> {
        let magnet_c = CString::new(magnet).unwrap();
        let dir_c = CString::new(dir.to_string_lossy().as_ref()).unwrap();
        let mut err: *mut c_char = std::ptr::null_mut();
        let ptr = unsafe {
            vesper_engine_add_magnet(self.handle, magnet_c.as_ptr(), dir_c.as_ptr(), paused, &mut err)
        };
        if !err.is_null() {
            return Err(unsafe { take_string(err) });
        }
        let json = unsafe { take_string(ptr) };
        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        Ok(value["id"].as_u64().unwrap() as usize)
    }

    fn list(&self) -> Vec<serde_json::Value> {
        let mut err: *mut c_char = std::ptr::null_mut();
        let ptr = unsafe { vesper_engine_list(self.handle, &mut err) };
        if !err.is_null() {
            panic!("list failed: {}", unsafe { take_string(err) });
        }
        let json = unsafe { take_string(ptr) };
        let value: serde_json::Value = serde_json::from_str(&json).unwrap();
        value["torrents"].as_array().cloned().unwrap_or_default()
    }

    fn status(&self, id: usize) -> serde_json::Value {
        let mut err: *mut c_char = std::ptr::null_mut();
        let ptr = unsafe { vesper_engine_status(self.handle, id, &mut err) };
        if !err.is_null() {
            panic!("status failed: {}", unsafe { take_string(err) });
        }
        serde_json::from_str(&unsafe { take_string(ptr) }).unwrap()
    }

    fn stream_url(&self, id: usize, file: usize) -> String {
        let mut err: *mut c_char = std::ptr::null_mut();
        let ptr = unsafe { vesper_engine_stream_url(self.handle, id, file, &mut err) };
        if !err.is_null() {
            panic!("stream_url failed: {}", unsafe { take_string(err) });
        }
        unsafe { take_string(ptr) }
    }

    fn cached_ranges(&self, id: usize, file: usize) -> String {
        let mut err: *mut c_char = std::ptr::null_mut();
        let ptr = unsafe { vesper_engine_cached_ranges(self.handle, id, file, &mut err) };
        if !err.is_null() {
            panic!("cached_ranges failed: {}", unsafe { take_string(err) });
        }
        unsafe { take_string(ptr) }
    }

    fn pause(&self, id: usize) {
        let mut err: *mut c_char = std::ptr::null_mut();
        assert!(unsafe { vesper_engine_pause(self.handle, id, &mut err) });
        assert!(err.is_null());
    }

    fn resume(&self, id: usize) {
        let mut err: *mut c_char = std::ptr::null_mut();
        assert!(unsafe { vesper_engine_resume(self.handle, id, &mut err) });
        assert!(err.is_null());
    }

    fn remove(&self, id: usize) {
        let mut err: *mut c_char = std::ptr::null_mut();
        assert!(unsafe { vesper_engine_remove(self.handle, id, false, &mut err) });
        assert!(err.is_null());
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            unsafe { vesper_engine_stop(self.handle) };
            self.handle = std::ptr::null_mut();
        }
    }
}

unsafe fn take_string(ptr: *mut c_char) -> String {
    assert!(!ptr.is_null());
    let value = CStr::from_ptr(ptr).to_str().unwrap().to_string();
    vesper_string_free(ptr);
    value
}

fn http_first_byte(port: u16, url: &str) -> Result<u8, String> {
    let path = url
        .split_once(&format!("127.0.0.1:{port}"))
        .map(|(_, p)| p)
        .unwrap_or("/");
    let addr: SocketAddr = ([127, 0, 0, 1], port).into();
    let mut stream = TcpStream::connect_timeout(&addr, Duration::from_secs(5))
        .map_err(|e| format!("connect: {e}"))?;
    stream
        .set_read_timeout(Some(Duration::from_secs(120)))
        .unwrap();
    let request = format!(
        "GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nRange: bytes=0-0\r\nConnection: close\r\n\r\n"
    );
    stream.write_all(request.as_bytes()).unwrap();
    let deadline = Instant::now() + Duration::from_secs(120);
    let mut raw = Vec::new();
    let mut buf = [0u8; 4096];
    loop {
        if let Some(idx) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
            if raw.len() > idx + 4 {
                return Ok(raw[idx + 4]);
            }
        }
        if Instant::now() > deadline {
            return Err("timeout reading first byte".into());
        }
        match stream.read(&mut buf) {
            Ok(0) => return Err("EOF before body".into()),
            Ok(n) => raw.extend_from_slice(&buf[..n]),
            Err(e)
                if e.kind() == std::io::ErrorKind::WouldBlock
                    || e.kind() == std::io::ErrorKind::TimedOut =>
            {
                continue
            }
            Err(e) => return Err(format!("read: {e}")),
        }
    }
}

fn temp_dir(label: &str) -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let dir = std::env::temp_dir().join(format!(
        "vesper-bench-{label}-{}-{nanos}",
        std::process::id()
    ));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

async fn wait_seeder(session: &std::sync::Arc<Session>, id: usize) {
    let handle = session
        .get(librqbit::api::TorrentIdOrHash::Id(id))
        .unwrap();
    handle.wait_until_initialized().await.unwrap();
    let deadline = Instant::now() + Duration::from_secs(600);
    while !handle.stats().finished {
        assert!(Instant::now() < deadline, "seeder did not finish checking");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

fn main() {
    let mode = std::env::args().nth(1).unwrap_or_else(|| "new".into());
    let size_mb: u64 = std::env::var("BENCH_SIZE_MB")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(3072);
    let piece_kb: u64 = std::env::var("BENCH_PIECE_KB")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(1024);

    let seed_dir = temp_dir("seed");
    let cache_dir = temp_dir("cache");
    let state_dir = temp_dir("state");
    let payload_path = seed_dir.join("movie.bin");
    {
        let file = std::fs::File::create(&payload_path).unwrap();
        file.set_len(size_mb * 1024 * 1024).unwrap();
    }

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()
        .unwrap();
    let (seeder_session, listen_addr, info_hash) = rt.block_on(async {
        let created = librqbit::create_torrent(
            &payload_path,
            librqbit::CreateTorrentOptions {
                piece_length: Some((piece_kb * 1024) as u32),
                ..Default::default()
            },
            &librqbit::spawn_utils::BlockingSpawner::new(1),
        )
        .await
        .unwrap();
        let torrent_bytes = created.as_bytes().unwrap();
        let info_hash = created.info_hash().as_string();
        println!(
            "setup: {size_mb} MiB sparse file, piece {} KiB, info_hash {info_hash}",
            piece_kb
        );

        let seeder_session = Session::new_with_opts(
            seed_dir.clone(),
            SessionOptions {
                dht: None,
                disable_trackers: true,
                listen: Some(ListenerOptions {
                    mode: ListenerMode::TcpOnly,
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
        let listen_addr = seeder_session.listen_addr().unwrap();
        let seeder_t0 = Instant::now();
        let seeder_handle = seeder_session
            .add_torrent(
                AddTorrent::from_bytes(torrent_bytes.clone()),
                Some(AddTorrentOptions {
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
        let seeder_id = seeder_handle.id();
        wait_seeder(&seeder_session, seeder_id).await;
        println!(
            "seeder ready on {listen_addr} in {:.3}s",
            seeder_t0.elapsed().as_secs_f64()
        );
        (seeder_session, listen_addr, info_hash)
    });

    let magnet = format!("magnet:?xt=urn:btih:{info_hash}");
    let base_config = |persist: bool| {
        let mut config = serde_json::json!({
            "downloadDir": cache_dir.to_string_lossy(),
            "bindPort": 0,
            "listenPort": 0,
            "disableDht": true,
            "disableTrackers": true,
            "ipv4Only": true,
            "concurrentInitLimit": 2,
            "initialPeers": [listen_addr.to_string()],
        });
        if persist {
            let session_dir = state_dir.join("session");
            let dht_file = state_dir.join("dht.json");
            config["sessionDir"] = serde_json::json!(session_dir.to_string_lossy());
            config["dhtStateFile"] = serde_json::json!(dht_file.to_string_lossy());
            config["homeDir"] = serde_json::json!(state_dir.to_string_lossy());
        }
        config
    };

    if mode == "legacy" {
        let engine = Engine::start(base_config(false));
        let t0 = Instant::now();
        let id = engine.add_magnet(&magnet, &cache_dir, false).unwrap();
        let url = engine.stream_url(id, 0);
        http_first_byte(engine.port, &url).unwrap();
        let first_open = t0.elapsed().as_secs_f64();
        let ranges = engine.cached_ranges(id, 0);
        println!("first_open: {first_open:.3}s cachedRanges={ranges}");
        engine.remove(id);
        std::thread::sleep(Duration::from_millis(200));

        let t0 = Instant::now();
        let id = engine.add_magnet(&magnet, &cache_dir, false).unwrap();
        let url = engine.stream_url(id, 0);
        http_first_byte(engine.port, &url).unwrap();
        let reopen_same = t0.elapsed().as_secs_f64();
        println!("reopen_same_run: {reopen_same:.3}s");
        engine.remove(id);
        drop(engine);

        let start_t0 = Instant::now();
        let engine = Engine::start(base_config(false));
        let t0 = Instant::now();
        let id = engine.add_magnet(&magnet, &cache_dir, false).unwrap();
        let url = engine.stream_url(id, 0);
        http_first_byte(engine.port, &url).unwrap();
        let reopen_restart = t0.elapsed().as_secs_f64();
        println!(
            "reopen_after_restart: {reopen_restart:.3}s (engine start {:.3}s)",
            start_t0.elapsed().as_secs_f64()
        );
        drop(engine);
    } else {
        let engine = Engine::start(base_config(true));
        let t0 = Instant::now();
        let id = engine.add_magnet(&magnet, &cache_dir, false).unwrap();
        let url = engine.stream_url(id, 0);
        http_first_byte(engine.port, &url).unwrap();
        let first_open = t0.elapsed().as_secs_f64();
        let ranges = engine.cached_ranges(id, 0);
        println!("first_open: {first_open:.3}s cachedRanges={ranges}");
        engine.pause(id);
        let paused = engine.status(id);
        println!("paused: state={} paused={}", paused["state"], paused["paused"]);

        let t0 = Instant::now();
        let managed = engine.list();
        let entry = managed
            .iter()
            .find(|t| t["infoHash"] == info_hash.as_str())
            .expect("paused torrent stays managed");
        let id = entry["id"].as_u64().unwrap() as usize;
        if entry["paused"].as_bool().unwrap() {
            engine.resume(id);
        }
        let url = engine.stream_url(id, 0);
        http_first_byte(engine.port, &url).unwrap();
        let reopen_same = t0.elapsed().as_secs_f64();
        println!("reopen_same_run: {reopen_same:.3}s (list+resume+first byte)");
        engine.pause(id);
        drop(engine);

        let start_t0 = Instant::now();
        let engine2 = Engine::start(base_config(true));
        let engine_start = start_t0.elapsed().as_secs_f64();
        let t0 = Instant::now();
        let managed = engine2.list();
        let entry = managed
            .iter()
            .find(|t| t["infoHash"] == info_hash.as_str())
            .expect("restored torrent stays managed");
        let id = entry["id"].as_u64().unwrap() as usize;
        if entry["paused"].as_bool().unwrap() {
            engine2.resume(id);
        }
        let url = engine2.stream_url(id, 0);
        http_first_byte(engine2.port, &url).unwrap();
        let reopen_restart = t0.elapsed().as_secs_f64();
        println!(
            "reopen_after_restart: resume->first byte {reopen_restart:.3}s (engine start {engine_start:.3}s)"
        );
        drop(engine2);
    }

    drop(seeder_session);
    let _ = std::fs::remove_dir_all(&seed_dir);
    let _ = std::fs::remove_dir_all(&cache_dir);
    let _ = std::fs::remove_dir_all(&state_dir);
}
