use std::collections::HashSet;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{anyhow, bail, Context, Result};
use librqbit::api::TorrentIdOrHash;
use librqbit::http_api::{HttpApi, HttpApiOptions};
use librqbit::{
    AddTorrent, AddTorrentOptions, AddTorrentResponse, Api, DhtSessionConfig, ListenerMode,
    ListenerOptions, ManagedTorrent, Session, SessionOptions, TorrentStatsState,
};
use librqbit_dualstack_sockets::{BindOpts, TcpListener};
use tokio::runtime::{Handle, Runtime};
use tokio::task::JoinHandle;

use crate::models::{EngineConfig, TorrentFileDto, TorrentListDto, TorrentStatusDto};

/// Opaque handle returned to Swift. Owns the Tokio runtime, the librqbit
/// `Session`, and the localhost HTTP Range server task.
pub struct VesperEngineHandle {
    runtime: Mutex<Option<Runtime>>,
    runtime_handle: Handle,
    session: std::sync::Arc<Session>,
    http_port: u16,
    http_task: Mutex<Option<JoinHandle<()>>>,
    default_output_folder: PathBuf,
}

impl VesperEngineHandle {
    pub fn into_handle(self) -> *mut VesperEngineHandle {
        Box::into_raw(Box::new(self))
    }

    pub fn http_port(&self) -> u16 {
        self.http_port
    }

    pub fn add_magnet(
        &self,
        magnet_uri: &str,
        output_dir: Option<String>,
        paused: bool,
    ) -> Result<TorrentStatusDto> {
        let output_dir = self.resolve_output_dir(output_dir);
        self.runtime_handle
            .block_on(self.add_torrent_inner(
                AddTorrent::from_url(magnet_uri.to_string()),
                output_dir,
                paused,
            ))
    }

    pub fn add_torrent_bytes(
        &self,
        bytes: Vec<u8>,
        output_dir: Option<String>,
        paused: bool,
    ) -> Result<TorrentStatusDto> {
        if bytes.is_empty() {
            bail!("torrent data is empty");
        }
        let output_dir = self.resolve_output_dir(output_dir);
        self.runtime_handle
            .block_on(self.add_torrent_inner(AddTorrent::from_bytes(bytes), output_dir, paused))
    }

    async fn add_torrent_inner(
        &self,
        add: AddTorrent<'_>,
        output_dir: String,
        paused: bool,
    ) -> Result<TorrentStatusDto> {
        let options = AddTorrentOptions {
            paused,
            output_folder: Some(output_dir),
            overwrite: true,
            ..Default::default()
        };
        let response = self
            .session
            .add_torrent(add, Some(options))
            .await
            .context("failed to add torrent")?;
        match response {
            AddTorrentResponse::Added(id, handle) | AddTorrentResponse::AlreadyManaged(id, handle) => {
                Ok(status_from_handle(id, &handle))
            }
            AddTorrentResponse::ListOnly(_) => bail!("unexpected list-only torrent response"),
        }
    }

    pub fn stream_url(&self, torrent_id: usize, file_index: usize) -> Result<String> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;
        let file_count = handle
            .with_metadata(|m| m.info.iter_file_details().count())
            .context("torrent metadata is not available")?;
        if file_count == 0 {
            bail!("torrent {torrent_id} has no files");
        }
        if file_index >= file_count {
            bail!("file index {file_index} out of range (torrent {torrent_id} has {file_count} files)");
        }
        Ok(format!(
            "http://127.0.0.1:{}/torrents/{}/stream/{}",
            self.http_port, torrent_id, file_index
        ))
    }

    /// Restricts download/upload piece selection to a single file inside the
    /// torrent. This keeps a multi-file movie or season pack from spending
    /// swarm bandwidth on files the viewer is not streaming.
    pub fn select_only_file(&self, torrent_id: usize, file_index: usize) -> Result<()> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;
        let file_count = handle
            .with_metadata(|m| m.info.iter_file_details().count())
            .with_context(|| format!("torrent {torrent_id} metadata is not available"))?;
        if file_count == 0 {
            bail!("torrent {torrent_id} has no files");
        }
        if file_index >= file_count {
            bail!(
                "file index {file_index} out of range (torrent {torrent_id} has {file_count} files)"
            );
        }

        let only_files = HashSet::from([file_index]);
        self.runtime_handle.block_on(async {
            // A freshly added torrent runs an initial file check before it can
            // accept a selection update; wait for it instead of failing the
            // caller's request during that short window.
            tokio::time::timeout(Duration::from_secs(15), handle.wait_until_initialized())
                .await
                .map_err(|_| {
                    anyhow!("timed out waiting for torrent {torrent_id} to initialize")
                })?
                .with_context(|| format!("torrent {torrent_id} failed to initialize"))?;
            self.session
                .update_only_files(&handle, &only_files)
                .await
                .with_context(|| {
                    format!("failed to select file {file_index} for torrent {torrent_id}")
                })
        })
    }

    pub fn status(&self, torrent_id: usize) -> Result<TorrentStatusDto> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;
        Ok(status_from_handle(torrent_id, &handle))
    }

    pub fn list(&self) -> Result<TorrentListDto> {
        let mut torrents = self.session.with_torrents(|iter| {
            iter.map(|(id, handle)| status_from_handle(id, handle))
                .collect::<Vec<_>>()
        });
        torrents.sort_by_key(|t| t.id);
        Ok(TorrentListDto { torrents })
    }

    pub fn pause(&self, torrent_id: usize) -> Result<()> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;
        if handle.is_paused() {
            return Ok(());
        }
        self.runtime_handle
            .block_on(self.session.pause(&handle))
            .context("failed to pause torrent")
    }

    pub fn resume(&self, torrent_id: usize) -> Result<()> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;
        if !handle.is_paused() {
            return Ok(());
        }
        self.runtime_handle
            .block_on(self.session.unpause(&handle))
            .context("failed to resume torrent")
    }

    pub fn remove(&self, torrent_id: usize, delete_files: bool) -> Result<()> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;
        if handle.with_metadata(|_| ()).is_err() {
            // librqbit's Session::delete unwraps metadata that a magnet has not
            // resolved yet. The session removes the torrent from its table
            // before that panic, so contain it and treat a cleared slot as a
            // successful removal.
            let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                self.runtime_handle
                    .block_on(self.session.delete(TorrentIdOrHash::Id(torrent_id), delete_files))
            }));
            return match outcome {
                Ok(Ok(())) => Ok(()),
                Ok(Err(err)) => Err(err).context("failed to remove torrent"),
                Err(_) => {
                    if self
                        .session
                        .get(TorrentIdOrHash::Id(torrent_id))
                        .is_none()
                    {
                        Ok(())
                    } else {
                        bail!("librqbit panicked while removing unresolved torrent")
                    }
                }
            };
        }
        self.runtime_handle
            .block_on(self.session.delete(TorrentIdOrHash::Id(torrent_id), delete_files))
            .context("failed to remove torrent")
    }

    fn resolve_output_dir(&self, output_dir: Option<String>) -> String {
        output_dir
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| self.default_output_folder.to_string_lossy().into_owned())
    }
}

impl Drop for VesperEngineHandle {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.http_task.lock() {
            if let Some(task) = guard.take() {
                task.abort();
            }
        }
        if let Ok(mut guard) = self.runtime.lock() {
            if let Some(runtime) = guard.take() {
                let session = self.session.clone();
                // `Session::stop` cancels all torrent tasks (and sleeps ~1s).
                let _ = runtime.block_on(async move {
                    tokio::time::timeout(Duration::from_secs(2), session.stop()).await
                });
                runtime.shutdown_timeout(Duration::from_secs(1));
            }
        }
    }
}

fn status_from_handle(id: usize, handle: &Arc<ManagedTorrent>) -> TorrentStatusDto {
    let stats = handle.stats();
    let (state, paused) = match &stats.state {
        TorrentStatsState::Initializing { paused } => ("initializing", *paused),
        TorrentStatsState::Live => ("live", false),
        TorrentStatsState::Paused => ("paused", true),
        TorrentStatsState::Error => ("error", false),
    };

    let only_files = handle.only_files();
    let files = handle
        .with_metadata(|meta| {
            meta.info
                .iter_file_details()
                .enumerate()
                .map(|(index, detail)| TorrentFileDto {
                    index,
                    name: detail.filename.to_string(),
                    length: detail.len,
                    included: only_files
                        .as_ref()
                        .map(|indices| indices.contains(&index))
                        .unwrap_or(true),
                })
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();

    let (download_speed_bps, upload_speed_bps) = stats
        .live
        .as_ref()
        .map(|live| {
            (
                live.download_speed.as_bytes(),
                live.upload_speed.as_bytes(),
            )
        })
        .unwrap_or((0, 0));
    let (live_peers, seen_peers) = stats
        .live
        .as_ref()
        .map(|live| {
            let peer_stats = &live.snapshot.peer_stats;
            (peer_stats.live as u64, peer_stats.seen as u64)
        })
        .unwrap_or((0, 0));

    TorrentStatusDto {
        id,
        info_hash: handle.info_hash().as_string(),
        name: handle.name(),
        state: state.to_string(),
        paused,
        finished: stats.finished,
        progress_bytes: stats.progress_bytes,
        total_bytes: stats.total_bytes,
        uploaded_bytes: stats.uploaded_bytes,
        download_speed_bps,
        upload_speed_bps,
        live_peers,
        seen_peers,
        error: stats.error.or_else(|| {
            handle.with_state(|s| match s {
                librqbit::ManagedTorrentState::Error(err) => Some(format!("{err:?}")),
                _ => None,
            })
        }),
        output_folder: handle.output_folder().to_string_lossy().into_owned(),
        files,
    }
}

pub fn start(config: EngineConfig) -> Result<VesperEngineHandle> {
    let default_output_folder = match config.download_dir.as_ref() {
        Some(dir) if !dir.trim().is_empty() => PathBuf::from(dir),
        _ => std::env::temp_dir().join("vesper-torrent"),
    };
    std::fs::create_dir_all(&default_output_folder)
        .with_context(|| format!("failed to create download dir {:?}", default_output_folder))?;

    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("vesper-torrent")
        .enable_all()
        .build()
        .context("failed to build tokio runtime")?;
    let runtime_handle = runtime.handle().clone();

    let session_options = SessionOptions {
        dht: if config.disable_dht {
            None
        } else {
            Some(DhtSessionConfig {
                bootstrap_addrs: None,
                port: None,
                // Swift owns persistence; do not write DHT state into an unknown cwd.
                persistence: None,
            })
        },
        disable_trackers: config.disable_trackers,
        fastresume: false,
        persistence: None,
        listen: Some(ListenerOptions {
            // uTP alongside TCP lets librqbit reach peers on NAT/residential
            // networks that block or throttle plain TCP swarm connections.
            mode: ListenerMode::TcpAndUtp,
            listen_addr: SocketAddr::from(([0, 0, 0, 0], config.listen_port)),
            ipv4_only: config.ipv4_only,
            ..Default::default()
        }),
        concurrent_init_limit: config.concurrent_init_limit,
        peer_limit: config.peer_limit,
        ipv4_only: config.ipv4_only,
        client_name_and_version: Some("Vesper/1.0".to_string()),
        ..Default::default()
    };

    let (session, http_port, http_task) = runtime.block_on(async {
        let session = Session::new_with_opts(default_output_folder.clone(), session_options)
            .await
            .context("failed to start librqbit session")?;

        let api = Api::new(session.clone(), None, None);
        let http_api = HttpApi::new(
            api,
            Some(HttpApiOptions {
                read_only: false,
                basic_auth: None,
                allow_create: false,
                max_upload_body_size: None,
            }),
        );

        let listener = TcpListener::bind_tcp(
            SocketAddr::from(([127, 0, 0, 1], config.bind_port)),
            BindOpts {
                request_dualstack: false,
                reuseport: false,
                device: None,
            },
        )
        .map_err(|e| anyhow!("failed to bind localhost HTTP API: {e}"))?;
        let port = listener.bind_addr().port();
        let task = tokio::spawn(async move {
            if let Err(err) = http_api.make_http_api_and_run(listener, None).await {
                eprintln!("vesper-torrent HTTP API stopped: {err:#}");
            }
        });

        Ok::<_, anyhow::Error>((session, port, task))
    })?;

    Ok(VesperEngineHandle {
        runtime: Mutex::new(Some(runtime)),
        runtime_handle,
        session,
        http_port,
        http_task: Mutex::new(Some(http_task)),
        default_output_folder,
    })
}
