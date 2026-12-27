# Vesper patches to librqbit 9.1.0

Vendored from crates.io (`librqbit` 9.1.0, Apache-2.0). The web page, the
examples, and `build.rs`, which only builds the web page, were dropped. Every
change below is marked with a `// Vesper:` comment in the source.

## Why

librqbit gives each piece to one peer. When a slow peer took the piece the
player was waiting for, the quicker peers downloaded the pieces after it and
playback did not start until the slow peer was done. A piece is often 8 to 16 MB.

## What

- **Peers share the piece playback needs.** `TorrentStreams::urgent_pieces`
  names it, and `PieceTracker::next_request` chooses chunk by chunk what each
  peer is asked for: chunks of that piece nobody was asked for, then chunks a
  peer is 2.5 s late with, then the peer's own pieces, then a new piece.
  A chunk that arrives is cancelled at the other peers asked for it.
- **Shorter queues while playing.** A peer is asked for about one second of what
  it delivers, so it can turn to another piece soon. Requests for a place
  the player left are cancelled. Plain downloads keep the full queue.
- **Chunks are kept** when a peer dies, chokes us, loses its piece to another
  peer, or the torrent is paused.
- **Bad data.** A piece from several peers that fails its check is fetched again
  from one peer, and only a peer that sent a whole bad piece is dropped. The
  check waits until no peer is writing to the piece, and nobody starts the piece
  again while it is being checked.

## Tests

```bash
cd rust/vesper-torrent
cargo test --test playback_priority
cargo test --manifest-path vendor/librqbit/Cargo.toml --no-default-features \
  --features rust-tls,http-api,tracing-subscriber-utils --lib piece_tracker
```
