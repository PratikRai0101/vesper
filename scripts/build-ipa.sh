#!/usr/bin/env bash
# Builds an unsigned arm64 iPadOS Vesper.ipa for SideStore / AltStore.
#
# Pipeline:
#   1. Build Rust VesperTorrent.xcframework (unless --skip-rust)
#   2. Regenerate Vesper.xcodeproj with XcodeGen
#   3. Build Vesper.app for generic iOS device (arm64, unsigned)
#   4. Verify the device Mach-O slice, run the @Observable init gate (Release),
#      strip signing residue, stage Payload/
#   5. Zip into the target .ipa and print path, size, and SHA-256
#
# Usage: scripts/build-ipa.sh [--release|--debug] [--skip-rust] [--output <path>]
#
# Environment:
#   VESPER_CLONED_SOURCE_PACKAGES_DIR  Optional path passed to xcodebuild as
#                                      -clonedSourcePackagesDirPath
#   VESPER_BUILD_NUMBER   Optional CFBundleVersion override (CI passes its run number + 10)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XCFRAMEWORK="$ROOT/Frameworks/VesperTorrent.xcframework"
DERIVED_DATA="$ROOT/build/DerivedData"

CONFIGURATION="Release"
PROFILE="release"
SKIP_RUST=0
OUTPUT_IPA="$ROOT/build/Vesper.ipa"
OUTPUT_SPECIFIED=0

usage() {
  cat <<'EOF'
Usage: scripts/build-ipa.sh [options]

Builds an unsigned arm64 iPadOS Vesper.ipa ready for SideStore / AltStore.

Options:
  --release          Build release configuration (default)
  --debug            Build debug configuration
  --skip-rust        Skip rebuilding Frameworks/VesperTorrent.xcframework
                     (requires an existing built XCFramework)
  --output <path>    Output .ipa path (default: build/Vesper.ipa)
  -h, --help         Show this help text
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release)
      CONFIGURATION="Release"
      PROFILE="release"
      shift
      ;;
    --debug)
      CONFIGURATION="Debug"
      PROFILE="debug"
      shift
      ;;
    --skip-rust)
      SKIP_RUST=1
      shift
      ;;
    --output)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "error: --output requires a path" >&2
        usage >&2
        exit 2
      fi
      OUTPUT_IPA="$2"
      OUTPUT_SPECIFIED=1
      shift 2
      ;;
    --output=*)
      OUTPUT_IPA="${1#--output=}"
      if [[ -z "$OUTPUT_IPA" ]]; then
        echo "error: --output requires a path" >&2
        usage >&2
        exit 2
      fi
      OUTPUT_SPECIFIED=1
      shift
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

# Resolve a user-supplied relative --output path against the caller's cwd.
if [[ "$OUTPUT_SPECIFIED" -eq 1 && "$OUTPUT_IPA" != /* ]]; then
  OUTPUT_IPA="$PWD/$OUTPUT_IPA"
fi

if [[ -n "${VESPER_BUILD_NUMBER:-}" && ! "${VESPER_BUILD_NUMBER}" =~ ^[0-9]+$ ]]; then
  echo "error: VESPER_BUILD_NUMBER must be numeric (got: ${VESPER_BUILD_NUMBER})" >&2
  exit 2
fi

for tool in xcodegen xcodebuild lipo file zip unzip shasum python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: required tool '$tool' not found in PATH" >&2
    exit 1
  fi
done

echo "==> Vesper unsigned IPA build ($CONFIGURATION, iPadOS device arm64)"

# 1. Rust XCFramework
if [[ "$SKIP_RUST" -eq 1 ]]; then
  if [[ ! -d "$XCFRAMEWORK" ]]; then
    echo "error: --skip-rust was passed but $XCFRAMEWORK does not exist." >&2
    echo "       Run scripts/build-rust-xcframework.sh --$PROFILE first." >&2
    exit 1
  fi
  echo "==> Skipping Rust build (using existing Frameworks/VesperTorrent.xcframework)"
else
  echo "==> Building Rust XCFramework"
  "$ROOT/scripts/build-rust-xcframework.sh" "--$PROFILE"
fi

# 2. XcodeGen
echo "==> Generating Vesper.xcodeproj with XcodeGen"
(
  cd "$ROOT"
  xcodegen generate
)

# 3. xcodebuild (generic iPadOS hardware destination, unsigned)
echo "==> Building Vesper.app ($CONFIGURATION) for generic iOS device"
XCODEBUILD_ARGS=(
  -project "$ROOT/Vesper.xcodeproj"
  -scheme Vesper
  -configuration "$CONFIGURATION"
  -sdk iphoneos
  -destination 'generic/platform=iOS'
  -derivedDataPath "$DERIVED_DATA"
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  DEVELOPMENT_TEAM=""
  CURRENT_PROJECT_VERSION="${VESPER_BUILD_NUMBER:-1}"
  AD_HOC_CODE_SIGNING_ALLOWED=NO
)
if [[ -n "${VESPER_CLONED_SOURCE_PACKAGES_DIR:-}" ]]; then
  XCODEBUILD_ARGS+=(-clonedSourcePackagesDirPath "$VESPER_CLONED_SOURCE_PACKAGES_DIR")
fi
(
  cd "$ROOT"
  xcodebuild build "${XCODEBUILD_ARGS[@]}"
)

APP_PATH="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos/Vesper.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "error: built app bundle not found at $APP_PATH" >&2
  exit 1
fi

BINARY_PATH="$APP_PATH/Vesper"
if [[ ! -f "$BINARY_PATH" ]]; then
  echo "error: built executable not found at $BINARY_PATH" >&2
  exit 1
fi

# 4. Verify device Mach-O architecture
echo "==> Verifying Vesper.app"
FILE_INFO="$(file "$BINARY_PATH")"
LIPO_INFO="$(lipo -info "$BINARY_PATH")"
ARCHS="$(lipo -archs "$BINARY_PATH")"
echo "    file: $FILE_INFO"
echo "    lipo: $LIPO_INFO"

if ! grep -qw "arm64" <<<"$ARCHS"; then
  echo "error: built executable is not arm64 (architectures: $ARCHS)" >&2
  exit 1
fi
if grep -q "arm64e" <<<"$ARCHS"; then
  echo "error: unexpected arm64e slice in device binary (architectures: $ARCHS)" >&2
  exit 1
fi
if [[ "$(tr ' ' '\n' <<<"$ARCHS" | grep -c '^arm64$')" -ne 1 ]]; then
  echo "error: expected a thin arm64 device slice, got: $ARCHS" >&2
  exit 1
fi
echo "    verified: thin arm64 iOS device Mach-O"

if [[ "$CONFIGURATION" == "Release" ]]; then
  echo "==> Checking @Observable initializers (Release)"
  python3 "$ROOT/scripts/check-observable-inits.py" "$BINARY_PATH"
fi

PLIST_PATH="$APP_PATH/Info.plist"
if [[ ! -f "$PLIST_PATH" ]]; then
  echo "error: built Info.plist not found at $PLIST_PATH" >&2
  exit 1
fi
plutil -lint "$PLIST_PATH" >/dev/null

# Remove any code-signing residue (unsigned IPA for SideStore).
rm -rf "$APP_PATH/_CodeSignature"
find "$APP_PATH" -type d -name "_CodeSignature" -prune -exec rm -rf {} + 2>/dev/null || true

# 5. Stage Payload/ and zip
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vesper-ipa.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_DIR/Payload"
cp -R "$APP_PATH" "$STAGE_DIR/Payload/Vesper.app"

OUTPUT_DIR="$(dirname "$OUTPUT_IPA")"
mkdir -p "$OUTPUT_DIR"
rm -f "$OUTPUT_IPA"

echo "==> Packaging $(basename "$OUTPUT_IPA")"
(
  cd "$STAGE_DIR"
  zip -qry "$OUTPUT_IPA" Payload
)

IPA_LISTING="$(unzip -l "$OUTPUT_IPA")"
if ! grep -F "Payload/Vesper.app/Vesper" >/dev/null <<<"$IPA_LISTING"; then
  echo "error: packaged IPA is missing Payload/Vesper.app/Vesper" >&2
  exit 1
fi
if ! unzip -tq "$OUTPUT_IPA" >/dev/null; then
  echo "error: packaged IPA failed zip integrity test" >&2
  exit 1
fi

HUMAN_SIZE="$(du -h "$OUTPUT_IPA" | awk '{print $1}')"
BYTE_SIZE="$(stat -f%z "$OUTPUT_IPA")"
SHA256="$(shasum -a 256 "$OUTPUT_IPA" | awk '{print $1}')"

echo ""
echo "==> Built unsigned IPA"
echo "    path:   $OUTPUT_IPA"
echo "    size:   $HUMAN_SIZE ($BYTE_SIZE bytes)"
echo "    sha256: $SHA256"
