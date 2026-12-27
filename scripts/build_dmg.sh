#!/usr/bin/env bash
set -euo pipefail

CONFIGURATION="release"
SKIP_BUILD=0
AUTO_OPEN=1
OPEN_ONLY=0
APP_VERSION=""
DMG_NAME="MLXStation.dmg"
CODESIGN_ID="${CODESIGN_IDENTITY:--}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug)
            CONFIGURATION="debug"
            shift
            ;;
        --release)
            CONFIGURATION="release"
            shift
            ;;
        --skip-build)
            SKIP_BUILD=1
            shift
            ;;
        --no-open)
            AUTO_OPEN=0
            shift
            ;;
        --open)
            AUTO_OPEN=1
            shift
            ;;
        --open-only)
            OPEN_ONLY=1
            shift
            ;;
        --version)
            if [[ $# -lt 2 ]]; then
                echo "Error: --version requires a value (e.g. 1.0.0)"
                exit 1
            fi
            APP_VERSION="$2"
            shift 2
            ;;
        --output-name)
            if [[ $# -lt 2 ]]; then
                echo "Error: --output-name requires a filename (e.g. MLXStation-1.0.0-arm64.dmg)"
                exit 1
            fi
            DMG_NAME="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [options]"
            echo "Options:"
            echo "  --debug                Build in debug configuration"
            echo "  --release              Build in release configuration (default)"
            echo "  --skip-build           Skip compilation and package existing binaries"
            echo "  --no-open              Do not automatically open/mount the DMG after creation"
            echo "  --open                 Open/mount the DMG after creation (default)"
            echo "  --open-only            Open/mount existing DMG without rebuilding"
            echo "  --version <X.Y.Z>      Override CFBundleShortVersionString in packaged Info.plist"
            echo "  --output-name <name>   DMG output filename inside dist/ (default: MLXStation.dmg)"
            echo "  -h, --help             Show this help message"
            echo ""
            echo "Environment variables:"
            echo "  CODESIGN_IDENTITY      Code signing identity (default: '-' for ad-hoc signing)"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

# Validate output filename to prevent path traversal
if [[ "${DMG_NAME}" == *"/"* || "${DMG_NAME}" == *".."* || "${DMG_NAME}" != *.dmg ]]; then
    echo "Error: --output-name must be a plain filename ending in .dmg (got: ${DMG_NAME})"
    exit 1
fi

# Validate optional SemVer version string
if [[ -n "${APP_VERSION}" ]]; then
    if [[ ! "${APP_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
        echo "Error: --version must follow SemVer format X.Y.Z or X.Y.Z-prerelease (got: ${APP_VERSION})"
        exit 1
    fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

DIST_DIR="${ROOT_DIR}/dist"
DMG_OUTPUT="${DIST_DIR}/${DMG_NAME}"
SHA_OUTPUT="${DMG_OUTPUT}.sha256"

eject_volume() {
    local target="$1"
    diskutil eject "${target}" >/dev/null 2>&1 \
        || diskutil eject force "${target}" >/dev/null 2>&1 \
        || hdiutil detach "${target}" -force >/dev/null 2>&1 \
        || true
}

if [[ ${OPEN_ONLY} -eq 1 ]]; then
    if [[ ! -f "${DMG_OUTPUT}" ]]; then
        echo "Error: DMG file not found at ${DMG_OUTPUT}. Build it first without --open-only."
        exit 1
    fi
    echo "==> Opening and mounting existing DMG image..."
    if [[ -d "/Volumes/MLX Station" ]]; then
        eject_volume "/Volumes/MLX Station"
    fi
    open "${DMG_OUTPUT}"
    echo "==> DMG mounted and opened in Finder."
    exit 0
fi

TEMP_WORK_DIR=""
TEMP_MOUNT=""

cleanup() {
    if [[ -n "${TEMP_MOUNT}" ]] && mount | grep -Fq "on ${TEMP_MOUNT} "; then
        eject_volume "${TEMP_MOUNT}"
    fi
    if [[ -n "${TEMP_WORK_DIR}" && -d "${TEMP_WORK_DIR}" ]]; then
        if [[ -z "${TEMP_MOUNT}" ]] || ! mount | grep -Fq "on ${TEMP_MOUNT} "; then
            rm -rf "${TEMP_WORK_DIR}"
        fi
    fi
}
trap cleanup EXIT

if [[ "${CONFIGURATION}" == "release" ]]; then
    SWIFT_CONFIG_FLAG="-c release"
else
    SWIFT_CONFIG_FLAG=""
fi

if [[ ${SKIP_BUILD} -eq 0 ]]; then
    echo "==> Building target in ${CONFIGURATION} mode..."
    mkdir -p /tmp/clang-cache
    env CLANG_MODULE_CACHE_PATH=/tmp/clang-cache swift build ${SWIFT_CONFIG_FLAG}
fi

BIN_DIR="$(env CLANG_MODULE_CACHE_PATH=/tmp/clang-cache swift build ${SWIFT_CONFIG_FLAG} --show-bin-path 2>/dev/null | tail -n 1)"

if [[ -z "${BIN_DIR}" || ! -f "${BIN_DIR}/MLXStation" ]]; then
    echo "Error: Application binary not found in ${BIN_DIR:-<empty>}"
    exit 1
fi

RESOURCES_DIR="${ROOT_DIR}/Sources/MLXStationApp/Resources"
ICNS_FILE="${RESOURCES_DIR}/AppIcon.icns"
ICON_PNG="${RESOURCES_DIR}/AppIcon.png"

if [[ ! -f "${ICNS_FILE}" ]]; then
    echo "==> Generating application icon..."
    python3 "${SCRIPT_DIR}/generate_app_icon.py" "${ICON_PNG}" "${ICNS_FILE}"
fi

BUILD_OUT_DIR="${ROOT_DIR}/build"
APP_NAME="MLXStation.app"
APP_BUNDLE="${BUILD_OUT_DIR}/${APP_NAME}"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
APP_RESOURCES_DIR="${CONTENTS_DIR}/Resources"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"

echo "==> Creating macOS application bundle structure..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${APP_RESOURCES_DIR}" "${FRAMEWORKS_DIR}"

echo "==> Copying executables from ${BIN_DIR}..."
cp "${BIN_DIR}/MLXStation" "${MACOS_DIR}/MLXStation"
chmod +x "${MACOS_DIR}/MLXStation"

if [[ -f "${BIN_DIR}/mlxctl" ]]; then
    cp "${BIN_DIR}/mlxctl" "${MACOS_DIR}/mlxctl"
    chmod +x "${MACOS_DIR}/mlxctl"
fi

echo "==> Writing Info.plist and PkgInfo..."
if [[ -f "${SCRIPT_DIR}/Info.plist" ]]; then
    cp "${SCRIPT_DIR}/Info.plist" "${CONTENTS_DIR}/Info.plist"
elif [[ -f "${RESOURCES_DIR}/Info.plist" ]]; then
    cp "${RESOURCES_DIR}/Info.plist" "${CONTENTS_DIR}/Info.plist"
else
    cat << 'EOF' > "${CONTENTS_DIR}/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>MLX Station</string>
    <key>CFBundleExecutable</key>
    <string>MLXStation</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.arturkowynia.mlxstation</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MLXStation</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Artur Kowynia. All rights reserved.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSRequiresAquaSystemAppearance</key>
    <false/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF
fi

if [[ -n "${APP_VERSION}" ]]; then
    echo "==> Setting packaged CFBundleShortVersionString to ${APP_VERSION}..."
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION}" "${CONTENTS_DIR}/Info.plist"
fi

printf "APPL????" > "${CONTENTS_DIR}/PkgInfo"

echo "==> Copying resources and bundles..."
if [[ -f "${ICNS_FILE}" ]]; then
    cp "${ICNS_FILE}" "${APP_RESOURCES_DIR}/AppIcon.icns"
fi

if [[ -f "${ROOT_DIR}/Sources/PythonRuntime/runner.py" ]]; then
    echo "==> Copying Python runtime runner script..."
    cp "${ROOT_DIR}/Sources/PythonRuntime/runner.py" "${APP_RESOURCES_DIR}/runner.py"
    chmod +x "${APP_RESOURCES_DIR}/runner.py"
    if [[ -f "${ROOT_DIR}/Sources/PythonRuntime/requirements.txt" ]]; then
        cp "${ROOT_DIR}/Sources/PythonRuntime/requirements.txt" "${APP_RESOURCES_DIR}/requirements.txt"
    fi
fi

for lproj in "${RESOURCES_DIR}"/*.lproj; do
    if [[ -d "${lproj}" ]]; then
        cp -R "${lproj}" "${APP_RESOURCES_DIR}/"
    fi
done

for bundle in "${BIN_DIR}"/*.bundle; do
    if [[ -d "${bundle}" ]]; then
        cp -R "${bundle}" "${APP_RESOURCES_DIR}/"
    fi
done

echo "==> Bundling Swift compatibility frameworks..."
COMPAT_SPAN="$(find /Library/Developer/CommandLineTools /Applications/Xcode.app -name "libswiftCompatibilitySpan.dylib" 2>/dev/null | grep "macosx" | head -n 1 || true)"
if [[ -n "${COMPAT_SPAN}" && -f "${COMPAT_SPAN}" ]]; then
    cp "${COMPAT_SPAN}" "${FRAMEWORKS_DIR}/"
fi

install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_DIR}/MLXStation" 2>/dev/null || true
if [[ -f "${MACOS_DIR}/mlxctl" ]]; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_DIR}/mlxctl" 2>/dev/null || true
fi

CODESIGN_APP_ARGS=(--force --deep --sign "${CODESIGN_ID}")
CODESIGN_DMG_ARGS=(--force --sign "${CODESIGN_ID}")
if [[ "${CODESIGN_ID}" != "-" ]]; then
    CODESIGN_APP_ARGS+=(--options runtime --timestamp)
    CODESIGN_DMG_ARGS+=(--timestamp)
    echo "==> Signing application bundle with identity: ${CODESIGN_ID}..."
else
    echo "==> Signing application bundle (ad-hoc)..."
fi

codesign "${CODESIGN_APP_ARGS[@]}" "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "==> Preparing DMG staging environment..."
rm -rf "${DIST_DIR}"
mkdir -p "${DIST_DIR}"

TEMP_WORK_DIR="$(mktemp -d "${DIST_DIR}/.dmg_work.XXXXXX")"
rm -f "${DMG_OUTPUT}" "${SHA_OUTPUT}"

APP_SIZE_KB="$(du -sk "${APP_BUNDLE}" | awk '{print $1}')"
IMG_SIZE_MB="$(( (APP_SIZE_KB * 3 / 2) / 1024 + 64 ))"
if [[ ${IMG_SIZE_MB} -lt 200 ]]; then
    IMG_SIZE_MB=200
fi

USE_DISKUTIL_IMAGE=0
if diskutil image list >/dev/null 2>&1 || (diskutil image 2>&1 | grep -qi "create"); then
    USE_DISKUTIL_IMAGE=1
fi

echo "==> Creating DMG disk image (${IMG_SIZE_MB} MiB workspace)..."
if [[ ${USE_DISKUTIL_IMAGE} -eq 1 ]]; then
    TEMP_RW_DMG="${TEMP_WORK_DIR}/MLXStation-rw.dmg"
    TEMP_MOUNT="${TEMP_WORK_DIR}/mount"

    diskutil image create blank \
        --format RAW \
        --size "${IMG_SIZE_MB}MiB" \
        --volumeName "MLX Station" \
        -fs APFS \
        "${TEMP_RW_DMG}" >/dev/null

    diskutil image attach \
        --nobrowse \
        --mountPoint "${TEMP_MOUNT}" \
        "${TEMP_RW_DMG}" >/dev/null

    cp -RP "${APP_BUNDLE}" "${TEMP_MOUNT}/"
    ln -s /Applications "${TEMP_MOUNT}/Applications"
    find "${TEMP_MOUNT}" -maxdepth 2 -name ".DS_Store" -delete 2>/dev/null || true
    sync

    diskutil eject "${TEMP_MOUNT}" >/dev/null 2>&1 \
        || diskutil eject force "${TEMP_MOUNT}" >/dev/null 2>&1 \
        || hdiutil detach "${TEMP_MOUNT}" -force >/dev/null
    TEMP_MOUNT=""

    diskutil image resize --size min "${TEMP_RW_DMG}" >/dev/null 2>&1 || true

    diskutil image create from \
        --format UDZO \
        "${TEMP_RW_DMG}" \
        "${DMG_OUTPUT}" >/dev/null
else
    DMG_STAGING="${TEMP_WORK_DIR}/staging"
    mkdir -p "${DMG_STAGING}"
    cp -RP "${APP_BUNDLE}" "${DMG_STAGING}/"
    ln -s /Applications "${DMG_STAGING}/Applications"

    hdiutil create \
        -size "${IMG_SIZE_MB}m" \
        -volname "MLX Station" \
        -srcfolder "${DMG_STAGING}" \
        -ov \
        -format UDZO \
        "${DMG_OUTPUT}"
fi

echo "==> Signing DMG..."
codesign "${CODESIGN_DMG_ARGS[@]}" "${DMG_OUTPUT}"
codesign --verify "${DMG_OUTPUT}"

cleanup
TEMP_WORK_DIR=""

echo "==> Verifying DMG..."
if [[ ${USE_DISKUTIL_IMAGE} -eq 1 ]]; then
    diskutil image info "${DMG_OUTPUT}" >/dev/null
else
    hdiutil imageinfo "${DMG_OUTPUT}" >/dev/null
fi

echo "==> Generating SHA-256 checksum..."
(cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256" && shasum -a 256 -c "${DMG_NAME}.sha256")

echo "=========================================================="
echo " Packaging completed successfully!"
echo " DMG file created:   ${DMG_OUTPUT}"
echo " SHA-256 checksum:   ${SHA_OUTPUT}"
echo " App bundle created: ${APP_BUNDLE}"
echo "=========================================================="

if [[ ${AUTO_OPEN} -eq 1 ]]; then
    echo "==> Opening and mounting DMG in Finder..."
    if [[ -d "/Volumes/MLX Station" ]]; then
        eject_volume "/Volumes/MLX Station"
    fi
    open "${DMG_OUTPUT}"
    echo "==> DMG mounted and opened."
fi
