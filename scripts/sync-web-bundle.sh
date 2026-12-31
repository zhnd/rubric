#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
OUT_DIR="${REPO_ROOT}/apps/agent-web/out"
DEST_DIR="${REPO_ROOT}/apps/apple/RubricResources/web-bundle"

cd "${REPO_ROOT}"

echo "[sync-web-bundle] Building @rubric/bridge-schema and agent-web..."
pnpm --filter @rubric/bridge-schema build
pnpm --filter agent-web build

if [[ ! -f "${OUT_DIR}/index.html" ]]; then
  echo "[sync-web-bundle] Error: expected ${OUT_DIR}/index.html after static export." >&2
  exit 1
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rubric-web-bundle.XXXXXX")"
trap 'rm -rf "${STAGING_DIR}"' EXIT

cp -R "${OUT_DIR}/." "${STAGING_DIR}/"
touch "${STAGING_DIR}/.gitkeep"

if [[ ! -f "${STAGING_DIR}/index.html" ]]; then
  echo "[sync-web-bundle] Error: staged index.html missing." >&2
  exit 1
fi

if [[ ! -d "${STAGING_DIR}/_next/static" ]]; then
  echo "[sync-web-bundle] Error: staged _next/static missing." >&2
  exit 1
fi

WOFF2_COUNT="$(find "${STAGING_DIR}" -type f -name '*.woff2' | wc -l | tr -d ' ')"
if [[ "${WOFF2_COUNT}" -eq 0 ]]; then
  echo "[sync-web-bundle] Error: expected KaTeX .woff2 font assets in static bundle, found 0." >&2
  exit 1
fi

mkdir -p "${DEST_DIR}"
find "${DEST_DIR}" -mindepth 1 -maxdepth 1 ! -name '.gitkeep' -exec rm -rf {} +
cp -R "${STAGING_DIR}/." "${DEST_DIR}/"
touch "${DEST_DIR}/.gitkeep"

FILE_COUNT="$(find "${DEST_DIR}" -type f ! -name '.gitkeep' | wc -l | tr -d ' ')"

echo "[sync-web-bundle] Synced ${FILE_COUNT} files into ${DEST_DIR}"
echo "[sync-web-bundle] Verified: index.html=present, _next/static=present, woff2_fonts=${WOFF2_COUNT}"
