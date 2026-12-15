---
status: accepted
---

# Use librqbit (Rust) with an in-process localhost HTTP Range server

We are embedding `librqbit` (compiled pure-Rust with `rust-tls` into an `ios-arm64` `XCFramework`) as the native P2P BitTorrent engine, running its localhost HTTP Range server directly inside Rust rather than building a separate Swift `LocalRangeServer`.

## Considered Options

- **`anacrolix/torrent` (Go via `gomobile`)**: Proven streaming heuristics (TorrServer), but introduces Go GC memory overhead under tight iPadOS Jetsam limits and CGo/SQLite cross-compilation fragility.
- **`libtorrent` (C++)**: Strong swarm performance, but requires maintaining Boost/OpenSSL/CMake iOS cross-compilation and building a custom piece-deadline scheduler and HTTP Range server from scratch.

## Consequences

- Zero-copy streaming from the torrent engine to the video player over `127.0.0.1`, with piece prioritization handled natively on HTTP `Range` seeks.
- Swift only interacts with a thin control FFI (add/pause/remove torrent, select file, query stats, manage storage), keeping the boundary small.
- CI (`macos-latest`) requires the Rust toolchain with `aarch64-apple-ios` (and `aarch64-apple-ios-sim` for simulator testing).
