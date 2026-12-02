#!/usr/bin/env bash
# check_ytm.sh — READ-ONLY: do YTM links yield real title + artist?
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/python/providers/youtube.py ] || { echo "FATAL: run from repo root"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local Y="src-tauri/python/providers/youtube.py"
  local SB="src-tauri/binaries/searcher-${TRIPLE}"

  echo "── 1. Is the fix in the source? ──"
  grep -q 'FULL = ' "$Y" && echo "  ✓ FULL extraction opts present" || echo "  ✗ no FULL opts (still flat → stubs)"
  grep -q '_ytm_meta' "$Y" && echo "  ✓ ytmusicapi metadata fallback present" || echo "  ✗ no metadata fallback"
  grep -q 'Topic' "$Y" && echo "  ✓ '- Topic' artist cleanup present" || echo "  ! no Topic cleanup"
  if grep -A4 '^def single' "$Y" | grep -q 'FLAT'; then
    echo "  ✗ single() still uses FLAT — this is the bug"
  else
    echo "  ✓ single() not using FLAT"
  fi

  echo
  echo "── 2. Is the built sidecar current? ──"
  if [ ! -x "$SB" ]; then
    echo "  ✗ searcher binary missing"
  elif [ -n "$(find src-tauri/python -name '*.py' -newer "$SB" 2>/dev/null | head -1)" ]; then
    echo "  ✗ STALE — python newer than binary; the app runs OLD code"
    echo "    fix: ./run.sh   (rebuilds only what changed)"
  else
    echo "  ✓ binary current"
  fi

  echo
  echo "── 3. Live resolve (one metadata fetch per link) ──"
  local T; T=$(mktemp -d)
  cat > "$T/p.py" <<'PY'
import json, sys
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
tr = None
for l in open(sys.argv[1]):
    l = l.strip()
    if l.startswith("{"):
        try:
            t = find(json.loads(l), "tracks")
            if t is not None: tr = t
        except Exception: pass
if not tr:
    print("  ✗ no tracks returned"); sys.exit(0)
t = tr[0]
title = (t.get("title") or "").strip()
arts = t.get("artists") or []
artist = ", ".join(a for a in arts if a)
dur = (t.get("duration_ms") or t.get("durationMs") or 0) // 1000
bad = (not title) or title.lower() in ("unknown", "none") or artist in ("", "YouTube", "unknown")
print("  %s title=%r artist=%r %ds" % ("✗" if bad else "✓", title[:44], artist[:34], dur))
PY
  local U
  for U in "https://music.youtube.com/watch?v=co90_SWMa4o" \
           "https://music.youtube.com/watch?v=dQw4w9WgXcQ" \
           "https://www.youtube.com/watch?v=co90_SWMa4o"; do
    echo "  $U"
    printf '    source : '
    env -u PYTHONPATH "$PY" src-tauri/python/searcher.py --resolve "$U" > "$T/o" 2>&1
    "$PY" "$T/p.py" "$T/o" | sed 's/^  //'
    if [ -x "$SB" ]; then
      printf '    binary : '
      "$SB" --resolve "$U" > "$T/o" 2>&1
      "$PY" "$T/p.py" "$T/o" | sed 's/^  //'
    fi
  done
  rm -rf "$T"

  echo
  echo "✓ on both lines = YTM links give real title + artist in the app."
  echo "✗ 'YouTube' as artist or empty title = fix not active on that path."
  return 0
}
main "$@"
