#!/bin/bash
# Vesper auto-updater for a paired iPad (runs from a macOS LaunchAgent).
#
# One run:
#   1. Take an atomic lock (stale locks are recovered) and rotate the log.
#   2. Ask GitHub for the latest release (plain curl, no token).
#   3. Decide whether an install or a 7-day signature renewal is due.
#   4. Stop quietly if the iPad is not reachable.
#   5. Postpone when Vesper is open and the iPad is unlocked.
#   6. Download + checksum-verify the IPA (cached per release tag).
#   7. Build a tiny stub with Xcode automatic signing to obtain a fresh
#      7-day development profile for the Personal Team.
#   8. Re-bundle, sign and verify the real app with that profile/identity.
#   9. Install with devicectl, confirm the installed build, then record state.
#  10. Notify on success, and once per distinct tag+error on failure.
#
# Compatible with macOS /bin/bash 3.2 and launchd's minimal PATH.
set -euo pipefail

# Keep existing PATH entries first (tests stub tools there); append standard dirs.
export PATH="${PATH:-/usr/bin:/bin:/usr/sbin:/sbin}:/usr/bin:/bin:/usr/sbin:/sbin:/usr/sbin:/usr/local/bin:/opt/homebrew/bin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STUB_PROJECT="$SCRIPT_DIR/stub/Stub.xcodeproj"

UPDATER_DIR="$HOME/Library/Application Support/VesperUpdater"
CONFIG_FILE="$UPDATER_DIR/config"
STATE_FILE="$UPDATER_DIR/state.json"
FAIL_FILE="$UPDATER_DIR/last-failure"
CACHE_DIR="$UPDATER_DIR/cache"
LOCK_DIR="$UPDATER_DIR/update.lock"
LOG_FILE="$HOME/Library/Logs/VesperUpdater.log"

API_URL="${VESPER_RELEASES_API:-https://api.github.com/repos/PratikRai0101/vesper/releases/latest}"

DRY_RUN=0
FORCE=0
STATUS=0
LOCAL_IPA=""
OPT_TEAM=""
OPT_DEVICE=""
OPT_BUNDLE_ID=""

TMP_DIR=""
DL_DIR=""
LOCK_HELD=0
TAG=""
TAG_SAFE=""
NOW=0

FRESH_PROFILE_MIN_SECONDS=$((5 * 86400))   # a freshly issued profile lasts 7 days
RENEW_BEFORE_SECONDS=$((3 * 86400))        # renew when under 3 days remain
URGENT_SECONDS=$((24 * 3600))              # skip viewing check when under 24h remain
LOG_MAX_BYTES=1048576
LOCK_STALE_SECONDS=14400

usage() {
  cat <<'EOF'
Usage: vesper-update.sh [options]

Options:
  --dry-run          Build, sign and verify only; no device access, no state change.
  --force            Install even if the release tag already matches and the
                     profile is not near expiry.
  --status           Print config, installed state and cache info, then exit.
  --ipa <path>       Use a local IPA instead of the latest GitHub release.
  --team <team-id>   Override the Apple Personal Team id (or VESPER_TEAM_ID).
  --device <udid>    Override the iPad UDID (or VESPER_DEVICE_UDID).
  --bundle-id <id>   Override the bundle id (or VESPER_BUNDLE_ID).
  -h, --help         Show this help.

State and config live in ~/Library/Application Support/VesperUpdater/,
the log in ~/Library/Logs/VesperUpdater.log.
EOF
}

log() {
  local ts line
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  line="$ts [$$] $*"
  if [ -n "${LOG_FILE:-}" ] && [ -d "$(dirname "$LOG_FILE")" ]; then
    printf '%s\n' "$line" >> "$LOG_FILE" 2>/dev/null || true
  fi
  printf '%s\n' "$line"
}

cleanup() {
  if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR" 2>/dev/null || true
  fi
  if [ -n "${DL_DIR:-}" ] && [ -d "$DL_DIR" ]; then
    rm -rf "$DL_DIR" 2>/dev/null || true
  fi
  if [ "${LOCK_HELD:-0}" = "1" ] && [ -d "$LOCK_DIR" ]; then
    rm -rf "$LOCK_DIR" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

notify() {
  local title="$1" message="$2"
  if [ "${DRY_RUN:-0}" = "1" ]; then
    return 0
  fi
  title="$(printf '%s' "$title" | tr -d '"\\' | tr '\n\r' '  ')"
  message="$(printf '%s' "$message" | tr -d '"\\' | tr '\n\r' '  ')"
  if command -v osascript >/dev/null 2>&1; then
    osascript -e "display notification \"$message\" with title \"$title\"" >/dev/null 2>&1 || true
  fi
}

# Record/notify a failure once per distinct tag+error code, then exit 1.
fail() {
  local code="$1"; shift
  local message="$*"
  log "ERROR [$code] $message"
  if [ "${DRY_RUN:-0}" = "1" ]; then
    exit 1
  fi
  mkdir -p "$UPDATER_DIR" 2>/dev/null || true
  local sig prev=""
  sig="${TAG:-unknown}|$code"
  if [ -f "$FAIL_FILE" ]; then
    prev="$(cat "$FAIL_FILE" 2>/dev/null || true)"
  fi
  if [ "$prev" != "$sig" ]; then
    notify "Vesper update failed" "$message (${TAG:-unknown})"
    printf '%s\n' "$sig" > "$FAIL_FILE" 2>/dev/null || true
  else
    log "failure for $sig was already notified; suppressing repeat notification"
  fi
  exit 1
}

require_tools() {
  local tool
  for tool in "$@"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      log "ERROR [missing_tool] required tool '$tool' not found in PATH"
      exit 1
    fi
  done
}

is_iso_utc() {
  case "$1" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) return 0 ;;
    *) return 1 ;;
  esac
}

iso_to_epoch() {
  local ts="$1" out=""
  if is_iso_utc "$ts"; then
    out="$(date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$ts" +%s 2>/dev/null || true)"
  fi
  if [ -z "$out" ]; then
    printf '0\n'
  else
    printf '%s\n' "$out"
  fi
}

epoch_to_iso() {
  date -u -r "$1" +"%Y-%m-%dT%H:%M:%SZ"
}

is_hex64() {
  local value="$1"
  [ "${#value}" -eq 64 ] || return 1
  case "$value" in
    *[!0-9a-f]*) return 1 ;;
  esac
  return 0
}

is_safe_token() {
  case "$1" in
    ""|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

rotate_log() {
  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
  if [ -f "$LOG_FILE" ]; then
    local size
    size="$(stat -f%z "$LOG_FILE" 2>/dev/null || echo 0)"
    if [ "$size" -gt "$LOG_MAX_BYTES" ]; then
      mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null || true
    fi
  fi
}

acquire_lock() {
  mkdir -p "$UPDATER_DIR" 2>/dev/null || true
  chmod 700 "$UPDATER_DIR" 2>/dev/null || true
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" > "$LOCK_DIR/pid" 2>/dev/null || true
    LOCK_HELD=1
    return 0
  fi

  # Lock exists: recover only if the owner is gone or the lock is very old.
  local stale=0 owner="" mtime age
  if [ -f "$LOCK_DIR/pid" ]; then
    owner="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
  fi
  if [ -z "$owner" ] || ! kill -0 "$owner" 2>/dev/null; then
    stale=1
  else
    mtime="$(stat -f%m "$LOCK_DIR" 2>/dev/null || echo "$NOW")"
    age=$((NOW - mtime))
    if [ "$age" -gt "$LOCK_STALE_SECONDS" ]; then
      stale=1
    fi
  fi
  if [ "$stale" != "1" ]; then
    return 1
  fi
  log "removing stale lock (previous pid: ${owner:-unknown})"
  rm -rf "$LOCK_DIR" 2>/dev/null || true
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" > "$LOCK_DIR/pid" 2>/dev/null || true
    LOCK_HELD=1
    return 0
  fi
  return 1
}

load_state() {
  STATE_TAG=""
  STATE_BUILD=""
  STATE_VERSION=""
  STATE_EXPIRY_ISO=""
  STATE_EXPIRY_EPOCH=0
  if [ ! -f "$STATE_FILE" ]; then
    return 0
  fi
  local out
  out="$(python3 - "$STATE_FILE" <<'PY' 2>/dev/null || true
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    sys.exit(0)
if not isinstance(data, dict):
    sys.exit(0)
for key in ("tag", "build", "version", "profileExpiresAt"):
    value = data.get(key, "")
    text = "" if value is None else str(value)
    print(text.replace("\t", " ").replace("\n", " ").replace("\r", " "))
PY
)"
  STATE_TAG="$(printf '%s\n' "$out" | sed -n '1p')"
  STATE_BUILD="$(printf '%s\n' "$out" | sed -n '2p')"
  STATE_VERSION="$(printf '%s\n' "$out" | sed -n '3p')"
  STATE_EXPIRY_ISO="$(printf '%s\n' "$out" | sed -n '4p')"
  STATE_EXPIRY_EPOCH="$(iso_to_epoch "$STATE_EXPIRY_ISO")"
  unset out
}

print_status() {
  load_config
  load_state
  local now expiry_days expiry_hours
  now="$(date -u +%s)"
  echo "Updater dir:      $UPDATER_DIR"
  if [ -f "$CONFIG_FILE" ]; then
    echo "Config:           $CONFIG_FILE (present)"
  else
    echo "Config:           $CONFIG_FILE (missing; run install.sh)"
  fi
  echo "Team ID:          ${TEAM_ID:-(not set)}"
  echo "Device UDID:      ${DEVICE_UDID:-(not set)}"
  echo "Bundle ID:        ${BUNDLE_ID:-(not set)}"
  if [ -n "$STATE_TAG" ]; then
    echo "Installed tag:    $STATE_TAG"
    echo "Installed build:  ${STATE_BUILD:-(unknown)}"
    echo "Installed version: ${STATE_VERSION:-(unknown)}"
  else
    echo "Installed tag:    (none recorded)"
  fi
  if [ "$STATE_EXPIRY_EPOCH" -gt 0 ]; then
    local remaining=$((STATE_EXPIRY_EPOCH - now))
    if [ "$remaining" -lt 0 ]; then remaining=0; fi
    expiry_days=$((remaining / 86400))
    expiry_hours=$(((remaining % 86400) / 3600))
    echo "Profile expires:  $STATE_EXPIRY_ISO (${expiry_days}d ${expiry_hours}h remaining)"
  else
    echo "Profile expires:  (unknown)"
  fi
  local count=0 cached
  if [ -d "$CACHE_DIR" ]; then
    count="$(find "$CACHE_DIR" -maxdepth 1 -type f -name '*.ipa' 2>/dev/null | wc -l | tr -d ' ')"
    cached="$(find "$CACHE_DIR" -maxdepth 1 -type f -name '*.ipa' 2>/dev/null | sed -n '1p')"
  fi
  echo "Cached IPA:       ${count} file(s)${cached:+ (latest: $(basename "$cached"))}"
  if [ -f "$FAIL_FILE" ]; then
    echo "Last failure:     $(cat "$FAIL_FILE" 2>/dev/null || true)"
  else
    echo "Last failure:     (none)"
  fi
  echo "Log:              $LOG_FILE"
}

load_config() {
  TEAM_ID=""
  DEVICE_UDID=""
  BUNDLE_ID=""
  if [ -f "$CONFIG_FILE" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG_FILE"
  fi
  if [ -n "${VESPER_TEAM_ID:-}" ]; then TEAM_ID="$VESPER_TEAM_ID"; fi
  if [ -n "${VESPER_DEVICE_UDID:-}" ]; then DEVICE_UDID="$VESPER_DEVICE_UDID"; fi
  if [ -n "${VESPER_BUNDLE_ID:-}" ]; then BUNDLE_ID="$VESPER_BUNDLE_ID"; fi
  if [ -n "$OPT_TEAM" ]; then TEAM_ID="$OPT_TEAM"; fi
  if [ -n "$OPT_DEVICE" ]; then DEVICE_UDID="$OPT_DEVICE"; fi
  if [ -n "$OPT_BUNDLE_ID" ]; then BUNDLE_ID="$OPT_BUNDLE_ID"; fi
  if [ -z "$BUNDLE_ID" ] && [ -n "$TEAM_ID" ]; then
    BUNDLE_ID="app.vesper.ipad.$TEAM_ID"
  fi
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --status)
      STATUS=1
      shift
      ;;
    --ipa)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        echo "error: --ipa requires a path" >&2
        exit 2
      fi
      LOCAL_IPA="$2"
      shift 2
      ;;
    --ipa=*)
      LOCAL_IPA="${1#--ipa=}"
      if [ -z "$LOCAL_IPA" ]; then
        echo "error: --ipa requires a path" >&2
        exit 2
      fi
      shift
      ;;
    --team)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then echo "error: --team requires a value" >&2; exit 2; fi
      OPT_TEAM="$2"
      shift 2
      ;;
    --device)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then echo "error: --device requires a value" >&2; exit 2; fi
      OPT_DEVICE="$2"
      shift 2
      ;;
    --bundle-id)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then echo "error: --bundle-id requires a value" >&2; exit 2; fi
      OPT_BUNDLE_ID="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ "$STATUS" = "1" ]; then
  print_status
  exit 0
fi

NOW="$(date -u +%s)"

load_config

if [ -z "$TEAM_ID" ] || ! is_safe_token "$TEAM_ID"; then
  log "ERROR [config] TEAM_ID is missing or invalid; run install.sh --team <TEAM_ID> --device <UDID>"
  exit 1
fi
if ! is_safe_token "$BUNDLE_ID"; then
  log "ERROR [config] BUNDLE_ID is invalid"
  exit 1
fi
if [ "$DRY_RUN" != "1" ] && { [ -z "$DEVICE_UDID" ] || ! is_safe_token "$DEVICE_UDID"; }; then
  log "ERROR [config] DEVICE_UDID is missing or invalid; run install.sh --team <TEAM_ID> --device <UDID>"
  exit 1
fi
if [ -n "$LOCAL_IPA" ] && [[ "$LOCAL_IPA" != /* ]]; then
  LOCAL_IPA="$PWD/$LOCAL_IPA"
fi

require_tools python3 curl shasum unzip plutil security codesign xcrun xcodebuild

if [ "$DRY_RUN" != "1" ]; then
  rotate_log
  if ! acquire_lock; then
    log "another update is already running; exiting"
    exit 0
  fi
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vesper-update.XXXXXX")"

# ---------------------------------------------------------------------------
# Helpers that depend on temp files / derived values
# ---------------------------------------------------------------------------

# Validate that a devicectl JSON file reports outcome=success and has a result.
json_success() {
  python3 - "$1" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    sys.exit(1)
if not isinstance(data, dict):
    sys.exit(1)
info = data.get("info")
if not isinstance(info, dict) or info.get("outcome") != "success":
    sys.exit(1)
if not isinstance(data.get("result"), dict):
    sys.exit(1)
sys.exit(0)
PY
}

# List zip entries; fails with 2 on unreadable zip, 10 on a path traversal entry.
validate_ipa() {
  local ipa="$1" entries="$TMP_DIR/ipa-entries.txt"
  if ! unzip -Z1 "$ipa" > "$entries" 2>/dev/null; then
    return 2
  fi
  python3 - "$entries" <<'PY'
import sys
with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as handle:
    entries = [line.rstrip("\n") for line in handle]
if not entries:
    sys.exit(2)
for entry in entries:
    if not entry:
        continue
    if entry.startswith("/") or "\\" in entry:
        sys.exit(10)
    parts = [p for p in entry.split("/") if p not in ("", ".")]
    if any(p == ".." for p in parts):
        sys.exit(10)
sys.exit(0)
PY
}

read_plist_value() {
  local plist="$1" key="$2"
  plutil -extract "$key" raw -o - "$plist" 2>/dev/null || true
}

# Download the latest release metadata; sets RELEASE_TAG, IPA_URL, SHA_URL, SOURCE_URL.
fetch_release() {
  local release_json="$TMP_DIR/release.json" out
  if ! curl -fsSL --connect-timeout 10 --max-time 30 \
      -H 'Accept: application/vnd.github+json' \
      -o "$release_json" "$API_URL" >/dev/null 2>&1; then
    log "no latest release available (network error or 404); nothing to do"
    exit 0
  fi
  if ! out="$(python3 - "$release_json" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    sys.exit(1)
if not isinstance(data, dict):
    sys.exit(1)
def clean(value):
    if not isinstance(value, str):
        return ""
    return value.replace("\t", " ").replace("\n", " ").replace("\r", " ").strip()
assets = {}
for asset in data.get("assets") or []:
    if isinstance(asset, dict) and isinstance(asset.get("name"), str) and isinstance(asset.get("browser_download_url"), str):
        assets[asset["name"]] = asset["browser_download_url"]
print(clean(data.get("tag_name")))
print(clean(assets.get("Vesper.ipa", "")))
print(clean(assets.get("Vesper.ipa.sha256", "")))
print(clean(assets.get("source.json", "")))
PY
)"; then
    log "latest release metadata was not valid JSON; nothing to do"
    exit 0
  fi
  RELEASE_TAG="$(printf '%s\n' "$out" | sed -n '1p')"
  IPA_URL="$(printf '%s\n' "$out" | sed -n '2p')"
  SHA_URL="$(printf '%s\n' "$out" | sed -n '3p')"
  SOURCE_URL="$(printf '%s\n' "$out" | sed -n '4p')"
  if [ -z "$RELEASE_TAG" ]; then
    log "latest release has no tag; nothing to do"
    exit 0
  fi
  if [ -z "$IPA_URL" ] || [ -z "$SHA_URL" ]; then
    log "latest release $RELEASE_TAG has no Vesper.ipa / Vesper.ipa.sha256 assets; nothing to do"
    exit 0
  fi
  TAG="$RELEASE_TAG"
  TAG_SAFE="$(printf '%s' "$TAG" | sed 's/[^A-Za-z0-9._-]/_/g')"
}

# Read version/build metadata from the release's source.json asset (best effort).
fetch_release_metadata() {
  RELEASE_VERSION=""
  RELEASE_BUILD=""
  local meta="$TMP_DIR/release-source.json" out
  if [ -n "$SOURCE_URL" ] && curl -fsSL --connect-timeout 10 --max-time 30 -o "$meta" "$SOURCE_URL" >/dev/null 2>&1; then
    out="$(python3 - "$meta" <<'PY' 2>/dev/null || true
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
    entry = data["apps"][0]["versions"][0]
    print(str(entry.get("version", "")).replace("\n", " "))
    print(str(entry.get("buildVersion", "")).replace("\n", " "))
except Exception:
    pass
PY
)"
    RELEASE_VERSION="$(printf '%s\n' "$out" | sed -n '1p')"
    RELEASE_BUILD="$(printf '%s\n' "$out" | sed -n '2p')"
  fi
  if [ -z "$RELEASE_BUILD" ]; then
    case "$TAG" in
      build-*)
        RELEASE_BUILD="${TAG#build-}"
        case "$RELEASE_BUILD" in
          ""|*[!0-9]*) RELEASE_BUILD="" ;;
        esac
        ;;
    esac
  fi
}

# Prepare a local IPA: path, checksum, metadata and tag.
prepare_local_ipa() {
  if [ ! -f "$LOCAL_IPA" ]; then
    log "ERROR [local_ipa] local IPA not found: $LOCAL_IPA"
    exit 1
  fi
  local vrc=0
  validate_ipa "$LOCAL_IPA" || vrc=$?
  if [ "$vrc" -eq 10 ]; then
    TAG="local"
    TAG_SAFE="local"
    fail unsafe_ipa "local IPA contains a path traversal entry: $LOCAL_IPA"
  elif [ "$vrc" -ne 0 ]; then
    TAG="local"
    TAG_SAFE="local"
    fail invalid_ipa "local IPA is not a readable zip archive: $LOCAL_IPA"
  fi
  local entry out
  entry="$(unzip -Z1 "$LOCAL_IPA" 2>/dev/null | grep -E '^Payload/[^/]+\.app/Info\.plist$' | sed -n '1p' || true)"
  if [ -z "$entry" ]; then
    TAG="local"
    TAG_SAFE="local"
    fail invalid_ipa "local IPA has no Payload/<name>.app/Info.plist: $LOCAL_IPA"
  fi
  if ! unzip -p "$LOCAL_IPA" "$entry" > "$TMP_DIR/local-info.plist" 2>/dev/null; then
    TAG="local"
    TAG_SAFE="local"
    fail invalid_ipa "could not read Info.plist from local IPA"
  fi
  local build version
  build="$(read_plist_value "$TMP_DIR/local-info.plist" CFBundleVersion)"
  version="$(read_plist_value "$TMP_DIR/local-info.plist" CFBundleShortVersionString)"
  if [ -z "$build" ]; then
    TAG="local"
    TAG_SAFE="local"
    fail invalid_ipa "local IPA Info.plist has no CFBundleVersion"
  fi
  TAG="local-$build"
  TAG_SAFE="$(printf '%s' "$TAG" | sed 's/[^A-Za-z0-9._-]/_/g')"
  RELEASE_BUILD="$build"
  RELEASE_VERSION="$version"
  IPA_PATH="$LOCAL_IPA"
}

# True when the iPad has a build installed with --ipa whose number is at least
# the latest release's, so an automatic run must not put the older one back.
local_install_is_newer() {
  local release="${TAG#build-}"
  case "$STATE_TAG" in local-*) ;; *) return 1 ;; esac
  case "$release" in ''|*[!0-9]*) return 1 ;; esac
  case "$STATE_BUILD" in ''|*[!0-9]*) return 1 ;; esac
  [ "$release" -le "$STATE_BUILD" ]
}

# Check the iPad is reachable; logs one line and exits 0 when it is not.
# Note: `device info details` can return HTTP-like success for an unreachable
# device (properties.connection.state = "unavailable"), so the JSON connection
# state must say connected/available before doing any work.
check_device_reachable() {
  local details="$TMP_DIR/details.json" rc=0 state=""
  rm -f "$details"
  xcrun devicectl device info details \
    --device "$DEVICE_UDID" \
    --json-output "$details" \
    --timeout 15 >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ] && [ -f "$details" ]; then
    state="$(python3 - "$details" <<'PY' 2>/dev/null || true
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    sys.exit(0)
if not isinstance(data, dict) or (data.get("info") or {}).get("outcome") != "success":
    print("failed"); sys.exit(0)
result = data.get("result")
if not isinstance(result, dict):
    print("failed"); sys.exit(0)
states = []
props = result.get("properties")
if isinstance(props, dict) and isinstance(props.get("connection"), dict):
    states.append(props["connection"].get("state"))
legacy = result.get("connectionProperties")
if isinstance(legacy, dict):
    states.append(legacy.get("tunnelState"))
    states.append(legacy.get("state"))
texts = [s.strip().lower() for s in states if isinstance(s, str) and s.strip()]
if any(s in ("connected", "available") for s in texts):
    print("reachable")
elif texts:
    print(texts[0])
else:
    print("unknown")
PY
)"
  fi
  if [ "$rc" -ne 0 ] || [ "$state" != "reachable" ]; then
    log "iPad unreachable (devicectl exit $rc, connection ${state:-none}); will retry next run"
    exit 0
  fi
}

# Returns running / notrunning / unknown for the Vesper process.
vesper_process_state() {
  local procs="$TMP_DIR/processes.json" rc=0
  rm -f "$procs"
  xcrun devicectl device info processes \
    --device "$DEVICE_UDID" \
    --json-output "$procs" \
    --timeout 20 >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -f "$procs" ]; then
    printf 'unknown\n'
    return 0
  fi
  python3 - "$procs" "$BUNDLE_ID" <<'PY' 2>/dev/null || printf 'unknown\n'
import json, sys
path, bundle = sys.argv[1], sys.argv[2]
try:
    with open(path, "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    print("unknown"); sys.exit(0)
if not isinstance(data, dict) or (data.get("info") or {}).get("outcome") != "success":
    print("unknown"); sys.exit(0)
result = data.get("result")
procs = result.get("runningProcesses") if isinstance(result, dict) else None
if not isinstance(procs, list) or not procs:
    print("unknown"); sys.exit(0)

def collect(value, out):
    if isinstance(value, str):
        out.append(value)
    elif isinstance(value, dict):
        for key in ("url", "path", "executable", "filePath", "name"):
            if key in value:
                collect(value[key], out)
    elif isinstance(value, list):
        for item in value:
            collect(item, out)

identified = 0
for proc in procs:
    if not isinstance(proc, dict):
        continue
    texts = []
    for key in ("executable", "executablePath", "path", "bundleIdentifier", "bundleId",
                "name", "processName", "command", "arguments"):
        if key in proc:
            collect(proc[key], texts)
    texts = [t for t in texts if t]
    if not texts:
        continue
    identified += 1
    for text in texts:
        lower = text.lower()
        if "/vesper.app/" in lower or lower.endswith("vesper.app/vesper"):
            print("running"); sys.exit(0)
        if text.strip() == "Vesper":
            print("running"); sys.exit(0)
        if bundle and bundle.lower() in lower:
            print("running"); sys.exit(0)
print("unknown" if identified == 0 else "notrunning")
PY
}

# Returns locked / unlocked / unknown for the iPad.
device_lock_state() {
  local lock="$TMP_DIR/lock.json" rc=0
  rm -f "$lock"
  xcrun devicectl device info lockState \
    --device "$DEVICE_UDID" \
    --json-output "$lock" \
    --timeout 15 >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -f "$lock" ]; then
    printf 'unknown\n'
    return 0
  fi
  python3 - "$lock" <<'PY' 2>/dev/null || printf 'unknown\n'
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    print("unknown"); sys.exit(0)
if not isinstance(data, dict) or (data.get("info") or {}).get("outcome") != "success":
    print("unknown"); sys.exit(0)
result = data.get("result")
if not isinstance(result, dict):
    print("unknown"); sys.exit(0)
value = result.get("passcodeRequired")
if isinstance(value, bool):
    print("locked" if value else "unlocked"); sys.exit(0)
for key in ("locked", "isLocked", "deviceLocked"):
    value = result.get(key)
    if isinstance(value, bool):
        print("locked" if value else "unlocked"); sys.exit(0)
for key in ("lockState", "state"):
    value = result.get(key)
    if isinstance(value, str):
        text = value.strip().lower()
        if text in ("locked", "lock"):
            print("locked"); sys.exit(0)
        if text in ("unlocked", "unlock"):
            print("unlocked"); sys.exit(0)
print("unknown")
PY
}

# Exit 0 (postpone) when Vesper is open on an unlocked iPad, or when the state
# cannot be determined, unless the signature expires within 24 hours.
guard_viewing() {
  local proc_state lock_state urgent=0 remaining
  if [ "$STATE_EXPIRY_EPOCH" -gt 0 ]; then
    remaining=$((STATE_EXPIRY_EPOCH - NOW))
    if [ "$remaining" -lt "$URGENT_SECONDS" ]; then
      urgent=1
    fi
  fi
  proc_state="$(vesper_process_state)"
  # A closed app interrupts nobody, whatever the lock state is.
  if [ "$proc_state" = "notrunning" ]; then
    return 0
  fi
  lock_state="$(device_lock_state)"
  if [ "$proc_state" = "running" ] && [ "$lock_state" = "unlocked" ]; then
    if [ "$urgent" = "1" ]; then
      log "Vesper is open and unlocked, but the signature expires within 24h; updating anyway"
      return 0
    fi
    log "Vesper is open on the unlocked iPad; postponing until next run"
    exit 0
  fi
  if [ "$proc_state" = "unknown" ] || [ "$lock_state" = "unknown" ]; then
    if [ "$urgent" = "1" ]; then
      log "device state undetermined (process=$proc_state lock=$lock_state), but the signature expires within 24h; updating anyway"
      return 0
    fi
    log "cannot determine iPad state (process=$proc_state lock=$lock_state); postponing until next run"
    exit 0
  fi
  return 0
}

# Ensure a checksum-verified, safe IPA is available; sets IPA_PATH.
obtain_ipa() {
  if [ -n "$LOCAL_IPA" ]; then
    log "using local IPA $LOCAL_IPA"
    return 0
  fi
  local cache_ipa="$CACHE_DIR/$TAG_SAFE.ipa"
  local cache_sha="$CACHE_DIR/$TAG_SAFE.sha256"
  local expected actual
  if [ -f "$cache_ipa" ] && [ -f "$cache_sha" ]; then
    expected="$(awk 'NR==1 { print tolower($1) }' "$cache_sha" 2>/dev/null || true)"
    actual="$(shasum -a 256 "$cache_ipa" | awk '{ print tolower($1) }')"
    if is_hex64 "$expected" && [ "$expected" = "$actual" ]; then
      log "using cached verified IPA for $TAG"
      IPA_PATH="$cache_ipa"
      return 0
    fi
    log "cached IPA did not match its recorded checksum; downloading again"
  fi

  if [ "$DRY_RUN" = "1" ]; then
    DL_DIR="$TMP_DIR/download"
    mkdir -p "$DL_DIR"
  else
    mkdir -p "$CACHE_DIR"
    chmod 700 "$CACHE_DIR" 2>/dev/null || true
    DL_DIR="$CACHE_DIR/.download-${TAG_SAFE}-$$"
    rm -rf "$DL_DIR"
    mkdir -p "$DL_DIR"
  fi

  if ! curl -fsSL --connect-timeout 15 --max-time 900 --retry 2 --retry-delay 3 \
      -o "$DL_DIR/Vesper.ipa" "$IPA_URL" >/dev/null 2>&1; then
    fail download_failed "could not download Vesper.ipa for $TAG"
  fi
  if ! curl -fsSL --connect-timeout 15 --max-time 60 --retry 2 --retry-delay 2 \
      -o "$DL_DIR/Vesper.ipa.sha256" "$SHA_URL" >/dev/null 2>&1; then
    fail download_failed "could not download Vesper.ipa.sha256 for $TAG"
  fi

  expected="$(awk 'NR==1 { print tolower($1) }' "$DL_DIR/Vesper.ipa.sha256" 2>/dev/null || true)"
  if ! is_hex64 "$expected"; then
    fail checksum_mismatch "Vesper.ipa.sha256 for $TAG is malformed"
  fi
  actual="$(shasum -a 256 "$DL_DIR/Vesper.ipa" | awk '{ print tolower($1) }')"
  if [ "$expected" != "$actual" ]; then
    fail checksum_mismatch "SHA-256 mismatch for $TAG (expected $expected, got $actual)"
  fi

  local vrc=0
  validate_ipa "$DL_DIR/Vesper.ipa" || vrc=$?
  if [ "$vrc" -eq 10 ]; then
    fail unsafe_ipa "IPA for $TAG contains a path traversal entry; refusing"
  elif [ "$vrc" -ne 0 ]; then
    fail invalid_ipa "IPA for $TAG is not a readable zip archive"
  fi

  if [ "$DRY_RUN" = "1" ]; then
    log "checksum verified for $TAG ($expected); dry run keeps it in the temp dir"
    IPA_PATH="$DL_DIR/Vesper.ipa"
    return 0
  fi

  rm -f "$cache_ipa" "$cache_sha"
  mv "$DL_DIR/Vesper.ipa" "$cache_ipa"
  printf '%s  Vesper.ipa\n' "$expected" > "$cache_sha"
  rm -rf "$DL_DIR"
  DL_DIR=""
  local f
  for f in "$CACHE_DIR"/*.ipa "$CACHE_DIR"/*.sha256; do
    [ -e "$f" ] || continue
    case "$f" in
      "$cache_ipa"|"$cache_sha") ;;
      *) rm -f "$f" ;;
    esac
  done
  chmod 600 "$cache_ipa" "$cache_sha" 2>/dev/null || true
  IPA_PATH="$cache_ipa"
  log "downloaded and verified IPA for $TAG (sha256 $expected)"
}

# Build the stub app with Xcode automatic signing; sets OUT_STUB_APP on success.
OUT_STUB_APP=""
build_stub() {
  # Aim at the iPad first: Xcode only registers a device with a free Personal
  # Team when it is the destination, and without a registered device Apple gives
  # no profile. The generic destination still works once it is registered.
  build_stub_for "id=$DEVICE_UDID" "$1" "$2" \
    || build_stub_for 'generic/platform=iOS' "$1" "$2"
}

build_stub_for() {
  local destination="$1" derived="$2" xlog="$3"
  OUT_STUB_APP=""
  rm -rf "$derived"
  if ! xcodebuild build \
      -project "$STUB_PROJECT" \
      -scheme Stub \
      -configuration Release \
      -sdk iphoneos \
      -destination "$destination" \
      -destination-timeout 60 \
      -derivedDataPath "$derived" \
      -allowProvisioningUpdates \
      -allowProvisioningDeviceRegistration \
      CODE_SIGN_STYLE=Automatic \
      DEVELOPMENT_TEAM="$TEAM_ID" \
      PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
      >"$xlog" 2>&1; then
    return 1
  fi
  local app="$derived/Build/Products/Release-iphoneos/Stub.app"
  if [ ! -d "$app" ] || [ ! -f "$app/embedded.mobileprovision" ]; then
    return 1
  fi
  OUT_STUB_APP="$app"
  return 0
}

log_xcode_tail() {
  local xlog="$1" line
  if [ -f "$xlog" ]; then
    while IFS= read -r line; do
      log "xcodebuild: $line"
    done < <(tail -n 8 "$xlog" 2>/dev/null | tr -d '\r' | cut -c1-300)
  fi
}

# Decode a CMS provisioning profile into an XML plist file.
decode_profile() {
  local profile="$1" out="$2"
  security cms -D -i "$profile" > "$out" 2>/dev/null && [ -s "$out" ]
}

# Prints "<epoch>\t<iso>" for the profile's ExpirationDate.
profile_expiry() {
  python3 - "$1" <<'PY' 2>/dev/null
import datetime, plistlib, sys
try:
    with open(sys.argv[1], "rb") as handle:
        profile = plistlib.load(handle)
    expires = profile.get("ExpirationDate")
    if not isinstance(expires, datetime.datetime):
        sys.exit(1)
    if expires.tzinfo is None:
        expires = expires.replace(tzinfo=datetime.timezone.utc)
    expires = expires.astimezone(datetime.timezone.utc)
    print("%d\t%s" % (int(expires.timestamp()), expires.strftime("%Y-%m-%dT%H:%M:%SZ")))
except Exception:
    sys.exit(1)
PY
}

# Validate the decoded profile and write its Entitlements dict as XML.
validate_profile() {
  local plist="$1" ents_out="$2"
  python3 - "$plist" "$TEAM_ID" "$BUNDLE_ID" "$DEVICE_UDID" "$ents_out" <<'PY'
import plistlib, sys
plist_path, team, bundle, device, ents_out = sys.argv[1:6]
try:
    with open(plist_path, "rb") as handle:
        profile = plistlib.load(handle)
except Exception as error:
    print("cannot parse decoded provisioning profile: %s" % error)
    sys.exit(10)
teams = profile.get("TeamIdentifier") or []
if team not in teams:
    print("profile teams %r do not include %s" % (teams, team))
    sys.exit(11)
ents = profile.get("Entitlements")
if not isinstance(ents, dict):
    print("profile has no Entitlements dictionary")
    sys.exit(12)
app_id = ents.get("application-identifier")
if app_id != "%s.%s" % (team, bundle):
    print("profile application-identifier %r does not match %s.%s" % (app_id, team, bundle))
    sys.exit(13)
devices = profile.get("ProvisionedDevices")
if device:
    if not isinstance(devices, list) or device.upper() not in [str(d).upper() for d in devices]:
        print("profile does not cover device %s" % device)
        sys.exit(14)
try:
    with open(ents_out, "wb") as handle:
        plistlib.dump(ents, handle, fmt=plistlib.FMT_XML, sort_keys=False)
except Exception as error:
    print("cannot write entitlements: %s" % error)
    sys.exit(15)
sys.exit(0)
PY
}

# Remove cached Xcode profiles for this team+bundle so Xcode must fetch a fresh one.
purge_cached_profiles() {
  python3 - "$HOME" "$TEAM_ID" "$BUNDLE_ID" <<'PY' 2>/dev/null || echo 0
import glob, os, plistlib, subprocess, sys
home, team, bundle = sys.argv[1:4]
target = "%s.%s" % (team, bundle)
dirs = [
    os.path.join(home, "Library/Developer/Xcode/UserData/Provisioning Profiles"),
    os.path.join(home, "Library/MobileDevice/Provisioning Profiles"),
]
removed = 0
seen = set()
for directory in dirs:
    for pattern in ("*.mobileprovision", "*.provisionprofile"):
        for path in glob.glob(os.path.join(directory, pattern)):
            if path in seen:
                continue
            seen.add(path)
            try:
                raw = subprocess.run(["security", "cms", "-D", "-i", path],
                                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                     timeout=20).stdout
                profile = plistlib.loads(raw)
            except Exception:
                continue
            teams = profile.get("TeamIdentifier") or []
            ents = profile.get("Entitlements") or {}
            if team in teams and ents.get("application-identifier") == target:
                try:
                    os.remove(path)
                    removed += 1
                except OSError:
                    pass
print(removed)
PY
}

# Build the stub, decode its embedded profile and require a fresh expiration.
obtain_fresh_profile() {
  local attempt=1 xlog profile_plist expiry_line remaining removed
  while :; do
    xlog="$TMP_DIR/xcodebuild-$attempt.log"
    log "building signing stub with Xcode automatic signing (attempt $attempt)"
    if ! build_stub "$TMP_DIR/derived-$attempt" "$xlog"; then
      log_xcode_tail "$xlog"
      fail stub_build_failed "Xcode stub build failed; no fresh provisioning profile was produced"
    fi
    STUB_APP="$OUT_STUB_APP"
    PROFILE_PLIST="$TMP_DIR/stub-profile.plist"
    if ! decode_profile "$STUB_APP/embedded.mobileprovision" "$PROFILE_PLIST"; then
      fail profile_decode "could not decode embedded.mobileprovision from the stub build"
    fi
    if ! expiry_line="$(profile_expiry "$PROFILE_PLIST")"; then
      fail profile_decode "embedded.mobileprovision has no readable ExpirationDate"
    fi
    PROFILE_EXPIRY_EPOCH="${expiry_line%%	*}"
    PROFILE_EXPIRES_ISO="${expiry_line#*	}"
    remaining=$((PROFILE_EXPIRY_EPOCH - NOW))
    if [ "$remaining" -ge "$FRESH_PROFILE_MIN_SECONDS" ]; then
      break
    fi
    if [ "$attempt" -ge 2 ]; then
      fail stale_profile "provisioning profile expires $PROFILE_EXPIRES_ISO (less than 5 days away) after refresh"
    fi
    log "resulting profile expires $PROFILE_EXPIRES_ISO (under 5 days); purging cached profiles and rebuilding"
    removed="$(purge_cached_profiles)"
    log "purged $removed cached provisioning profile(s) for $TEAM_ID.$BUNDLE_ID"
    attempt=2
  done
  log "fresh provisioning profile obtained (expires $PROFILE_EXPIRES_ISO)"

  local vrc=0 vmsg=""
  vmsg="$(validate_profile "$PROFILE_PLIST" "$TMP_DIR/entitlements.plist" 2>&1)" || vrc=$?
  if [ "$vrc" -ne 0 ]; then
    fail profile_mismatch "provisioning profile is not usable for $BUNDLE_ID: ${vmsg:-unknown error}"
  fi

  local sign_info identity stub_team
  sign_info="$(codesign -dvv "$STUB_APP" 2>&1 || true)"
  identity="$(printf '%s\n' "$sign_info" | sed -n 's/^Authority=//p' | sed -n '1p')"
  stub_team="$(printf '%s\n' "$sign_info" | sed -n 's/^TeamIdentifier=//p' | sed -n '1p')"
  if [ -z "$identity" ]; then
    fail sign_identity "could not determine the signing identity from the stub build"
  fi
  if [ -n "$stub_team" ] && [ "$stub_team" != "$TEAM_ID" ]; then
    fail sign_identity "stub was signed by team $stub_team, expected $TEAM_ID"
  fi
  # Sign by certificate fingerprint: several certificates can share one name,
  # and codesign rejects an ambiguous name.
  local cert_prefix="$TMP_DIR/stub-cert" cert_sha=""
  if codesign -d --extract-certificates="$cert_prefix" "$STUB_APP" >/dev/null 2>&1 \
      && [ -s "${cert_prefix}0" ]; then
    cert_sha="$(shasum -a 1 "${cert_prefix}0" | awk '{ print toupper($1) }')"
  fi
  SIGN_IDENTITY="${cert_sha:-$identity}"
  log "signing identity: $identity${cert_sha:+ (${cert_sha:0:8})}"
}

# Extract, re-identify, embed profile, sign nested code then the app, and verify.
prepare_signed_app() {
  local payload="$TMP_DIR/payload"
  mkdir -p "$payload"
  if ! unzip -q "$IPA_PATH" -d "$payload" >"$TMP_DIR/unzip.log" 2>&1; then
    fail unzip_failed "could not extract IPA for signing"
  fi
  local app="" candidate
  for candidate in "$payload/Payload/"*.app; do
    if [ -d "$candidate" ]; then
      app="$candidate"
      break
    fi
  done
  if [ -z "$app" ]; then
    fail invalid_ipa "IPA has no Payload/*.app bundle"
  fi
  if [ ! -f "$app/Info.plist" ] || [ ! -f "$app/Vesper" ]; then
    fail invalid_ipa "IPA app bundle is missing Info.plist or the Vesper executable"
  fi
  EXPECTED_BUILD="$(read_plist_value "$app/Info.plist" CFBundleVersion)"
  EXPECTED_VERSION="$(read_plist_value "$app/Info.plist" CFBundleShortVersionString)"
  if [ -z "$EXPECTED_BUILD" ]; then
    fail invalid_ipa "IPA Info.plist has no CFBundleVersion"
  fi
  if [ -n "${RELEASE_BUILD:-}" ] && [ "$RELEASE_BUILD" != "$EXPECTED_BUILD" ] && [ -z "$LOCAL_IPA" ]; then
    log "WARNING: release metadata build $RELEASE_BUILD differs from IPA CFBundleVersion $EXPECTED_BUILD; trusting the IPA"
  fi

  if ! plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$app/Info.plist" >/dev/null 2>&1; then
    fail plist_update "could not set CFBundleIdentifier in the app Info.plist"
  fi
  local check_id
  check_id="$(read_plist_value "$app/Info.plist" CFBundleIdentifier)"
  if [ "$check_id" != "$BUNDLE_ID" ]; then
    fail plist_update "CFBundleIdentifier is $check_id after update, expected $BUNDLE_ID"
  fi

  # Strip any existing signature residue and embed the fresh profile.
  find "$app" -type d -name "_CodeSignature" -prune -exec rm -rf {} + 2>/dev/null || true
  rm -f "$app/embedded.mobileprovision"
  if ! cp "$STUB_APP/embedded.mobileprovision" "$app/embedded.mobileprovision"; then
    fail embed_profile "could not embed provisioning profile into the app"
  fi
  find "$app" -name "*.mobileprovision" -not -path "$app/embedded.mobileprovision" -type f -delete 2>/dev/null || true

  # Sign nested frameworks, dylibs, extensions (deepest paths first), then the app.
  local nested_list="$TMP_DIR/nested.txt"
  find "$app" -mindepth 1 \
    \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' -o -name '*.xpc' -o -name '*.app' \) \
    -print > "$nested_list" 2>/dev/null || true
  local comp count=0
  if [ -s "$nested_list" ]; then
    while IFS= read -r comp; do
      [ -n "$comp" ] || continue
      if ! codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$comp" >> "$TMP_DIR/codesign.log" 2>&1; then
        log "codesign failed for nested component: ${comp#$app/}"
        fail sign_failed "codesign failed for a nested component of Vesper"
      fi
      count=$((count + 1))
    done < <(awk '{ print length($0) "\t" $0 }' "$nested_list" | sort -rn | cut -f2-)
  fi
  log "signed $count nested component(s)"
  if ! codesign --force --sign "$SIGN_IDENTITY" --timestamp=none --generate-entitlement-der \
      --entitlements "$TMP_DIR/entitlements.plist" "$app" >> "$TMP_DIR/codesign.log" 2>&1; then
    fail sign_failed "codesign failed for Vesper.app"
  fi
  if ! codesign --verify --deep --strict --verbose=2 "$app" >> "$TMP_DIR/codesign.log" 2>&1; then
    fail verify_failed "codesign --verify --deep --strict failed for the signed app"
  fi
  SIGNED_APP="$app"
  log "signed and verified Vesper $EXPECTED_VERSION ($EXPECTED_BUILD) for $BUNDLE_ID"
}

# Ask devicectl for the installed bundleVersion of our bundle id.
installed_bundle_version() {
  local apps="$TMP_DIR/apps.json" rc=0
  rm -f "$apps"
  xcrun devicectl device info apps \
    --device "$DEVICE_UDID" \
    --bundle-id "$BUNDLE_ID" \
    --json-output "$apps" \
    --timeout 30 >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -f "$apps" ]; then
    printf '\n'
    return 0
  fi
  python3 - "$apps" "$BUNDLE_ID" <<'PY' 2>/dev/null || printf '\n'
import json, sys
path, bundle = sys.argv[1], sys.argv[2]
try:
    with open(path, "r", encoding="utf-8") as handle:
        data = json.load(handle)
except Exception:
    print(""); sys.exit(0)
if not isinstance(data, dict) or (data.get("info") or {}).get("outcome") != "success":
    print(""); sys.exit(0)
result = data.get("result")
apps = result.get("apps") if isinstance(result, dict) else None
if not isinstance(apps, list):
    print(""); sys.exit(0)
for app in apps:
    if isinstance(app, dict) and app.get("bundleIdentifier") == bundle:
        value = app.get("bundleVersion")
        print("" if value is None else str(value).replace("\n", " "))
        sys.exit(0)
print("")
PY
}

install_and_verify() {
  local install_json="$TMP_DIR/install.json" rc=0
  log "installing Vesper $EXPECTED_VERSION ($EXPECTED_BUILD) on iPad"
  rm -f "$install_json"
  xcrun devicectl device install app \
    --device "$DEVICE_UDID" \
    "$SIGNED_APP" \
    --json-output "$install_json" \
    --timeout 180 >"$TMP_DIR/install.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -f "$install_json" ] || ! json_success "$install_json"; then
    log "$(tail -n 3 "$TMP_DIR/install.log" 2>/dev/null | tr '\n' ' ' | cut -c1-300)"
    fail install_failed "devicectl install failed (exit $rc) for $TAG"
  fi
  log "devicectl install reported success"

  local seen="" attempt=1
  while :; do
    seen="$(installed_bundle_version | tr -d '[:space:]')"
    if [ "$seen" = "$EXPECTED_BUILD" ]; then
      break
    fi
    if [ "$attempt" -ge 3 ]; then
      fail verify_install_failed "installed bundleVersion is '${seen:-missing}', expected '$EXPECTED_BUILD'"
    fi
    attempt=$((attempt + 1))
    sleep 2
  done
  log "confirmed installed bundleVersion $seen for $BUNDLE_ID"
}

record_state() {
  local tmp="$UPDATER_DIR/.state.json.$$" installed_at
  installed_at="$(epoch_to_iso "$(date -u +%s)")"
  if ! python3 - "$tmp" "$TAG" "$EXPECTED_BUILD" "$EXPECTED_VERSION" "$BUNDLE_ID" "$PROFILE_EXPIRES_ISO" "$installed_at" <<'PY'
import json, sys
path, tag, build, version, bundle, expires, installed = sys.argv[1:8]
payload = {
    "tag": tag,
    "build": build,
    "version": version,
    "bundleId": bundle,
    "profileExpiresAt": expires,
    "installedAt": installed,
}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(payload, handle, indent=2)
    handle.write("\n")
PY
  then
    rm -f "$tmp"
    fail state_write_failed "could not write state file"
  fi
  chmod 600 "$tmp" 2>/dev/null || true
  if ! mv -f "$tmp" "$STATE_FILE"; then
    rm -f "$tmp"
    fail state_write_failed "could not atomically replace state file"
  fi
  rm -f "$FAIL_FILE" 2>/dev/null || true
  log "recorded state: tag=$TAG build=$EXPECTED_BUILD profileExpiresAt=$PROFILE_EXPIRES_ISO"
}

# ---------------------------------------------------------------------------
# Main flow
# ---------------------------------------------------------------------------
load_state

if [ -n "$LOCAL_IPA" ]; then
  prepare_local_ipa
else
  fetch_release
fi

# Step 3: is an install or renewal needed?
NEED_INSTALL=0
if [ "$FORCE" = "1" ]; then
  NEED_INSTALL=1
  log "forced update requested"
elif [ -z "$LOCAL_IPA" ] && local_install_is_newer; then
  # A build installed with --ipa stays until a newer release appears.
  exit 0
elif [ "$STATE_TAG" != "$TAG" ]; then
  NEED_INSTALL=1
  log "new release: installed tag is '${STATE_TAG:-none}', latest is '$TAG'"
else
  remaining=$((STATE_EXPIRY_EPOCH - NOW))
  if [ "$STATE_EXPIRY_EPOCH" -le 0 ] || [ "$remaining" -lt "$RENEW_BEFORE_SECONDS" ]; then
    NEED_INSTALL=1
    log "signature renewal due for $TAG (profile expires ${STATE_EXPIRY_ISO:-unknown}, $((remaining / 3600))h left)"
  fi
fi

if [ "$NEED_INSTALL" != "1" ]; then
  # Up to date: stay quiet in the log to keep background runs unobtrusive.
  exit 0
fi

if [ "$DRY_RUN" = "1" ]; then
  log "dry run: skipping device reachability and viewing checks"
else
  # Step 4: reachability before any download or signing.
  check_device_reachable
  # Step 5: never interrupt viewing on an unlocked iPad.
  guard_viewing
fi

if [ -z "$LOCAL_IPA" ]; then
  fetch_release_metadata
fi

# Step 6: verified IPA (cached when possible).
obtain_ipa

# Step 7: fresh profile from a stub build.
if [ ! -d "$STUB_PROJECT" ]; then
  fail stub_missing "stub Xcode project not found at $STUB_PROJECT"
fi
obtain_fresh_profile

# Step 8: prepare, sign and verify the real app.
prepare_signed_app

if [ "$DRY_RUN" = "1" ]; then
  log "dry run complete: Vesper $EXPECTED_VERSION ($EXPECTED_BUILD) signed for $BUNDLE_ID as $TAG; no device access, no state change"
  exit 0
fi

# Step 9: install, confirm, record state.
install_and_verify
record_state

# Step 10: success notification.
log "update complete: $TAG installed"
notify "Vesper updated" "Vesper $EXPECTED_VERSION ($TAG) installed on your iPad."
exit 0
