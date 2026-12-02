#!/usr/bin/env bash
# verify_and_test.sh — repo health check + real download test + PO token status
#   ./verify_and_test.sh            full verification
#   ./verify_and_test.sh --download also download real media (bandwidth: ~5MB)
#   ./verify_and_test.sh --po       also check/enable PO tokens
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }
  
  local DO_DL=0 DO_PO=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --download) DO_DL=1; shift ;;
      --po) DO_PO=1; shift ;;
      --help|-h) sed -n '2,6p' "$0"; return 0 ;;
      *) shift ;;
    esac
  done

  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  [ -n "$TRIPLE" ] || { echo "FATAL: rustc missing"; return 1; }

  echo "═══ REPO VERIFICATION ═══"
  echo "triple: $TRIPLE"
  echo

  echo "── 1. Python sidecars ──"
  local DL="src-tauri/binaries/searcher-${TRIPLE}"
  local DLR="src-tauri/binaries/downloader-${TRIPLE}"
  [ -x "$DL" ] && echo "  ✓ searcher present ($(du -h "$DL" | cut -f1))" || echo "  ✗ searcher missing"
  [ -x "$DLR" ] && echo "  ✓ downloader present ($(du -h "$DLR" | cut -f1))" || echo "  ✗ downloader missing"

  echo
  echo "── 2. Bundled binaries ──"
  local FF="src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}"
  local NODE="src-tauri/binaries/d3khan-node-${TRIPLE}"
  local POT="src-tauri/resources/pot-server/server/build/main.js"
  [ -x "$FF" ] && echo "  ✓ ffmpeg present ($(du -h "$FF" | cut -f1))" || echo "  ✗ ffmpeg missing"
  [ -x "$NODE" ] && echo "  ✓ node present ($(du -h "$NODE" | cut -f1))" || echo "  · node absent (PO tokens disabled)"
  [ -f "$POT" ] && echo "  ✓ bgutil script present" || echo "  · bgutil script absent"

  echo
  echo "── 3. Python dependencies ──"
  for m in yt_dlp ytmusicapi spotify_scraper; do
    "$PY" -c "import $m" 2>/dev/null && echo "  ✓ $m" || echo "  ✗ $m missing"
  done

  echo
  echo "── 4. Provider imports ──"
  ( cd src-tauri/python && "$PY" -c "import providers" ) && echo "  ✓ providers package imports" || echo "  ✗ providers import fails"
  "$PY" -c "from src-tauri.python.providers import spotify, youtube, ytmusic" 2>/dev/null && echo "  ✓ all providers load" || echo "  ! individual provider check needed"

  echo
  echo "── 5. Frontend syntax ──"
  command -v node >/dev/null 2>&1 && { node --check src/app.js && echo "  ✓ app.js parses" || echo "  ✗ app.js SyntaxError"; }
  grep -q 'function populateBulkDropdown' src/app.js && echo "  ✓ bulk dropdown present" || echo "  ! bulk dropdown missing"
  grep -q 'function probeAll' src/app.js && echo "  ✓ probeAll present" || echo "  ! probeAll missing"

  echo
  echo "── 6. Rust / config ──"
  grep -qE '1_?798_?761_?600|EXPIRY' src-tauri/src/lib.rs && echo "  · expiry gate present" || echo "  · no expiry gate"
  local V1 V2 V3
  V1=$("$PY" -c "import json;print(json.load(open('package.json'))['version'])" 2>/dev/null)
  V2=$("$PY" -c "import json;print(json.load(open('src-tauri/tauri.conf.json'))['version'])" 2>/dev/null)
  V3=$(grep -m1 '^version' src-tauri/Cargo.toml 2>/dev/null | cut -d'"' -f2)
  [ "$V1" = "$V2" ] && [ "$V1" = "$V3" ] && echo "  ✓ version consistent: $V1" || echo "  ✗ version mismatch: pkg=$V1 tauri=$V2 cargo=$V3"

  if [ $DO_PO -eq 1 ]; then
    echo
    echo "── 7. PO token infrastructure ──"
    if [ -x "$NODE" ] && [ -f "$POT" ]; then
      echo "  ✓ PO token infrastructure present"
      echo "  Checking tauri.conf.json for pot_server config..."
      if grep -q '"pot_server"' src-tauri/tauri.conf.json; then
        echo "  ✓ pot_server configured in tauri.conf.json"
      else
        echo "  · pot_server not in tauri.conf.json — adding it"
        "$PY" - <<'PYEOF'
import json, pathlib
p = pathlib.Path("src-tauri/tauri.conf.json")
conf = json.loads(p.read_text())
# Enable pot_server in the app config
if "tauri" not in conf: conf["tauri"] = {}
if "bundle" not in conf["tauri"]: conf["tauri"]["bundle"] = {}
if "externalBin" not in conf["tauri"]["bundle"]: conf["tauri"]["bundle"]["externalBin"] = []
# Ensure node is in externalBin
node_ref = "binaries/d3khan-node"
if node_ref not in conf["tauri"]["bundle"]["externalBin"]:
    conf["tauri"]["bundle"]["externalBin"].append(node_ref)
    print("  ✓ added d3khan-node to externalBin")
# Add resources for pot-server
if "resources" not in conf["tauri"]["bundle"]: conf["tauri"]["bundle"]["resources"] = []
pot_res = "resources/pot-server/**/*"
if pot_res not in conf["tauri"]["bundle"]["resources"]:
    conf["tauri"]["bundle"]["resources"].append(pot_res)
    print("  ✓ added pot-server to resources")
p.write_text(json.dumps(conf, indent=2))
print("  ✓ tauri.conf.json updated")
PYEOF
      fi
    else
      echo "  · PO token infrastructure not present (node or bgutil missing)"
      echo "  To enable: download d3khan-node and build bgutil-ytdlp-pot-provider"
    fi
  fi

  if [ $DO_DL -eq 1 ]; then
    echo
    echo "── 8. Real download test ──"
    if [ ! -x "$DLR" ] || [ ! -x "$FF" ]; then
      echo "  ✗ downloader or ffmpeg missing — skipping download test"
    else
      local TMP; TMP=$(mktemp -d)
      echo "  output dir: $TMP"
      echo
      echo "  Test 1: Audio download (mp3)"
      local URL="https://www.youtube.com/watch?v=BaW_jenozKc"
      "$DLR" "$URL" "$TMP/audio" "$FF" "" "" audio 0 best > "$TMP/audio.log" 2>&1
      # Find actual media files (not .log, not .part, not .jpg)
      local AFILE; AFILE=$(find "$TMP" -type f \( -name '*.mp3' -o -name '*.m4a' -o -name '*.opus' -o -name '*.webm' \) ! -name '*.log' ! -name '*.part' | head -1)
      if [ -n "$AFILE" ] && [ -f "$AFILE" ]; then
        local SIZE; SIZE=$(du -h "$AFILE" | cut -f1)
        echo "  ✓ audio downloaded: $(basename "$AFILE") ($SIZE)"
        # Validate with ffmpeg
        if "$FF" -v error -i "$AFILE" -f null - 2>/dev/null; then
          echo "  ✓ audio file valid (ffmpeg check passed)"
        else
          echo "  ✗ audio file corrupt"
          tail -10 "$TMP/audio.log" | sed 's/^/    /'
        fi
      else
        echo "  ✗ audio download failed — no media file produced"
        echo "  Last 10 lines of log:"
        tail -10 "$TMP/audio.log" | sed 's/^/    /'
      fi

      echo
      echo "  Test 2: Video download (360p mp4)"
      "$DLR" "$URL" "$TMP/video" "$FF" "" "" video 0 360 > "$TMP/video.log" 2>&1
      local VFILE; VFILE=$(find "$TMP" -type f \( -name '*.mp4' -o -name '*.webm' -o -name '*.mkv' \) ! -name '*.log' ! -name '*.part' | head -1)
      if [ -n "$VFILE" ] && [ -f "$VFILE" ]; then
        local SIZE; SIZE=$(du -h "$VFILE" | cut -f1)
        echo "  ✓ video downloaded: $(basename "$VFILE") ($SIZE)"
        if "$FF" -v error -i "$VFILE" -f null - 2>/dev/null; then
          echo "  ✓ video file valid (ffmpeg check passed)"
        else
          echo "  ✗ video file corrupt"
          tail -10 "$TMP/video.log" | sed 's/^/    /'
        fi
      else
        echo "  ✗ video download failed — no media file produced"
        echo "  Last 10 lines of log:"
        tail -10 "$TMP/video.log" | sed 's/^/    /'
      fi

      echo
      echo "  Cleanup..."
      rm -rf "$TMP"
      echo "  ✓ temp files removed"
    fi
  fi

  echo
  echo "═══ VERIFICATION COMPLETE ═══"
  if [ $DO_DL -eq 0 ]; then
    echo "Run with --download to test real media downloads"
  fi
  if [ $DO_PO -eq 0 ]; then
    echo "Run with --po to check/enable PO token infrastructure"
  fi
  echo
  echo "Next: cargo tauri dev"
  return 0
}
main "$@"
