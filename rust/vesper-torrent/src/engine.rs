use std::collections::{HashMap, HashSet};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use anyhow::{anyhow, bail, Context, Result};
use librqbit::api::TorrentIdOrHash;
use librqbit::http_api::{HttpApi, HttpApiOptions};
use librqbit::{
    AddTorrent, AddTorrentOptions, AddTorrentResponse, Api, DhtSessionConfig, ListenerMode,
    ListenerOptions, ManagedTorrent, Session, SessionOptions, SessionPersistenceConfig,
    TorrentStatsState,
};
use librqbit_dualstack_sockets::{BindOpts, TcpListener};
use tokio::runtime::{Handle, Runtime};
use tokio::task::JoinHandle;

use crate::models::{CachedRangeDto, EngineConfig, TorrentFileDto, TorrentListDto, TorrentStatusDto};
use crate::persistence::{self, FastresumeStore};

const MAX_CACHED_RANGES: usize = 200;
/// Each changed snapshot costs two fsyncs, so it stays infrequent. Pause,
/// remove and shutdown also write one; a kill only re-fetches the last pieces.
const SNAPSHOT_INTERVAL: Duration = Duration::from_secs(10);
/// Longest wait for a magnet link's file list.
const METADATA_TIMEOUT: Duration = Duration::from_secs(if cfg!(test) { 5 } else { 45 });

struct PendingResume {
    token: u64,
    cancel: Option<tokio::sync::oneshot::Sender<()>>,
}

/// Opaque handle returned to Swift. Owns the Tokio runtime, the librqbit
/// `Session`, and the localhost HTTP Range server task.
pub struct VesperEngineHandle {
    runtime: Mutex<Option<Runtime>>,
    runtime_handle: Handle,
    session: Arc<Session>,
    api: Api,
    http_port: u16,
    http_task: Mutex<Option<JoinHandle<()>>>,
    default_output_folder: PathBuf,
    fastresume_store: Option<Arc<FastresumeStore>>,
    snapshot_task: Mutex<Option<JoinHandle<()>>>,
    initial_peers: Vec<SocketAddr>,
    pending_resumes: Arc<Mutex<HashMap<usize, PendingResume>>>,
    /// Torrents whose live-intent initial check was asked to pause. librqbit
    /// leaves these in the initializing state with no running check; resuming
    /// must call unpause directly so it restarts the check.
    paused_during_init: Mutex<HashSet<usize>>,
    transition_lock: Arc<tokio::sync::Mutex<()>>,
    next_resume_token: AtomicU64,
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
        let hash = librqbit::Magnet::parse(magnet_uri)
            .ok()
            .and_then(|magnet| magnet.as_id20())
            .map(|hash| hash.as_string());
        self.prepare_output_folder(hash.as_deref(), &output_dir)?;
        let (id, handle) = self.runtime_handle.block_on(self.add_torrent_inner(
            AddTorrent::from_url(magnet_uri.to_string()),
            output_dir,
            paused,
        ))?;
        self.reconcile_added_state(id, &handle, paused)?;
        let status = status_from_handle(id, &handle);
        self.spawn_initial_snapshot_wait(handle);
        Ok(status)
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
        let hash = librqbit::torrent_from_bytes(&bytes)
            .ok()
            .map(|torrent| torrent.info_hash.as_string());
        self.prepare_output_folder(hash.as_deref(), &output_dir)?;
        let (id, handle) = self.runtime_handle.block_on(self.add_torrent_inner(
            AddTorrent::from_bytes(bytes),
            output_dir,
            paused,
        ))?;
        self.reconcile_added_state(id, &handle, paused)?;
        let status = status_from_handle(id, &handle);
        self.spawn_initial_snapshot_wait(handle);
        Ok(status)
    }

    async fn add_torrent_inner(
        &self,
        add: AddTorrent<'_>,
        output_dir: String,
        paused: bool,
    ) -> Result<(usize, Arc<ManagedTorrent>)> {
        let options = AddTorrentOptions {
            paused,
            output_folder: Some(output_dir),
            overwrite: true,
            initial_peers: if self.initial_peers.is_empty() {
                None
            } else {
                Some(self.initial_peers.clone())
            },
            ..Default::default()
        };
        // A magnet link has no file list until a peer sends it. librqbit would
        // wait for one forever, and callers queue up behind this request.
        let response = tokio::time::timeout(
            METADATA_TIMEOUT,
            self.session.add_torrent(add, Some(options)),
        )
        .await
        .map_err(|_| anyhow!("no peers: nobody sharing this torrent answered"))?
        .context("failed to add torrent")?;
        match response {
            AddTorrentResponse::Added(id, handle) | AddTorrentResponse::AlreadyManaged(id, handle) => {
                Ok((id, handle))
            }
            AddTorrentResponse::ListOnly(_) => bail!("unexpected list-only torrent response"),
        }
    }

    fn spawn_initial_snapshot_wait(&self, handle: Arc<ManagedTorrent>) {
        let Some(store) = self.fastresume_store.clone() else {
            return;
        };
        let api = self.api.clone();
        let session = self.session.clone();
        self.runtime_handle.spawn(async move {
            if matches!(
                tokio::time::timeout(
                    Duration::from_secs(600),
                    handle.wait_until_initialized(),
                )
                .await,
                Ok(Ok(()))
            ) {
                snapshot_fastresume(&api, &session, &store);
            }
        });
    }

    fn prepare_output_folder(&self, info_hash: Option<&str>, output_dir: &str) -> Result<()> {
        let Some(hash) = info_hash else {
            return Ok(());
        };
        let existing = self.session.with_torrents(|iter| {
            let mut found = None;
            for (id, handle) in iter {
                if handle.info_hash().as_string().eq_ignore_ascii_case(hash) {
                    found = Some((id, handle.clone()));
                    break;
                }
            }
            found
        });
        let Some((existing_id, existing_handle)) = existing else {
            return Ok(());
        };
        if same_output_folder(existing_handle.output_folder(), Path::new(output_dir)) {
            return Ok(());
        }
        // librqbit returns AlreadyManaged purely by info hash and ignores the
        // requested output folder. Remove the old-folder entry without
        // deleting its files so the add below opens in the requested folder.
        self.remove(existing_id, false)
    }

    fn reconcile_added_state(
        &self,
        torrent_id: usize,
        handle: &Arc<ManagedTorrent>,
        paused: bool,
    ) -> Result<()> {
        if paused {
            if !handle.is_paused() {
                self.pause(torrent_id)?;
            }
        } else if handle.is_paused() {
            self.resume(torrent_id)?;
        }
        Ok(())
    }

    fn cancel_pending_resume(&self, torrent_id: usize) {
        let removed = match self.pending_resumes.lock() {
            Ok(mut map) => map.remove(&torrent_id),
            Err(_) => None,
        };
        if let Some(pending) = removed {
            if let Some(cancel) = pending.cancel {
                let _ = cancel.send(());
            }
        }
    }

    fn schedule_pending_resume(&self, torrent_id: usize, handle: Arc<ManagedTorrent>) {
        let (token, cancel_rx) = {
            let mut map = match self.pending_resumes.lock() {
                Ok(guard) => guard,
                Err(_) => return,
            };
            if let Some(previous) = map.remove(&torrent_id) {
                if let Some(cancel) = previous.cancel {
                    let _ = cancel.send(());
                }
            }
            let token = self.next_resume_token.fetch_add(1, Ordering::Relaxed);
            let (cancel_tx, cancel_rx) = tokio::sync::oneshot::channel();
            map.insert(
                torrent_id,
                PendingResume {
                    token,
                    cancel: Some(cancel_tx),
                },
            );
            (token, cancel_rx)
        };
        let pending = self.pending_resumes.clone();
        let transition = self.transition_lock.clone();
        let session = self.session.clone();
        self.runtime_handle.spawn(async move {
            let wait = tokio::time::timeout(Duration::from_secs(600), handle.wait_until_initialized());
            tokio::pin!(wait);
            tokio::select! {
                _ = cancel_rx => return,
                result = &mut wait => {
                    if !matches!(result, Ok(Ok(()))) {
                        clear_pending_resume(&pending, torrent_id, token);
                        return;
                    }
                }
            }
            let _guard = transition.lock().await;
            {
                let mut map = match pending.lock() {
                    Ok(guard) => guard,
                    Err(_) => return,
                };
                match map.get(&torrent_id) {
                    Some(entry) if entry.token == token => {
                        map.remove(&torrent_id);
                    }
                    _ => return,
                }
            }
            let Some(current) = session.get(TorrentIdOrHash::Id(torrent_id)) else {
                return;
            };
            if !Arc::ptr_eq(&current, &handle) || !current.is_paused() {
                return;
            }
            let _ = session.unpause(&current).await;
        });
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

    /// Sorted, non-overlapping byte spans of one file that are verified on
    /// disk, expressed as 0...1 fractions. Returns an empty list while the
    /// torrent is initializing or in error, and never blocks on I/O.
    pub fn cached_ranges(&self, torrent_id: usize, file_index: usize) -> Result<Vec<CachedRangeDto>> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;

        match &handle.stats().state {
            TorrentStatsState::Initializing { .. } | TorrentStatsState::Error => {
                return Ok(Vec::new());
            }
            _ => {}
        }

        let file_info = handle
            .with_metadata(|meta| {
                let file = meta.file_infos.get(file_index)?;
                Some((
                    file.offset_in_torrent,
                    file.len,
                    meta.lengths().default_piece_length(),
                    meta.lengths().total_length(),
                ))
            })
            .context("torrent metadata is not available")?;
        let Some((file_offset, file_len, piece_length, total_length)) = file_info else {
            bail!(
                "file index {file_index} out of range (torrent {torrent_id} has {} files)",
                handle
                    .with_metadata(|meta| meta.file_infos.len())
                    .unwrap_or_default()
            );
        };

        let (have_bits, _total_pieces) = match self.api.api_dump_haves(TorrentIdOrHash::Id(torrent_id)) {
            Ok(value) => value,
            Err(_) => return Ok(Vec::new()),
        };
        let byte_spans = ranges_from_have_bytes(
            have_bits.as_raw_slice(),
            file_offset,
            file_len,
            piece_length,
            total_length,
        );
        Ok(byte_spans_to_cached_ranges(byte_spans, file_len, MAX_CACHED_RANGES))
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
        self.cancel_pending_resume(torrent_id);
        let result: Result<()> = self.runtime_handle.block_on(async {
            let _guard = self.transition_lock.lock().await;
            let Some(handle) = self.session.get(TorrentIdOrHash::Id(torrent_id)) else {
                bail!("torrent {torrent_id} not found");
            };
            if handle.is_paused() {
                return Ok(());
            }
            let was_initializing = matches!(
                handle.stats().state,
                TorrentStatsState::Initializing { .. }
            );
            self.session
                .pause(&handle)
                .await
                .context("failed to pause torrent")?;
            if was_initializing {
                match handle.stats().state {
                    TorrentStatsState::Initializing { .. } => {
                        if let Ok(mut set) = self.paused_during_init.lock() {
                            set.insert(torrent_id);
                        }
                    }
                    TorrentStatsState::Live => {
                        // The check finished in the tiny window before the
                        // pause request was observed. Pause the live torrent.
                        self.session
                            .pause(&handle)
                            .await
                            .context("failed to pause torrent")?;
                    }
                    _ => {}
                }
            }
            Ok(())
        });
        if result.is_ok() {
            self.snapshot_now();
        }
        result
    }

    pub fn resume(&self, torrent_id: usize) -> Result<()> {
        let handle = self
            .session
            .get(TorrentIdOrHash::Id(torrent_id))
            .with_context(|| format!("torrent {torrent_id} not found"))?;
        if !handle.is_paused() {
            return Ok(());
        }
        if matches!(
            handle.stats().state,
            TorrentStatsState::Initializing { .. }
        ) {
            let restarts_check = self
                .paused_during_init
                .lock()
                .map(|mut set| set.remove(&torrent_id))
                .unwrap_or(false);
            if restarts_check {
                // The initial check was aborted by pause; unpause restarts it.
                return self.runtime_handle.block_on(async {
                    let _guard = self.transition_lock.lock().await;
                    let Some(current) = self.session.get(TorrentIdOrHash::Id(torrent_id)) else {
                        bail!("torrent {torrent_id} not found");
                    };
                    self.session
                        .unpause(&current)
                        .await
                        .context("failed to resume torrent")
                });
            }
            // librqbit drops an unpause issued during the initial check: the
            // spawn that finishes the check keeps the original paused intent.
            // Remember the resume instead and apply it once initialization ends.
            self.schedule_pending_resume(torrent_id, handle);
            return Ok(());
        }
        self.runtime_handle.block_on(async {
            let _guard = self.transition_lock.lock().await;
            let Some(current) = self.session.get(TorrentIdOrHash::Id(torrent_id)) else {
                bail!("torrent {torrent_id} not found");
            };
            if !current.is_paused() {
                return Ok(());
            }
            self.session
                .unpause(&current)
                .await
                .context("failed to resume torrent")
        })
    }

    pub fn remove(&self, torrent_id: usize, delete_files: bool) -> Result<()> {
        self.cancel_pending_resume(torrent_id);
        if let Ok(mut set) = self.paused_during_init.lock() {
            set.remove(&torrent_id);
        }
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
                self.runtime_handle.block_on(async {
                    let _guard = self.transition_lock.lock().await;
                    self.session
                        .delete(TorrentIdOrHash::Id(torrent_id), delete_files)
                        .await
                })
            }));
            let result = match outcome {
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
            if result.is_ok() {
                self.snapshot_now();
            }
            return result;
        }
        self.runtime_handle.block_on(async {
            let _guard = self.transition_lock.lock().await;
            self.session
                .delete(TorrentIdOrHash::Id(torrent_id), delete_files)
                .await
                .context("failed to remove torrent")
        })?;
        self.snapshot_now();
        Ok(())
    }

    fn snapshot_now(&self) {
        if let Some(store) = &self.fastresume_store {
            snapshot_fastresume(&self.api, &self.session, store);
        }
    }

    fn resolve_output_dir(&self, output_dir: Option<String>) -> String {
        output_dir
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| self.default_output_folder.to_string_lossy().into_owned())
    }
}

impl Drop for VesperEngineHandle {
    fn drop(&mut self) {
        if let Ok(mut guard) = self.snapshot_task.lock() {
            if let Some(task) = guard.take() {
                task.abort();
            }
        }
        self.snapshot_now();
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

fn clear_pending_resume(
    pending: &Arc<Mutex<HashMap<usize, PendingResume>>>,
    torrent_id: usize,
    token: u64,
) {
    if let Ok(mut map) = pending.lock() {
        if map.get(&torrent_id).is_some_and(|entry| entry.token == token) {
            map.remove(&torrent_id);
        }
    }
}

fn cleanup_stale_dht_temp_files(state_path: &Path) {
    let Some(parent) = state_path.parent() else {
        return;
    };
    let Some(file_name) = state_path.file_name().and_then(|name| name.to_str()) else {
        return;
    };
    let prefix = format!("{file_name}.tmp.");
    let Ok(entries) = std::fs::read_dir(parent) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_file() {
            continue;
        }
        let matches = path
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|name| name.starts_with(&prefix));
        if matches {
            let _ = std::fs::remove_file(path);
        }
    }
}

fn same_output_folder(a: &Path, b: &Path) -> bool {
    if a == b {
        return true;
    }
    if let (Ok(left), Ok(right)) = (a.canonicalize(), b.canonicalize()) {
        if left == right {
            return true;
        }
    }
    fn normalized(path: &Path) -> String {
        let text = path.to_string_lossy();
        if text.len() > 1 {
            text.trim_end_matches('/').to_string()
        } else {
            text.into_owned()
        }
    }
    normalized(a) == normalized(b)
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

fn snapshot_fastresume(api: &Api, session: &Arc<Session>, store: &FastresumeStore) {
    let torrents: Vec<(usize, Arc<ManagedTorrent>)> = session
        .with_torrents(|iter| iter.map(|(id, handle)| (id, handle.clone())).collect());
    let mut snapshots: HashMap<String, Vec<u8>> = HashMap::new();
    let mut managed: HashSet<String> = HashSet::new();
    for (id, handle) in torrents {
        let hash = handle.info_hash().as_string();
        managed.insert(hash.clone());
        let Ok(expected_len) =
            handle.with_metadata(|meta| meta.lengths().piece_bitfield_bytes())
        else {
            continue;
        };
        let Ok((have_bits, _)) = api.api_dump_haves(TorrentIdOrHash::Id(id)) else {
            continue;
        };
        let bytes = have_bits.as_raw_slice();
        if bytes.len() == expected_len {
            snapshots.insert(hash, bytes.to_vec());
        } else if bytes.len() > expected_len {
            snapshots.insert(hash, bytes[..expected_len].to_vec());
        }
    }
    store.update(&snapshots, &managed);
}

fn bit_is_set(bytes: &[u8], index: usize) -> bool {
    let byte = index / 8;
    bytes
        .get(byte)
        .is_some_and(|value| (value & (0x80 >> (index % 8))) != 0)
}

/// Converts the torrent's have-pieces bitfield into merged byte spans clipped
/// to one file's byte range. Pieces shared with neighbouring files count for
/// the bytes that fall inside this file.
fn ranges_from_have_bytes(
    have_bytes: &[u8],
    file_offset: u64,
    file_len: u64,
    piece_length: u32,
    total_length: u64,
) -> Vec<(u64, u64)> {
    if file_len == 0 || piece_length == 0 || total_length == 0 {
        return Vec::new();
    }
    let piece_len = u64::from(piece_length);
    let file_end = file_offset.saturating_add(file_len).min(total_length);
    let offset = file_offset.min(total_length);
    if offset >= file_end {
        return Vec::new();
    }
    let first_piece = offset / piece_len;
    let end_piece = file_end.div_ceil(piece_len);
    let mut spans: Vec<(u64, u64)> = Vec::new();
    for piece_index in first_piece..end_piece {
        if !bit_is_set(have_bytes, piece_index as usize) {
            continue;
        }
        let piece_start = piece_index * piece_len;
        let piece_end = (piece_start + piece_len).min(total_length);
        let start = piece_start.max(file_offset);
        let end = piece_end.min(file_end);
        if start >= end {
            continue;
        }
        let relative_start = start - file_offset;
        let relative_end = end - file_offset;
        if let Some(last) = spans.last_mut() {
            if last.1 >= relative_start {
                last.1 = last.1.max(relative_end);
                continue;
            }
        }
        spans.push((relative_start, relative_end));
    }
    spans
}

fn byte_spans_to_cached_ranges(
    mut spans: Vec<(u64, u64)>,
    file_len: u64,
    max_spans: usize,
) -> Vec<CachedRangeDto> {
    if file_len == 0 || spans.is_empty() {
        return Vec::new();
    }
    let cap = max_spans.max(1);
    while spans.len() > cap {
        // Drop the smallest fragments instead of closing gaps: the play bar
        // may show less cached data when fragmented, but never claims bytes
        // that are not actually verified on disk.
        let mut smallest_index = 0usize;
        let mut smallest_len = u64::MAX;
        for (index, (start, end)) in spans.iter().enumerate() {
            let len = end.saturating_sub(*start);
            if len <= smallest_len {
                smallest_len = len;
                smallest_index = index;
            }
        }
        spans.remove(smallest_index);
    }
    let total = file_len as f64;
    spans
        .into_iter()
        .filter_map(|(start, end)| {
            let start_fraction = (start as f64 / total).clamp(0.0, 1.0);
            let end_fraction = (end as f64 / total).clamp(0.0, 1.0);
            if end_fraction <= start_fraction {
                None
            } else {
                Some(CachedRangeDto {
                    start: start_fraction,
                    end: end_fraction,
                })
            }
        })
        .collect()
}

fn parse_initial_peers(raw: Option<&Vec<String>>) -> Result<Vec<SocketAddr>> {
    let mut peers = Vec::new();
    if let Some(values) = raw {
        for value in values {
            let trimmed = value.trim();
            if trimmed.is_empty() {
                continue;
            }
            let addr: SocketAddr = trimmed
                .parse()
                .with_context(|| format!("invalid initial peer address {trimmed:?}"))?;
            peers.push(addr);
        }
    }
    Ok(peers)
}

fn build_session_options(
    config: &EngineConfig,
    use_session_persistence: bool,
    use_dht_persistence: bool,
) -> SessionOptions {
    let session_dir = config
        .session_dir
        .as_ref()
        .filter(|dir| !dir.trim().is_empty())
        .map(PathBuf::from);
    let dht_state_file = config
        .dht_state_file
        .as_ref()
        .filter(|path| !path.trim().is_empty())
        .map(PathBuf::from);
    SessionOptions {
        dht: if config.disable_dht {
            None
        } else {
            Some(DhtSessionConfig {
                bootstrap_addrs: None,
                port: None,
                persistence: if use_dht_persistence {
                    dht_state_file.map(|config_filename| librqbit::dht::DhtPersistenceConfig {
                        dump_interval: Some(Duration::from_secs(
                            config.dht_dump_interval_secs.unwrap_or(60).max(1),
                        )),
                        config_filename: Some(config_filename),
                    })
                } else {
                    None
                },
            })
        },
        disable_trackers: config.disable_trackers,
        fastresume: use_session_persistence && session_dir.is_some(),
        persistence: if use_session_persistence {
            session_dir.map(|folder| SessionPersistenceConfig::Json {
                folder: Some(folder),
            })
        } else {
            None
        },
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
    }
}

pub fn start(config: EngineConfig) -> Result<VesperEngineHandle> {
    let default_output_folder = match config.download_dir.as_ref() {
        Some(dir) if !dir.trim().is_empty() => PathBuf::from(dir),
        _ => std::env::temp_dir().join("vesper-torrent"),
    };
    std::fs::create_dir_all(&default_output_folder)
        .with_context(|| format!("failed to create download dir {:?}", default_output_folder))?;

    let initial_peers = parse_initial_peers(config.initial_peers.as_ref())?;
    if let Some(dht_path) = config
        .dht_state_file
        .as_ref()
        .map(|path| path.trim())
        .filter(|path| !path.is_empty())
    {
        cleanup_stale_dht_temp_files(Path::new(dht_path));
    }

    let session_dir = config
        .session_dir
        .as_ref()
        .filter(|dir| !dir.trim().is_empty())
        .map(PathBuf::from);
    let mut use_session_persistence = false;
    if let Some(dir) = &session_dir {
        match persistence::prepare_session_state(dir, config.home_dir.as_deref()) {
            Ok(()) => use_session_persistence = true,
            Err(err) => {
                eprintln!("vesper-torrent: ignoring unusable session persistence: {err:#}");
                let _ = persistence::reset_session_state(dir);
            }
        }
    }
    let use_dht_persistence = config
        .dht_state_file
        .as_ref()
        .is_some_and(|path| !path.trim().is_empty());
    let use_dht_persistence = use_dht_persistence && !config.disable_dht;

    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("vesper-torrent")
        .enable_all()
        .build()
        .context("failed to build tokio runtime")?;
    let runtime_handle = runtime.handle().clone();

    let session_result = runtime.block_on(async {
        let options = build_session_options(
            &config,
            use_session_persistence,
            use_dht_persistence,
        );
        Session::new_with_opts(default_output_folder.clone(), options).await
    });
    let (session, session_persistence_active) = match session_result {
        Ok(session) => (session, use_session_persistence),
        Err(err) if use_session_persistence || use_dht_persistence => {
            eprintln!("vesper-torrent: persistence failed to load, falling back: {err:#}");
            if use_session_persistence {
                if let Some(dir) = &session_dir {
                    let _ = persistence::reset_session_state(dir);
                }
            }
            let retry = runtime.block_on(async {
                let options = build_session_options(&config, false, false);
                Session::new_with_opts(default_output_folder.clone(), options).await
            });
            (
                retry.context("failed to start librqbit session")?,
                false,
            )
        }
        Err(err) => return Err(err).context("failed to start librqbit session"),
    };

    let fastresume_store = if session_persistence_active {
        session_dir
            .as_ref()
            .map(|dir| Arc::new(FastresumeStore::new(dir.clone())))
    } else {
        None
    };

    let (api, http_port, http_task, snapshot_task) = runtime.block_on(async {
        let api = Api::new(session.clone(), None, None);
        let http_api = HttpApi::new(
            api.clone(),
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

        let snapshot_task = fastresume_store.as_ref().map(|store| {
            let api = api.clone();
            let session = session.clone();
            let store = store.clone();
            runtime_handle.spawn(async move {
                let mut interval = tokio::time::interval(SNAPSHOT_INTERVAL);
                loop {
                    interval.tick().await;
                    let (api, session, store) = (api.clone(), session.clone(), store.clone());
                    let _ = tokio::task::spawn_blocking(move || {
                        snapshot_fastresume(&api, &session, &store);
                    })
                    .await;
                }
            })
        });

        Ok::<_, anyhow::Error>((api, port, task, snapshot_task))
    })?;

    Ok(VesperEngineHandle {
        runtime: Mutex::new(Some(runtime)),
        runtime_handle,
        session,
        api,
        http_port,
        http_task: Mutex::new(Some(http_task)),
        default_output_folder,
        fastresume_store,
        snapshot_task: Mutex::new(snapshot_task),
        initial_peers,
        pending_resumes: Arc::new(Mutex::new(HashMap::new())),
        paused_during_init: Mutex::new(HashSet::new()),
        transition_lock: Arc::new(tokio::sync::Mutex::new(())),
        next_resume_token: AtomicU64::new(1),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn have_bytes(bits: &[bool]) -> Vec<u8> {
        let mut bytes = vec![0u8; bits.len().div_ceil(8)];
        for (index, have) in bits.iter().enumerate() {
            if *have {
                bytes[index / 8] |= 0x80 >> (index % 8);
            }
        }
        bytes
    }

    #[test]
    fn cached_ranges_empty_partial_complete_single_file() {
        let piece_len = 16 * 1024u32;
        let total_len = 56 * 1024u64;
        let file_len = 56 * 1024;

        // Empty.
        assert!(ranges_from_have_bytes(&have_bytes(&[false; 4]), 0, file_len, piece_len, total_len).is_empty());

        // Partial: first and last pieces.
        let spans = ranges_from_have_bytes(&have_bytes(&[true, false, false, true]), 0, file_len, piece_len, total_len);
        assert_eq!(spans, vec![(0, 16 * 1024), (48 * 1024, 56 * 1024)]);
        let ranges = byte_spans_to_cached_ranges(spans, file_len, MAX_CACHED_RANGES);
        assert_eq!(ranges.len(), 2);
        assert!((ranges[0].start - 0.0).abs() < 1e-9);
        assert!((ranges[0].end - (16.0 / 56.0)).abs() < 1e-9);
        assert!((ranges[1].start - (48.0 / 56.0)).abs() < 1e-9);
        assert!((ranges[1].end - 1.0).abs() < 1e-9);

        // Complete.
        let spans = ranges_from_have_bytes(&have_bytes(&[true; 4]), 0, file_len, piece_len, total_len);
        let ranges = byte_spans_to_cached_ranges(spans, file_len, MAX_CACHED_RANGES);
        assert_eq!(ranges.len(), 1);
        assert_eq!(ranges[0].start, 0.0);
        assert_eq!(ranges[0].end, 1.0);

        // Zero-length file.
        assert!(ranges_from_have_bytes(&have_bytes(&[true; 4]), 0, 0, piece_len, total_len).is_empty());
    }

    #[test]
    fn cached_ranges_multi_file_shared_boundary_pieces() {
        // File A: 40 KiB (pieces 0, 1, and first 8 KiB of piece 2).
        // File B: 24 KiB (last 8 KiB of piece 2, plus piece 3).
        let piece_len = 16 * 1024u32;
        let total_len = 64 * 1024u64;
        let a_len = 40 * 1024;
        let b_len = 24 * 1024;
        let b_offset = a_len;

        // Only shared piece 2 is present: A's last 8 KiB and B's first 8 KiB.
        let bytes = have_bytes(&[false, false, true, false]);
        let a_spans = ranges_from_have_bytes(&bytes, 0, a_len, piece_len, total_len);
        assert_eq!(a_spans, vec![(32 * 1024, 40 * 1024)]);
        let a_ranges = byte_spans_to_cached_ranges(a_spans, a_len, MAX_CACHED_RANGES);
        assert_eq!(a_ranges.len(), 1);
        assert!((a_ranges[0].start - 0.8).abs() < 1e-9);
        assert!((a_ranges[0].end - 1.0).abs() < 1e-9);

        let b_spans = ranges_from_have_bytes(&bytes, b_offset, b_len, piece_len, total_len);
        assert_eq!(b_spans, vec![(0, 8 * 1024)]);
        let b_ranges = byte_spans_to_cached_ranges(b_spans, b_len, MAX_CACHED_RANGES);
        assert_eq!(b_ranges.len(), 1);
        assert_eq!(b_ranges[0].start, 0.0);
        assert!((b_ranges[0].end - (8192.0 / 24576.0)).abs() < 1e-9);

        // First piece only: no bytes for B.
        let bytes = have_bytes(&[true, false, false, false]);
        assert_eq!(
            ranges_from_have_bytes(&bytes, 0, a_len, piece_len, total_len),
            vec![(0, 16 * 1024)]
        );
        assert!(ranges_from_have_bytes(&bytes, b_offset, b_len, piece_len, total_len).is_empty());

        // Last piece only: no bytes for A, tail of B.
        let bytes = have_bytes(&[false, false, false, true]);
        assert!(ranges_from_have_bytes(&bytes, 0, a_len, piece_len, total_len).is_empty());
        assert_eq!(
            ranges_from_have_bytes(&bytes, b_offset, b_len, piece_len, total_len),
            vec![(8 * 1024, b_len)]
        );
    }

    #[test]
    fn cached_ranges_cap_drops_smallest_fragments() {
        let piece_len = 1024u32;
        let total_len = 600 * 1024u64;
        let file_len = 600 * 1024;
        // 300 single-piece spans separated by one missing piece each.
        let mut bits = vec![false; 600];
        for index in (0..600).step_by(2) {
            bits[index] = true;
        }
        let spans = ranges_from_have_bytes(&have_bytes(&bits), 0, file_len, piece_len, total_len);
        assert_eq!(spans.len(), 300);
        let ranges = byte_spans_to_cached_ranges(spans, file_len, MAX_CACHED_RANGES);
        assert!(ranges.len() <= MAX_CACHED_RANGES);
        assert_eq!(ranges.len(), MAX_CACHED_RANGES);
        // Sorted, non-overlapping, within 0...1.
        for pair in ranges.windows(2) {
            assert!(pair[0].end < pair[1].start);
        }
        assert_eq!(ranges.first().unwrap().start, 0.0);
        assert!(ranges.last().unwrap().end <= 1.0);
        for range in &ranges {
            let covered_pieces = (range.end - range.start) * 600.0;
            assert!((covered_pieces - 1.0).abs() < 1e-6, "range claimed too much: {covered_pieces}");
        }
    }
}
