#!/usr/bin/env zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
APP_NAME="WhisperKey"
BUILD_DIR="${SCRIPT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
BINARY_PATH="${MACOS_DIR}/${APP_NAME}"
INSTALL_DIR="${HOME}/Applications"

OPT_FLAG="-O"
DO_INSTALL=0
DO_RUN=0
DO_CLEAN=0

for arg in "$@"; do
    case "$arg" in
        --debug)
            OPT_FLAG="-Onone"
            ;;
        --release)
            OPT_FLAG="-O"
            ;;
        --install)
            DO_INSTALL=1
            ;;
        --run)
            DO_RUN=1
            ;;
        --clean)
            DO_CLEAN=1
            ;;
        -h|--help)
            cat <<'EOF'
Usage: zsh build.sh [options]

Options:
  --release   Compile with optimizations (default)
  --debug     Compile without optimizations
  --install   Copy built WhisperKey.app to ~/Applications/WhisperKey.app
  --run       Launch WhisperKey.app after building
  --clean     Remove build/ before compiling
  -h, --help  Show this help message
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

if [[ "$DO_CLEAN" -eq 1 ]]; then
    rm -rf "${BUILD_DIR}"
fi

ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macosx14.0"
SDK_PATH="$(xcrun --show-sdk-path)"

echo "==> Building ${APP_NAME} (${TARGET}, ${OPT_FLAG})..."

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

SWIFT_SOURCES=(
    "${SCRIPT_DIR}/Sources/SettingsStore.swift"
    "${SCRIPT_DIR}/Sources/TextInjector.swift"
    "${SCRIPT_DIR}/Sources/HotkeyManager.swift"
    "${SCRIPT_DIR}/Sources/AudioTranscriber.swift"
    "${SCRIPT_DIR}/Sources/HUDPanel.swift"
    "${SCRIPT_DIR}/Sources/PopoverView.swift"
    "${SCRIPT_DIR}/Sources/WhisperKeyApp.swift"
)

swiftc \
    -swift-version 6 \
    -parse-as-library \
    -target "${TARGET}" \
    -sdk "${SDK_PATH}" \
    ${OPT_FLAG} \
    -framework AppKit \
    -framework SwiftUI \
    -framework AVFoundation \
    -framework Speech \
    -framework Carbon \
    -framework ApplicationServices \
    -framework UniformTypeIdentifiers \
    -o "${BINARY_PATH}" \
    "${SWIFT_SOURCES[@]}"

cp "${SCRIPT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
printf 'APPL????' > "${CONTENTS_DIR}/PkgInfo"

echo "==> Codesigning (ad-hoc)..."
codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1

BINARY_SIZE="$(du -sh "${BINARY_PATH}" | awk '{print $1}')"
echo "==> Built: ${APP_BUNDLE} (${BINARY_SIZE})"

if [[ "$DO_INSTALL" -eq 1 ]]; then
    mkdir -p "${INSTALL_DIR}"
    rm -rf "${INSTALL_DIR}/${APP_NAME}.app"
    cp -R "${APP_BUNDLE}" "${INSTALL_DIR}/${APP_NAME}.app"
    echo "==> Installed: ${INSTALL_DIR}/${APP_NAME}.app"
fi

if [[ "$DO_RUN" -eq 1 ]]; then
    if [[ "$DO_INSTALL" -eq 1 ]]; then
        open "${INSTALL_DIR}/${APP_NAME}.app"
    else
        open "${APP_BUNDLE}"
    fi
fi
