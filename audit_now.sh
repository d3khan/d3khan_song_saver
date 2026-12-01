#!/usr/bin/env bash
# audit_now.sh — READ-ONLY health check of the whole repo. Writes nothing but this report.
#   ./audit_now.sh              full audit
#   ./audit_now.sh --probe URL  + live search/size probes
#   ./audit_now.sh --cargo      + cargo check (slow)
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }
  local PROBE="" CARGO=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --probe) PROBE="${2:-}"; shift 2 ;;
      --cargo) CARGO=1; shift ;;
      *) shift ;;
    esac
  done
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local -a OK=() BAD=()
  ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; OK+=("$1"); }
  bad() { printf '  \033[31m✗\033[0m %s\n' "$1"; BAD+=("$1"); }
  hdr() { printf '\n\033[1;34m── %s ──\033[0m\n' "$1"; }
  has() { grep -q "$2" "$1" 2>/dev/null; }
  hasE() { grep -qE "$2" "$1" 2>/dev/null; }

  hdr "PYTHON: syntax + imports"
  local f SY=0
  while IFS= read -r f; do
    "$PY" -m py_compile "$f" 2>/dev/null || { bad "syntax: $f"; SY=1; }
  done < <(find src-tauri/python -name '*.py' 2>/dev/null)
  [ $SY -eq 0 ] && ok "all .py compile"
  ( cd src-tauri/python && "$PY" -c "import providers" ) 2>/dev/null && ok "providers imports" || bad "providers import fails"
  "$PY" -c "import spotify_scraper" 2>/dev/null && ok "spotify_scraper installed" || bad "spotify_scraper missing"
  "$PY" -c "import ytmusicapi" 2>/dev/null && ok "ytmusicapi installed" || bad "ytmusicapi missing"

  hdr "PYTHON: spotify provider"
  has src-tauri/python/providers/spotify.py 'abspath(file)' && bad "spotify: abspath(file) NameError" || ok "spotify: __file__ correct"
  has src-tauri/python/providers/spotify.py 'def init(self)' && bad "spotify: def init(self)" || ok "spotify: __init__ correct"
  has src-tauri/python/providers/spotify.py 'to_dict\|_d(' && ok "spotify: v3 model adapter" || bad "spotify: still dict-only (v3 crash)"
  has src-tauri/python/providers/spotify.py 'get_album' && has src-tauri/python/providers/spotify.py 'get_playlist' \
    && ok "spotify: album+playlist branches" || bad "spotify: album/playlist missing"

  hdr "PYTHON: search modes + sizes"
  has src-tauri/python/providers/ytmusic.py 'filt = "videos"\|filter=filt' && ok "ytmusic: mode filter (songs/videos)" || bad "ytmusic: ignores mode"
  has src-tauri/python/providers/ytmusic.py 'MUSIC_VIDEO_TYPE_ATV' && ok "ytmusic: ATV/OMV ranking" || bad "ytmusic: no ranking"
  has src-tauri/python/providers/youtube.py 'FULL = ' && ok "youtube: full extraction for single links" || bad "youtube: flat extraction stubs YTM links"
  has src-tauri/python/providers/youtube.py '_ytm_meta' && ok "youtube: YTM metadata fallback" || bad "youtube: no metadata fallback"
  has src-tauri/python/providers/__init__.py 'DEFAULT_LIMIT = 20' && ok "limit 20" || bad "limit not 20"
  has src-tauri/python/providers/__init__.py 'split_envelope' && ok "mode envelope parsed" || bad "mode envelope missing"
  has src-tauri/python/searcher.py '_norm_vcodec' && ok "real codec extraction" || bad "codec hardcoded"
  has src-tauri/python/searcher.py '"vcodec": "avc1"' && bad "hardcoded avc1 label" || ok "no placeholder codec"
  has src-tauri/python/searcher.py 'size_kind' && ok "size_kind emitted" || bad "size_kind missing"
  local SUF
  SUF=$(grep -rInEi 'official audio|official video|music video' --include='*.py' --include='*.js' src src-tauri/python 2>/dev/null \
        | grep -vE ':[0-9]+:[[:space:]]*(#|//)' | grep -v '\.bak')
  [ -z "$SUF" ] && ok "no query suffixes" || { bad "suffixes remain:"; printf '%s\n' "$SUF" | sed 's/^/      /'; }

  hdr "JS: parse + tokens"
  if command -v node >/dev/null 2>&1; then
    node --check src/app.js 2>/dev/null && ok "app.js parses" || bad "app.js SyntaxError (buttons dead)"
  else bad "node missing — cannot parse-check"; fi
  [ "$(grep -c 'const isLink =' src/app.js)" = "1" ] && ok "isLink single" || bad "isLink duplicated"
  grep -q 'window\.TAURI\|window\. TAURI' src/app.js && bad "window.TAURI (missing __)" || ok "__TAURI__ correct"
  grep -qE '"DOMContentLoaded "|\( "[a-z-]+ "\)|= >|& &' src/app.js && bad "mangled JS tokens" || ok "no mangled tokens"

  hdr "JS: required behaviours"
  has src/app.js 'hasQuality' && ok "quality gate ON (download needs selection)" || bad "quality gate OFF"
  has src/app.js '__autoPick' && bad "auto-pick bypasses selection" || ok "no auto-pick"
  has src/app.js 'resolve_bulk_input' && bad "bulk uses drop-links call" || ok "bulk resolves per link"
  has src/app.js 'function populateBulkDropdown' && ok "bulk dropdown totals" || bad "populateBulkDropdown missing"
  has src/app.js 'bulk-find-btn' && ok "bulk Find button" || bad "bulk Find button missing"
  has src/app.js 'function sizeLabel' && ok "honest size labels" || bad "sizeLabel missing"
  has src/app.js 'function probeAll' && ok "per-track pricing" || bad "probeAll missing"

  hdr "HTML / CSS"
  [ "$(grep -c '<script>' src/index.html)" = "0" ] && ok "no inline scripts" || bad "inline script present"
  grep -q 'id="quality-select"' src/index.html && ok "quality select present" || bad "quality select missing"
  grep -q 'id="find-btn"' src/index.html && ok "find button present" || bad "find button missing"

  hdr "RUST / CONFIG"
  grep -qE '1_?798_?761_?600' src-tauri/src/lib.rs && bad "EXPIRY TIME-BOMB in lib.rs (~Jan 1 2027)" || ok "no expiry bomb"
  local V1 V2 V3
  V1=$("$PY" -c "import json;print(json.load(open('package.json'))['version'])" 2>/dev/null)
  V2=$("$PY" -c "import json;print(json.load(open('src-tauri/tauri.conf.json'))['version'])" 2>/dev/null)
  V3=$(grep -m1 '^version' src-tauri/Cargo.toml 2>/dev/null | cut -d'"' -f2)
  if [ -n "$V1" ] && [ "$V1" = "$V2" ] && [ "$V1" = "$V3" ]; then ok "version consistent: $V1"; else bad "version mismatch: pkg=$V1 tauri=$V2 cargo=$V3"; fi
  grep -q 'tags' .github/workflows/release.yml 2>/dev/null && ok "release.yml triggers on tags" || bad "release.yml tag trigger missing"
  grep -q 'spotify' .github/workflows/release.yml 2>/dev/null && ok "CI installs spotify deps" || bad "CI missing spotify deps"
  grep -q 'Refusing to build' run.sh && bad "run.sh refuses build on OPTIONAL missing binaries" || ok "run.sh tolerant"
  grep -q 'cargo tauri dev' run.sh && ok "run.sh has dev path" || bad "run.sh release-only"

  if [ $CARGO -eq 1 ]; then
    hdr "CARGO"
    cargo check --manifest-path src-tauri/Cargo.toml -q 2>&1 | tail -5 && ok "cargo check passed" || bad "cargo check failed"
  fi

  if [ -n "$PROBE" ]; then
    hdr "LIVE PROBES"
    local T; T=$(mktemp -d)
    "$PY" src-tauri/python/searcher.py --search "WAP" 20 audio > "$T/a" 2>&1
    "$PY" src-tauri/python/searcher.py --search "WAP" 20 video > "$T/v" 2>&1
    "$PY" src-tauri/python/searcher.py --formats "$PROBE" best > "$T/f" 2>&1
    "$PY" - "$T/a" "$T/v" "$T/f" <<'PY'
import json, sys
def rows(path, key):
    out = None
    for l in open(path):
        l = l.strip()
        if l.startswith("{"):
            try:
                o = json.loads(l)
                def find(o, k):
                    if isinstance(o, dict):
                        if k in o: return o[k]
                        for v in o.values():
                            r = find(v, k)
                            if r is not None: return r
                    elif isinstance(o, list):
                        for v in o:
                            r = find(v, k)
                            if r is not None: return r
                t = find(o, key)
                if t is not None: out = t
            except Exception: pass
    return out or []
a, v, q = rows(sys.argv[1], "tracks"), rows(sys.argv[2], "tracks"), rows(sys.argv[3], "qualities")
ia = {t.get("id") for t in a}; iv = {t.get("id") for t in v}
print("  audio %d / video %d results, overlap %d -> %s" % (len(a), len(v), len(ia & iv),
      "MODES DIFFER" if ia and iv and len(ia & iv) < min(len(ia), len(iv)) else "IDENTICAL/BROKEN"))
vids = [x for x in q if x.get("type") == "video"]
print("  qualities: %d rows (%d video), all avc1: %s, all sized: %s" % (
      len(q), len(vids), all(x.get("vcodec") == "avc1" for x in vids),
      all(x.get("size_bytes") for x in q)))
PY
    rm -rf "$T"
  fi

  hdr "SCORECARD"
  echo "  PASS ${#OK[@]}   FAIL ${#BAD[@]}"
  local x
  for x in "${BAD[@]:-}"; do [ -n "$x" ] && echo "    ✗ $x"; done
  [ ${#BAD[@]} -eq 0 ] && echo "  ✓ no known issues remain in the local tree"
  return 0
}
main "$@"
