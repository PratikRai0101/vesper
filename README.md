<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/vesper-icon-dark.png" />
    <img src="docs/assets/vesper-icon.png" width="144" alt="Vesper app icon: a dark cat with big round eyes, at sunset" />
  </picture>

  <h1>Vesper</h1>

  <p><strong>Three things to watch tonight.</strong></p>
  <p>
    A native, open-source media center for iPad.<br />
    Films, series, and good YouTube from the sources you choose, with torrents that stream on the iPad itself. No server, account, or tracking.
  </p>

  <p>
    <a href="https://www.pratikrai.dev/work/vesper">Case study</a> ·
    <a href="#install">Install</a> ·
    <a href="#what-it-does">Features</a> ·
    <a href="#architecture">Architecture</a> ·
    <a href="https://github.com/PratikRai0101/vesper/issues">Issues</a> ·
    <a href="#contributing">Contribute</a>
  </p>

  <p>
    <a href="#requirements"><img src="https://img.shields.io/badge/iPadOS-17%2B-2B2045?logo=apple&amp;logoColor=white" alt="iPadOS 17 or later" /></a>
    <a href="#architecture"><img src="https://img.shields.io/badge/Swift-5.10-E2774F?logo=swift&amp;logoColor=white" alt="Swift 5.10" /></a>
    <a href="#architecture"><img src="https://img.shields.io/badge/Rust-librqbit-DE6B7B?logo=rust&amp;logoColor=white" alt="Rust, with librqbit" /></a>
    <a href="https://github.com/PratikRai0101/vesper/releases/latest"><img src="https://img.shields.io/github/v/release/PratikRai0101/vesper?color=F2B066" alt="Latest release" /></a>
    <a href="#license"><img src="https://img.shields.io/badge/license-MIT%20source%20%C2%B7%20GPL--3.0%20app-1C1430.svg" alt="MIT source, GPL-3.0 app" /></a>
    <a href="https://github.com/PratikRai0101/vesper/stargazers"><img src="https://img.shields.io/github/stars/PratikRai0101/vesper?style=flat&amp;color=E6AA5A" alt="GitHub stars" /></a>
  </p>
</div>

> [!NOTE]
> **Vesper is not on the App Store.** You install it as an unsigned `.ipa` with [SideStore or AltStore](#install), or [build it yourself](#build-an-unsigned-ipa-locally). A paid Apple developer account is not needed.

## Why Vesper?

Media apps answer "what should I watch?" with endless rows, and on an iPad they usually need a paid service or a computer at home to play a torrent.

Vesper opens with three suggestions instead. When you press Play, the iPad does the work: a torrent engine written in Rust runs inside the app and hands the video to a native player.

**Vesper** is Latin for evening, and for the evening star.

## See Vesper in action

<p align="center">
  <img src="docs/screenshots/home.webp" width="1000" alt="Vesper's Home screen on an iPad: Sprite Fright fills the screen with 8 of 10 minutes left, above a row called Three for tonight" />
  <br />
  <sub><strong>Three for tonight.</strong> Something to finish and something new. If none of them fit, ask for three others.</sub>
</p>

<table>
  <tr>
    <td width="33%"><img src="docs/screenshots/film.webp" alt="The page for Sintel, with a Resume button and the stream it will use written below" /></td>
    <td width="33%"><img src="docs/screenshots/streams.webp" alt="Choosing a stream for Sintel: recommended, next best and smallest on top, and a torrent grayed out because it needs a VPN" /></td>
    <td width="33%"><img src="docs/screenshots/player.webp" alt="Sprite Fright playing with subtitles and the player controls showing" /></td>
  </tr>
  <tr>
    <td align="center"><strong>Press Play and it plays</strong><br /><sub>It remembers the stream you used before</sub></td>
    <td align="center"><strong>Or choose for yourself</strong><br /><sub>The best three on top, everything else below</sub></td>
    <td align="center"><strong>A native player</strong><br /><sub>Subtitles, floating video, and a lock</sub></td>
  </tr>
  <tr>
    <td width="33%"><img src="docs/screenshots/picks.webp" alt="Picks: three videos about the Sun, Pluto and rock dams, sorted by length" /></td>
    <td width="33%"><img src="docs/screenshots/library.webp" alt="The library, with three saved films on top and posters with progress below" /></td>
    <td width="33%"><img src="docs/screenshots/studio.webp" alt="The Blender Studio page, with free short films that come with Vesper" /></td>
  </tr>
  <tr>
    <td align="center"><strong>YouTube without the feed</strong><br /><sub>Fifteen videos a day, and then it ends</sub></td>
    <td align="center"><strong>What you saved, in reach</strong><br /><sub>Three to pick from, then the whole library</sub></td>
    <td align="center"><strong>Films from day one</strong><br /><sub>Blender Studio’s open films come built in</sub></td>
  </tr>
</table>

<p align="center"><sub>Vesper in the iPad simulator with sample data. Films © Blender Foundation | <a href="https://studio.blender.org">studio.blender.org</a>, <a href="THIRD_PARTY_NOTICES.md#films-and-artwork">Creative Commons</a>. Picks show videos by NASA and the U.S. Geological Survey.</sub></p>

## What it does

### Help you choose

- **Three for tonight** on Home: something to finish, the next episode, or something new, and a button for three others
- Suggestions learned from what you watch, worked out on the iPad, with a page that shows what Vesper knows and a switch to turn them off
- **Picks**: fifteen videos a day from YouTube channels you choose, sorted by how long you have. No YouTube account
- **Blender Studio's open films** built in, so there is something to play before you add a source
- Hold a poster to see details, start again, mark it watched, or remove it

### Play from your own sources

- Install any **Stremio addon** by its address, or bring the ones from your Stremio account
- Install **Nuvio plugin repositories**, which run on the iPad inside a JavaScript sandbox
- Vesper ranks what comes back by quality, size, and what your iPad can decode
- Play again with the stream you used last time, and the same kind of stream for the next episode

### Stream torrents on the iPad

- [`librqbit`](https://github.com/ikatson/rqbit) runs inside the app and starts playing before the file is complete
- Jump ahead, and the engine fetches that part first
- **Only use torrents with a VPN on**: with this switch on and no VPN, the engine stops and torrent streams turn gray. Another switch limits torrents to Wi-Fi
- The engine starts when a torrent needs it, and stops after 90 seconds without work, to save battery
- A stream cache with a size limit (30 GB unless you change it) that clears the oldest files first

### Watch comfortably

- 4K, HDR, and Dolby Vision, in MKV and MP4, decoded by the iPad where it can
- Floating Picture in Picture
- **Lock** the player so a stray touch does nothing
- Skip intros, recaps, and credits, by button or automatically
- Subtitles from the file or your addons, with style and timing controls
- Double tap to jump 10 seconds, drag for brightness and volume, pinch to fill the screen
- Keyboard: `Space`, arrows, `F` fit, `M` mute, `P` Picture in Picture, `S` skip, `Esc`

### Keep it for the train

- Download films and episodes to the iPad, and carry on with the screen locked if you turn that on
- Downloads are never cleared automatically
- See what uses the space, and free it in one place

### Share one iPad

- Profiles, each with their own library, progress, sync, and playback choices
- Optional sync with **Trakt** or **Simkl**
- Save everything to a backup file, and restore it

## Install

### Requirements

- An iPad with **iPadOS 17** or later
- [SideStore](https://sidestore.io) or AltStore
- Recommended: a free [TMDB API key](https://www.themoviedb.org/settings/api), for better film information
- To build it: a Mac with Xcode, Rust (`aarch64-apple-ios` and `aarch64-apple-ios-sim`), and `xcodegen`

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

1. Open **Vesper** and play one of the built-in films, to see that everything works.
2. Open the menu under your profile picture and choose **Sources**. Paste the address of a Stremio addon or a Nuvio plugin repository.
3. In **Settings**, add your TMDB key, and sign in to Trakt or Simkl if you use them.
4. If you use torrents, look at **VPN and torrents** in Settings before you start.

Vesper has no films of its own apart from Blender Studio's. You choose the sources, and you are responsible for having the right to watch what you play from them.

## Privacy by design

Vesper has no server, analytics, or telemetry. This is everything it contacts, and why:

| Data | Where it goes |
| --- | --- |
| Profiles, progress, library, downloads | Stays on your iPad. No iCloud |
| Film information and artwork | `api.themoviedb.org` or `api.tmdb.org` with your own key, and `image.tmdb.org`. Without a key, `v3-cinemeta.strem.io` and `images.metahub.space` |
| Streams, catalogs, outside subtitles | The addons and plugin repositories you install |
| Picks and trailers | Public channel feeds on `www.youtube.com`, thumbnails on `i.ytimg.com`, and YouTube's own player on `www.youtube-nocookie.com` |
| Blender Studio's films | `video.blender.org` |
| Skip times | IntroDB and AniSkip |
| Sync, if you sign in | Trakt or Simkl |
| Importing from Stremio, if you use it | `api.strem.io` |
| Torrents | Other people sharing the same file, who can see your IP address, or your VPN's |

## Architecture

```text
TMDB API ──────────────────────► Canonical Title Spine (TMDB + IMDb + MAL)
Stremio Addons ───► HTTP Client ─┐
Nuvio Plugins ────► JSC Sandbox ─┼─► StreamAggregator ──► Stream Picker / Play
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
| `Vesper/Services/` | TMDB, Three for tonight, Picks, Blender Studio, Stremio protocol, `JavaScriptCore` Plugin runtime, Torrent bridge, Cache/Downloads, Keep-Alive, P2P guardrails, Trakt/Simkl, IntroDB/AniSkip |
| `Vesper/Player/` | `KSPlayer` wrapper, floating PiP, gestures, keyboard shortcuts, Skip UI, subtitle styling, lock, Stream switcher |
| `Vesper/Features/` | SwiftUI screens (Home, Picks, Search, Detail, Library, Downloads, Studio, Sources, Settings) |
| `scripts/` · `sideStore/` | Rust `XCFramework` build, one-command unsigned `.ipa` builder, SideStore feed generator, Mac → iPad auto-updater |

## Project status

Vesper is in daily use on one iPad Pro, and still changing. Every push to `main` becomes a [release](https://github.com/PratikRai0101/vesper/releases).

- [x] Torrent engine, addons, plugins, and downloads
- [x] New design: Three for tonight, Picks, and the stream picker
- [x] Battery work: 10.3% to 7% of one processor core during playback on an iPad Pro (M2)
- [ ] Follow the iPad's larger text setting
- [ ] A full check with VoiceOver, Split View, and Stage Manager

The Swift suite has 653 tests, and the Rust engine 27.

## Contributing

Issues and focused pull requests are welcome.

1. Read [`CONTEXT.md`](CONTEXT.md) and the [decision records](docs/adr) first, so names and earlier choices stay consistent.
2. Check the [open issues](https://github.com/PratikRai0101/vesper/issues), or open one before starting something large.
3. Never put API keys or sign-in tokens in logs, issues, or commits.

Found a security problem? Please report it privately, as described in [SECURITY.md](SECURITY.md).

## Credits

- [librqbit](https://github.com/ikatson/rqbit) by Igor Katson, the torrent engine
- [KSPlayer](https://github.com/kingslay/KSPlayer) and [FFmpeg](https://ffmpeg.org), which play the video
- [Blender Studio](https://studio.blender.org), for films anyone may share
- [Nuvio](https://github.com/tapframe/NuvioStreaming) and the [Stremio addon SDK](https://github.com/Stremio/stremio-addon-sdk), which Vesper learned from and works with
- <a href="https://www.themoviedb.org">TMDB</a>. This product uses the TMDB API but is not endorsed or certified by TMDB.

## License

| What | License |
| --- | --- |
| Vesper's own source code | [MIT](LICENSE) |
| The built app, `Vesper.ipa` | [GPL-3.0](Vendor/KSPlayer/LICENSE), because it includes KSPlayer and a GPL build of FFmpeg |
| Built-in films and their artwork | [Creative Commons](THIRD_PARTY_NOTICES.md#films-and-artwork), © Blender Foundation |

[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) lists everything Vesper includes.

## Support the project

If Vesper is useful to you, [star the repository](https://github.com/PratikRai0101/vesper).
