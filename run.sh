#!/usr/bin/env bash
# run.sh — per-sidecar change detection, then launch.
#   ./run.sh            build changed sidecars -> cargo tauri dev
#   ./run.sh --release  build changed sidecars -> tauri build (installers)
#   ./run.sh --audit    report only
#   ./run.sh --force    rebuild both sidecars
set -uo pipefail

main() {
  local MODE="dev" AUDIT=0 FORCE=0
  case "${1:-}" in
    --help|-h) sed -n '2,7p' "$0"; return 0 ;;
    --audit)   AUDIT=1 ;;
    --release) MODE="release" ;;
    --force)   FORCE=1 ;;
    "")        ;;
    *) echo "unknown option: $1"; return 1 ;;
  esac

  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/tauri.conf.json ] || { echo "FATAL: not the repo root"; return 1; }
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  [ -n "$TRIPLE" ] || { echo "FATAL: rustc missing"; return 1; }

  local BIN="src-tauri/binaries" PYD="src-tauri/python"
  mkdir -p "$BIN"
  hdr() { printf '\n\033[1;34m── %s ──\033[0m\n' "$1"; }
  ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; }
  wrn() { printf '  \033[33m!\033[0m %s\n' "$1"; }
  skp() { printf '  \033[36m·\033[0m %s\n' "$1"; }
  blt() { printf '  \033[32m▶\033[0m %s\n' "$1"; }

  hdr "1. Environment"
  local PY="python3"
  if [ -f venv/bin/activate ]; then
    # shellcheck disable=SC1091
    source venv/bin/activate; PY="$(pwd)/venv/bin/python"; ok "venv active"
  elif [ -n "${VIRTUAL_ENV:-}" ]; then PY="$VIRTUAL_ENV/bin/python"; ok "venv active"
  else wrn "no venv — system Python"; fi
  "$PY" -m PyInstaller --version >/dev/null 2>&1 || { echo "  ✗ PyInstaller missing"; return 1; }
  ok "PyInstaller $("$PY" -m PyInstaller --version 2>&1)"
  for m in yt_dlp yt_dlp_plugins ytmusicapi spotify_scraper; do
    "$PY" -c "import $m" >/dev/null 2>&1 && ok "$m" || wrn "$m missing"
  done

  hdr "2. Bundled binaries"
  [ -f "$BIN/d3khan-ffmpeg-$TRIPLE" ] && ok "ffmpeg" || wrn "ffmpeg missing (conversion will fail)"
  [ -f "$BIN/d3khan-node-$TRIPLE" ]   && ok "node"   || skp "node absent (PO tokens off — normal)"
  [ -f src-tauri/resources/pot-server/server/build/main.js ] && ok "bgutil" || skp "bgutil absent (normal)"

  hdr "3. Syntax + import gate"
  local f
  while IFS= read -r f; do
    "$PY" -m py_compile "$f" 2>/dev/null || { echo "  ✗ syntax: $f"; "$PY" -m py_compile "$f"; return 1; }
  done < <(find "$PYD" -name '*.py')
  ok "all Python compiles"
  ( cd "$PYD" && "$PY" -c "import providers" ) || { echo "  ✗ providers import failed"; return 1; }
  ok "providers package imports"

  hdr "4. Per-sidecar change detection"
  deps() {
    echo "$PYD/$1.py"
    find "$PYD/core" "$PYD/providers" -name '*.py' 2>/dev/null
    [ -f "$PYD/search_cache.py" ] && echo "$PYD/search_cache.py"
  }
  local -a TODO=()
  local sc out d stale newest
  for sc in searcher downloader; do
    out="$BIN/${sc}-${TRIPLE}"
    if [ $FORCE -eq 1 ]; then blt "$sc: --force"; TODO+=("$sc"); continue; fi
    if [ ! -f "$out" ]; then blt "$sc: binary missing"; TODO+=("$sc"); continue; fi
    stale=0; newest=""
    while IFS= read -r d; do
      [ -e "$d" ] || continue
      if [ "$d" -nt "$out" ]; then stale=1; newest="$d"; break; fi
    done < <(deps "$sc")
    if [ $stale -eq 1 ]; then blt "$sc: changed ($newest)"; TODO+=("$sc")
    else skp "$sc: up to date"; fi
  done

  if [ $AUDIT -eq 1 ]; then
    hdr "Audit only"; echo "  pending: ${TODO[*]:-none}"; return 0
  fi

  hdr "5. Build"
  if [ ${#TODO[@]} -eq 0 ]; then
    skp "nothing to rebuild"
  else
    local COL=""
    for m in yt_dlp yt_dlp_plugins ytmusicapi spotify_scraper httpx httpcore anyio yt_dlp_ejs jeepney secretstorage; do
      if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
        COL="$COL --collect-all $m"
      elif "$PY" -c "import $m" 2>/dev/null; then
        COL="$COL --hidden-import $m"
      fi
    done
    COL="$COL --collect-submodules yt_dlp_plugins"
for sc in "${TODO[@]}"; do
      echo
      blt "PyInstaller -> $sc"
      if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level WARN \
           --name "$sc" $COL --exclude-module gi --exclude-module tkinter \
           --exclude-module spotify_scraper.cli "$PYD/${sc}.py"; then
        cp -f "dist/$sc" "$BIN/${sc}-${TRIPLE}"
        chmod +x "$BIN/${sc}-${TRIPLE}"; touch "$BIN/${sc}-${TRIPLE}"
        ok "$sc built ($(du -h "$BIN/${sc}-${TRIPLE}" | cut -f1))"
      else
        echo "  ✗ $sc build failed"; return 2
      fi
    done
    rm -rf build dist ./*.spec
    ok "artefacts cleaned"
  fi

  hdr "6. Launch"
  export WEBKIT_DISABLE_DMABUF_RENDERER=1
  export WEBKIT_DISABLE_COMPOSITING_MODE=1
  export LIBGL_ALWAYS_SOFTWARE=1
  ok "software rendering on"
  if [ "$MODE" = "release" ]; then
    npm run build || return 3
    ok "installers in src-tauri/target/release/bundle/"
  else
    echo "  Ctrl+C stops the dev server and returns you here."
    cargo tauri dev
  fi
  return 0
}
main "$@"
