#!/usr/bin/env bash
#
# build-control-ui.sh — build the WebRTC control SPA (../unitree_ui) and copy the
# result into this repo so webapp.py can serve it under the /control-ui/ URL prefix.
#
# The SPA is built with a RELATIVE base (--base=./) so its index.html references
# assets as ./assets/... and works when served from /control-ui/ instead of /.
# We pass base on the command line only — unitree_ui's committed vite.config.ts is
# never modified.
#
# Idempotent: re-running rebuilds and replaces the copied files cleanly.
set -euo pipefail

# Resolve paths relative to this script, not the caller's cwd.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FWTOOLS_REPO="$(cd "${SCRIPT_DIR}/.." && pwd)"
UI_SRC="${UNITREE_UI_DIR:-$(cd "${FWTOOLS_REPO}/.." && pwd)/unitree_ui}"
DEST="${FWTOOLS_REPO}/assets/web/control-ui"

echo "==> build-control-ui"
echo "    control UI source : ${UI_SRC}"
echo "    destination       : ${DEST}"

if [ ! -d "${UI_SRC}" ]; then
  echo "ERROR: control UI source not found at ${UI_SRC}" >&2
  echo "       set UNITREE_UI_DIR to its path and retry." >&2
  exit 1
fi

cd "${UI_SRC}"

# 1. Install dependencies only when needed (node_modules missing or lockfile newer).
if [ ! -d node_modules ] || [ package-lock.json -nt node_modules ]; then
  echo "==> installing npm dependencies"
  if [ -f package-lock.json ]; then
    npm ci
  else
    npm install
  fi
else
  echo "==> npm dependencies already present (skipping install)"
fi

# 2. Build with a relative base so assets resolve under /control-ui/.
#    'npm run build' is 'tsc && vite build'; we run them so base stays on the CLI.
echo "==> type-checking (tsc)"
npx tsc

echo "==> vite build (base=./)"
npx vite build --base=./

if [ ! -f dist/index.html ]; then
  echo "ERROR: vite build did not produce dist/index.html" >&2
  exit 1
fi

# 3. Clean the destination and copy the fresh build in.
echo "==> copying dist -> control-ui (clean)"
rm -rf "${DEST}"
mkdir -p "${DEST}"
cp -a dist/. "${DEST}/"

echo "==> done"
echo "    copied $(find "${DEST}" -type f | wc -l) files into ${DEST}"
echo "    served by webapp.py at /control-ui/"
