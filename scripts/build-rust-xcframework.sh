#!/usr/bin/env bash
# Builds Vesper's embedded Rust torrent engine as a static XCFramework containing
# ios-arm64 and ios-arm64-simulator slices.
#
# Usage: scripts/build-rust-xcframework.sh [--debug|--release]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE_DIR="$ROOT/rust/vesper-torrent"
HEADERS_DIR="$CRATE_DIR/include"
OUT_DIR="$ROOT/Frameworks/VesperTorrent.xcframework"
CRATE_NAME="vesper_torrent"
LIB_NAME="libvesper_torrent.a"

PROFILE="debug"
RELEASE=0

for arg in "$@"; do
  case "$arg" in
    --debug)
      PROFILE="debug"
      RELEASE=0
      ;;
    --release)
      PROFILE="release"
      RELEASE=1
      ;;
    -h|--help)
      echo "Usage: $0 [--debug|--release]"
      exit 0
      ;;
    *)
      echo "error: unknown argument: $arg" >&2
      echo "Usage: $0 [--debug|--release]" >&2
      exit 2
      ;;
  esac
done

DEVICE_TARGET="aarch64-apple-ios"
SIM_TARGET="aarch64-apple-ios-sim"

# Match the Xcode project's iPadOS 17.0 deployment target. Without this, C
# dependencies (e.g. aws-lc-rs) compile with the SDK's minimum OS version and
# the linker warns that they are newer than the app's deployment target.
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"

for target in "$DEVICE_TARGET" "$SIM_TARGET"; do
  if command -v rustup >/dev/null 2>&1 && ! rustup target list --installed | grep -qx "$target"; then
    echo "error: Rust target $target is not installed. Run: rustup target add $target" >&2
    exit 1
  fi
  echo "==> Building $CRATE_NAME ($PROFILE) for $target (min iOS $IPHONEOS_DEPLOYMENT_TARGET)"
  build_args=(--target "$target" --lib)
  if [[ "$RELEASE" -eq 1 ]]; then
    build_args+=(--release)
  fi
  (
    cd "$CRATE_DIR"
    cargo build "${build_args[@]}"
  )
done

DEVICE_LIB="$CRATE_DIR/target/$DEVICE_TARGET/$PROFILE/$LIB_NAME"
SIM_LIB="$CRATE_DIR/target/$SIM_TARGET/$PROFILE/$LIB_NAME"

for lib in "$DEVICE_LIB" "$SIM_LIB"; do
  if [[ ! -f "$lib" ]]; then
    echo "error: expected library not found: $lib" >&2
    exit 1
  fi
done

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vesper-torrent-xcframework.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT
STAGED_XCFRAMEWORK="$STAGING_DIR/VesperTorrent.xcframework"

echo "==> Creating XCFramework"
rm -rf "$STAGED_XCFRAMEWORK"
xcodebuild -create-xcframework \
  -library "$DEVICE_LIB" -headers "$HEADERS_DIR" \
  -library "$SIM_LIB" -headers "$HEADERS_DIR" \
  -output "$STAGED_XCFRAMEWORK"

# xcodebuild copies .h files but not module.modulemap; place it in each slice's
# Headers directory so Swift can `import VesperTorrent`.
for slice in "$STAGED_XCFRAMEWORK"/*/; do
  if [[ -d "${slice}Headers" ]]; then
    cp "$HEADERS_DIR/module.modulemap" "${slice}Headers/module.modulemap"
  fi
done

if [[ ! -f "$STAGED_XCFRAMEWORK/ios-arm64/Headers/vesper_torrent.h" ]] || \
   [[ ! -f "$STAGED_XCFRAMEWORK/ios-arm64-simulator/Headers/vesper_torrent.h" ]]; then
  echo "error: XCFramework slices are missing headers" >&2
  find "$STAGED_XCFRAMEWORK" -maxdepth 3 -print >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT_DIR")"
rm -rf "$OUT_DIR"
mv "$STAGED_XCFRAMEWORK" "$OUT_DIR"

echo "==> Built $OUT_DIR ($PROFILE)"
find "$OUT_DIR" -maxdepth 3 -type f -exec ls -lh {} \;
