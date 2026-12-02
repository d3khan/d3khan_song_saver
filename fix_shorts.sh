#!/usr/bin/env bash
# fix_shorts.sh — allow vertical videos (Shorts) to pass the 1080p height cap.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local SB="src-tauri/binaries/searcher-${TRIPLE}"

  echo "── 1. Patch searcher.py: min(height, width) > cap ──"
  "$PY" - <<'PYEOF'
import pathlib, re, py_compile
p = pathlib.Path("src-tauri/python/searcher.py"); s = p.read_text(encoding="utf-8")

# Find the height cap check in cmd_formats
old = r'if h > cap:\s*\n\s*continue'
new = '''w = f.get("width") or 0
                if min(h, w or h) > cap:
                    continue'''

s2, n = re.subn(old, new, s, count=1)
if n:
    p.write_text(s2, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
    print("  ✓ Shorts geometry fix applied")
else:
    print("  ! pattern not found — check searcher.py manually")
PYEOF

  echo
  echo "── 2. Rebuild searcher ──"
  local COL="--collect-all yt_dlp --collect-submodules yt_dlp_plugins --collect-all jeepney --collect-all secretstorage"
  local m
  for m in ytmusicapi spotify_scraper httpx httpcore anyio Cryptodome; do
    if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
      COL="$COL --collect-all $m"
    elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
  done
  if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level ERROR \
      --name searcher $COL --exclude-module gi --exclude-module tkinter \
      --exclude-module spotify_scraper.cli src-tauri/python/searcher.py >/dev/null 2>&1; then
    cp -f dist/searcher "$SB"; chmod +x "$SB"; touch "$SB"
    rm -rf build dist searcher.spec
    echo "  ✓ searcher rebuilt"
  else echo "  ✗ build failed"; return 2; fi

  echo
  echo "── 3. Prove it: probe a real Short ──"
  local O; O=$(mktemp)
  "$SB" --formats "https://www.youtube.com/shorts/aqz-KE-bpKQ" best > "$O" 2>&1
  "$PY" - "$O" <<'PY'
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
rows = None
for l in open(sys.argv[1]):
    l = l.strip()
    if l.startswith("{"):
        try: rows = find(json.loads(l), "qualities") or rows
        except Exception: pass
if rows is None:
    print("  ✗ no qualities:", open(sys.argv[1]).read()[:200])
else:
    v = [q for q in rows if q.get("type") == "video"]
    a = [q for q in rows if q.get("type") == "audio"]
    print("  ✓ video tiers: %d   audio tiers: %d" % (len(v), len(a)))
    if v:
        print("  ✓ SHORTS WORK — vertical video tiers survived the cap")
        for q in v[:3]:
            print("    %sx%s fps=%s" % (q.get("width"), q.get("height"), q.get("fps")))
    else:
        print("  ✗ still no video tiers")
PY
  rm -f "$O"
  return 0
}
main "$@"
