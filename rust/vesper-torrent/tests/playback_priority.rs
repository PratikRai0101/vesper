//! How long the player waits for the part of the film it is about to show.
//!
//! Real peers differ widely in speed. These tests put a slow peer on the
//! piece the player needs, with quicker peers around it, and measure when the
//! first bytes at the playback position arrive.

use std::io::SeekFrom;
use std::net::SocketAddr;
use std::num::NonZeroU32;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use librqbit::limits::LimitsConfig;
use librqbit::{
    AddTorrent, AddTorrentOptions, CreateTorrentOptions, ListenerMode, ListenerOptions,
    ManagedTorrent, Session, SessionOptions,
};
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio::net::{TcpListener, TcpStream};

const MB: usize = 1024 * 1024;
const PIECE: usize = 4 * MB;
const PIECES: usize = 16;

struct Scratch(PathBuf);

impl Scratch {
    fn new(label: &str) -> Self {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("vesper-{label}-{}-{nanos}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }

    fn dir(&self, name: &str) -> PathBuf {
        let dir = self.0.join(name);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Bytes that differ from piece to piece, so a misplaced chunk is noticed.
fn film() -> Vec<u8> {
    let mut state = 0x9E37_79B9_7F4A_7C15u64;
    let mut out = Vec::with_capacity(PIECE * PIECES);
    while out.len() < PIECE * PIECES {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        out.extend_from_slice(&state.to_le_bytes());
    }
    out
}

fn options(upload_bps: Option<u32>, listen: bool) -> SessionOptions {
    SessionOptions {
        dht: None,
        disable_trackers: true,
        disable_local_service_discovery: true,
        listen: listen.then(|| ListenerOptions {
            mode: ListenerMode::TcpOnly,
            listen_addr: SocketAddr::from(([127, 0, 0, 1], 0)),
            ipv4_only: true,
            ..Default::default()
        }),
        ipv4_only: true,
        ratelimits: LimitsConfig {
            upload_bps: upload_bps.and_then(NonZeroU32::new),
            download_bps: None,
        },
        ..Default::default()
    }
}

struct Seeder {
    _session: Arc<Session>,
    addr: SocketAddr,
    file: PathBuf,
}

async fn seeder(dir: PathBuf, data: &[u8], torrent: &[u8], upload_bps: u32) -> Seeder {
    let file = dir.join("film.bin");
    std::fs::write(&file, data).unwrap();
    let session = Session::new_with_opts(dir.clone(), options(Some(upload_bps), true))
        .await
        .unwrap();
    let handle = add(&session, torrent, &dir, None).await;
    assert!(handle.stats().finished, "seeder must have the whole film");
    Seeder {
        addr: session.listen_addr().unwrap(),
        _session: session,
        file,
    }
}

async fn add(
    session: &Arc<Session>,
    torrent: &[u8],
    dir: &Path,
    peers: Option<Vec<SocketAddr>>,
) -> Arc<ManagedTorrent> {
    let handle = session
        .add_torrent(
            AddTorrent::from_bytes(torrent.to_vec()),
            Some(AddTorrentOptions {
                output_folder: Some(dir.to_string_lossy().into_owned()),
                overwrite: true,
                initial_peers: peers,
                ..Default::default()
            }),
        )
        .await
        .unwrap()
        .into_handle()
        .unwrap();
    handle.wait_until_initialized().await.unwrap();
    handle
}

/// Forwards to `target`, but only starts talking after `delay`.
async fn late(target: SocketAddr, delay: Duration) -> SocketAddr {
    let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((mut from, _)) = listener.accept().await {
            tokio::spawn(async move {
                tokio::time::sleep(delay).await;
                if let Ok(mut to) = TcpStream::connect(target).await {
                    let _ = tokio::io::copy_bidirectional(&mut from, &mut to).await;
                }
            });
        }
    });
    addr
}

async fn torrent_of(file: &Path) -> Vec<u8> {
    librqbit::create_torrent(
        file,
        CreateTorrentOptions {
            piece_length: Some(PIECE as u32),
            ..Default::default()
        },
        &librqbit::spawn_utils::BlockingSpawner::new(1),
    )
    .await
    .unwrap()
    .as_bytes()
    .unwrap()
    .to_vec()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn quick_peers_finish_the_piece_the_player_waits_for() {
    let scratch = Scratch::new("priority");
    let data = film();
    let source = scratch.dir("source").join("film.bin");
    std::fs::write(&source, &data).unwrap();
    let torrent = torrent_of(&source).await;

    let slow = seeder(scratch.dir("slow"), &data, &torrent, 64 * 1024).await;
    let mut peers = vec![slow.addr];
    let mut quick = Vec::new();
    for index in 0..3 {
        let s = seeder(scratch.dir(&format!("quick{index}")), &data, &torrent, MB as u32).await;
        peers.push(late(s.addr, Duration::from_secs(1)).await);
        quick.push(s);
    }

    let out = scratch.dir("out");
    let session = Session::new_with_opts(out.clone(), options(None, false))
        .await
        .unwrap();
    let handle = add(&session, &torrent, &out, Some(peers)).await;
    let mut stream = handle.clone().stream(0).await.unwrap();
    let mut buf = vec![0u8; 64 * 1024];

    // Alone, the slow peer needs 64 s for one piece; the quick ones together
    // need under 2 s.
    let limit = Duration::from_secs(60);
    let begun = Instant::now();
    tokio::time::timeout(limit, stream.read_exact(&mut buf))
        .await
        .expect("the film never started")
        .unwrap();
    let start = begun.elapsed();
    assert_eq!(buf, data[..buf.len()]);

    let target = PIECE * 12 + 12345;
    let begun = Instant::now();
    stream.seek(SeekFrom::Start(target as u64)).await.unwrap();
    tokio::time::timeout(limit, stream.read_exact(&mut buf))
        .await
        .expect("the film never went on after the jump")
        .unwrap();
    let jump = begun.elapsed();
    assert_eq!(buf, data[target..target + buf.len()]);

    println!("start {start:?}, jump {jump:?}");
    assert!(start < Duration::from_secs(10), "start took {start:?}");
    assert!(jump < Duration::from_secs(10), "jump took {jump:?}");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_peer_with_bad_data_does_not_spoil_the_film() {
    let scratch = Scratch::new("bad-peer");
    let data = film();
    let source = scratch.dir("source").join("film.bin");
    std::fs::write(&source, &data).unwrap();
    let torrent = torrent_of(&source).await;

    let mut peers = Vec::new();
    let mut seeders = Vec::new();
    for index in 0..3 {
        let s = seeder(scratch.dir(&format!("seed{index}")), &data, &torrent, 8 * MB as u32).await;
        peers.push(s.addr);
        seeders.push(s);
    }
    // Goes bad after its own check, so it still claims to have every piece.
    std::fs::write(&seeders[0].file, vec![0xAA; data.len()]).unwrap();

    let out = scratch.dir("out");
    let session = Session::new_with_opts(out.clone(), options(None, false))
        .await
        .unwrap();
    let handle = add(&session, &torrent, &out, Some(peers)).await;
    let mut stream = handle.clone().stream(0).await.unwrap();
    let mut got = Vec::new();
    let begun = Instant::now();
    tokio::time::timeout(Duration::from_secs(90), stream.read_to_end(&mut got))
        .await
        .expect("the film never finished")
        .unwrap();
    let stats = handle.stats();
    println!("finished in {:?}, {stats}", begun.elapsed());
    assert!(got == data, "the film was damaged");
}

/// Forwards to `target` with every byte arriving `delay` later.
async fn far(target: SocketAddr, delay: Duration) -> SocketAddr {
    async fn pump(
        mut from: impl tokio::io::AsyncRead + Unpin + Send + 'static,
        mut to: impl tokio::io::AsyncWrite + Unpin + Send + 'static,
        delay: Duration,
    ) {
        use tokio::io::AsyncWriteExt;
        let (tx, mut rx) = tokio::sync::mpsc::channel::<(Instant, Vec<u8>)>(4096);
        tokio::spawn(async move {
            while let Some((due, bytes)) = rx.recv().await {
                tokio::time::sleep_until(due.into()).await;
                if to.write_all(&bytes).await.is_err() {
                    return;
                }
            }
        });
        let mut buf = vec![0u8; 16 * 1024];
        while let Ok(n @ 1..) = from.read(&mut buf).await {
            if tx.send((Instant::now() + delay, buf[..n].to_vec())).await.is_err() {
                return;
            }
        }
    }
    let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((from, _)) = listener.accept().await {
            if let Ok(to) = TcpStream::connect(target).await {
                let (from_read, from_write) = from.into_split();
                let (to_read, to_write) = to.into_split();
                tokio::spawn(pump(from_read, to_write, delay));
                tokio::spawn(pump(to_read, from_write, delay));
            }
        }
    });
    addr
}

/// Sharing a piece must not cost speed or fetch much twice. Peers are far away
/// (200 ms there and back) and unequal, and the whole film is read.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn playing_through_uses_the_whole_line() {
    let scratch = Scratch::new("through");
    let data = film();
    let source = scratch.dir("source").join("film.bin");
    std::fs::write(&source, &data).unwrap();
    let torrent = torrent_of(&source).await;

    let mut seeders = Vec::new();
    let mut peers = Vec::new();
    for (index, kbps) in [3072, 2048, 1024, 512, 64].into_iter().enumerate() {
        let s = seeder(scratch.dir(&format!("s{index}")), &data, &torrent, kbps * 1024).await;
        peers.push(far(s.addr, Duration::from_millis(100)).await);
        seeders.push(s);
    }
    let out = scratch.dir("out");
    let session = Session::new_with_opts(out.clone(), options(None, false))
        .await
        .unwrap();
    let handle = add(&session, &torrent, &out, Some(peers)).await;
    let begun = Instant::now();
    let mut stream = handle.clone().stream(0).await.unwrap();
    let mut got = vec![0u8; data.len()];
    stream.read_exact(&mut got[..1]).await.unwrap();
    let start = begun.elapsed();
    tokio::time::timeout(Duration::from_secs(120), stream.read_exact(&mut got[1..]))
        .await
        .expect("the film never finished")
        .unwrap();
    let took = begun.elapsed();
    let fetched = handle.stats().live.unwrap().snapshot.fetched_bytes;
    let twice = fetched as f64 / data.len() as f64 - 1.0;
    println!("start {start:?}, through {took:?}, {:.1}% fetched twice", twice * 100.0);
    assert!(got == data, "the film was damaged");
    // 6.6 MB/s in all: 64 MB in just under 10 s at best.
    assert!(took < Duration::from_secs(20), "took {took:?}");
    assert!(twice < 0.10, "{:.1}% fetched twice", twice * 100.0);
}
