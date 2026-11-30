#!/usr/bin/env bash
# run.sh — build orchestrator for d3khan_song_saver
# Usage: ./run.sh [--audit|--help]
# Note: all logic is inside main(); the script exits with main's return code.
#       No `exit` at top level, so pasting this file never kills the terminal.
set -uo pipefail

main() {
  case "${1:-}" in
    --help|-h)
      sed -n '2,6p' "$0"
      return 0
      ;;
  esac

  local AUDIT_ONLY=0
  [[ "${1:-}" == "--audit" ]] && AUDIT_ONLY=1

  local REPO="${2:-$(pwd)}"
  [[ "$REPO" == "--audit" ]] && REPO="$(pwd)"
  cd "$REPO" 2>/dev/null || { echo "FATAL: cannot cd $REPO"; return 1; }

  [ -f package.json ]              || { echo "FATAL: not d3khan_song_saver (no package.json)"; return 1; }
  [ -f src-tauri/tauri.conf.json ] || { echo "FATAL: missing src-tauri/tauri.conf.json"; return 1; }

  local TRIPLE
  TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  [ -n "${TRIPLE:-}" ] || { echo "FATAL: rustc not installed"; return 1; }

  local -a MISSING=() WARN=() BUILT=() SKIP=()

  hdr()  { printf '\n\033[1;34m── %s ──\033[0m\n' "$1"; }
  ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
  bad()  { printf '  \033[31m✗\033[0m %s\n' "$1"; MISSING+=("$1"); }
  wrn()  { printf '  \033[33m!\033[0m %s\n' "$1"; WARN+=("$1"); }
  skp()  { printf '  \033[36m·\033[0m %s\n' "$1"; SKIP+=("$1"); }
  blt()  { printf '  \033[32m▶\033[0m %s\n' "$1"; BUILT+=("$1"); }

  find_sidecar() {
    local name="$1" p
    for p in \
      "src-tauri/binaries/${name}-${TRIPLE}" \
      "src-tauri/binaries/${name}-${TRIPLE}.exe" \
      "dist/${name}" \
      "dist/${name}.exe" ; do
      [ -f "$p" ] && { echo "$p"; return 0; }
    done
    return 1
  }

  find_rust_bin() {
    local rel="src-tauri/target/release" n cand
    [ -d "$rel" ] || return 1
    for n in d3khan_song_saver d3khan-song-saver song_saver app; do
      [ -x "$rel/$n" ] && { echo "$rel/$n"; return 0; }
    done
    cand=$(find "$rel" -maxdepth 1 -type f -executable -name 'd3khan*' 2>/dev/null | head -1)
    [ -n "$cand" ] && { echo "$cand"; return 0; }
    return 1
  }

  hdr "1. Binary prerequisites"

  local FF=""
  for p in "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}" "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}.exe"; do
    [ -f "$p" ] && FF="$p" && break
  done
  if [ -n "$FF" ]; then ok "d3khan-ffmpeg: $FF ($(du -h "$FF" | cut -f1))"
  else bad "d3khan-ffmpeg-${TRIPLE} missing"; fi

  local NODE=""
  for p in "src-tauri/binaries/d3khan-node-${TRIPLE}" "src-tauri/binaries/d3khan-node-${TRIPLE}.exe"; do
    [ -f "$p" ] && NODE="$p" && break
  done
  if [ -n "$NODE" ]; then ok "d3khan-node: $NODE ($(du -h "$NODE" | cut -f1))"
  else bad "d3khan-node-${TRIPLE} missing"; fi

  local POT="src-tauri/resources/pot-server/server/build/main.js"
  if [ -f "$POT" ]; then ok "bgutil script: $POT"
  else bad "bgutil script missing at $POT"; fi

  local sc P
  for sc in searcher downloader; do
    P=$(find_sidecar "$sc") && ok "sidecar $sc: $P" || bad "sidecar $sc missing"
  done

  hdr "2. Fix wiring in repo files"

  grep -q '"binaries/d3khan-node"' src-tauri/tauri.conf.json \
    && ok "tauri.conf.json: externalBin includes d3khan-node" \
    || bad "tauri.conf.json: externalBin missing binaries/d3khan-node"

  grep -q '"resources"' src-tauri/tauri.conf.json \
    && grep -q 'pot-server' src-tauri/tauri.conf.json \
    && ok "tauri.conf.json: resources includes pot-server" \
    || bad "tauri.conf.json: no resources/pot-server entry"

  grep -q 'pot_server' src-tauri/src/lib.rs 2>/dev/null \
    && ok "lib.rs: pot_server wired" \
    || bad "lib.rs: pot_server module/hook missing"

  [ -f src-tauri/src/pot_server.rs ] \
    && ok "src-tauri/src/pot_server.rs exists" \
    || bad "src-tauri/src/pot_server.rs missing"

  hdr "3. Installer hooks (expected no-ops)"
  local HOOKS_FOUND=0 hook
  for hook in src-tauri/installer/hooks.nsh src-tauri/windows/hooks.nsh \
              hooks.nsh installer/hooks.nsh \
              post-install.sh src-tauri/installer/post-install.sh ; do
    [ -f "$hook" ] || continue
    HOOKS_FOUND=$((HOOKS_FOUND+1))
    if grep -qE 'externalBin|bundled|ready' "$hook"; then
      ok "$hook — correctly a no-op"
    else
      wrn "$hook exists but doesn't mention 'bundled'/'externalBin'"
    fi
  done
  [ $HOOKS_FOUND -eq 0 ] && skp "no installer hooks in this repo (fine)"

  local -a OTHER=() s
  mapfile -t OTHER < <(
    find . -maxdepth 2 -type f \
      \( -name '*package*.sh' -o -name '*release*.sh' -o -name 'build*.sh' \) \
      -not -path './.backups_*' -not -path './venv/*' -not -path './node_modules/*' \
      -not -path './src-tauri/target/*' -not -path './bgutil-ytdlp-pot-provider/*' \
      2>/dev/null
  )
  for s in "${OTHER[@]}"; do
    [ "$s" = "./run.sh" ] && continue
    grep -qE 'cargo clean|rm -rf.*src-tauri/target|rm.*binaries/d3khan' "$s" \
      && wrn "$s wipes target/ or binaries/"
    grep -qE 'export PATH=.*node_modules|export PATH=.*/node' "$s" \
      && wrn "$s prepends node to PATH"
  done

  hdr "4. Toolchain"
  command -v cargo >/dev/null && ok "cargo" || bad "cargo missing"
  if command -v cargo-tauri >/dev/null 2>&1 || cargo tauri --version >/dev/null 2>&1; then
    ok "cargo tauri"
  else
    bad "cargo tauri missing"
  fi
  if [ -n "${VIRTUAL_ENV:-}" ] || [ -f venv/bin/activate ]; then ok "Python env"
  else wrn "No venv active"; fi
  if command -v pyinstaller >/dev/null 2>&1 || python -m PyInstaller --version >/dev/null 2>&1; then
    ok "PyInstaller"
  else wrn "PyInstaller not on PATH"; fi

  hdr "5. Change detection"

  newer_than() {
    local out="$1"; shift
    [ -z "$out" ] && return 0
    [ ! -e "$out" ] && return 0
    local s; for s in "$@"; do [ -e "$s" ] && [ "$s" -nt "$out" ] && return 0; done
    return 1
  }

  local -a PY_SRC=()
  mapfile -t PY_SRC < <(find src-tauri/python -name '*.py' 2>/dev/null)
  local SIDECAR_NEEDS=0
  for sc in searcher downloader; do
    local OUT
    OUT=$(find_sidecar "$sc") || OUT="dist/$sc"
    newer_than "$OUT" "${PY_SRC[@]}" && SIDECAR_NEEDS=1
  done

  local RUST_BIN
  RUST_BIN=$(find_rust_bin || echo "")
  local -a RS_SRC=()
  mapfile -t RS_SRC < <(
    find src-tauri/src -name '*.rs' 2>/dev/null
    echo src-tauri/Cargo.toml
    echo src-tauri/tauri.conf.json
  )
  local RUST_NEEDS=0
  newer_than "$RUST_BIN" "${RS_SRC[@]}" && RUST_NEEDS=1
  [ -n "$NODE" ] && newer_than "$RUST_BIN" "$NODE" && RUST_NEEDS=1
  [ -n "$FF"   ] && newer_than "$RUST_BIN" "$FF"   && RUST_NEEDS=1
  [ -n "$POT"  ] && newer_than "$RUST_BIN" "$POT"  && RUST_NEEDS=1

  local BUNDLE_DIR="src-tauri/target/release/bundle"
  local BUNDLE_NEEDS=0
  if [ ! -d "$BUNDLE_DIR" ] || [ -z "$(find "$BUNDLE_DIR" -type f 2>/dev/null | head -1)" ]; then
    BUNDLE_NEEDS=1
  elif [ $RUST_NEEDS -eq 1 ] || [ $SIDECAR_NEEDS -eq 1 ]; then
    BUNDLE_NEEDS=1
  fi

  [ $SIDECAR_NEEDS -eq 1 ] && blt "sidecars: sources newer than output" || skp "sidecars: up to date"
  [ $RUST_NEEDS    -eq 1 ] && blt "Rust binary: sources/binaries newer" || skp "Rust binary: up to date"
  [ $BUNDLE_NEEDS  -eq 1 ] && blt "bundle: needs rebuild"                || skp "bundle: up to date"

  hdr "6. Build (only what changed)"

  if [ ${#MISSING[@]} -gt 0 ]; then
    echo
    echo "Refusing to build — ${#MISSING[@]} prerequisite(s) missing:"
    for m in "${MISSING[@]}"; do echo "  ✗ $m"; done
    echo
    echo "Nothing was downloaded. Fix the above, then re-run."
    return 1
  fi

  if [ $AUDIT_ONLY -eq 1 ]; then
    hdr "Audit complete (no build performed)"
    echo "  Re-run './run.sh' to build."
    return 0
  fi

  if [ $SIDECAR_NEEDS -eq 1 ]; then
    echo "  Building sidecars (PyInstaller)..."
    local COLLECT="--collect-all ytmusicapi --collect-all yt_dlp"
    python -c "import yt_dlp_ejs" 2>/dev/null && COLLECT="$COLLECT --collect-all yt_dlp_ejs"
    pyinstaller --onefile --noupx --clean --name searcher   $COLLECT src-tauri/python/searcher.py   || return 2
    pyinstaller --onefile --noupx --clean --name downloader $COLLECT src-tauri/python/downloader.py || return 2
    mkdir -p src-tauri/binaries
    for sc in searcher downloader; do
      local SRC="dist/${sc}" DST="src-tauri/binaries/${sc}-${TRIPLE}"
      [ -f "${SRC}.exe" ] && SRC="${SRC}.exe" && DST="${DST}.exe"
      cp "$SRC" "$DST"
    done
    ok "sidecars built and copied"
  else
    skp "sidecar build (unchanged)"
  fi

  if [ $RUST_NEEDS -eq 1 ] || [ $BUNDLE_NEEDS -eq 1 ]; then
    echo "  Running: npm run build  (= tauri build)"
    npm run build || { echo "FATAL: tauri build failed"; return 3; }
    ok "Rust + bundle complete"
  else
    skp "tauri build (unchanged)"
  fi

  hdr "7. Artifacts"
  if [ -d "$BUNDLE_DIR" ]; then
    shopt -s nullglob
    local f
    for f in "$BUNDLE_DIR"/*.deb "$BUNDLE_DIR"/*.rpm "$BUNDLE_DIR"/*/*.exe "$BUNDLE_DIR"/*/*.AppImage; do
      [ -f "$f" ] && ok "$f ($(du -h "$f" | cut -f1))"
    done
    shopt -u nullglob
  fi

  echo
  echo "BUILT: ${#BUILT[@]}   SKIPPED: ${#SKIP[@]}   WARN: ${#WARN[@]}   MISSING: ${#MISSING[@]}"
  return 0
}

# Call main — no `exit` anywhere. Terminal survives regardless.
main "$@"
