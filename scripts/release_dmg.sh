#!/usr/bin/env bash
set -euo pipefail

# MLX Station - GitHub CLI DMG Release Script
# Builds the macOS arm64 DMG installer, verifies its SHA-256 checksum,
# and publishes a GitHub Release using the GitHub CLI (gh).

DRAFT=0
PRERELEASE=0
SKIP_TESTS=0
DRY_RUN=0
NOTES_FILE=""
REPO=""
TAG=""

usage() {
    echo "Usage: $0 <tag> [options]"
    echo ""
    echo "Arguments:"
    echo "  <tag>                  Release tag in SemVer format (e.g. v1.0.0 or v1.0.0-beta.1)"
    echo ""
    echo "Options:"
    echo "  --draft                Create the GitHub Release as a draft"
    echo "  --prerelease           Mark the GitHub Release as a pre-release"
    echo "  --skip-tests           Skip running 'swift test' before packaging"
    echo "  --dry-run              Build/verify artifact and print gh command without publishing"
    echo "  --notes-file <file>    Path to a Markdown file with custom release notes"
    echo "  --repo <owner/repo>    Target GitHub repository (defaults to current git remote)"
    echo "  -h, --help             Show this help message"
}

if [[ $# -eq 0 ]]; then
    usage
    exit 1
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --draft)
            DRAFT=1
            shift
            ;;
        --prerelease)
            PRERELEASE=1
            shift
            ;;
        --skip-tests)
            SKIP_TESTS=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --notes-file)
            if [[ $# -lt 2 ]]; then
                echo "Error: --notes-file requires a file path"
                exit 1
            fi
            NOTES_FILE="$2"
            shift 2
            ;;
        --repo)
            if [[ $# -lt 2 ]]; then
                echo "Error: --repo requires owner/repo"
                exit 1
            fi
            REPO="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            echo "Unknown option: $1"
            usage
            exit 1
            ;;
        *)
            if [[ -z "${TAG}" ]]; then
                TAG="$1"
                shift
            else
                echo "Error: Unexpected extra argument: $1"
                usage
                exit 1
            fi
            ;;
    esac
done

if [[ -z "${TAG}" ]]; then
    echo "Error: Release tag is required (e.g. v1.0.0)"
    usage
    exit 1
fi

if [[ ! "${TAG}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    echo "Error: Tag must match ^vX.Y.Z(-prerelease)?$ (got: ${TAG})"
    exit 1
fi

if [[ -n "${NOTES_FILE}" && ! -f "${NOTES_FILE}" ]]; then
    echo "Error: Notes file not found: ${NOTES_FILE}"
    exit 1
fi

if [[ -n "${REPO}" && ! "${REPO}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    echo "Error: Invalid --repo value (expected owner/repo, got: ${REPO})"
    exit 1
fi

VERSION="${TAG#v}"
DMG_NAME="MLXStation-${VERSION}-arm64.dmg"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

DIST_DIR="${ROOT_DIR}/dist"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
SHA_PATH="${DMG_PATH}.sha256"

# Check GitHub CLI availability and auth
if ! command -v gh >/dev/null 2>&1; then
    echo "Error: GitHub CLI ('gh') is not installed. Install with: brew install gh"
    exit 1
fi

if [[ ${DRY_RUN} -eq 1 ]]; then
    if ! gh auth status >/dev/null 2>&1; then
        echo "Warning: 'gh' is not authenticated or offline (continuing because --dry-run is set)."
    fi
else
    if ! gh auth status >/dev/null 2>&1; then
        echo "Error: GitHub CLI is not authenticated. Run: gh auth login"
        exit 1
    fi
    if [[ -n "$(git status --porcelain)" ]]; then
        echo "Error: Working tree is not clean. Commit or stash changes before creating a release."
        exit 1
    fi
fi

# Run test suite unless skipped
if [[ ${SKIP_TESTS} -eq 0 ]]; then
    echo "==> Running test suite (swift test)..."
    mkdir -p /tmp/clang-cache
    env CLANG_MODULE_CACHE_PATH=/tmp/clang-cache swift test
else
    echo "==> Skipping tests (--skip-tests)."
fi

# Build and package DMG
echo "==> Building DMG for version ${VERSION} (${DMG_NAME})..."
"${SCRIPT_DIR}/build_dmg.sh" \
    --release \
    --no-open \
    --version "${VERSION}" \
    --output-name "${DMG_NAME}"

# Verify artifacts and checksum
if [[ ! -f "${DMG_PATH}" || ! -f "${SHA_PATH}" ]]; then
    echo "Error: Expected release artifacts missing in ${DIST_DIR}"
    exit 1
fi

echo "==> Verifying SHA-256 checksum..."
(cd "${DIST_DIR}" && shasum -a 256 -c "${DMG_NAME}.sha256")
CHECKSUM_VALUE="$(awk '{print $1}' "${SHA_PATH}")"

GH_CMD=(gh release create "${TAG}" "${DMG_PATH}" "${SHA_PATH}" --title "MLX Station ${TAG}")
if [[ -n "${REPO}" ]]; then
    GH_CMD+=(--repo "${REPO}")
fi
if [[ ${DRAFT} -eq 1 ]]; then
    GH_CMD+=(--draft)
fi
if [[ ${PRERELEASE} -eq 1 ]]; then
    GH_CMD+=(--prerelease)
fi
if [[ -n "${NOTES_FILE}" ]]; then
    GH_CMD+=(--notes-file "${NOTES_FILE}")
else
    GH_CMD+=(--generate-notes)
fi

if [[ ${DRY_RUN} -eq 1 ]]; then
    echo ""
    echo "=========================================================="
    echo " DRY RUN COMPLETE — No tag or release was created."
    echo " Tag:      ${TAG}"
    echo " Artifact: ${DMG_PATH}"
    echo " SHA-256:  ${CHECKSUM_VALUE}"
    echo " Command:"
    printf "   %q" "${GH_CMD[@]}"
    echo ""
    echo "=========================================================="
    exit 0
fi

# Create and push git tag if missing
if ! git rev-parse "${TAG}" >/dev/null 2>&1; then
    echo "==> Creating annotated git tag ${TAG}..."
    git tag -a "${TAG}" -m "Release ${TAG}"
fi

if [[ -z "${REPO}" ]]; then
    echo "==> Pushing tag ${TAG} to origin..."
    git push origin "${TAG}"
fi

# Check if release already exists for idempotent behavior
GH_VIEW_ARGS=(gh release view "${TAG}")
if [[ -n "${REPO}" ]]; then
    GH_VIEW_ARGS+=(--repo "${REPO}")
fi

if "${GH_VIEW_ARGS[@]}" >/dev/null 2>&1; then
    echo "==> Release ${TAG} already exists; uploading updated assets..."
    GH_UPLOAD_ARGS=(gh release upload "${TAG}" "${DMG_PATH}" "${SHA_PATH}" --clobber)
    if [[ -n "${REPO}" ]]; then
        GH_UPLOAD_ARGS+=(--repo "${REPO}")
    fi
    "${GH_UPLOAD_ARGS[@]}"
else
    echo "==> Creating GitHub Release ${TAG}..."
    "${GH_CMD[@]}"
fi

echo "==> Release ${TAG} published successfully!"
