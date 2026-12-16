# Vesper automatic updates (Mac → iPad)

iPadOS has no silent self-update for sideloaded apps, and a free Apple Developer
account signs apps for only 7 days. This LaunchAgent fills that gap on the
owner's Mac: every 10 minutes it checks the latest `build-*` GitHub Release,
re-signs the IPA with Xcode's automatic signing for the Personal Team (which
renews the 7-day provisioning profile) and installs it on a paired iPad with
`xcrun devicectl`.

It needs no GitHub token — only public release downloads.

## Requirements and limits

- **Mac awake** and logged in, with Xcode installed and signed in to the free
  Personal Team that owns the app.
- **iPad paired** to that Mac and **reachable** over USB or the same Wi-Fi
  network at some point during the 10-minute cycle.
- The iPad must be unlocked at least once while Vesper is closed; an install is
  postponed while Vesper is running on an unlocked iPad so viewing is never
  interrupted. If the signature has under 24 hours left, the updater updates
  anyway.
- First-time installs still need the app installed once (SideStore or Xcode);
  the updater installs over the same bundle id and team, which keeps app data.
- If the iPad is unreachable or locked/busy, the run exits quietly and the next
  run retries. The log is rotated at 1 MB (one `.1` backup).

## Install

Find the Personal Team ID in **Xcode → Settings → Accounts** (the free
"Personal Team", not a company/college team) and the iPad UDID with:

```bash
xcrun devicectl list devices
```

Then run:

```bash
./scripts/auto-update/install.sh --team <TEAM_ID> --device <DEVICE_UDID> \
  [--bundle-id app.vesper.ipad.<TEAM_ID>]
```

`install.sh`:

- copies `vesper-update.sh` and the checked-in `stub/` Xcode project to
  `~/Library/Application Support/VesperUpdater/`,
- writes `~/Library/Application Support/VesperUpdater/config` with mode 600
  (contains the team id, device UDID and bundle id — never commit real values),
- writes `~/Library/LaunchAgents/app.vesper.updater.plist` (`RunAtLoad`,
  `StartInterval` 600) and bootstraps it into `gui/$UID`.

The first run starts immediately.

## One run

1. Atomic `mkdir` lock (stale locks from dead/old processes are recovered) and
   log rotation (`~/Library/Logs/VesperUpdater.log`).
2. `GET https://api.github.com/repos/PratikRai0101/vesper/releases/latest` with
   plain `curl`. Network errors and 404 are quiet no-ops.
3. An update is due when the release tag differs from the recorded tag, the
   recorded profile expiry is under 3 days away, or `--force` is given.
4. Check the iPad is reachable via `devicectl device info details` JSON
   (`properties.connection.state` must be `connected`). Unreachable: one log
   line and exit 0, before any download or signing.
5. Viewing guard: if `device info processes` JSON shows the Vesper process and
   `device info lockState` JSON says `passcodeRequired: false`, postpone. If
   either state cannot be determined, postpone unless the signature expires
   within 24 hours.
6. Download `Vesper.ipa` + `Vesper.ipa.sha256` into a fresh temp dir, verify the
   SHA-256, reject zip entries with absolute or `..` paths, and cache the
   verified IPA per tag so retries and renewals do not download it again.
7. Build the stub app (`stub/Stub.xcodeproj`) with
   `xcodebuild -allowProvisioningUpdates` and automatic signing for the team and
   bundle id, obtaining a fresh embedded profile. The resulting
   `ExpirationDate` must be at least 5 days away; if Xcode reused a cached
   profile that is too close to expiry, the cached profiles for that team and
   bundle are removed and the stub is rebuilt once.
8. Set `CFBundleIdentifier` in the app's `Info.plist`, embed the fresh profile,
   extract its `Entitlements`, sign nested frameworks/dylibs/extensions first
   and then the app with the same identity that signed the stub, and run
   `codesign --verify --deep --strict`.
9. `devicectl device install app`, then confirm the installed `bundleVersion`
   via `device info apps --json-output`. Only then atomically write state
   (`~/Library/Application Support/VesperUpdater/state.json`).
10. macOS notification on success. Failures notify once per distinct
    tag+error code (recorded in `last-failure`) and are cleared on success.
    Temp dirs and the lock are always cleaned up by an EXIT trap.

## Flags

```text
vesper-update.sh [--dry-run] [--force] [--status] [--ipa <path>]
                 [--team <TEAM_ID>] [--device <UDID>] [--bundle-id <id>]
```

- `--dry-run` — everything through building the stub, signing and verifying;
  skips all device access and changes no state/cache. Works with `--ipa`.
- `--force` — install even when tag matches and the profile is not near expiry
  (viewing guard still applies unless the signature is under 24 hours).
- `--status` — print config, recorded tag/build/version, profile expiry, cached
  IPA and log path; does not touch the network or device.
- `--ipa <path>` — install a local IPA instead of the latest release (uses its
  `CFBundleVersion` for the local tag). Handy for a real dry run:
  `vesper-update.sh --dry-run --ipa build/Vesper.ipa --team <TEAM_ID>`.
- `--team`, `--device`, `--bundle-id` — override the config file (also
  `VESPER_TEAM_ID`, `VESPER_DEVICE_UDID`, `VESPER_BUNDLE_ID`).
- `VESPER_RELEASES_API` overrides the release API URL.

## Tests

```bash
./scripts/auto-update/test.sh
```

Runs offline with stubbed `curl`, `xcrun`, `codesign`, `xcodebuild`, `security`,
`osascript` and `launchctl`, covering: nothing to do; new release installs and
records state; unreachable device (including `connection.state: unavailable`)
changes nothing; app running and unlocked postpones; bad checksum refuses and
notifies once; install failure does not record state; near-expiry renewal with
the same tag reuses the cached IPA; path traversal IPA rejected; undetermined
device state postpones unless under 24 hours; dry run touches nothing; 404 and
network failure are quiet; lock contention/stale lock/log rotation; install and
uninstall scripts; `--status`.

## Uninstall

```bash
./scripts/auto-update/uninstall.sh
```

Unloads `app.vesper.updater` and removes the LaunchAgent plist, the updater
directory (config, script, stub, state, cache) and the log files. Vesper and
its installed profile on the iPad are untouched.
