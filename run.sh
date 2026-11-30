#!/usr/bin/env bash
# run.sh — dev runner for d3khan_song_saver
# Modes: ./run.sh [--audit | --build | --help]
# Ctrl+C during dev returns to your shell — no `exit` anywhere.
set -uo pipefail

GOT_SIGINT=0

main() {
  case "${1:-}" in --help|-h) sed -n '3,5p' "$0"; return 0 ;; esac

  local MODE="dev"
  case "${1:-}" in
    --audit) MODE="audit" ;;
    --build) MODE="build" ;;
  esac

  local REPO="${2:-$(pwd)}"
  [[ "$REPO" == --* ]] && REPO="$(pwd)"
  cd "$REPO" 2>/dev/null || { echo "FATAL: cannot cd $REPO"; return 1; }
  [ -f package.json ]              || { echo "FATAL: not d3khan_song_saver"; return 1; }
  [ -f src-tauri/tauri.conf.json ] || { echo "FATAL: missing tauri.conf.json"; return 1; }

  local TRIPLE
  TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  [ -n "$TRIPLE" ] || { echo "FATAL: rustc not installed"; return 1; }

  local -a MISSING=() WARN=() BUILT=() SKIP=()
  hdr() { printf '\n\033[1;34m── %s ──\033[0m\n' "$1"; }
  ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; }
  bad() { printf '  \033[31m✗\033[0m %s\n' "$1"; MISSING+=("$1"); }
  wrn() { printf '  \033[33m!\033[0m %s\n' "$1"; WARN+=("$1"); }
  skp() { printf '  \033[36m·\033[0m %s\n' "$1"; SKIP+=("$1"); }
  blt() { printf '  \033[32m▶\033[0m %s\n' "$1"; BUILT+=("$1"); }

  find_sidecar() {
    local name="$1" p
    for p in "src-tauri/binaries/${name}-${TRIPLE}" \
             "src-tauri/binaries/${name}-${TRIPLE}.exe" \
             "dist/${name}" "dist/${name}.exe"; do
      [ -f "$p" ] && { echo "$p"; return 0; }
    done
    return 1
  }

  hdr "1. Binary prerequisites"
  local FF="" NODE="" POT="" p sc
  for p in "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}" "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}.exe"; do
    [ -f "$p" ] && FF="$p" && break
  done
  [ -n "$FF" ] && ok "d3khan-ffmpeg: $FF" || bad "d3khan-ffmpeg-${TRIPLE} missing"

  for p in "src-tauri/binaries/d3khan-node-${TRIPLE}" "src-tauri/binaries/d3khan-node-${TRIPLE}.exe"; do
    [ -f "$p" ] && NODE="$p" && break
  done
  [ -n "$NODE" ] && ok "d3khan-node: $NODE" || bad "d3khan-node-${TRIPLE} missing"

  POT="src-tauri/resources/pot-server/server/build/main.js"
  [ -f "$POT" ] && ok "bgutil: $POT" || bad "bgutil missing at $POT"

  for sc in searcher downloader; do
    p=$(find_sidecar "$sc") && ok "sidecar $sc: $p" || bad "sidecar $sc missing"
  done

  hdr "2. Fix wiring in repo"
  grep -q '"binaries/d3khan-node"' src-tauri/tauri.conf.json \
    && ok "externalBin: d3khan-node" || bad "externalBin missing d3khan-node"
  grep -q '"resources"' src-tauri/tauri.conf.json && grep -q 'pot-server' src-tauri/tauri.conf.json \
    && ok "resources: pot-server" || bad "resources missing pot-server"
  grep -q 'pot_server' src-tauri/src/lib.rs 2>/dev/null \
    && ok "lib.rs: pot_server wired" || bad "lib.rs: pot_server missing"
  [ -f src-tauri/src/pot_server.rs ] && ok "pot_server.rs exists" || bad "pot_server.rs missing"

  hdr "3. Installer hooks (no-ops — expected)"
  for p in src-tauri/installer/hooks.nsh src-tauri/windows/hooks.nsh hooks.nsh \
           installer/hooks.nsh post-install.sh; do
    [ -f "$p" ] && ok "$p — no-op (correct)" || true
  done

  hdr "4. Toolchain"
  command -v cargo >/dev/null && ok "cargo" || bad "cargo missing"
  if command -v cargo-tauri >/dev/null 2>&1 || cargo tauri --version >/dev/null 2>&1; then
    ok "cargo tauri"
  else
    bad "cargo tauri missing"
  fi
  if [ -n "${VIRTUAL_ENV:-}" ] || [ -f venv/bin/activate ]; then ok "python env"; else wrn "no venv active"; fi

  if [ ${#MISSING[@]} -gt 0 ] && [ "$MODE" != "dev" ]; then
    echo; echo "Refusing $MODE — ${#MISSING[@]} prerequisite(s) missing:"
    for m in "${MISSING[@]}"; do echo "  ✗ $m"; done
    return 1
  fi
  if [ "$MODE" = "audit" ]; then hdr "Audit complete"; return 0; fi

  newer_than() {
    local out="$1"; shift
    { [ -z "$out" ] || [ ! -e "$out" ]; } && return 0
    local s; for s in "$@"; do [ -e "$s" ] && [ "$s" -nt "$out" ] && return 0; done
    return 1
  }

  hdr "5. Change detection"

  # Shared Python = everything under src-tauri/python EXCEPT the two entrypoints.
  # A change here rebuilds BOTH sidecars because both import these.
  local -a SHARED_PY=()
  mapfile -t SHARED_PY < <(
    find src-tauri/python -name '*.py' \
      ! -name 'searcher.py' \
      ! -name 'downloader.py' \
      2>/dev/null
  )

  local SEARCHER_NEEDS=0 DOWNLOADER_NEEDS=0
  local SEARCHER_OUT DOWNLOADER_OUT
  SEARCHER_OUT=$(find_sidecar searcher)     || SEARCHER_OUT="dist/searcher"
  DOWNLOADER_OUT=$(find_sidecar downloader) || DOWNLOADER_OUT="dist/downloader"

  # Per-sidecar: own entrypoint + all shared modules.
  newer_than "$SEARCHER_OUT"   src-tauri/python/searcher.py   "${SHARED_PY[@]}" && SEARCHER_NEEDS=1
  newer_than "$DOWNLOADER_OUT" src-tauri/python/downloader.py "${SHARED_PY[@]}" && DOWNLOADER_NEEDS=1

  local SIDECAR_NEEDS=0
  { [ $SEARCHER_NEEDS -eq 1 ] || [ $DOWNLOADER_NEEDS -eq 1 ]; } && SIDECAR_NEEDS=1

  [ $SEARCHER_NEEDS   -eq 1 ] && blt "searcher: sources newer"   || skp "searcher: up to date"
  [ $DOWNLOADER_NEEDS -eq 1 ] && blt "downloader: sources newer" || skp "downloader: up to date"

  # Rust needs rebuild if its sources, bundled binaries, or either sidecar changed.
  local RUST_BIN="" RUST_NEEDS=0 n rel="src-tauri/target/release"
  for n in d3khan_song_saver d3khan-song-saver app; do
    [ -x "$rel/$n" ] && { RUST_BIN="$rel/$n"; break; }
  done
  local -a RS_SRC=()
  mapfile -t RS_SRC < <(
    find src-tauri/src -name '*.rs' 2>/dev/null
    echo src-tauri/Cargo.toml
    echo src-tauri/tauri.conf.json
  )
  newer_than "$RUST_BIN" "${RS_SRC[@]}" && RUST_NEEDS=1
  [ -n "$NODE" ] && newer_than "$RUST_BIN" "$NODE" && RUST_NEEDS=1
  [ -n "$FF"   ] && newer_than "$RUST_BIN" "$FF"   && RUST_NEEDS=1
  [ -n "$POT"  ] && newer_than "$RUST_BIN" "$POT"  && RUST_NEEDS=1
  [ $SIDECAR_NEEDS -eq 1 ] && RUST_NEEDS=1

  [ $RUST_NEEDS -eq 1 ] && blt "Rust + bundle: needs rebuild" || skp "Rust + bundle: up to date"

  # ---- dev mode ----
  if [ "$MODE" = "dev" ]; then
    hdr "6. Starting cargo tauri dev"
    echo "  Press Ctrl+C to stop — you'll stay in this shell."
    GOT_SIGINT=0
    trap 'GOT_SIGINT=1; echo; echo "  Ctrl+C received — stopping dev server..."' INT TERM
    cargo tauri dev
    local DEV_RC=$?
    trap - INT TERM
    if [ "$GOT_SIGINT" = "1" ]; then
      echo "  Dev server stopped. Back at your prompt."
      return 0
    fi
    echo "  cargo tauri dev exited with code $DEV_RC"
    return $DEV_RC
  fi

  # ---- build mode ----
  hdr "6. Build (only what changed)"

  if [ $SIDECAR_NEEDS -eq 1 ]; then
    local COLLECT="--collect-all ytmusicapi --collect-all yt_dlp"
    python -c "import yt_dlp_ejs" 2>/dev/null && COLLECT="$COLLECT --collect-all yt_dlp_ejs"
    mkdir -p src-tauri/binaries

    if [ $SEARCHER_NEEDS -eq 1 ]; then
      echo "  Building sidecar: searcher..."
      pyinstaller --onefile --noupx --clean --name searcher $COLLECT src-tauri/python/searcher.py || return 2
      local SRC="dist/searcher" DST="src-tauri/binaries/searcher-${TRIPLE}"
      if [ -f "${SRC}.exe" ]; then SRC="${SRC}.exe"; DST="${DST}.exe"; fi
      cp "$SRC" "$DST"
      ok "searcher built"
    else
      skp "searcher build (unchanged)"
    fi

    if [ $DOWNLOADER_NEEDS -eq 1 ]; then
      echo "  Building sidecar: downloader..."
      pyinstaller --onefile --noupx --clean --name downloader $COLLECT src-tauri/python/downloader.py || return 2
      local SRC="dist/downloader" DST="src-tauri/binaries/downloader-${TRIPLE}"
      if [ -f "${SRC}.exe" ]; then SRC="${SRC}.exe"; DST="${DST}.exe"; fi
      cp "$SRC" "$DST"
      ok "downloader built"
    else
      skp "downloader build (unchanged)"
    fi
  else
    skp "sidecars (unchanged)"
  fi

  if [ $RUST_NEEDS -eq 1 ]; then
    echo "  Running: npm run build"
    npm run build || { echo "FATAL: build failed"; return 3; }
    ok "Rust + bundle complete"
  else
    skp "tauri build (unchanged)"
  fi

  hdr "7. Artifacts"
  local B="src-tauri/target/release/bundle"
  if [ -d "$B" ]; then
    shopt -s nullglob
    for p in "$B"/*.deb "$B"/*.rpm "$B"/*/*.exe "$B"/*/*.AppImage; do
      [ -f "$p" ] && ok "$p ($(du -h "$p" | cut -f1))"
    done
    shopt -u nullglob
  fi
  return 0
}

main "$@"
