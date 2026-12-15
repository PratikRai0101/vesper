# Vesper Architecture

Native iPadOS (17.0+) media center combining Nuvio's multi-Profile discovery, local JS Plugins, Intro/Outro Skip Segments, and Trakt/Simkl sync with Stremio Addons and native on-device P2P torrent streaming.

All domain terminology follows [CONTEXT.md](../CONTEXT.md). Locked architectural decisions live in [docs/adr/](./adr/).

## High-Level Module Map

```
Vesper/
├── CONTEXT.md
├── docs/
│   ├── ARCHITECTURE.md
│   └── adr/0001..0006
├── project.yml                        # XcodeGen specification (iPadOS 17.0+)
├── rust/
│   └── vesper-torrent/                # Pure-Rust librqbit staticlib + localhost HTTP Range server (ADR-0001)
│       ├── Cargo.toml
│       ├── include/vesper_torrent.h
│       └── src/
│           ├── lib.rs                 # Panic-safe C-FFI surface
│           ├── engine.rs              # librqbit Session + HTTP API Range server
│           └── models.rs              # JSON DTOs exchanged across FFI
├── Frameworks/
│   └── VesperTorrent.xcframework/     # Built by scripts/build-rust-xcframework.sh (gitignored)
├── Vesper/
│   ├── App/                           # VesperApp, AppContainer, Info.plist
│   ├── Domain/                        # Canonical models matching CONTEXT.md
│   ├── Persistence/                   # Local-first store, ProfileManager, JSON backup (ADR-0004)
│   ├── Services/
│   │   ├── TMDB/                      # Canonical Title spine + external IDs (ADR-0003)
│   │   ├── Stremio/                   # Stremio HTTP protocol (manifest/catalog/meta/stream/subtitles)
│   │   ├── Plugins/                   # JavaScriptCore Plugin runtime + URLSession bridge (ADR-0006)
│   │   ├── Torrent/                   # TorrentEngine FFI bridge, StreamCacheManager, DownloadManager,
│   │   │                              # BackgroundDownloadKeepAlive (ADR-0005), P2PNetworkGuard
│   │   ├── Sync/                      # Trakt & Simkl per-Profile two-way sync
│   │   ├── SkipSegments/              # IntroDB + AniSkip + MKV chapter SkipSegment resolver
│   │   └── Streams/                   # Live StreamAggregator + StreamRanker (Picker vs Auto-Play)
│   ├── Player/                        # KSPlayer integration (ADR-0002), PiP, gestures, keyboard,
│   │                                  # Skip Segment UI, Subtitle styling/offset, Stream Switcher
│   └── Features/
│       ├── Navigation/                # iPadOS collapsible sidebar / floating top bar + Profile switcher
│       ├── Home/                      # Full-bleed Hero spotlight + Continue Watching + TMDB/Addon shelves
│       ├── Search/                    # Unified TMDB + Addon search
│       ├── Detail/                    # TitleDetailView, Episode picker, Trailers, StreamPickerSheet
│       ├── Library/                   # Per-Profile Library
│       ├── Downloads/                 # Persistent Downloads + Stream Cache storage breakdown
│       ├── Sources/                   # Stremio Addons + Nuvio Plugin Repositories manager
│       └── Settings/                  # TMDB key, playback mode, P2P safety, keep-alive, Trakt/Simkl, backup
├── VesperTests/                       # Swift XCTest suite
├── scripts/
│   ├── build-rust-xcframework.sh      # Builds ios-arm64 + ios-arm64-simulator XCFramework
│   └── build-ipa.sh                   # One-command Rust + XcodeGen + unsigned Vesper.ipa for SideStore
├── sideStore/
│   └── source.json                    # SideStore / AltStore repository manifest template
└── .github/workflows/
    └── build-ipa.yml                  # macos-latest CI producing unsigned Vesper.ipa
```

## Rust ↔ Swift C-FFI Contract (`vesper_torrent.h`)

To avoid ABI fragility, Swift interacts with `vesper-torrent` via an opaque `VesperEngineHandle` and UTF-8 JSON payloads (freed with `vesper_string_free`):

- `VesperEngineHandle* vesper_engine_start(const char* config_json, char** err_out)`
- `uint16_t vesper_engine_http_port(const VesperEngineHandle* handle)`
- `void vesper_engine_stop(VesperEngineHandle* handle)`
- `char* vesper_engine_add_magnet(const VesperEngineHandle* handle, const char* magnet_uri, const char* output_dir, bool paused, char** err_out)`
- `char* vesper_engine_add_torrent_bytes(const VesperEngineHandle* handle, const uint8_t* data, size_t len, const char* output_dir, bool paused, char** err_out)`
- `char* vesper_engine_stream_url(const VesperEngineHandle* handle, size_t torrent_id, size_t file_index, char** err_out)`
- `char* vesper_engine_status(const VesperEngineHandle* handle, size_t torrent_id, char** err_out)`
- `char* vesper_engine_list(const VesperEngineHandle* handle, char** err_out)`
- `bool vesper_engine_pause(const VesperEngineHandle* handle, size_t torrent_id, char** err_out)`
- `bool vesper_engine_resume(const VesperEngineHandle* handle, size_t torrent_id, char** err_out)`
- `bool vesper_engine_remove(const VesperEngineHandle* handle, size_t torrent_id, bool delete_files, char** err_out)`
- `void vesper_string_free(char* ptr)`

All `librqbit` HTTP Range streaming happens directly on `127.0.0.1:<port>` inside Rust; `KSPlayer` opens that localhost URL directly with zero video bytes crossing the FFI boundary.

## Milestones & Verification Gates

1. **Milestone 1 — Rust Torrent Engine & App Scaffold**: `vesper-torrent` crate (`cargo test` + iOS/Sim XCFramework build), XcodeGen `project.yml`, canonical Domain models, local-first Persistence & ProfileManager, `xcodebuild` green.
2. **Milestone 2 — Metadata, Addons, JS Plugins, Sync & Skip Segments**: TMDB client, Stremio HTTP protocol client, `JavaScriptCore` Nuvio Plugin runtime + PluginRepository manager, Trakt/Simkl sync, IntroDB/AniSkip resolvers, full Swift unit tests passing.
3. **Milestone 3 — P2P Engine Bridge, Cache, Downloads & Safety**: Swift `TorrentEngine`, bounded LRU `StreamCacheManager` + byte-reusing `DownloadManager`, `BackgroundDownloadKeepAlive` (`AVAudioSession`), `P2PNetworkGuard` (VPN + Wi-Fi toggles), `StreamAggregator` & `StreamRanker`, unit tests passing.
4. **Milestone 4 — `KSPlayer` Video Player & PiP**: `KSPlayer` SPM integration, HDR/DV + floating PiP, touch gestures + Magic Keyboard shortcuts, Skip Segment UI + Auto-Skip, Subtitle selector + styling/offset, in-player Stream Switcher, torrent stats HUD, Watch Progress scrobble.
5. **Milestone 5 — Cinematic iPad-Native Nuvio UI**: True-black dark UI, collapsible iPad sidebar/top bar, full-bleed Hero spotlight + shelves, Title Detail + Episode picker + live Stream Picker, Library, Downloads/Cache manager, Sources (Addons & Plugins), Settings & Profile switcher.
6. **Milestone 6 — SideStore Packaging & Verification**: `scripts/build-ipa.sh`, `.github/workflows/build-ipa.yml`, `sideStore/source.json`, full unsigned `.ipa` build + end-to-end test and ADR audit.
