#!/usr/bin/env bash
# run.sh — build orchestrator for d3khan_song_saver
# Usage:
#   ./run.sh              build changed sidecars, then cargo tauri dev
#   ./run.sh --release    build changed sidecars, then tauri build (installers)
#   ./run.sh --audit      report only, build nothing
#   ./run.sh --force      rebuild both sidecars regardless of mtime
#   ./run.sh --help
# All logic lives in main(); no top-level exit, so pasting never kills the shell.
set -uo pipefail

main() {
  local MODE="dev" AUDIT_ONLY=0 FORCE=0
  case "${1:-}" in
    --help|-h) sed -n '2,10p' "$0"; return 0 ;;
    --audit)   AUDIT_ONLY=1 ;;
    --release) MODE="release" ;;
    --force)   FORCE=1 ;;
    "")        ;;
    *) echo "unknown option: $1 (try --help)"; return 1 ;;
  esac

  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd to script dir"; return 1; }
  [ -f package.json ]              || { echo "FATAL: not d3khan_song_saver (no package.json)"; return 1; }
  [ -f src-tauri/tauri.conf.json ] || { echo "FATAL: missing src-tauri/tauri.conf.json"; return 1; }

  local TRIPLE
  TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  [ -n "${TRIPLE:-}" ] || { echo "FATAL: rustc not installed"; return 1; }

  local BIN_DIR="src-tauri/binaries" PY_DIR="src-tauri/python"
  mkdir -p "$BIN_DIR"

  hdr() { printf '\n\033[1;34m── %s ──\033[0m\n' "$1"; }
  ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; }
  bad() { printf '  \033[31m✗\033[0m %s\n' "$1"; }
  wrn() { printf '  \033[33m!\033[0m %s\n' "$1"; }
  skp() { printf '  \033[36m·\033[0m %s\n' "$1"; }
  blt() { printf '  \033[32m▶\033[0m %s\n' "$1"; }

  # ---------- 1. Python env ----------
  hdr "1. Python environment"
  if [ -f venv/bin/activate ]; then
    # shellcheck disable=SC1091
    source venv/bin/activate && ok "venv activated"
  elif [ -n "${VIRTUAL_ENV:-}" ]; then
    ok "venv already active: $VIRTUAL_ENV"
  else
    wrn "no venv — using system Python"
  fi
  command -v python >/dev/null 2>&1 || { bad "python missing"; return 1; }
  ok "python: $(python --version 2>&1)"

  if python -m PyInstaller --version >/dev/null 2>&1; then
    ok "PyInstaller $(python -m PyInstaller --version 2>&1)"
  else
    bad "PyInstaller missing — pip install pyinstaller"; return 1
  fi

  # _cffi_backend: system cryptography hook explodes without it (see build log)
  if python -c "import _cffi_backend" >/dev/null 2>&1; then
    ok "_cffi_backend present"
  else
    wrn "_cffi_backend missing — installing cffi (small wheel)"
    if python -m pip install --user --disable-pip-version-check -q cffi >/dev/null 2>&1; then
      ok "cffi installed"
    else
      wrn "cffi install failed (offline?) — excluding cryptography from the freeze"
    fi
  fi

  # ---------- 2. Bundled binaries (informational, never fatal) ----------
  hdr "2. Bundled binaries"
  local p FF="" NODE=""
  for p in "$BIN_DIR/d3khan-ffmpeg-${TRIPLE}" "$BIN_DIR/d3khan-ffmpeg-${TRIPLE}.exe"; do
    [ -f "$p" ] && FF="$p" && break
  done
  [ -n "$FF" ] && ok "ffmpeg: $FF ($(du -h "$FF" | cut -f1))" || wrn "d3khan-ffmpeg missing (audio conversion will fail)"

  for p in "$BIN_DIR/d3khan-node-${TRIPLE}" "$BIN_DIR/d3khan-node-${TRIPLE}.exe"; do
    [ -f "$p" ] && NODE="$p" && break
  done
  [ -n "$NODE" ] && ok "node: $NODE ($(du -h "$NODE" | cut -f1))" || wrn "d3khan-node missing (PO tokens off — that's fine)"

  local POT="src-tauri/resources/pot-server/server/build/main.js"
  [ -f "$POT" ] && ok "bgutil script present" || skp "bgutil script absent (PO tokens disabled — normal)"

  # ---------- 3. Syntax check before any expensive work ----------
  hdr "3. Python syntax check"
  local py SYNTAX_FAIL=0
  while IFS= read -r py; do
    if ! python -m py_compile "$py" 2>/dev/null; then
      bad "syntax error: $py"
      python -m py_compile "$py"
      SYNTAX_FAIL=1
    fi
  done < <(find "$PY_DIR" -name '*.py' 2>/dev/null)
  if [ $SYNTAX_FAIL -eq 1 ]; then
    bad "fix the syntax errors above — nothing was built"
    return 1
  fi
  ok "all Python sources compile"

  # ---------- 4. PER-SIDECAR change detection ----------
  hdr "4. Per-sidecar change detection"

  # newest mtime among a sidecar's real dependencies
  deps_for() {
    local name="$1"
    echo "$PY_DIR/${name}.py"
    find "$PY_DIR/core" "$PY_DIR/providers" -name '*.py' 2>/dev/null
    [ -f "$PY_DIR/search_cache.py" ] && echo "$PY_DIR/search_cache.py"
  }

  needs_build() {
    local bin="$1"; shift
    [ ! -f "$bin" ] && return 0
    local d
    for d in "$@"; do
      [ -e "$d" ] && [ "$d" -nt "$bin" ] && return 0
    done
    return 1
  }

  newest_dep() {
    local newest="" d
    for d in "$@"; do
      [ -e "$d" ] || continue
      if [ -z "$newest" ] || [ "$d" -nt "$newest" ]; then newest="$d"; fi
    done
    echo "$newest"
  }

  local -a TO_BUILD=()
  local sc BIN
  for sc in searcher downloader; do
    BIN="$BIN_DIR/${sc}-${TRIPLE}"
    local -a DEPS=()
    mapfile -t DEPS < <(deps_for "$sc")
    if [ $FORCE -eq 1 ]; then
      blt "$sc: --force"; TO_BUILD+=("$sc")
    elif [ ! -f "$BIN" ]; then
      blt "$sc: binary missing → will build"; TO_BUILD+=("$sc")
    elif needs_build "$BIN" "${DEPS[@]}"; then
      blt "$sc: changed ($(newest_dep "${DEPS[@]}")) → will rebuild"
      TO_BUILD+=("$sc")
    else
      skp "$sc: up to date, skipping"
    fi
  done

  if [ $AUDIT_ONLY -eq 1 ]; then
    hdr "Audit complete — nothing built"
    echo "  pending sidecars: ${TO_BUILD[*]:-none}"
    return 0
  fi

  # ---------- 5. Build only the sidecars that changed ----------
  hdr "5. Building sidecars"
  if [ ${#TO_BUILD[@]} -eq 0 ]; then
    skp "no sidecar needs rebuilding"
  else
    # --collect-all only when the module really is a package (kills the
    # "skipping data collection ... not a package" warnings)
    local COLLECT=""
    for mod in ytmusicapi yt_dlp yt_dlp_ejs curl_cffi; do
      python - "$mod" <<'PYCHK' >/dev/null 2>&1
import importlib.util, sys
s = importlib.util.find_spec(sys.argv[1])
sys.exit(0 if s and s.submodule_search_locations else 1)
PYCHK
      if [ $? -eq 0 ]; then
        COLLECT="$COLLECT --collect-all $mod"
      else
        python -c "import $mod" >/dev/null 2>&1 && COLLECT="$COLLECT --hidden-import $mod"
      fi
    done

    local EXCLUDE="--exclude-module gi --exclude-module tkinter --exclude-module matplotlib"
    if ! python -c "import _cffi_backend" >/dev/null 2>&1; then
      EXCLUDE="$EXCLUDE --exclude-module cryptography --exclude-module Crypto"
    fi

    for sc in "${TO_BUILD[@]}"; do
      echo
      blt "PyInstaller → $sc"
      if python -m PyInstaller --onefile --noupx --clean --noconfirm \
           --log-level WARN \
           --name "$sc" $COLLECT $EXCLUDE \
           "$PY_DIR/${sc}.py"; then
        local SRC="dist/${sc}" DST="$BIN_DIR/${sc}-${TRIPLE}"
        [ -f "${SRC}.exe" ] && SRC="${SRC}.exe" && DST="${DST}.exe"
        if [ -f "$SRC" ]; then
          cp -f "$SRC" "$DST"
          chmod +x "$DST"
          touch "$DST"          # so the next run correctly reports "up to date"
          ok "$sc built → $DST ($(du -h "$DST" | cut -f1))"
        else
          bad "$sc: dist output missing"; return 2
        fi
      else
        bad "$sc build failed"; return 2
      fi
    done
    rm -rf build dist ./*.spec
    ok "build artefacts cleaned"
  fi

  # ---------- 6. Launch ----------
  hdr "6. Launching"
  export WEBKIT_DISABLE_DMABUF_RENDERER=1
  export WEBKIT_DISABLE_COMPOSITING_MODE=1
  export LIBGL_ALWAYS_SOFTWARE=1
  ok "software rendering enabled (Intel GMA 4500MHD)"

  if [ "$MODE" = "release" ]; then
    echo "  Running: npm run build  (tauri build → installers)"
    npm run build || { bad "tauri build failed"; return 3; }
    ok "installers in src-tauri/target/release/bundle/"
  else
    echo "  Running: cargo tauri dev"
    echo "  Press Ctrl+C to stop — you stay in this shell."
    echo "  '[pot_server] not started (PO tokens disabled)' is NORMAL."
    cargo tauri dev
  fi
  return 0
}

main "$@"
