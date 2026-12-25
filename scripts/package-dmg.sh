#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
VERSION=""
OUT_DIR="${REPO_ROOT}/dist/release"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2:-}"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    *)
      echo "usage: $0 [--version <semver>] [--out-dir <dir>]" >&2
      exit 1
      ;;
  esac
done

cd "${REPO_ROOT}"

if [[ -z "${VERSION}" ]]; then
  VERSION="$(node scripts/release-version.mjs --current)"
fi
VERSION="${VERSION#v}"

mkdir -p "${OUT_DIR}"
OUT_DIR="$(CDPATH='' cd -- "${OUT_DIR}" && pwd)"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/rubric-package.XXXXXX")"
DERIVED_DATA="${TMP_ROOT}/DerivedData"
STAGE_DIR="${TMP_ROOT}/stage"
trap 'rm -rf "${TMP_ROOT}"' EXIT

echo "[package-dmg] Syncing web bundle..."
./scripts/sync-web-bundle.sh

echo "[package-dmg] Building Rubric.app (${VERSION}, Release, arm64)..."
xcodebuild \
  -project apps/apple/Rubric.xcodeproj \
  -scheme Rubric \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${DERIVED_DATA}" \
  build

APP_PATH="${DERIVED_DATA}/Build/Products/Release/Rubric.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "[package-dmg] Error: expected ${APP_PATH} to exist." >&2
  exit 1
fi

if [[ ! -f "${APP_PATH}/Contents/Resources/web-bundle/index.html" ]]; then
  echo "[package-dmg] Error: web-bundle/index.html missing inside ${APP_PATH}." >&2
  exit 1
fi

if [[ ! -d "${APP_PATH}/Contents/Resources/web-bundle/_next/static" ]]; then
  echo "[package-dmg] Error: web-bundle/_next/static missing inside ${APP_PATH}." >&2
  exit 1
fi

PLIST_VERSION="$(defaults read "${APP_PATH}/Contents/Info.plist" CFBundleShortVersionString)"
if [[ "${PLIST_VERSION}" != "${VERSION}" ]]; then
  echo "[package-dmg] Error: app CFBundleShortVersionString is '${PLIST_VERSION}', expected '${VERSION}'." >&2
  exit 1
fi

echo "[package-dmg] Verifying code signature..."
codesign --verify --deep --strict "${APP_PATH}"

mkdir -p "${STAGE_DIR}"
ditto "${APP_PATH}" "${STAGE_DIR}/Rubric.app"
ln -s /Applications "${STAGE_DIR}/Applications"

DMG_NAME="Rubric_${VERSION}_arm64.dmg"
DMG_PATH="${OUT_DIR}/${DMG_NAME}"
rm -f "${DMG_PATH}"

created=0
if diskutil image create from -h >/dev/null 2>&1; then
  echo "[package-dmg] Creating ${DMG_PATH} with diskutil image..."
  for attempt in 1 2 3; do
    rm -f "${DMG_PATH}"
    if diskutil image create from \
      --format UDZO \
      --volumeName "Rubric" \
      "${STAGE_DIR}" \
      "${DMG_PATH}"; then
      created=1
      break
    fi
    echo "[package-dmg] diskutil attempt ${attempt} failed; retrying in 3s..." >&2
    sleep 3
  done
else
  echo "[package-dmg] Creating ${DMG_PATH} with hdiutil..."
  for attempt in 1 2 3; do
    if hdiutil create \
      -volname "Rubric" \
      -srcfolder "${STAGE_DIR}" \
      -ov \
      -format UDZO \
      "${DMG_PATH}"; then
      created=1
      break
    fi
    echo "[package-dmg] hdiutil attempt ${attempt} failed; retrying in 3s..." >&2
    sleep 3
  done
fi

if [[ "${created}" -ne 1 ]]; then
  echo "[package-dmg] Error: failed to create ${DMG_PATH} after 3 attempts." >&2
  exit 1
fi

(cd "${OUT_DIR}" && shasum -a 256 "${DMG_NAME}" > SHA256SUMS.txt)

echo "[package-dmg] Built ${DMG_PATH}"
cat "${OUT_DIR}/SHA256SUMS.txt"
