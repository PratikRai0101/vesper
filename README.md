<div align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Vesper app icon" />

  <h1>Vesper</h1>

  <p><strong>A native iPadOS media center with on-device P2P torrent streaming.</strong></p>
  <p>
    Nuvio's discovery, multi-profile, and JS plugin experience — rebuilt natively for iPadOS.<br />
    Stremio Addons, Nuvio Plugins, Rust P2P torrents, 4K HDR/Dolby Vision, and floating Picture-in-Picture, with no relay server required.
  </p>

  <p>
    <a href="#install">Install</a> ·
    <a href="#what-it-does">Features</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="https://github.com/PratikRai0101/vesper/issues">Issues</a> ·
    <a href="#contributing">Contribute</a>
  </p>

  <p>
    <a href="#requirements"><img src="https://img.shields.io/badge/iPadOS-17%2B-19191B?logo=apple&amp;logoColor=white" alt="iPadOS 17 or later" /></a>
    <a href="#architecture"><img src="https://img.shields.io/badge/Swift-5.10-E2774F?logo=swift&amp;logoColor=white" alt="Swift 5.10" /></a>
    <a href="#architecture"><img src="https://img.shields.io/badge/Rust-librqbit-42C08D?logo=rust&amp;logoColor=white" alt="Rust librqbit" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-3A3160.svg" alt="MIT License" /></a>
    <a href="https://github.com/PratikRai0101/vesper/stargazers"><img src="https://img.shields.io/github/stars/PratikRai0101/vesper?style=flat&amp;color=E6AA5A" alt="GitHub stars" /></a>
  </p>
</div>

> [!NOTE]
> **Vesper is distributed as an unsigned `.ipa` for SideStore / AltStore.** It requires no paid Apple Developer account and no iCloud/CloudKit entitlements — everything runs locally on your iPad and syncs optionally through Trakt or Simkl.

## Why Vesper?

Watching on an iPad usually forces a trade-off: Stremio's web/iOS clients can't stream P2P torrents natively on-device without a Debrid subscription or a home server, and cross-platform wrappers lose native HDR, floating PiP, or iPad ergonomics.

Vesper puts the entire pipeline on the iPad itself: a pure-Rust `librqbit` BitTorrent engine streaming over `127.0.0.1` straight into `KSPlayer` (`AVSampleBufferDisplayLayer` + VideoToolbox), paired with TMDB metadata, Stremio Addons, Nuvio JS Plugins, and offline Downloads. No backend, no account, nothing to host.

## What it does

### Native on-device P2P torrent streaming

- Embedded `librqbit` (Rust, `rust-tls`) with an in-process localhost HTTP Range server — zero video bytes copied across FFI and dynamic piece prioritization when you seek
- **Bounded Stream Cache** (30 GB default, configurable) that auto-evicts oldest entries so resuming a movie is instant without filling your storage
- **Persistent Downloads** that never auto-evict and reuse any bytes already buffered in Stream Cache
- Seeding stops automatically when you close the player or a Download finishes
- Optional **Background Download Keep-Alive** (auto-shuts off when the queue drains) so multi-episode Downloads finish with the screen locked
- Settings toggles for **VPN-only P2P lock** (blocks swarms unless a VPN is active while keeping direct HTTP streams working) and **Wi-Fi-only P2P**

### Stremio Addons + Nuvio JS Plugins

- Install any **Stremio Addon** by manifest URL (`manifest`, `catalog`, `meta`, `stream`, `subtitles`)
- Install **Nuvio Plugin Repositories** and run local JS **Plugins** on-device inside an isolated `JavaScriptCore` sandbox with native `URLSession` shims
- **TMDB canonical Title spine** carrying linked IMDb and MAL IDs so Addons, Plugins, and Skip Segments all resolve cleanly from one Title model
- Choose between the live **Stream Picker** (quality, HDR/DV, codec, seeders, file size) or **Instant Auto-Play** via a per-Profile toggle, with a one-tap **Change Stream** switcher inside the player

### Built for the iPad screen

- **4K HDR / Dolby Vision** hardware decoding, MKV/MP4 support, Spatial Audio, and native floating **Picture-in-Picture** via `KSPlayer`
- **Skip Segments** from IntroDB, AniSkip, and embedded MKV chapters — one-tap Skip Intro / Recap / Next Episode button plus a per-Profile Auto-Skip toggle
- Embedded and Stremio **Subtitle** tracks with live font styling and timing offset (`+/- 0.5s`)
- True-black dark interface with a full-bleed Hero spotlight, horizontal Continue Watching and catalog shelves, touch gestures (brightness, volume, double-tap seek, pinch zoom), Magic Keyboard shortcuts (`Space`, arrows, `F`, `M`), and Split View / Stage Manager support

### Local-first Profiles & sync

- Multiple **Profiles** on one iPad: isolated Watch Progress, Library, Trakt/Simkl sync, and playback preferences per Profile
- Device-wide shared Addons, Plugins, TMDB key, and Downloaded video files (no duplicate 15 GB files across Profiles)
- Full JSON backup export/import for migrating or reinstalling via SideStore

## Install

### Requirements

- iPad running **iPadOS 17** or later
- [SideStore](https://sidestore.io) (or AltStore) for sideloading
- A free [TMDB API key](https://www.themoviedb.org/settings/api) entered in Settings
- For building locally: macOS with Xcode, Rust (`aarch64-apple-ios` & `aarch64-apple-ios-sim`), and `xcodegen`

### SideStore source feed (recommended)

Add Vesper's source feed in SideStore once to receive one-tap updates from GitHub Releases. The feed is published with each Release, so it always points at the latest build:

```text
https://github.com/PratikRai0101/vesper/releases/latest/download/source.json
```

### Automatic updates from a Mac

Every push to `main` publishes a GitHub Release tagged `build-<run_number>` (marked latest) with `Vesper.ipa`, its SHA-256 checksum and a generated `source.json`. An optional LaunchAgent on a Mac can then re-sign the latest IPA with Xcode's free Personal Team (renewing the 7-day provisioning profile) and install it on a paired iPad with `devicectl`, with no manual step:

```bash
# Personal Team ID: Xcode > Settings > Accounts. Device UDID: xcrun devicectl list devices
./scripts/auto-update/install.sh --team <TEAM_ID> --device <DEVICE_UDID>
```

Limits, stated plainly:

- The Mac must be awake and signed in to Xcode with the Personal Team that owns the app.
- The iPad must be paired to that Mac and reachable over USB or the same Wi-Fi network.
- An update is postponed while Vesper is open on an unlocked iPad; the next run retries in 10 minutes.
- Free-account signatures expire after 7 days; the updater renews the signature automatically once under 3 days remain.

See [`scripts/auto-update/README.md`](scripts/auto-update/README.md) for flags, status, logs and uninstall.

### Build an unsigned `.ipa` locally

```bash
git clone https://github.com/PratikRai0101/vesper.git
cd vesper
./scripts/build-ipa.sh
```

This compiles `rust/vesper-torrent` into `Frameworks/VesperTorrent.xcframework`, generates `Vesper.xcodeproj` via XcodeGen, and outputs an unsigned `Vesper.ipa` ready to AirDrop into SideStore.

## Quick start

1. Open **Vesper** on your iPad and create or select your **Profile**.
2. Go to **Settings** and enter your free **TMDB API key** (and optionally sign in to **Trakt** or **Simkl**).
3. Open **Sources** to install your **Stremio Addons** (by manifest URL) and **Nuvio Plugin Repositories**.
4. Pick any Title, tap Play, and choose a direct or P2P torrent **Stream** (or toggle **Instant Auto-Play** in Settings).

## Privacy by design

Vesper has no backend server, analytics, or telemetry. Everything stays on your iPad except the external services you explicitly configure:

| Data | Where it goes |
| --- | --- |
| Profiles, Watch Progress, Library, Stream Cache, Downloads | Local Application Support / Caches on your iPad only (no CloudKit) |
| Title metadata & artwork | `api.themoviedb.org` with automatic failover to `api.tmdb.org` using your own TMDB API key; `v3-cinemeta.strem.io` when TMDB is unreachable or no TMDB API key is set |
| Streams, catalogs & external subtitles | Only the Stremio Addons and Nuvio Plugin Repositories you install |
| Watch Progress & Library sync (optional) | Trakt or Simkl API when signed in on a Profile |
| Skip Segments | IntroDB and AniSkip lookup endpoints |
| P2P torrent swarms | BitTorrent peers directly from your iPad (enable **VPN-only P2P** in Settings to enforce VPN) |

## Architecture

```text
TMDB API ──────────────────────► Canonical Title Spine (TMDB + IMDb + MAL)
Stremio Addons ───► HTTP Client ─┐
Nuvio Plugins ────► JSC Sandbox ─┼─► StreamAggregator ──► Stream Picker / Auto-Play
IntroDB / AniSkip ─► SkipResolver┘                              │
                                                                ▼
                                  ┌─── Direct HTTP ──────────────────────────┐
                                  │                                          ▼
                                  └─── P2P Torrent ──► librqbit (Rust) ──► KSPlayer (HDR + PiP)
                                                        127.0.0.1 Range     + Subtitles + Skips
```

| Path | Responsibility |
| --- | --- |
| [`CONTEXT.md`](CONTEXT.md) | Ubiquitous domain language (`Title`, `Episode`, `Addon`, `Plugin`, `Stream`, `Skip Segment`, `Profile`, `Stream Cache`, `Download`) |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Module layout, C-FFI contract, and milestone gates |
| [`docs/adr/`](docs/adr) | Architecture Decision Records (`0001`–`0006`) |
| `rust/vesper-torrent/` | Pure-Rust `librqbit` staticlib, panic-safe C-FFI, and localhost HTTP Range server |
| `Vesper/Domain/` · `Vesper/Persistence/` | Canonical Swift models, atomic local store, Profiles, and JSON backup |
| `Vesper/Services/` | TMDB, Stremio protocol, `JavaScriptCore` Plugin runtime, Torrent bridge, Cache/Downloads, Keep-Alive, P2P guardrails, Trakt/Simkl, IntroDB/AniSkip |
| `Vesper/Player/` | `KSPlayer` wrapper, floating PiP, gestures, keyboard shortcuts, Skip UI, subtitle styling, Stream switcher |
| `Vesper/Features/` | iPad-native SwiftUI screens (Home, Search, Detail, Library, Downloads, Sources, Settings) |
| `scripts/` · `sideStore/` | Rust `XCFramework` build, one-command unsigned `.ipa` builder, SideStore feed generator, Mac → iPad auto-updater |

## Project status

All six V1 milestones are implemented and verified:

- [x] Domain model ([`CONTEXT.md`](CONTEXT.md)), Architecture Decision Records ([`docs/adr/`](docs/adr)), and blueprint ([`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md))
- [x] Milestone 1: Rust `librqbit` engine, `XCFramework` build, XcodeGen scaffold, Domain & local persistence
- [x] Milestone 2: TMDB spine, Stremio Addon protocol, `JavaScriptCore` Nuvio Plugin runtime, Trakt/Simkl & Skip Segments
- [x] Milestone 3: Swift `TorrentEngine` bridge, Stream Cache, persistent Downloads, Background Keep-Alive & P2P guardrails
- [x] Milestone 4: `KSPlayer` HDR/DV video player, floating PiP, touch/keyboard controls, Subtitles & Skip UI
- [x] Milestone 5: Cinematic iPad-native Nuvio interface
- [x] Milestone 6: SideStore unsigned `.ipa` pipeline & GitHub Actions CI

## Contributing

Issues and focused pull requests are welcome.

1. Read [`CONTEXT.md`](CONTEXT.md) and [`docs/adr/`](docs/adr) first so terminology and locked trade-offs stay consistent.
2. Check [open issues](https://github.com/PratikRai0101/vesper/issues), or open one before starting anything large.
3. Keep all credentials local — never log API keys or OAuth tokens.

Found a security problem? Please report it privately, as described in [SECURITY.md](SECURITY.md).

## Credits

- Torrent engine powered by [`librqbit`](https://github.com/ikatson/rqbit).
- Media playback powered by [`KSPlayer`](https://github.com/kingslay/KSPlayer), vendored at `Vendor/KSPlayer` (2.3.4) with a small seek-reliability patch described in `Vendor/KSPlayer/VESPER_PATCHES.md` (note: review upstream GPL/LGPL terms if redistributing compiled binaries).
- Inspired by [Nuvio](https://github.com/tapframe/NuvioStreaming) and the [Stremio Addon SDK](https://github.com/Stremio/stremio-addon-sdk).
- Blender Studio's open films come built into Vesper: *Charge*, *Sprite Fright*, *Coffee Run*, *Spring*, *The Daily Dweebs*, *Caminandes* (*Llama Drama*, *Gran Dillama*, *Llamigos*), *Cosmos Laundromat*, *Glass Half*, *Tears of Steel*, *Sintel*, *Big Buck Bunny*, *Elephants Dream*, *Agent 327: Operation Barbershop*, *HERO*, *Wing It!* and *Singularity*. Welcome artwork and the built-in profile faces come from the same films. © Blender Foundation | studio.blender.org, CC BY ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); *Singularity* is CC BY-SA; *Agent 327: Operation Barbershop* is CC BY-ND; *Caminandes 1: Llama Drama* is CC BY 3.0); artwork cropped and resized.

## License

Vesper's own source code is available under the [MIT License](LICENSE).

## Support the project

If Vesper is useful to you, [star the repository](https://github.com/PratikRai0101/vesper).
