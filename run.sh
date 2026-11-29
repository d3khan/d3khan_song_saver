#!/usr/bin/env bash
# run.sh — build (only what changed) + launch with software-rendering fallback
set -uo pipefail
cd "$(dirname "$0")" || exit 1

# --- the three vars that stop the white screen / garbled glyphs on old GPUs ---
export WEBKIT_DISABLE_DMABUF_RENDERER=1
export WEBKIT_DISABLE_COMPOSITING_MODE=1
export LIBGL_ALWAYS_SOFTWARE=1

BIN=src-tauri/binaries/downloader-x86_64-unknown-linux-gnu
SRC=src-tauri/python/downloader.py

# rebuild sidecar ONLY if the python is newer than the binary (saves your time/bandwidth)
if [ ! -f "$BIN" ] || [ "$SRC" -nt "$BIN" ]; then
  echo "rebuilding downloader sidecar (python changed or missing)…"
  COLLECT="--collect-all ytmusicapi --collect-all yt_dlp"
  python -c "import yt_dlp_ejs" 2>/dev/null && COLLECT="$COLLECT --collect-all yt_dlp_ejs"
  pyinstaller --onefile --noupx --clean --name downloader $COLLECT "$SRC" || exit 1
  mkdir -p src-tauri/binaries
  mv -f dist/downloader "$BIN"
  chmod +x "$BIN"
  rm -rf build dist __pycache__
else
  echo "sidecar up to date, skipping pyinstaller"
fi

echo "launching (software rendering on)… this is the one Rust compile"
cargo tauri dev