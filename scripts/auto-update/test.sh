#!/bin/bash
# Offline test suite for the Vesper Mac auto-updater.
#
# Uses stubbed curl, xcrun, codesign, xcodebuild, security, osascript and
# launchctl on PATH plus throwaway HOME directories. No network, no device and
# no real Xcode build are used.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPDATER="$HERE/vesper-update.sh"
INSTALLER="$HERE/install.sh"
UNINSTALLER="$HERE/uninstall.sh"

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/vesper-update-test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT

STUBS="$ROOT/stubs"
FIXTURES="$ROOT/fixtures"
mkdir -p "$STUBS" "$FIXTURES"

TEAM="TESTTEAM01"
BUNDLE="app.vesper.ipad.$TEAM"
UDID="00000000-0000000000000000"

PASS=0
FAIL=0
FAILED_NAMES=""
CASE_FAILURES=0
CURRENT_HOME=""
CURRENT_STATE=""

# ---------------------------------------------------------------------------
# Stub tools
# ---------------------------------------------------------------------------
cat > "$STUBS/curl" <<'STUB'
#!/bin/bash
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H|--connect-timeout|--max-time|--retry|--retry-delay) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
mkdir -p "$TEST_STATE"
printf '%s\n' "$url" >> "$TEST_STATE/curl.log"
case "$url" in
  *api.github.com*)
    if [ "${FAKE_RELEASE_MISSING:-0}" = "1" ]; then exit 22; fi
    if [ "${FAKE_NETWORK_DOWN:-0}" = "1" ]; then exit 7; fi
    cp "$TEST_FIXTURES/release.json" "$out" || exit 22
    exit 0 ;;
  *Vesper.ipa.sha256)
    if [ -n "${FAKE_SHA_SOURCE:-}" ]; then
      cp "$FAKE_SHA_SOURCE" "$out" || exit 22
    elif [ "${FAKE_BAD_CHECKSUM:-0}" = "1" ]; then
      cp "$TEST_FIXTURES/bad.sha256" "$out" || exit 22
    else
      cp "$TEST_FIXTURES/Vesper.ipa.sha256" "$out" || exit 22
    fi
    exit 0 ;;
  *Vesper.ipa)
    if [ -n "${FAKE_IPA_SOURCE:-}" ]; then
      cp "$FAKE_IPA_SOURCE" "$out" || exit 22
    else
      cp "$TEST_FIXTURES/Vesper.ipa" "$out" || exit 22
    fi
    exit 0 ;;
  *source.json)
    cp "$TEST_FIXTURES/source.json" "$out" || exit 22
    exit 0 ;;
  *) exit 22 ;;
esac
STUB

cat > "$STUBS/xcrun" <<'STUB'
#!/bin/bash
mkdir -p "$TEST_STATE"
printf '%s\n' "$*" >> "$TEST_STATE/xcrun.log"
out=""
args=("$@")
i=0
while [ $i -lt ${#args[@]} ]; do
  case "${args[$i]}" in
    --json-output) i=$((i + 1)); out="${args[$i]:-}" ;;
  esac
  i=$((i + 1))
done
write_out() {
  if [ -n "$out" ]; then printf '%s\n' "$1" > "$out"; fi
}
case "$*" in
  *"device info details"*)
    if [ "${FAKE_DEVICE_REACHABLE:-1}" = "0" ]; then
      write_out '{"info":{"outcome":"failed"},"error":{"code":1000}}'
      exit 1
    fi
    if [ "${FAKE_DETAILS_STATE:-connected}" != "connected" ]; then
      write_out '{"info":{"outcome":"success"},"result":{"identifier":"fake-ipad","properties":{"connection":{"state":"unavailable"}},"connectionProperties":{"tunnelState":"unavailable"}}}'
      exit 0
    fi
    write_out '{"info":{"outcome":"success"},"result":{"identifier":"fake-ipad","properties":{"connection":{"state":"connected"}},"connectionProperties":{"tunnelState":"connected"}}}'
    exit 0 ;;
  *"device info processes"*)
    case "${FAKE_PROCESS_STATE:-notrunning}" in
      running)
        write_out '{"info":{"outcome":"success"},"result":{"runningProcesses":[{"executable":"/sbin/launchd","processIdentifier":1},{"executable":"/private/var/containers/Bundle/Application/ABC/Vesper.app/Vesper","processIdentifier":42}]}}' ;;
      unknown)
        write_out '{"info":{"outcome":"success"},"result":{"runningProcesses":[{"processIdentifier":1},{"processIdentifier":2}]}}' ;;
      failed)
        exit 1 ;;
      *)
        write_out '{"info":{"outcome":"success"},"result":{"runningProcesses":[{"executable":"/sbin/launchd","processIdentifier":1},{"executable":"/usr/libexec/otherd","processIdentifier":9}]}}' ;;
    esac
    exit 0 ;;
  *"device info lockState"*)
    case "${FAKE_LOCK_STATE:-unlocked}" in
      locked) write_out '{"info":{"outcome":"success"},"result":{"deviceIdentifier":"x","passcodeRequired":true,"unlockedSinceBoot":true}}' ;;
      unlocked) write_out '{"info":{"outcome":"success"},"result":{"deviceIdentifier":"x","passcodeRequired":false,"unlockedSinceBoot":true}}' ;;
      unknown) write_out '{"info":{"outcome":"failed"},"result":{}}' ;;
      failed) exit 1 ;;
    esac
    exit 0 ;;
  *"device info apps"*)
    installed=""
    if [ -f "$TEST_STATE/installed_build" ]; then installed="$(cat "$TEST_STATE/installed_build")"; fi
    if [ -n "${FAKE_INSTALLED_BUILD_OVERRIDE:-}" ]; then installed="$FAKE_INSTALLED_BUILD_OVERRIDE"; fi
    if [ -z "$installed" ]; then
      write_out '{"info":{"outcome":"success"},"result":{"apps":[]}}'
    else
      write_out "{\"info\":{\"outcome\":\"success\"},\"result\":{\"apps\":[{\"bundleIdentifier\":\"$FAKE_BUNDLE_ID\",\"bundleVersion\":\"$installed\",\"version\":\"1.0\"}]}}"
    fi
    exit 0 ;;
  *"device install app"*)
    if [ "${FAKE_INSTALL_FAIL:-0}" = "1" ]; then
      write_out '{"info":{"outcome":"failed"},"error":{"code":1000}}'
      echo "fake install failure" >&2
      exit 1
    fi
    printf '%s' "${FAKE_INSTALLED_BUILD:-12}" > "$TEST_STATE/installed_build"
    write_out '{"info":{"outcome":"success"},"result":{"installedApplications":[{"bundleIdentifier":"app.vesper.ipad.TESTTEAM01"}]}}'
    exit 0 ;;
  *)
    exit 1 ;;
esac
STUB

cat > "$STUBS/xcodebuild" <<'STUB'
#!/bin/bash
mkdir -p "$TEST_STATE"
printf '%s\n' "$*" >> "$TEST_STATE/xcodebuild.log"
derived=""
while [ $# -gt 0 ]; do
  case "$1" in
    -derivedDataPath) derived="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [ "${FAKE_XCODEBUILD_FAIL:-0}" = "1" ]; then
  echo "fake xcodebuild failure" >&2
  exit 65
fi
app="$derived/Build/Products/Release-iphoneos/Stub.app"
mkdir -p "$app"
cp "$TEST_FIXTURES/profile.mobileprovision" "$app/embedded.mobileprovision"
printf 'stub-binary' > "$app/Stub"
exit 0
STUB

cat > "$STUBS/codesign" <<'STUB'
#!/bin/bash
mkdir -p "$TEST_STATE"
printf '%s\n' "$*" >> "$TEST_STATE/codesign.log"
case "$*" in
  -dvv*)
    echo "Identifier=app.vesper.ipad.TESTTEAM01"
    echo "Authority=Apple Development: Test Signer (TESTTEAM01)"
    echo "Authority=Apple Worldwide Developer Relations Certification Authority"
    echo "TeamIdentifier=${FAKE_SIGN_TEAM:-TESTTEAM01}"
    exit 0 ;;
esac
last=""
for arg in "$@"; do last="$arg"; done
if [ -d "$last" ] && [ "${last##*/}" != "Stub.app" ]; then
  mkdir -p "$last/_CodeSignature" 2>/dev/null || true
fi
exit 0
STUB

cat > "$STUBS/security" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "cms" ]; then
  cat "$TEST_FIXTURES/profile-decoded.plist"
  exit 0
fi
exit 1
STUB

cat > "$STUBS/osascript" <<'STUB'
#!/bin/bash
mkdir -p "$TEST_STATE"
printf '%s\n' "$*" >> "$TEST_STATE/notifications.log"
exit 0
STUB

cat > "$STUBS/launchctl" <<'STUB'
#!/bin/bash
mkdir -p "$TEST_STATE"
printf '%s\n' "$*" >> "$TEST_STATE/launchctl.log"
exit 0
STUB

chmod +x "$STUBS"/*

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------
make_ipa() { # output build version [extra python snippet]
  local out="$1" build="$2" version="$3" extra="${4:-}"
  python3 - "$out" "$build" "$version" "$extra" <<'PY'
import sys, zipfile
out, build, version, extra = sys.argv[1:5]
info = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.vesper.ipad</string>
<key>CFBundleVersion</key><string>%s</string>
<key>CFBundleShortVersionString</key><string>%s</string>
<key>CFBundleExecutable</key><string>Vesper</string>
</dict></plist>
""" % (build, version)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("Payload/Vesper.app/Info.plist", info)
    z.writestr("Payload/Vesper.app/Vesper", "fake-mach-o")
    z.writestr("Payload/Vesper.app/Frameworks/KSPlayer.framework/KSPlayer", "fake-framework")
    z.writestr("Payload/Vesper.app/Frameworks/libdemo.dylib", "fake-dylib")
    if extra == "traversal":
        z.writestr("../evil.txt", "nope")
        z.writestr("Payload/Vesper.app/../../escape.txt", "nope")
PY
}

make_ipa "$FIXTURES/Vesper.ipa" 12 1.0
(cd "$FIXTURES" && shasum -a 256 Vesper.ipa > Vesper.ipa.sha256)
printf '%s  Vesper.ipa\n' "0000000000000000000000000000000000000000000000000000000000000000" > "$FIXTURES/bad.sha256"
cat > "$FIXTURES/source.json" <<'EOF'
{"apps":[{"bundleIdentifier":"app.vesper.ipad","versions":[{"version":"1.0","buildVersion":"12","date":"2026-12-16T00:00:00Z","size":123,"downloadURL":"https://example.invalid/Vesper.ipa"}]}]}
EOF
cat > "$FIXTURES/release.json" <<'EOF'
{
  "tag_name": "build-12",
  "assets": [
    {"name": "Vesper.ipa", "browser_download_url": "https://github.com/PratikRai0101/vesper/releases/download/build-12/Vesper.ipa"},
    {"name": "Vesper.ipa.sha256", "browser_download_url": "https://github.com/PratikRai0101/vesper/releases/download/build-12/Vesper.ipa.sha256"},
    {"name": "source.json", "browser_download_url": "https://github.com/PratikRai0101/vesper/releases/download/build-12/source.json"}
  ]
}
EOF
printf 'FAKE-CMS-PROFILE-BYTES\n' > "$FIXTURES/profile.mobileprovision"

write_profile() { # expiry_epoch
  python3 - "$FIXTURES/profile-decoded.plist" "$1" "$TEAM" "$BUNDLE" "$UDID" <<'PY'
import datetime, plistlib, sys
path, expiry, team, bundle, udid = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
profile = {
    "TeamIdentifier": [team],
    "ExpirationDate": datetime.datetime.fromtimestamp(expiry, datetime.timezone.utc).replace(tzinfo=None),
    "ProvisionedDevices": [udid],
    "Entitlements": {
        "application-identifier": "%s.%s" % (team, bundle),
        "com.apple.developer.team-identifier": team,
        "get-task-allow": True,
        "keychain-access-groups": ["%s.*" % team],
    },
}
with open(path, "wb") as handle:
    plistlib.dump(profile, handle, fmt=plistlib.FMT_XML)
PY
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
new_case() {
  local name="$1"
  CASE_NAME="$name"
  CASE_FAILURES=0
  CURRENT_HOME="$ROOT/cases/$name/home"
  CURRENT_STATE="$ROOT/cases/$name/state"
  mkdir -p "$CURRENT_HOME/Library/Application Support/VesperUpdater" "$CURRENT_HOME/Library/Logs" "$CURRENT_STATE"
  cat > "$CURRENT_HOME/Library/Application Support/VesperUpdater/config" <<EOF
TEAM_ID='$TEAM'
DEVICE_UDID='$UDID'
BUNDLE_ID='$BUNDLE'
EOF
  chmod 600 "$CURRENT_HOME/Library/Application Support/VesperUpdater/config"
  UPDATER_DIR="$CURRENT_HOME/Library/Application Support/VesperUpdater"
  rm -f "$CURRENT_STATE/curl.log" "$CURRENT_STATE/xcrun.log" "$CURRENT_STATE/xcodebuild.log" \
        "$CURRENT_STATE/codesign.log" "$CURRENT_STATE/notifications.log" "$CURRENT_STATE/launchctl.log" \
        "$CURRENT_STATE/installed_build"
}

write_state() { # tag build expiry_iso
  python3 - "$UPDATER_DIR/state.json" "$1" "$2" "$3" <<'PY'
import json, sys
path, tag, build, expiry = sys.argv[1:5]
with open(path, "w", encoding="utf-8") as handle:
    json.dump({"tag": tag, "build": build, "version": "1.0",
               "bundleId": "app.vesper.ipad.TESTTEAM01",
               "profileExpiresAt": expiry, "installedAt": "2026-12-16T00:00:00Z"}, handle, indent=2)
PY
}

state_field() {
  python3 - "$UPDATER_DIR/state.json" "$1" <<'PY' 2>/dev/null || true
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as handle:
        data = json.load(handle)
    value = data.get(sys.argv[2], "")
    print("" if value is None else value)
except Exception:
    pass
PY
}

iso_in() { # seconds_from_now
  date -u -r $(( $(date -u +%s) + $1 )) +"%Y-%m-%dT%H:%M:%SZ"
}

run_updater() {
  env -i \
    HOME="$CURRENT_HOME" \
    PATH="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin" \
    TEST_STATE="$CURRENT_STATE" \
    TEST_FIXTURES="$FIXTURES" \
    FAKE_BUNDLE_ID="$BUNDLE" \
    FAKE_DEVICE_REACHABLE="${FAKE_DEVICE_REACHABLE:-1}" \
    FAKE_DETAILS_STATE="${FAKE_DETAILS_STATE:-connected}" \
    FAKE_PROCESS_STATE="${FAKE_PROCESS_STATE:-notrunning}" \
    FAKE_LOCK_STATE="${FAKE_LOCK_STATE:-unlocked}" \
    FAKE_BAD_CHECKSUM="${FAKE_BAD_CHECKSUM:-0}" \
    FAKE_INSTALL_FAIL="${FAKE_INSTALL_FAIL:-0}" \
    FAKE_INSTALLED_BUILD="${FAKE_INSTALLED_BUILD:-12}" \
    FAKE_INSTALLED_BUILD_OVERRIDE="${FAKE_INSTALLED_BUILD_OVERRIDE:-}" \
    FAKE_XCODEBUILD_FAIL="${FAKE_XCODEBUILD_FAIL:-0}" \
    FAKE_RELEASE_MISSING="${FAKE_RELEASE_MISSING:-0}" \
    FAKE_NETWORK_DOWN="${FAKE_NETWORK_DOWN:-0}" \
    FAKE_IPA_SOURCE="${FAKE_IPA_SOURCE:-}" \
    FAKE_SHA_SOURCE="${FAKE_SHA_SOURCE:-}" \
    FAKE_SIGN_TEAM="${FAKE_SIGN_TEAM:-$TEAM}" \
    ${EXTRA_ENV:-} \
    /bin/bash "$UPDATER" "$@"
}

expect_eq() { # expected actual message
  if [ "$1" != "$2" ]; then
    echo "  [mismatch] $3: expected '$1', got '$2'"
    CASE_FAILURES=$((CASE_FAILURES + 1))
  fi
}
expect_ne() {
  if [ "$1" = "$2" ]; then
    echo "  [unexpected] $3: did not expect '$2'"
    CASE_FAILURES=$((CASE_FAILURES + 1))
  fi
}
expect_exists() {
  if [ ! -e "$1" ]; then
    echo "  [missing] $2: $1"
    CASE_FAILURES=$((CASE_FAILURES + 1))
  fi
}
expect_not_exists() {
  if [ -e "$1" ]; then
    echo "  [unexpected file] $2: $1"
    CASE_FAILURES=$((CASE_FAILURES + 1))
  fi
}
expect_contains() { # file pattern message
  if [ ! -f "$1" ] || ! grep -q -- "$2" "$1" 2>/dev/null; then
    echo "  [missing text] $3: pattern '$2' not found in $1"
    CASE_FAILURES=$((CASE_FAILURES + 1))
  fi
}
expect_not_contains() { # file pattern message
  if [ -f "$1" ] && grep -q -- "$2" "$1" 2>/dev/null; then
    echo "  [unexpected text] $3: pattern '$2' found in $1"
    CASE_FAILURES=$((CASE_FAILURES + 1))
  fi
}
expect_output_contains() { # output pattern message
  case "$1" in
    *"$2"*) ;;
    *)
      echo "  [missing output] $3: pattern '$2' not found in output"
      CASE_FAILURES=$((CASE_FAILURES + 1)) ;;
  esac
}
expect_line_count() { # file count message
  local count=0
  if [ -f "$1" ]; then count="$(wc -l < "$1" | tr -d ' ')"; fi
  if [ "$count" != "$2" ]; then
    echo "  [line count] $3: expected $2 line(s) in $1, got $count"
    CASE_FAILURES=$((CASE_FAILURES + 1))
  fi
}

report_case() {
  if [ "$CASE_FAILURES" -eq 0 ]; then
    PASS=$((PASS + 1))
    echo "ok - $CASE_NAME"
  else
    FAIL=$((FAIL + 1))
    FAILED_NAMES="$FAILED_NAMES $CASE_NAME"
    echo "FAIL - $CASE_NAME ($CASE_FAILURES failed check(s))"
  fi
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
NOW="$(date -u +%s)"

test_nothing_to_do() {
  new_case "nothing to do"
  write_state "build-12" "12" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_eq "build-12" "$(state_field tag)" "state tag unchanged"
  expect_not_exists "$CURRENT_STATE/xcodebuild.log" "no stub build"
  expect_not_exists "$CURRENT_STATE/xcrun.log" "no device access"
  expect_not_exists "$CURRENT_STATE/notifications.log" "no notification"
  expect_contains "$CURRENT_STATE/curl.log" "api.github.com" "release API queried"
  expect_not_contains "$CURRENT_STATE/curl.log" "Vesper.ipa" "IPA not downloaded"
  report_case
}

test_new_release_installs() {
  new_case "new release installs and records state"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  local expiry_epoch=$((NOW + 7 * 86400))
  write_profile "$expiry_epoch"
  local out rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_eq "build-12" "$(state_field tag)" "state tag"
  expect_eq "12" "$(state_field build)" "state build"
  expect_eq "1.0" "$(state_field version)" "state version"
  expect_eq "$(date -u -r "$expiry_epoch" +"%Y-%m-%dT%H:%M:%SZ")" "$(state_field profileExpiresAt)" "state profile expiry"
  expect_eq "12" "$(cat "$CURRENT_STATE/installed_build" 2>/dev/null || true)" "installed build"
  expect_contains "$CURRENT_STATE/notifications.log" "Vesper updated" "success notification"
  expect_contains "$CURRENT_STATE/xcodebuild.log" "DEVELOPMENT_TEAM=$TEAM" "stub built for team"
  expect_contains "$CURRENT_STATE/xcodebuild.log" "-allowProvisioningUpdates" "provisioning updates allowed"
  expect_contains "$CURRENT_STATE/codesign.log" "--entitlements" "app signed with profile entitlements"
  expect_contains "$CURRENT_STATE/codesign.log" "--verify --deep --strict" "deep verification run"
  expect_contains "$CURRENT_STATE/codesign.log" "KSPlayer.framework" "nested framework signed"
  expect_contains "$CURRENT_STATE/codesign.log" "libdemo.dylib" "nested dylib signed"
  expect_contains "$CURRENT_STATE/xcrun.log" "device install app" "devicectl install invoked"
  expect_contains "$CURRENT_STATE/xcrun.log" "device info apps" "installed app verified"
  expect_exists "$UPDATER_DIR/cache/build-12.ipa" "verified IPA cached"
  expect_exists "$UPDATER_DIR/cache/build-12.sha256" "checksum cached"
  expect_not_exists "$UPDATER_DIR/update.lock" "lock released"
  expect_not_exists "$UPDATER_DIR/last-failure" "no failure marker"
  expect_output_contains "$out" "update complete" "log output"
  report_case
}

test_local_build_is_not_downgraded() {
  new_case "a newer local build is not replaced by an older release"
  write_state "local-13" "13" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_eq "local-13" "$(state_field tag)" "state tag unchanged"
  expect_not_exists "$CURRENT_STATE/xcrun.log" "no device access"
  report_case

  new_case "a newer release replaces a local build"
  write_state "local-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_eq "build-12" "$(state_field tag)" "state tag"
  report_case
}

test_unreachable_device() {
  new_case "unreachable device changes nothing"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  local before
  before="$(cat "$UPDATER_DIR/state.json")"
  out="$(FAKE_DEVICE_REACHABLE=0 run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_eq "$before" "$(cat "$UPDATER_DIR/state.json")" "state file untouched"
  expect_not_exists "$CURRENT_STATE/xcodebuild.log" "no signing work"
  expect_not_exists "$CURRENT_STATE/codesign.log" "no codesign"
  expect_not_exists "$CURRENT_STATE/notifications.log" "no notification"
  expect_not_contains "$CURRENT_STATE/curl.log" "Vesper.ipa" "no IPA download before reachability"
  expect_output_contains "$out" "unreachable" "one reachability log line"

  # devicectl details can succeed while reporting connection state "unavailable".
  before="$(cat "$UPDATER_DIR/state.json")"
  rc=0
  out="$(FAKE_DETAILS_STATE=unavailable run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "unavailable-state exit code"
  expect_eq "$before" "$(cat "$UPDATER_DIR/state.json")" "state untouched when unavailable"
  expect_not_exists "$CURRENT_STATE/xcodebuild.log" "no signing when unavailable"
  expect_not_contains "$CURRENT_STATE/curl.log" "Vesper.ipa" "no IPA download when unavailable"
  expect_output_contains "$out" "unavailable" "unavailable connection logged"
  report_case
}

test_running_unlocked_postpones() {
  new_case "app running and unlocked postpones"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(FAKE_PROCESS_STATE=running FAKE_LOCK_STATE=unlocked run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_eq "build-11" "$(state_field tag)" "state unchanged"
  expect_not_exists "$CURRENT_STATE/xcodebuild.log" "no signing work"
  expect_not_exists "$CURRENT_STATE/codesign.log" "no codesign"
  expect_not_contains "$CURRENT_STATE/curl.log" "Vesper.ipa" "no IPA download while viewing"
  expect_output_contains "$out" "postponing" "postpone logged"
  report_case
}

test_bad_checksum() {
  new_case "bad checksum refuses"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(FAKE_BAD_CHECKSUM=1 run_updater 2>&1)" || rc=$?
  expect_ne "0" "$rc" "nonzero exit"
  expect_eq "build-11" "$(state_field tag)" "state unchanged"
  expect_not_exists "$CURRENT_STATE/xcodebuild.log" "no signing after bad checksum"
  expect_not_exists "$CURRENT_STATE/codesign.log" "no codesign after bad checksum"
  expect_not_exists "$UPDATER_DIR/cache/build-12.ipa" "bad IPA not cached"
  expect_line_count "$CURRENT_STATE/notifications.log" "1" "failure notified once"
  expect_contains "$CURRENT_STATE/notifications.log" "Vesper update failed" "failure notification title"
  expect_output_contains "$out" "SHA-256 mismatch" "mismatch logged"

  # Second identical failure must not notify again.
  rc=0
  out="$(FAKE_BAD_CHECKSUM=1 run_updater 2>&1)" || rc=$?
  expect_ne "0" "$rc" "nonzero exit on retry"
  expect_line_count "$CURRENT_STATE/notifications.log" "1" "no repeat notification for same tag+error"
  expect_output_contains "$out" "already notified" "repeat suppressed in log"
  report_case
}

test_install_failure() {
  new_case "install failure does not record state"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(FAKE_INSTALL_FAIL=1 run_updater 2>&1)" || rc=$?
  expect_ne "0" "$rc" "nonzero exit"
  expect_eq "build-11" "$(state_field tag)" "state tag unchanged"
  expect_eq "11" "$(state_field build)" "state build unchanged"
  expect_not_exists "$CURRENT_STATE/installed_build" "nothing installed"
  expect_line_count "$CURRENT_STATE/notifications.log" "1" "failure notified once"
  expect_contains "$CURRENT_STATE/notifications.log" "Vesper update failed" "failure notification"
  expect_output_contains "$out" "install failed" "install failure logged"
  expect_not_exists "$UPDATER_DIR/update.lock" "lock released after failure"
  report_case
}

test_near_expiry_renewal() {
  new_case "near-expiry renewal with the same tag"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "first install exit code"
  expect_eq "build-12" "$(state_field tag)" "first install tag"

  # Simulate time passing: same release tag, recorded profile now under 3 days.
  write_state "build-12" "12" "$(iso_in $((2 * 86400)))"
  : > "$CURRENT_STATE/curl.log"
  rm -f "$CURRENT_STATE/xcodebuild.log" "$CURRENT_STATE/notifications.log"
  local fresh_expiry=$((NOW + 7 * 86400))
  write_profile "$fresh_expiry"
  rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "renewal exit code"
  expect_eq "build-12" "$(state_field tag)" "tag stays the same"
  expect_eq "$(date -u -r "$fresh_expiry" +"%Y-%m-%dT%H:%M:%SZ")" "$(state_field profileExpiresAt)" "profile expiry refreshed"
  expect_exists "$CURRENT_STATE/xcodebuild.log" "stub rebuilt for renewal"
  expect_exists "$CURRENT_STATE/codesign.log" "app re-signed for renewal"
  expect_contains "$CURRENT_STATE/curl.log" "api.github.com" "release checked"
  expect_not_contains "$CURRENT_STATE/curl.log" "/Vesper.ipa" "cached IPA reused without redownload"
  expect_output_contains "$out" "renewal due" "renewal logged"
  expect_output_contains "$out" "using cached verified IPA" "cache reuse logged"
  expect_contains "$CURRENT_STATE/notifications.log" "Vesper updated" "renewal success notification"
  report_case
}

test_stale_profile_rejected() {
  new_case "stale cached profile is not reused"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 2 * 86400))
  local out rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_ne "0" "$rc" "nonzero exit for stale profile"
  expect_eq "build-11" "$(state_field tag)" "state unchanged"
  expect_output_contains "$out" "purging cached profiles" "stale profile triggers purge/rebuild"
  expect_output_contains "$out" "less than 5 days away" "stale profile rejected"
  expect_line_count "$CURRENT_STATE/xcodebuild.log" "2" "stub rebuilt once after purge"
  expect_not_exists "$CURRENT_STATE/codesign.log" "app not signed with stale profile"
  report_case
}

test_path_traversal() {
  new_case "path traversal IPA rejected"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local evil="$CURRENT_STATE/evil.ipa"
  make_ipa "$evil" 12 1.0 traversal
  (cd "$CURRENT_STATE" && shasum -a 256 evil.ipa | sed 's/evil.ipa/Vesper.ipa/' > evil.sha256)
  local out rc=0
  out="$(FAKE_IPA_SOURCE="$evil" FAKE_SHA_SOURCE="$CURRENT_STATE/evil.sha256" run_updater 2>&1)" || rc=$?
  expect_ne "0" "$rc" "nonzero exit"
  expect_eq "build-11" "$(state_field tag)" "state unchanged"
  expect_not_exists "$CURRENT_STATE/xcodebuild.log" "no signing work"
  expect_not_exists "$UPDATER_DIR/cache/build-12.ipa" "unsafe IPA not cached"
  expect_output_contains "$out" "path traversal" "traversal rejection logged"
  report_case
}

test_unknown_state() {
  new_case "undetermined device state postpones unless under 24h"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(FAKE_PROCESS_STATE=unknown FAKE_LOCK_STATE=unknown run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_eq "build-11" "$(state_field tag)" "state unchanged when undetermined"
  expect_not_exists "$CURRENT_STATE/xcodebuild.log" "no signing when undetermined"
  expect_output_contains "$out" "cannot determine iPad state" "undetermined postponed"

  # Vesper is closed: an unknown lock state must not hold the update back.
  rc=0
  out="$(FAKE_PROCESS_STATE=notrunning FAKE_LOCK_STATE=unknown run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "closed app exit code"
  expect_eq "build-12" "$(state_field tag)" "closed app installs with unknown lock state"

  # Signature under 24h: proceed even though state is undetermined.
  write_state "build-11" "11" "$(iso_in $((12 * 3600)))"
  rc=0
  out="$(FAKE_PROCESS_STATE=unknown FAKE_LOCK_STATE=unknown run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "urgent renewal exit code"
  expect_eq "build-12" "$(state_field tag)" "urgent renewal installs"
  expect_output_contains "$out" "within 24h" "urgency override logged"
  report_case
}

test_dry_run() {
  new_case "dry run with local IPA has no device or state changes"
  # Remove config to prove env/flags are enough for a dry run.
  rm -f "$UPDATER_DIR/config"
  write_state "build-12" "12" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(FAKE_DEVICE_REACHABLE=0 FAKE_PROCESS_STATE=running FAKE_LOCK_STATE=unlocked \
    EXTRA_ENV="VESPER_TEAM_ID=$TEAM VESPER_BUNDLE_ID=$BUNDLE" \
    run_updater --dry-run --ipa "$FIXTURES/Vesper.ipa" 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code"
  expect_output_contains "$out" "dry run complete" "dry run summary"
  expect_not_exists "$CURRENT_STATE/xcrun.log" "no device access in dry run"
  expect_exists "$CURRENT_STATE/xcodebuild.log" "stub built in dry run"
  expect_exists "$CURRENT_STATE/codesign.log" "app signed and verified in dry run"
  expect_contains "$CURRENT_STATE/codesign.log" "--verify --deep --strict" "verify ran in dry run"
  expect_eq "build-12" "$(state_field tag)" "state unchanged"
  expect_eq "12" "$(state_field build)" "state build unchanged"
  expect_not_exists "$CURRENT_STATE/installed_build" "no install in dry run"
  expect_not_exists "$CURRENT_STATE/notifications.log" "no notification in dry run"
  expect_not_exists "$UPDATER_DIR/cache/build-12.ipa" "no local IPA cached in dry run"
  report_case
}

test_release_unavailable() {
  new_case "release 404 and network failure exit quietly"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  local out rc=0
  out="$(FAKE_RELEASE_MISSING=1 run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "404 exit code"
  expect_eq "build-11" "$(state_field tag)" "state unchanged on 404"
  expect_not_exists "$CURRENT_STATE/notifications.log" "no notification on 404"
  expect_output_contains "$out" "nothing to do" "404 logged quietly"
  rc=0
  out="$(FAKE_NETWORK_DOWN=1 run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "network failure exit code"
  expect_not_exists "$CURRENT_STATE/notifications.log" "no notification on network failure"
  report_case
}

test_lock_and_rotation() {
  new_case "lock contention, stale lock recovery and log rotation"
  write_state "build-11" "11" "$(iso_in $((6 * 86400)))"
  write_profile $((NOW + 7 * 86400))
  # Live lock held by this test shell blocks the run.
  mkdir -p "$UPDATER_DIR/update.lock"
  printf '%s\n' "$$" > "$UPDATER_DIR/update.lock/pid"
  local out rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code when locked"
  expect_output_contains "$out" "already running" "lock contention logged"
  expect_eq "build-11" "$(state_field tag)" "state unchanged when locked"
  expect_exists "$UPDATER_DIR/update.lock" "other run's lock left alone"
  expect_not_exists "$CURRENT_STATE/xcrun.log" "no device access when locked"

  # Dead owner: stale lock is recovered and the update completes.
  printf '%s\n' "999999" > "$UPDATER_DIR/update.lock/pid"
  rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "exit code after stale lock"
  expect_output_contains "$out" "removing stale lock" "stale lock recovered"
  expect_eq "build-12" "$(state_field tag)" "update installed after stale lock"
  expect_not_exists "$UPDATER_DIR/update.lock" "lock released"

  # Log rotation: an oversized log moves to .1 on the next regular run.
  local log="$CURRENT_HOME/Library/Logs/VesperUpdater.log"
  python3 - "$log" <<'PY'
import sys
with open(sys.argv[1], "w") as handle:
    handle.write("x" * 1100000 + "\n")
PY
  write_state "build-12" "12" "$(iso_in $((6 * 86400)))"
  rc=0
  out="$(run_updater 2>&1)" || rc=$?
  expect_eq "0" "$rc" "no-op run exit code"
  expect_exists "$log.1" "log rotated to .1"
  expect_not_exists "$log" "fresh log started after rotation"
  report_case
}

test_install_uninstall_scripts() {
  new_case "install.sh and uninstall.sh"
  rm -f "$UPDATER_DIR/config" "$UPDATER_DIR/state.json"
  local out rc=0
  out="$(env -i HOME="$CURRENT_HOME" PATH="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin" TEST_STATE="$CURRENT_STATE" \
    /bin/bash "$INSTALLER" --team "$TEAM" --device "$UDID" 2>&1)" || rc=$?
  expect_eq "0" "$rc" "install exit code"
  local config="$UPDATER_DIR/config"
  expect_exists "$config" "config written"
  expect_eq "600" "$(stat -f%Lp "$config" 2>/dev/null || true)" "config mode 600"
  expect_contains "$config" "TEAM_ID='$TEAM'" "team in config"
  expect_contains "$config" "DEVICE_UDID='$UDID'" "device in config"
  expect_contains "$config" "BUNDLE_ID='$BUNDLE'" "default bundle id in config"
  expect_exists "$UPDATER_DIR/vesper-update.sh" "updater copied"
  expect_exists "$UPDATER_DIR/stub/Stub.xcodeproj/project.pbxproj" "stub copied"
  local plist="$CURRENT_HOME/Library/LaunchAgents/app.vesper.updater.plist"
  expect_exists "$plist" "LaunchAgent plist written"
  plutil -lint "$plist" >/dev/null 2>&1
  expect_eq "0" "$?" "plist lints"
  expect_contains "$plist" "<key>RunAtLoad</key>" "RunAtLoad present"
  expect_contains "$plist" "<integer>600</integer>" "StartInterval 600"
  expect_contains "$plist" "$UPDATER_DIR/vesper-update.sh" "script path in plist"
  expect_contains "$CURRENT_STATE/launchctl.log" "bootstrap gui/" "agent bootstrapped"
  expect_contains "$CURRENT_STATE/launchctl.log" "enable gui/" "agent enabled"

  rc=0
  out="$(env -i HOME="$CURRENT_HOME" PATH="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin" TEST_STATE="$CURRENT_STATE" \
    /bin/bash "$UNINSTALLER" 2>&1)" || rc=$?
  expect_eq "0" "$rc" "uninstall exit code"
  expect_not_exists "$plist" "plist removed"
  expect_not_exists "$UPDATER_DIR" "updater dir removed"
  expect_not_exists "$CURRENT_HOME/Library/Logs/VesperUpdater.log" "log removed"
  expect_contains "$CURRENT_STATE/launchctl.log" "bootout gui/" "agent booted out"
  report_case
}

test_status() {
  new_case "status flag reports state without changes"
  write_state "build-12" "12" "$(iso_in $((5 * 86400)))"
  local out rc=0
  out="$(run_updater --status 2>&1)" || rc=$?
  expect_eq "0" "$rc" "status exit code"
  case "$out" in
    *"Installed tag:    build-12"*) ;;
    *) echo "  [missing text] status: installed tag not printed"; CASE_FAILURES=$((CASE_FAILURES + 1)) ;;
  esac
  expect_not_exists "$CURRENT_STATE/xcrun.log" "status does not touch device"
  expect_not_exists "$CURRENT_STATE/curl.log" "status does not hit network"
  report_case
}

test_nothing_to_do
test_new_release_installs
test_local_build_is_not_downgraded
test_unreachable_device
test_running_unlocked_postpones
test_bad_checksum
test_install_failure
test_near_expiry_renewal
test_stale_profile_rejected
test_path_traversal
test_unknown_state
test_dry_run
test_release_unavailable
test_lock_and_rotation
test_install_uninstall_scripts
test_status

echo ""
echo "Passed: $PASS  Failed: $FAIL"
if [ "$FAIL" -ne 0 ]; then
  echo "Failed cases:$FAILED_NAMES"
  exit 1
fi
exit 0
