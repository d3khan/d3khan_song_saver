#!/usr/bin/env bash
set -uo pipefail

# Ensure we are in the repo root
cd "$(dirname "$0")" || exit 1

echo "🐍 Setting up environment..."
if [ -d "venv" ]; then
  echo "   Activating venv..."
  source venv/bin/activate
else
  echo "⚠️  No venv found. Using system Python. (Consider creating one: python3 -m venv venv)"
fi

# WebKitGTK software rendering workarounds for Intel GMA 4500MHD
export WEBKIT_DISABLE_DMABUF_RENDERER=1
export WEBKIT_DISABLE_COMPOSITING_MODE=1
export LIBGL_ALWAYS_SOFTWARE=1

BIN_DIR="src-tauri/binaries"
PY_DIR="src-tauri/python"
TRIPLE="x86_64-unknown-linux-gnu"

mkdir -p "$BIN_DIR"

build_sidecar() {
  local name="$1"
  local src="$PY_DIR/${name}.py"
  local bin="$BIN_DIR/${name}-${TRIPLE}"
  
  if [ ! -f "$bin" ] || [ "$src" -nt "$bin" ]; then
    echo "🔨 Rebuilding ${name} sidecar..."
    local COLLECT="--collect-all ytmusicapi --collect-all yt_dlp"
    python -c "import yt_dlp_ejs" 2>/dev/null && COLLECT="$COLLECT --collect-all yt_dlp_ejs"
    
    if pyinstaller --onefile --noupx --clean --name "$name" $COLLECT "$src"; then
      mv -f "dist/${name}" "$bin"
      chmod +x "$bin"
      rm -rf build dist __pycache__
      echo "   ✅ ${name} built successfully."
    else
      echo "❌ ${name} build failed. Check Python dependencies."
      exit 1
    fi
  else
    echo "   ⏭️  ${name} up to date, skipping build."
  fi
}

echo "🔍 Checking sidecars..."
build_sidecar "searcher"
build_sidecar "downloader"

echo "🚀 Launching Tauri dev server (software rendering enabled)…"
cargo tauri dev
