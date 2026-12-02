#!/usr/bin/env bash
# confirm_now.sh — READ-ONLY confirmation of current repo state. Writes nothing.
#   ./confirm_now.sh
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local -a OK=() BAD=()
  ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; OK+=("$1"); }
  bad() { printf '  \033[31m✗\033[0m %s\n' "$1"; BAD+=("$1"); }
  hdr() { printf '\n\033[1;34m── %s ──\033[0m\n' "$1"; }

  hdr "PYTHON: compile (in-memory, no pycache)"
  local SYNOW; SYNOW=$( "$PY" - <<'PYCHK'
import sys, pathlib
sys.dont_write_bytecode = True
bad = []
for f in sorted(pathlib.Path("src-tauri/python").rglob("*.py")):
    try:
        compile(f.read_text(encoding="utf-8", errors="replace"), str(f), "exec")
    except SyntaxError as e:
        bad.append("%s line %s: %s" % (f, e.lineno, e.msg))
print("FAIL" if bad else "OK")
for b in bad: print("   ", b)
PYCHK
)
  case "$SYNOW" in OK*) ok "all .py compile" ;; *) bad "python syntax:"; printf '%s\n' "$SYNOW" | tail -n +2 ;; esac
  ( cd src-tauri/python && "$PY" -B -c "import providers" ) 2>/dev/null \
    && ok "providers imports" || bad "providers import fails"

  hdr "PYTHON: spotify provider"
  grep -q 'abspath(file)' src-tauri/python/providers/spotify.py && bad "spotify: abspath(file) NameError" || ok "spotify: __file__ correct"
  grep -q 'def init(self)' src-tauri/python/providers/spotify.py && bad "spotify: def init(self)" || ok "spotify: __init__ correct"
  grep -qE 'to_dict|_d\(' src-tauri/python/providers/spotify.py && ok "spotify: v3 model adapter" || bad "spotify: dict-only (v3 crash)"
  grep -q 'get_album' src-tauri/python/providers/spotify.py && grep -q 'get_playlist' src-tauri/python/providers/spotify.py \
    && ok "spotify: album+playlist" || bad "spotify: album/playlist missing"

  hdr "PYTHON: search modes + sizes"
  grep -qE 'filt = "videos"|filter=filt' src-tauri/python/providers/ytmusic.py && ok "ytmusic: mode filter" || bad "ytmusic: ignores mode"
  grep -q 'MUSIC_VIDEO_TYPE_ATV' src-tauri/python/providers/ytmusic.py && ok "ytmusic: ATV/OMV ranking" || bad "ytmusic: no ranking"
  grep -q 'FULL = ' src-tauri/python/providers/youtube.py && ok "youtube: full extraction" || bad "youtube: flat stubs YTM links"
  grep -q '_ytm_meta' src-tauri/python/providers/youtube.py && ok "youtube: YTM fallback" || bad "youtube: no fallback"
  grep -q 'DEFAULT_LIMIT = 20' src-tauri/python/providers/__init__.py && ok "limit 20" || bad "limit not 20"
  grep -q 'split_envelope' src-tauri/python/providers/__init__.py && ok "mode envelope parsed" || bad "envelope missing"
  grep -q '_norm_vcodec' src-tauri/python/searcher.py && ok "real codecs" || bad "codec hardcoded"
  grep -q '"vcodec": "avc1"' src-tauri/python/searcher.py && bad "hardcoded avc1" || ok "no placeholder codec"
  grep -q 'size_kind' src-tauri/python/searcher.py && ok "size_kind emitted" || bad "size_kind missing"
  local SUF; SUF=$(grep -rInEi 'official audio|official video|music video' --include='*.py' --include='*.js' src src-tauri/python 2>/dev/null \
    | grep -vE ':[0-9]+:[[:space:]]*(#|//)' | grep -v '\.bak')
  [ -z "$SUF" ] && ok "no query suffixes" || { bad "suffixes remain:"; printf '%s\n' "$SUF" | sed 's/^/      /'; }

  hdr "JS: parse + tokens"
  if command -v node >/dev/null 2>&1; then
    node --check src/app.js 2>/dev/null && ok "app.js parses" || bad "app.js SyntaxError (UI dead)"
  else bad "node missing — cannot parse-check"; fi
  local NL; NL=$(grep -c 'const isLink =' src/app.js)
  [ "$NL" = "1" ] && ok "isLink single" || bad "isLink declared ${NL}x"
  grep -qE 'window\.TAURI|window\. TAURI' src/app.js && bad "window.TAURI (missing __)" || ok "__TAURI__ correct"
  grep -qE '"DOMContentLoaded "|\( "[a-z-]+ "\)|= >|& &' src/app.js && bad "mangled JS tokens" || ok "no mangled tokens"

  hdr "JS: required behaviours"
  grep -q 'hasQuality' src/app.js && ok "quality gate ON" || bad "quality gate OFF"
  grep -q '__autoPick' src/app.js && bad "auto-pick present" || ok "no auto-pick"
  grep -q 'resolve_bulk_input' src/app.js && bad "bulk uses drop-links call" || ok "bulk per-link"
  grep -q 'function populateBulkDropdown' src/app.js && ok "bulk dropdown" || bad "populateBulkDropdown missing"
  grep -q 'function probeAll' src/app.js && ok "probeAll" || bad "probeAll missing"
  grep -q 'bulk-find-btn' src/app.js && ok "bulk Find button" || bad "bulk Find button missing"
  grep -q 'function sizeLabel' src/app.js && ok "honest size labels" || bad "sizeLabel missing"

  hdr "CSS / HTML"
  local ORPH; ORPH=$(grep -cE '^\{' src/styles.css)
  [ "$ORPH" = "0" ] && ok "no orphan CSS rules" || bad "$ORPH orphan '{' rules in styles.css (missing *)"
  [ "$(grep -c '<script>' src/index.html)" = "0" ] && ok "no inline scripts" || bad "inline script present"
  grep -q 'id="quality-select"' src/index.html && ok "quality select" || bad "quality select missing"

  hdr "RUST / CONFIG / BINARIES"
  [ -f src-tauri/src/pot_server.rs ] && ok "pot_server.rs exists" || bad "pot_server.rs missing"
  grep -q 'pot_server' src-tauri/src/lib.rs && ok "lib.rs wires pot_server" || bad "lib.rs missing pot_server"
  grep -qE '1_?798_?761_?600|EXPIRY' src-tauri/src/lib.rs && ok "expiry gate present" || bad "expiry gate missing"
  "$PY" -c "import json,sys;sys.exit(0 if 'tauri' not in json.load(open('src-tauri/tauri.conf.json')) else 1)" \
    && ok "tauri.conf.json: no nested 'tauri' key" || bad "tauri.conf.json: nested 'tauri' key (build blocker)"
  grep -q 'binaries/d3khan-node' src-tauri/tauri.conf.json && ok "externalBin has d3khan-node" || bad "externalBin missing node"
  local V1 V2 V3
  V1=$("$PY" -c "import json;print(json.load(open('package.json'))['version'])" 2>/dev/null)
  V2=$("$PY" -c "import json;print(json.load(open('src-tauri/tauri.conf.json'))['version'])" 2>/dev/null)
  V3=$(grep -m1 '^version' src-tauri/Cargo.toml 2>/dev/null | cut -d'"' -f2)
  [ -n "$V1" ] && [ "$V1" = "$V2" ] && [ "$V1" = "$V3" ] && ok "version consistent: $V1" || bad "version mismatch pkg=$V1 tauri=$V2 cargo=$V3"
  local sc
  for sc in searcher downloader; do
    local B="src-tauri/binaries/${sc}-${TRIPLE}"
    if [ -x "$B" ]; then
      if [ -n "$(find src-tauri/python -name '*.py' -newer "$B" 2>/dev/null | head -1)" ]; then
        bad "$sc binary STALE (python newer)"
      else ok "$sc binary current"; fi
    else bad "$sc binary missing"; fi
  done
  [ -x "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}" ] && ok "ffmpeg bundled" || bad "ffmpeg missing"
  [ -x "src-tauri/binaries/d3khan-node-${TRIPLE}" ] && ok "node bundled (PO tokens)" || bad "node missing (PO tokens off)"
  [ -f src-tauri/resources/pot-server/server/build/main.js ] && ok "bgutil script" || bad "bgutil script missing"
  grep -q 'Refusing to build' run.sh && bad "run.sh refuses build on optional missing" || ok "run.sh tolerant"
  grep -q 'cargo tauri dev' run.sh && ok "run.sh has dev path" || bad "run.sh release-only"

  hdr "SCORECARD"
  echo "  PASS ${#OK[@]}   FAIL ${#BAD[@]}"
  local x
  if [ ${#BAD[@]} -gt 0 ]; then
    echo
    echo "  BROKEN — fix in this order:"
    local i=1
    for x in "${BAD[@]}"; do echo "    $i) $x"; i=$((i+1)); done
  else
    echo "  ✓ nothing known is broken in the local tree"
  fi
  return 0
}
main "$@"
