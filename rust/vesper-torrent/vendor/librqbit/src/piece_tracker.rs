//! Coordinates piece download state by wrapping ChunkTracker with inflight piece tracking.
//!
//! This module provides the [`PieceTracker`] type which encapsulates the relationship between
//! queued pieces (in ChunkTracker) and in-flight pieces (being downloaded by a peer).
//!
//! The key invariant maintained is: a piece is in exactly one state at any time:
//! - HAVE (completed)
//! - QUEUED (available to download)
//! - IN_FLIGHT (currently being downloaded)
//! - NOT_NEEDED (not selected for download)

use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};

use buffers::ByteBuf;
use librqbit_core::lengths::{ChunkInfo, ValidPieceIndex};
use peer_binary_protocol::Piece;

use crate::{
    chunk_tracker::{ChunkMarkingResult, ChunkTracker},
    file_info::FileInfo,
    type_aliases::{FileInfos, FilePriorities, PeerHandle},
};

/// Tracks a piece currently being downloaded.
#[derive(Debug, Clone)]
pub struct InflightPiece {
    pub peer: PeerHandle,
    pub started: Instant,
    // Vesper: who was asked for which chunk, and when.
    requests: HashMap<u32, Vec<(PeerHandle, Instant)>>,
}

// Vesper: a chunk of a piece the player waits for is asked of a second peer
// once the first has not delivered it for this long.
pub(crate) const REPEAT_REQUEST_AFTER: Duration = Duration::from_millis(2500);

// Vesper: what a peer should be asked for next.
#[derive(Debug, Default)]
pub struct NextRequest {
    pub chunk: Option<ChunkInfo>,
    /// Set when a piece changed owner. The caller MUST call `peers.on_steal()`.
    pub stolen: Option<(ValidPieceIndex, PeerHandle)>,
}

/// Result of attempting to acquire a piece.
#[derive(Debug)]
pub enum AcquireResult {
    /// A new piece was reserved from the queue.
    Reserved(ValidPieceIndex),
    /// A piece was stolen from a slower peer.
    Stolen {
        piece: ValidPieceIndex,
        from_peer: PeerHandle,
    },
    /// No pieces are available for this peer.
    NoneAvailable,
}

/// Parameters for acquiring a piece.
pub struct AcquireRequest<'a, I, P, S>
where
    I: Iterator<Item = ValidPieceIndex>,
    P: Fn(ValidPieceIndex) -> bool,
    S: Fn(ValidPieceIndex) -> bool,
{
    /// The peer requesting a piece.
    pub peer: PeerHandle,
    /// The peer's average piece download time (for steal calculations).
    pub peer_avg_time: Option<Duration>,
    /// Priority pieces to check first (e.g., for streaming).
    pub priority_pieces: I,
    /// File download priority ordering.
    pub file_priorities: &'a FilePriorities,
    /// File metadata for iterating pieces.
    pub file_infos: &'a FileInfos,
    /// Returns true if the peer has the given piece.
    pub peer_has_piece: P,
    /// Returns true if the piece can be stolen (e.g., not locked for writing).
    pub can_steal: S,
}

/// Coordinates piece download state.
///
/// Wraps a [`ChunkTracker`] with tracking of which pieces are currently being downloaded
/// (in-flight) and by which peer. This ensures that:
///
/// - A piece is only assigned to one peer at a time (unless stolen)
/// - Pieces are properly requeued when a peer dies
/// - State transitions maintain invariants
pub struct PieceTracker {
    chunks: ChunkTracker,
    inflight: HashMap<ValidPieceIndex, InflightPiece>,
    // Vesper: complete pieces whose hash is being checked.
    checking: HashSet<ValidPieceIndex>,
    // Vesper: who sent the chunks of an unfinished piece. `None` if several did.
    sources: HashMap<ValidPieceIndex, Option<PeerHandle>>,
    // Vesper: pieces that failed their check with chunks from several peers.
    // One peer at a time downloads these, so the next failure names the culprit.
    solo: HashSet<ValidPieceIndex>,
}

impl PieceTracker {
    // === CONSTRUCTION ===

    /// Create a new PieceTracker wrapping the given ChunkTracker.
    pub fn new(chunks: ChunkTracker) -> Self {
        Self {
            chunks,
            inflight: HashMap::new(),
            checking: HashSet::new(),
            sources: HashMap::new(),
            solo: HashSet::new(),
        }
    }

    /// Read-only access to the underlying ChunkTracker.
    pub fn chunks(&self) -> &ChunkTracker {
        &self.chunks
    }

    /// Consume the PieceTracker, requeuing any in-flight pieces.
    ///
    /// This is used when pausing a torrent - any pieces that were being downloaded
    /// need to be put back in the queue so they can be re-downloaded on resume.
    pub fn into_chunks(mut self) -> ChunkTracker {
        // Requeue all in-flight pieces so they'll be re-downloaded on resume
        // Vesper: chunks that arrived are kept.
        let pieces: Vec<_> = self.inflight.drain().map(|(piece, _)| piece).collect();
        for piece in pieces {
            self.requeue(piece);
        }
        for piece in std::mem::take(&mut self.checking) {
            self.chunks.mark_piece_broken_if_not_have(piece);
        }
        self.chunks
    }

    // === CHUNK REQUESTS (Vesper) ===

    /// Choose the next chunk to ask `req.peer` for.
    ///
    /// Everyone who has an `urgent` piece downloads it together: first the
    /// chunks nobody was asked for, then those a peer is late with. After that
    /// a peer goes on with its own pieces, those near a playback position
    /// first, and only then gets a new one from `acquire_piece`.
    pub fn next_request<P, S>(
        &mut self,
        urgent: &[ValidPieceIndex],
        upcoming: &[ValidPieceIndex],
        req: AcquireRequest<impl Iterator<Item = ValidPieceIndex>, P, S>,
    ) -> NextRequest
    where
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        let peer = req.peer;
        for &piece in urgent {
            if self.chunks.is_piece_have(piece)
                || self.checking.contains(&piece)
                || !(req.peer_has_piece)(piece)
            {
                continue;
            }
            match self.inflight.get(&piece) {
                None => {
                    self.reserve_piece(piece, peer);
                }
                Some(info) if info.peer != peer && self.solo.contains(&piece) => continue,
                Some(_) => {}
            }
            if let Some(chunk) = self.request_chunk(piece, peer, true) {
                return NextRequest {
                    chunk: Some(chunk),
                    stolen: None,
                };
            }
        }

        let mut own: Vec<_> = self
            .inflight
            .iter()
            .filter(|(_, info)| info.peer == peer)
            .map(|(piece, info)| (*piece, info.started))
            .collect();
        own.sort_by_key(|(piece, started)| {
            let place = upcoming.iter().position(|p| p == piece);
            (place.unwrap_or(usize::MAX), *started)
        });
        // After a jump, what is needed now goes before what was begun earlier.
        let upcoming_is_free = upcoming.iter().any(|p| {
            !self.chunks.is_piece_have(*p)
                && !self.inflight.contains_key(p)
                && !self.checking.contains(p)
                && (req.peer_has_piece)(*p)
        });
        for (piece, _) in own {
            if upcoming_is_free && !upcoming.contains(&piece) {
                break;
            }
            if let Some(chunk) = self.request_chunk(piece, peer, false) {
                return NextRequest {
                    chunk: Some(chunk),
                    stolen: None,
                };
            }
        }

        match self.acquire_piece(req) {
            AcquireResult::Reserved(piece) => NextRequest {
                chunk: self.request_chunk(piece, peer, false),
                stolen: None,
            },
            AcquireResult::Stolen { piece, from_peer } => NextRequest {
                chunk: self.request_chunk(piece, peer, false),
                stolen: Some((piece, from_peer)),
            },
            AcquireResult::NoneAvailable => NextRequest::default(),
        }
    }

    /// Note down and return a chunk of an in-flight piece to ask `peer` for.
    fn request_chunk(
        &mut self,
        piece: ValidPieceIndex,
        peer: PeerHandle,
        repeat_late: bool,
    ) -> Option<ChunkInfo> {
        let repeat_late = repeat_late && !self.solo.contains(&piece);
        let info = self.inflight.get_mut(&piece)?;
        let now = Instant::now();
        let mut late: Option<(usize, ChunkInfo)> = None;
        let mut pick = None;
        for chunk in self.chunks.get_lengths().iter_chunk_infos(piece) {
            if self.chunks.is_chunk_downloaded(&chunk) {
                continue;
            }
            let asked = info
                .requests
                .get(&chunk.chunk_index)
                .map(Vec::as_slice)
                .unwrap_or_default();
            let Some((_, last)) = asked.last() else {
                pick = Some(chunk);
                break;
            };
            if repeat_late
                && now.duration_since(*last) >= REPEAT_REQUEST_AFTER
                && asked.iter().all(|(p, _)| *p != peer)
                && late.as_ref().is_none_or(|(count, _)| asked.len() < *count)
            {
                late = Some((asked.len(), chunk));
            }
        }
        let chunk = pick.or(late.map(|(_, chunk)| chunk))?;
        info.requests
            .entry(chunk.chunk_index)
            .or_default()
            .push((peer, now));
        Some(chunk)
    }

    /// Forget that `peer` was asked for these chunks, so others can be.
    pub fn forget_requests(&mut self, peer: PeerHandle, chunks: &[ChunkInfo]) {
        for chunk in chunks {
            if let Some(info) = self.inflight.get_mut(&chunk.piece_index)
                && let Some(asked) = info.requests.get_mut(&chunk.chunk_index)
            {
                asked.retain(|(p, _)| *p != peer);
            }
        }
    }

    /// Whether a chunk that `peer` sent is still of use.
    pub fn wants_chunk(&self, peer: PeerHandle, chunk: &ChunkInfo) -> bool {
        self.inflight
            .get(&chunk.piece_index)
            .is_some_and(|info| info.peer == peer || !self.solo.contains(&chunk.piece_index))
            && !self.chunks.is_chunk_downloaded(chunk)
    }

    /// The peers other than `peer` that were asked for a chunk that arrived.
    pub fn take_other_requesters(
        &mut self,
        peer: PeerHandle,
        chunk: &ChunkInfo,
    ) -> Vec<PeerHandle> {
        self.inflight
            .get_mut(&chunk.piece_index)
            .and_then(|info| info.requests.remove(&chunk.chunk_index))
            .unwrap_or_default()
            .into_iter()
            .map(|(p, _)| p)
            .filter(|p| *p != peer)
            .collect()
    }

    /// Put an unfinished piece back in the queue with the chunks it has.
    fn requeue(&mut self, piece: ValidPieceIndex) {
        if self.solo.contains(&piece) {
            self.sources.remove(&piece);
            self.chunks.mark_piece_broken_if_not_have(piece);
        } else {
            self.chunks.requeue_piece_keeping_chunks(piece);
        }
    }

    // === PIECE ACQUISITION ===

    /// Attempt to acquire a piece for the requesting peer.
    ///
    /// The acquisition strategy is:
    /// 1. Try to steal a piece from a peer that's 10x slower
    /// 2. Try to reserve a piece from the queue (priority pieces first)
    /// 3. Try to steal a piece from a peer that's 3x slower
    ///
    /// If `Stolen` is returned, the caller MUST call `peers.on_steal()` to notify
    /// the old peer and update counters.
    pub fn acquire_piece<I, P, S>(&mut self, mut req: AcquireRequest<I, P, S>) -> AcquireResult
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        // 1. Try steal with 10x threshold (very slow peer)
        if let Some(result) = self.try_steal(&req, 10.0) {
            return result;
        }

        // 2. Try reserve from priority_pieces then queued pieces
        // First check priority pieces that aren't already downloaded or in-flight
        for piece in &mut req.priority_pieces {
            if !self.chunks.is_piece_have(piece)
                && !self.inflight.contains_key(&piece)
                && !self.checking.contains(&piece)
                && (req.peer_has_piece)(piece)
            {
                return self.reserve_piece(piece, req.peer);
            }
        }

        // Then check naturally ordered queued pieces
        // Note: iter_queued_pieces only returns pieces in queue_pieces (not in-flight)
        let queued: Vec<_> = self
            .chunks
            .iter_queued_pieces(req.file_priorities, req.file_infos)
            .collect();

        for piece in queued {
            if (req.peer_has_piece)(piece) && !self.checking.contains(&piece) {
                return self.reserve_piece(piece, req.peer);
            }
        }

        // 3. Try steal with 3x threshold (moderately slow peer)
        if let Some(result) = self.try_steal(&req, 3.0) {
            return result;
        }

        AcquireResult::NoneAvailable
    }

    /// Reserve a piece: remove from queue, add to inflight.
    fn reserve_piece(&mut self, piece: ValidPieceIndex, peer: PeerHandle) -> AcquireResult {
        // Vesper: chunks may be left from an earlier attempt.
        let (arrived, total) = self.chunks.chunk_progress(piece);
        if arrived == total {
            self.chunks.mark_piece_broken_if_not_have(piece);
            self.sources.remove(&piece);
        } else if arrived > 0 {
            self.sources.entry(piece).or_insert(None);
        }
        self.chunks.reserve_needed_piece(piece);
        self.inflight.insert(
            piece,
            InflightPiece {
                peer,
                started: Instant::now(),
                requests: HashMap::new(),
            },
        );
        AcquireResult::Reserved(piece)
    }

    /// Try to steal a piece from a slower peer.
    fn try_steal<I, P, S>(
        &mut self,
        req: &AcquireRequest<I, P, S>,
        threshold: f64,
    ) -> Option<AcquireResult>
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        let my_avg = req.peer_avg_time?;
        let min_elapsed = Duration::from_secs_f64(my_avg.as_secs_f64() * threshold);

        // Find the slowest piece from another peer that exceeds threshold
        // and that the stealing peer actually has (can download)
        let (piece, old_peer, _) = self
            .inflight
            .iter()
            .filter(|(_, info)| info.peer != req.peer)
            .filter(|(p, _)| (req.peer_has_piece)(**p))
            .map(|(p, info)| (*p, info.peer, info.started.elapsed()))
            .filter(|(_, _, elapsed)| *elapsed >= min_elapsed)
            .max_by_key(|(_, _, elapsed)| *elapsed)?;

        // Check can_steal (e.g., per_piece_lock)
        if !(req.can_steal)(piece) {
            return None;
        }

        // Update ownership (piece stays in inflight, just changes owner)
        let info = self.inflight.get_mut(&piece)?;
        info.peer = req.peer;
        info.started = Instant::now();
        // Vesper: its requests to the old owner are cancelled by the caller.
        for asked in info.requests.values_mut() {
            asked.retain(|(p, _)| *p != old_peer);
        }
        if self.solo.contains(&piece) {
            self.sources.remove(&piece);
            self.chunks.mark_piece_broken_if_not_have(piece);
            self.chunks.reserve_needed_piece(piece);
        }

        Some(AcquireResult::Stolen {
            piece,
            from_peer: old_peer,
        })
    }

    // === PIECE COMPLETION ===

    /// Remove piece from inflight tracking (e.g., after all chunks received).
    ///
    /// Returns download duration if piece was in-flight.
    /// Note: Does NOT mark the piece as downloaded - caller should do hash check
    /// and then call `mark_piece_hash_ok` or `mark_piece_hash_failed`.
    pub fn take_inflight(&mut self, piece: ValidPieceIndex) -> Option<Duration> {
        let inflight = self.inflight.remove(&piece)?;
        self.checking.insert(piece);
        Some(inflight.started.elapsed())
    }

    /// Mark piece as downloaded after successful hash verification.
    pub fn mark_piece_hash_ok(&mut self, piece: ValidPieceIndex) {
        self.checking.remove(&piece);
        self.sources.remove(&piece);
        self.solo.remove(&piece);
        self.chunks.mark_piece_downloaded(piece);
    }

    /// Mark piece as failed after hash verification failure - requeues the piece.
    ///
    /// Vesper: returns the peer that sent all of it, if it was only one.
    pub fn mark_piece_hash_failed(&mut self, piece: ValidPieceIndex) -> Option<PeerHandle> {
        self.checking.remove(&piece);
        let source = self.sources.remove(&piece).flatten();
        if source.is_none() {
            self.solo.insert(piece);
        }
        self.chunks.mark_piece_broken_if_not_have(piece);
        source
    }

    /// Release all pieces owned by a peer (on peer death).
    ///
    /// Moves all pieces owned by the peer from IN_FLIGHT back to QUEUED.
    /// Returns the number of pieces released.
    pub fn release_pieces_owned_by(&mut self, peer: PeerHandle) -> usize {
        // Collect pieces to release (can't modify while iterating)
        let pieces_to_release: Vec<_> = self
            .inflight
            .iter()
            .filter(|(_, info)| info.peer == peer)
            .map(|(p, _)| *p)
            .collect();

        // Vesper: nobody waits for this peer's chunks any more.
        for info in self.inflight.values_mut() {
            for asked in info.requests.values_mut() {
                asked.retain(|(p, _)| *p != peer);
            }
        }

        let count = pieces_to_release.len();
        for piece in pieces_to_release {
            // Vesper: a peer that was helping takes over, and otherwise the
            // chunks that arrived are kept for whoever is next.
            if let Some(info) = self.inflight.get_mut(&piece)
                && let Some((helper, _)) = info.requests.values().flatten().next().copied()
            {
                info.peer = helper;
                info.started = Instant::now();
                continue;
            }
            self.inflight.remove(&piece);
            self.requeue(piece);
        }
        count
    }

    // === QUERIES ===

    /// Get the inflight info for a piece, if it's currently being downloaded.
    #[allow(dead_code)]
    pub fn get_inflight(&self, piece: ValidPieceIndex) -> Option<&InflightPiece> {
        self.inflight.get(&piece)
    }

    /// Check if a piece is currently in-flight.
    #[allow(dead_code)]
    pub fn is_inflight(&self, piece: ValidPieceIndex) -> bool {
        self.inflight.contains_key(&piece)
    }

    /// Get the number of pieces currently in-flight.
    #[allow(dead_code)]
    pub fn inflight_count(&self) -> usize {
        self.inflight.len()
    }

    // === PASS-THROUGH METHODS ===

    /// Mark a chunk as downloaded. Returns the result indicating if the piece is complete.
    pub fn mark_chunk_downloaded(
        &mut self,
        peer: PeerHandle,
        piece: &Piece<ByteBuf<'_>>,
    ) -> Option<ChunkMarkingResult> {
        if let Some(index) = self.chunks.get_lengths().validate_piece_index(piece.index) {
            let source = self.sources.entry(index).or_insert(Some(peer));
            if *source != Some(peer) {
                *source = None;
            }
        }
        self.chunks.mark_chunk_downloaded(piece)
    }

    /// Update which files are selected for download.
    pub fn update_only_files(
        &mut self,
        file_infos: &FileInfos,
        new_only_files: &HashSet<usize>,
    ) -> anyhow::Result<crate::chunk_tracker::HaveNeededSelected> {
        self.chunks.update_only_files(file_infos, new_only_files)
    }

    /// Update per-file have bytes when a piece completes. Returns remaining bytes for the file.
    pub fn update_file_have_on_piece_completed(
        &mut self,
        piece_id: ValidPieceIndex,
        file_id: usize,
        file_info: &FileInfo,
    ) -> u64 {
        self.chunks
            .update_file_have_on_piece_completed(piece_id, file_id, file_info)
    }

    /// Flush the have pieces bitfield to disk.
    pub fn flush_have_pieces(&mut self, flush_async: bool) -> anyhow::Result<()> {
        self.chunks.get_have_pieces_mut().flush(flush_async)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{bitv::BitV as BitVTrait, type_aliases::BF};
    use librqbit_core::lengths::Lengths;
    use std::net::{IpAddr, Ipv4Addr, SocketAddr};

    fn peer(id: u8) -> PeerHandle {
        SocketAddr::new(IpAddr::V4(Ipv4Addr::new(127, 0, 0, id)), 6881)
    }

    /// Create a simple ChunkTracker for testing.
    /// Creates a torrent with the specified number of pieces, all selected.
    fn make_test_chunk_tracker(num_pieces: u32) -> ChunkTracker {
        // Create a simple single-file torrent
        let piece_length = 16384u32; // 16KB pieces
        let total_length = piece_length as u64 * num_pieces as u64;

        let lengths = Lengths::new(total_length, piece_length).unwrap();

        let bf_len = lengths.piece_bitfield_bytes();

        // No pieces downloaded yet (empty have)
        let have = BF::from_boxed_slice(vec![0u8; bf_len].into_boxed_slice());

        // All pieces selected
        let mut selected = BF::from_boxed_slice(vec![0u8; bf_len].into_boxed_slice());
        for i in 0..num_pieces as usize {
            selected.set(i, true);
        }

        // Single file spanning all pieces
        let file_infos = vec![crate::file_info::FileInfo {
            relative_filename: "test.dat".into(),
            offset_in_torrent: 0,
            len: total_length,
            piece_range: 0..num_pieces,
            attrs: Default::default(),
        }];

        ChunkTracker::new(have.into_dyn(), selected, lengths, &file_infos).unwrap()
    }

    fn make_test_file_infos(num_pieces: u32) -> FileInfos {
        let piece_length = 16384u64;
        vec![crate::file_info::FileInfo {
            relative_filename: "test.dat".into(),
            offset_in_torrent: 0,
            len: piece_length * num_pieces as u64,
            piece_range: 0..num_pieces,
            attrs: Default::default(),
        }]
    }

    fn make_default_file_priorities(file_infos: &FileInfos) -> FilePriorities {
        (0..file_infos.len()).collect()
    }

    #[test]
    fn test_new_piece_tracker() {
        let chunks = make_test_chunk_tracker(10);
        let tracker = PieceTracker::new(chunks);
        assert_eq!(tracker.inflight_count(), 0);
    }

    #[test]
    fn test_reserve_piece_from_queue() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true, // Peer has all pieces
            can_steal: |_| true,
        });

        // Should reserve piece 0 (first in queue)
        match result {
            AcquireResult::Reserved(piece) => {
                assert_eq!(piece.get(), 0);
                assert!(tracker.is_inflight(piece));
                assert_eq!(tracker.inflight_count(), 1);
            }
            _ => panic!("Expected Reserved, got {:?}", result),
        }
    }

    #[test]
    fn test_reserve_filters_by_peer_has_piece() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Peer only has piece 2 and later
        // Note: iter_queued_pieces iterates in order: first, last, middle
        // So for 0..5: 0, 4, 1, 2, 3
        // With filter >= 2, we get 4 first (skips 0, takes 4)
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |p| p.get() >= 2,
            can_steal: |_| true,
        });

        match result {
            AcquireResult::Reserved(piece) => {
                // Got piece 4 (first one peer has in iteration order)
                assert!(piece.get() >= 2, "Should have gotten a piece >= 2");
            }
            _ => panic!("Expected Reserved, got {:?}", result),
        }
    }

    #[test]
    fn test_complete_piece() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Reserve a piece first
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        let piece = match result {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        // Complete the piece (take_inflight + hash check + mark_piece_hash_ok)
        let duration = tracker.take_inflight(piece);
        assert!(duration.is_some());
        assert!(!tracker.is_inflight(piece));
        // Simulate successful hash check
        tracker.mark_piece_hash_ok(piece);
        assert!(tracker.chunks().is_piece_have(piece));
    }

    #[test]
    fn test_fail_piece_requeues() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Reserve piece 0
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        let piece = match result {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        assert!(tracker.is_inflight(piece));

        // Fail the piece (take_inflight + hash check fails + mark_piece_hash_failed)
        let duration = tracker.take_inflight(piece);
        assert!(duration.is_some());
        // Simulate failed hash check
        tracker.mark_piece_hash_failed(piece);

        // Should no longer be in-flight
        assert!(!tracker.is_inflight(piece));
        // Should not be in have
        assert!(!tracker.chunks().is_piece_have(piece));
        // Should be back in queue - verify by trying to reserve it again
        let result2 = tracker.acquire_piece(AcquireRequest {
            peer: peer(2),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |p| p == piece, // Only has the failed piece
            can_steal: |_| true,
        });

        match result2 {
            AcquireResult::Reserved(p) => assert_eq!(p, piece),
            _ => panic!("Expected piece to be re-reservable after fail"),
        }
    }

    #[test]
    fn test_release_pieces_owned_by_peer() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        let peer_a = peer(1);
        let peer_b = peer(2);

        // Peer A reserves first two pieces (order: 0, 4, 1, 2, 3)
        // So peer A gets pieces 0 and 4
        let piece_a1 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };
        let piece_a2 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        // Peer B reserves next piece
        let piece_b = match tracker.acquire_piece(AcquireRequest {
            peer: peer_b,
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        assert_eq!(tracker.inflight_count(), 3);
        assert!(tracker.is_inflight(piece_a1));
        assert!(tracker.is_inflight(piece_a2));
        assert!(tracker.is_inflight(piece_b));

        // Peer A dies
        let released = tracker.release_pieces_owned_by(peer_a);
        assert_eq!(released, 2);
        assert_eq!(tracker.inflight_count(), 1); // Only peer B's piece remains

        // Verify peer B's piece is still in-flight
        assert!(tracker.is_inflight(piece_b));
        // Verify peer A's pieces are no longer in-flight
        assert!(!tracker.is_inflight(piece_a1));
        assert!(!tracker.is_inflight(piece_a2));
    }

    #[test]
    fn test_into_chunks_requeues_inflight() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Reserve pieces 0 and 1
        tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });
        tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        assert_eq!(tracker.inflight_count(), 2);

        // Convert back to chunks (simulates pause)
        let chunks = tracker.into_chunks();

        // Create a new tracker and verify pieces are back in queue
        let mut new_tracker = PieceTracker::new(chunks);
        let result = new_tracker.acquire_piece(AcquireRequest {
            peer: peer(2),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        // Should get piece 0 again (was requeued)
        match result {
            AcquireResult::Reserved(p) => assert_eq!(p.get(), 0),
            _ => panic!("Expected to reserve piece 0 after into_chunks"),
        }
    }

    #[test]
    fn test_priority_pieces_checked_first() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Priority pieces: piece 3, then piece 2
        let piece3 = tracker
            .chunks()
            .get_lengths()
            .validate_piece_index(3)
            .unwrap();
        let piece2 = tracker
            .chunks()
            .get_lengths()
            .validate_piece_index(2)
            .unwrap();
        let priority = vec![piece3, piece2];

        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: priority.into_iter(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        // Should get piece 3 (first priority piece)
        match result {
            AcquireResult::Reserved(p) => assert_eq!(p.get(), 3),
            _ => panic!("Expected Reserved(3), got {:?}", result),
        }
    }

    #[test]
    fn test_none_available_when_no_pieces() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Peer has no pieces
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| false, // Peer has nothing
            can_steal: |_| true,
        });

        match result {
            AcquireResult::NoneAvailable => {}
            _ => panic!("Expected NoneAvailable, got {:?}", result),
        }
    }

    #[test]
    fn test_take_inflight_nonexistent_piece_returns_none() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);
        let piece = tracker
            .chunks()
            .get_lengths()
            .validate_piece_index(0)
            .unwrap();

        // Try to take a piece that's not in-flight
        let result = tracker.take_inflight(piece);
        assert!(result.is_none());
    }

    #[test]
    fn test_steal_only_pieces_peer_has() {
        // This test verifies the fix for a bug where try_steal didn't check
        // if the stealing peer actually has the piece in their bitfield.
        // Without this check, a peer could "steal" a piece they can't download,
        // leaving it stuck in inflight forever.

        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        let peer_a = peer(1);
        let peer_b = peer(2);

        // Peer A reserves pieces 0 and 4 (first two in iteration order)
        let piece_0 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => {
                assert_eq!(p.get(), 0);
                p
            }
            _ => panic!("Expected Reserved"),
        };

        let piece_4 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => {
                assert_eq!(p.get(), 4);
                p
            }
            _ => panic!("Expected Reserved"),
        };

        // Sleep briefly so pieces become stealable
        std::thread::sleep(Duration::from_millis(5));

        // Peer B tries to acquire with:
        // - Very short avg_time (1ms) so 3x threshold = 3ms < 5ms elapsed
        // - peer_has_piece returns true ONLY for piece 4, NOT piece 0
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer_b,
            peer_avg_time: Some(Duration::from_millis(1)),
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |p| p.get() == 4, // Peer B only has piece 4
            can_steal: |_| true,
        });

        // Should steal piece 4 (which peer B has), NOT piece 0 (which peer B doesn't have)
        match result {
            AcquireResult::Stolen { piece, from_peer } => {
                assert_eq!(piece, piece_4, "Should steal piece 4 (the one peer B has)");
                assert_eq!(from_peer, peer_a);
                // Verify piece 0 is still owned by peer A (wasn't stolen)
                assert_eq!(tracker.get_inflight(piece_0).unwrap().peer, peer_a);
            }
            _ => panic!("Expected Stolen, got {:?}", result),
        }
    }

    // === Vesper ===

    fn next(tracker: &mut PieceTracker, from: PeerHandle, urgent: &[u32]) -> Option<(u32, u32)> {
        let lengths = *tracker.chunks().get_lengths();
        let urgent: Vec<_> = urgent
            .iter()
            .map(|p| lengths.validate_piece_index(*p).unwrap())
            .collect();
        let file_infos = make_file_infos(&lengths);
        tracker
            .next_request(
                &urgent,
                &urgent,
                AcquireRequest {
                    peer: from,
                    peer_avg_time: None,
                    priority_pieces: urgent.iter().copied(),
                    file_priorities: &vec![0],
                    file_infos: &file_infos,
                    peer_has_piece: |_| true,
                    can_steal: |_| true,
                },
            )
            .chunk
            .map(|c| (c.piece_index.get(), c.chunk_index))
    }

    fn receive(tracker: &mut PieceTracker, from: PeerHandle, piece: u32, chunk: u32) -> bool {
        let data = vec![0u8; 16384];
        let message = Piece::from_data(piece, chunk * 16384, data.as_slice());
        matches!(
            tracker.mark_chunk_downloaded(from, &message),
            Some(ChunkMarkingResult::Completed)
        )
    }

    fn make_file_infos(lengths: &Lengths) -> FileInfos {
        vec![FileInfo {
            relative_filename: "film".into(),
            offset_in_torrent: 0,
            piece_range: 0..lengths.total_pieces(),
            len: lengths.total_length(),
            attrs: Default::default(),
        }]
    }

    /// Two pieces of four chunks each.
    fn film() -> PieceTracker {
        let lengths = Lengths::new(8 * 16384, 4 * 16384).unwrap();
        let bits = |fill: u8| BF::from_boxed_slice(vec![fill; 1].into_boxed_slice());
        PieceTracker::new(
            ChunkTracker::new(bits(0).into_dyn(), bits(0b1100_0000), lengths, &make_file_infos(&lengths))
                .unwrap(),
        )
    }

    #[test]
    fn peers_share_the_urgent_piece_and_then_go_ahead() {
        let mut t = film();
        assert_eq!(next(&mut t, peer(1), &[0]), Some((0, 0)));
        assert_eq!(next(&mut t, peer(2), &[0]), Some((0, 1)));
        assert_eq!(next(&mut t, peer(1), &[0]), Some((0, 2)));
        assert_eq!(next(&mut t, peer(2), &[0]), Some((0, 3)));
        // All of it is on its way, and nobody is late.
        assert_eq!(next(&mut t, peer(2), &[0]), Some((1, 0)));
    }

    #[test]
    fn without_a_player_a_piece_stays_with_one_peer() {
        let mut t = film();
        assert_eq!(next(&mut t, peer(1), &[]), Some((0, 0)));
        assert_eq!(next(&mut t, peer(2), &[]), Some((1, 0)));
        assert_eq!(next(&mut t, peer(1), &[]), Some((0, 1)));
    }

    #[test]
    fn a_late_chunk_of_the_urgent_piece_is_asked_of_another_peer() {
        let mut t = film();
        for _ in 0..4 {
            next(&mut t, peer(1), &[0]);
        }
        let piece = t.chunks().get_lengths().validate_piece_index(0).unwrap();
        for asked in t.inflight.get_mut(&piece).unwrap().requests.values_mut() {
            asked[0].1 -= REPEAT_REQUEST_AFTER;
        }
        // The same peer is not asked twice.
        assert_eq!(next(&mut t, peer(1), &[0]), Some((1, 0)));
        assert_eq!(next(&mut t, peer(2), &[0]), Some((0, 0)));
        let chunk = t.chunks().get_lengths().iter_chunk_infos(piece).next().unwrap();
        assert_eq!(t.take_other_requesters(peer(2), &chunk), vec![peer(1)]);
    }

    #[test]
    fn a_dead_peers_chunks_are_kept() {
        let mut t = film();
        next(&mut t, peer(1), &[]);
        next(&mut t, peer(1), &[]);
        assert!(!receive(&mut t, peer(1), 0, 0));
        assert_eq!(t.release_pieces_owned_by(peer(1)), 1);
        assert_eq!(next(&mut t, peer(2), &[0]), Some((0, 1)));
    }

    #[test]
    fn a_shared_piece_that_fails_is_fetched_again_from_one_peer() {
        let mut t = film();
        let piece = t.chunks().get_lengths().validate_piece_index(0).unwrap();
        for from in [1, 2, 1, 2] {
            let (_, chunk) = next(&mut t, peer(from), &[0]).unwrap();
            receive(&mut t, peer(from), 0, chunk);
        }
        t.take_inflight(piece);
        // Nobody starts it again while it is being checked.
        assert_eq!(next(&mut t, peer(1), &[0]), Some((1, 0)));
        assert_eq!(t.mark_piece_hash_failed(piece), None);

        assert_eq!(next(&mut t, peer(2), &[0]), Some((0, 0)));
        assert_ne!(next(&mut t, peer(1), &[0]).map(|c| c.0), Some(0));
        receive(&mut t, peer(2), 0, 0);
        for chunk in 1..4 {
            assert_eq!(next(&mut t, peer(2), &[0]), Some((0, chunk)));
            receive(&mut t, peer(2), 0, chunk);
        }
        t.take_inflight(piece);
        assert_eq!(t.mark_piece_hash_failed(piece), Some(peer(2)));
    }
}
