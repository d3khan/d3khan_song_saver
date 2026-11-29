#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")" || exit 1
if [ -d "venv" ]; then echo "🐍 activating venv..."; source venv/bin/activate; else echo "⚠️  no venv found"; fi
export WEBKIT_DISABLE_DMABUF_RENDERER=1
export WEBKIT_DISABLE_COMPOSITING_MODE=1
export LIBGL_ALWAYS_SOFTWARE=1
BIN_DIR=src-tauri/binaries
PY_DIR=src-tauri/python
TRIPLE=x86_64-unknown-linux-gnu
mkdir -p "$BIN_DIR"
build_sidecar() {
  local name="$1"
  local src="$PY_DIR/${name}.py"
  local bin="$BIN_DIR/${name}-${TRIPLE}"
  if [ ! -f "$bin" ] || [ "$src" -nt "$bin" ]; then
    echo "🔨 rebuilding ${name} sidecar..."
    local COLLECT="--collect-all ytmusicapi --collect-all yt_dlp"
    python -c "import yt_dlp_ejs" 2>/dev/null && COLLECT="$COLLECT --collect-all yt_dlp_ejs"
    pyinstaller --onefile --noupx --clean --name "$name" $COLLECT "$src" || { echo "❌ $name build failed"; exit 1; }
    mv -f "dist/${name}" "$bin"
    chmod +x "$bin"
    rm -rf build dist __pycache__
  else
    echo "   – ${name} up to date, skipping"
  fi
}
build_sidecar searcher
build_sidecar downloader
echo "launching (software rendering on)…"
cargo tauri dev
