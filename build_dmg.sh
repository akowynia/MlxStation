#!/usr/bin/env bash
set -euo pipefail

# MLX Station - Unified DMG Build & Launch Script
# Builds the macOS application bundle, creates a signed DMG installer,
# and automatically mounts and displays the DMG volume in Finder.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_SCRIPT="${SCRIPT_DIR}/scripts/build_dmg.sh"

if [[ ! -f "${TARGET_SCRIPT}" ]]; then
    echo "Error: Sub-script not found at ${TARGET_SCRIPT}"
    exit 1
fi

chmod +x "${TARGET_SCRIPT}"
exec "${TARGET_SCRIPT}" "$@"

