#!/usr/bin/env bash
# Builds and bundles OpenLearningNotes.app for macOS 15+ (Apple Silicon).
#
# Usage:
#   ./scripts/bundle-app.sh [options]
#
# Options:
#   --configuration debug|release   SwiftPM build configuration (default: release)
#   --scratch-path <path>           Optional SwiftPM --scratch-path (avoids .build/ lock contention)
#   --sign-identity <identity>      Code signing identity (default: "-" ad-hoc local signing;
#                                   passing a Developer ID identity enables Hardened Runtime
#                                   with --options runtime and --timestamp)
#   --output <path>                 Output .app bundle path (default: build/OpenLearningNotes.app)
#   --version <semver>              CFBundleShortVersionString (default: 0.1.0)
#   --build-number <number>         CFBundleVersion (default: 1)
#   -h, --help                      Show this help text

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CONFIGURATION="release"
SCRATCH_PATH=""
SIGN_IDENTITY="-"
OUTPUT_APP="${REPO_ROOT}/build/OpenLearningNotes.app"
APP_VERSION="0.1.0"
BUILD_NUMBER="1"

usage() {
    cat <<'EOF'
Usage: ./scripts/bundle-app.sh [options]

Builds OpenLearningNotesApp via SwiftPM and assembles a signed macOS .app bundle:
  build/OpenLearningNotes.app/Contents/{MacOS/OpenLearningNotes,Resources/AppIcon.icns,Info.plist}

Options:
  --configuration debug|release   SwiftPM build configuration (default: release)
  --scratch-path <path>           Optional SwiftPM --scratch-path directory
  --sign-identity <identity>      Code signing identity (default: "-" ad-hoc signing;
                                  Developer ID identities enable Hardened Runtime)
  --output <path>                 Output .app path (default: build/OpenLearningNotes.app)
  --version <semver>              CFBundleShortVersionString (default: 0.1.0)
  --build-number <number>         CFBundleVersion (default: 1)
  -h, --help                      Show this help message

Examples:
  ./scripts/bundle-app.sh
  ./scripts/bundle-app.sh --configuration debug --scratch-path /tmp/oln-build
  ./scripts/bundle-app.sh --sign-identity "Developer ID Application: Your Name (TEAMID)"
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --configuration)
            [[ $# -ge 2 ]] || { echo "error: --configuration requires an argument" >&2; exit 2; }
            CONFIGURATION="$2"
            shift 2
            ;;
        --configuration=*)
            CONFIGURATION="${1#*=}"
            shift
            ;;
        --scratch-path)
            [[ $# -ge 2 ]] || { echo "error: --scratch-path requires an argument" >&2; exit 2; }
            SCRATCH_PATH="$2"
            shift 2
            ;;
        --scratch-path=*)
            SCRATCH_PATH="${1#*=}"
            shift
            ;;
        --sign-identity)
            [[ $# -ge 2 ]] || { echo "error: --sign-identity requires an argument" >&2; exit 2; }
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --sign-identity=*)
            SIGN_IDENTITY="${1#*=}"
            shift
            ;;
        --output)
            [[ $# -ge 2 ]] || { echo "error: --output requires an argument" >&2; exit 2; }
            OUTPUT_APP="$2"
            shift 2
            ;;
        --output=*)
            OUTPUT_APP="${1#*=}"
            shift
            ;;
        --version)
            [[ $# -ge 2 ]] || { echo "error: --version requires an argument" >&2; exit 2; }
            APP_VERSION="$2"
            shift 2
            ;;
        --version=*)
            APP_VERSION="${1#*=}"
            shift
            ;;
        --build-number)
            [[ $# -ge 2 ]] || { echo "error: --build-number requires an argument" >&2; exit 2; }
            BUILD_NUMBER="$2"
            shift 2
            ;;
        --build-number=*)
            BUILD_NUMBER="${1#*=}"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown argument '$1'" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case "${CONFIGURATION}" in
    debug|release) ;;
    *)
        echo "error: --configuration must be 'debug' or 'release' (got '${CONFIGURATION}')" >&2
        exit 2
        ;;
esac

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: bundle-app.sh must run on macOS" >&2
    exit 1
fi

for required_cmd in swift codesign iconutil plutil; do
    if ! command -v "${required_cmd}" >/dev/null 2>&1; then
        echo "error: required macOS tool '${required_cmd}' not found in PATH" >&2
        exit 1
    fi
done

echo "==> Building OpenLearningNotesApp (${CONFIGURATION})..."
SWIFT_BUILD_ARGS=(
    --package-path "${REPO_ROOT}"
    -c "${CONFIGURATION}"
    --product OpenLearningNotesApp
)
SWIFT_BIN_PATH_ARGS=(
    --package-path "${REPO_ROOT}"
    -c "${CONFIGURATION}"
    --show-bin-path
)

if [[ -n "${SCRATCH_PATH}" ]]; then
    SWIFT_BUILD_ARGS+=(--scratch-path "${SCRATCH_PATH}")
    SWIFT_BIN_PATH_ARGS+=(--scratch-path "${SCRATCH_PATH}")
fi

swift build "${SWIFT_BUILD_ARGS[@]}"

BIN_DIR="$(swift build "${SWIFT_BIN_PATH_ARGS[@]}")"
BUILT_BINARY="${BIN_DIR}/OpenLearningNotesApp"

if [[ ! -x "${BUILT_BINARY}" ]]; then
    echo "error: expected built executable at '${BUILT_BINARY}'" >&2
    exit 1
fi

CONTENTS_DIR="${OUTPUT_APP}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
INFO_PLIST="${CONTENTS_DIR}/Info.plist"
EXECUTABLE_DST="${MACOS_DIR}/OpenLearningNotes"
ICON_DST="${RESOURCES_DIR}/AppIcon.icns"

echo "==> Assembling ${OUTPUT_APP}..."
rm -rf "${OUTPUT_APP}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BUILT_BINARY}" "${EXECUTABLE_DST}"
chmod 755 "${EXECUTABLE_DST}"

# Copy any SwiftPM resource bundles emitted alongside the binary (if present).
shopt -s nullglob
for bundle_dir in "${BIN_DIR}"/*.bundle; do
    cp -R "${bundle_dir}" "${RESOURCES_DIR}/"
done
shopt -u nullglob

# Generate crisp macOS squircle AppIcon.icns.
echo "==> Generating AppIcon.icns..."
swift "${SCRIPT_DIR}/generate-app-icon.swift" --output "${ICON_DST}"

# Standard macOS PkgInfo marker.
printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"

# Write Info.plist with explicit macOS 15+ metadata and PRD §3.6 TCC usage descriptions.
cat > "${INFO_PLIST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Open Learning Notes</string>
    <key>CFBundleExecutable</key>
    <string>OpenLearningNotes</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.openlearningnotes.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Open Learning Notes</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Open Learning Notes reads and writes your portable Markdown learning vault, notes, and archived documentation snapshots inside your chosen Documents folder.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Open Learning Notes accesses files on your Desktop only when you choose to open a vault or import Markdown or PDF sources located there.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Open Learning Notes optionally uses your local network or private tailnet to connect with your paired Phone Remote Control companion.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Open Learning Notes uses your microphone for voice-to-text dictation in chat and notes.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Open Learning Notes uses Apple Speech Recognition to transcribe your voice locally into chat prompts and notes.</string>
</dict>
</plist>
EOF

plutil -lint "${INFO_PLIST}" >/dev/null

# Strip Finder/quarantine extended attributes prior to codesigning.
xattr -cr "${OUTPUT_APP}" 2>/dev/null || true

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "==> Ad-hoc code signing ${OUTPUT_APP}..."
    codesign --force --deep --sign - "${OUTPUT_APP}"
else
    echo "==> Developer ID code signing ${OUTPUT_APP} with Hardened Runtime (${SIGN_IDENTITY})..."
    # Sign inside-out: nested bundles/frameworks/libraries first, then executable, then .app bundle.
    # No dangerous entitlements (never allow-dyld-environment-variables or disable-library-validation).
    while IFS= read -r -d '' nested_item; do
        codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${nested_item}"
    done < <(find "${CONTENTS_DIR}" -maxdepth 3 \( -name "*.dylib" -o -name "*.framework" -o -name "*.xpc" -o -name "*.bundle" \) -print0)

    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${EXECUTABLE_DST}"
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${OUTPUT_APP}"
fi

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "${OUTPUT_APP}"

echo ""
echo "Bundled successfully: ${OUTPUT_APP}"
echo "  Bundle ID:     dev.openlearningnotes.app"
echo "  Version:       ${APP_VERSION} (${BUILD_NUMBER})"
echo "  Configuration: ${CONFIGURATION}"
echo "  Signing:       $( [[ "${SIGN_IDENTITY}" == "-" ]] && echo "ad-hoc (-)" || echo "Hardened Runtime (${SIGN_IDENTITY})" )"
echo "  Launch:        open \"${OUTPUT_APP}\""
