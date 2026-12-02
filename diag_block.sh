#!/usr/bin/env bash
# diag_block.sh — Shorts geometry, PO plugin bundling, cookie/throttle options.
#   ./diag_block.sh            diagnose + fix bundling + rebuild searcher
#   ./diag_block.sh --no-build diagnose only
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }
  local BUILD=1; [ "${1:-}" = "--no-build" ] && BUILD=0
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local SB="src-tauri/binaries/searcher-${TRIPLE}"
  local LOG=/tmp/d3khan-pot-server.log
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_block_$STAMP"; mkdir -p "$BK"
  cp run.sh src-tauri/python/providers/youtube.py "$BK/" 2>/dev/null
  echo "backups -> $BK/"

  echo
  echo "── 1. Shorts: does the id extract, and do video tiers survive the cap? ──"
  grep -q '/shorts/' src-tauri/python/providers/youtube.py \
    && echo "  ✓ _vid() matches /shorts/" || echo "  ✗ /shorts/ not in _vid()"
  local SURL="https://www.youtube.com/shorts/aqz-KE-bpKQ"
  local O; O=$(mktemp)
  "$PY" src-tauri/python/searcher.py --formats "$SURL" best > "$O" 2>&1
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
    print("  video tiers: %d   audio tiers: %d" % (len(v), len(a)))
    if not v and a:
        print("  ✗ CONFIRMED: vertical video filtered out by the height cap")
    for q in v[:4]:
        print("    %sp fps=%s" % (q.get("height"), q.get("fps")))
PY
  rm -f "$O"

  echo
  echo "── 2. Is the PO plugin installed, and under what module names? ──"
  "$PY" - <<'PY'
import pkgutil
try:
    import yt_dlp_plugins
    names = [m.name for m in pkgutil.walk_packages(list(yt_dlp_plugins.__path__), "yt_dlp_plugins.")]
    pot = [n for n in names if "pot" in n.lower() or "bgutil" in n.lower()]
    print("  ✓ yt_dlp_plugins present, %d modules" % len(names))
    for n in pot: print("    ", n)
    if not pot: print("  ✗ no bgutil/pot module found")
except Exception as e:
    print("  ✗ yt_dlp_plugins not importable:", e)
PY

  echo
  echo "── 3. Does the FROZEN binary actually request PO tokens? ──"
  local BEFORE=0 AFTER=0
  [ -f "$LOG" ] && BEFORE=$(wc -c < "$LOG")
  if [ -x "$SB" ]; then
    "$SB" --formats "https://www.youtube.com/watch?v=dQw4w9WgXcQ" best >/dev/null 2>&1
    sleep 1
    [ -f "$LOG" ] && AFTER=$(wc -c < "$LOG")
    if [ "$AFTER" -gt "$BEFORE" ]; then
      echo "  ✓ server log grew ($BEFORE → $AFTER) — plugin IS calling the server"
    else
      echo "  ✗ server log unchanged — frozen sidecar is NOT using PO tokens"
    fi
  else
    echo "  · searcher binary missing"
  fi
  grep -q 'yt_dlp_plugins' run.sh && echo "  ✓ run.sh collects yt_dlp_plugins" || echo "  ✗ run.sh does NOT collect yt_dlp_plugins"

  echo
  echo "── 4. Fix bundling + add cookie/throttle options ──"
  python3 - <<'PYEOF'
import pathlib, re
p = pathlib.Path("run.sh"); s = p.read_text(encoding="utf-8"); n = 0
if "yt_dlp_plugins" not in s:
    s2 = s.replace("for m in yt_dlp ytmusicapi", "for m in yt_dlp yt_dlp_plugins ytmusicapi", 1)
    if s2 != s: s = s2; n += 1
    s2 = s.replace('for sc in "${TODO[@]}"; do',
                   'COL="$COL --collect-submodules yt_dlp_plugins"\nfor sc in "${TODO[@]}"; do', 1)
    if s2 != s: s = s2; n += 1
    s2 = s.replace('local COLLECT="--collect-all ytmusicapi --collect-all yt_dlp"',
                   'local COLLECT="--collect-all ytmusicapi --collect-all yt_dlp --collect-submodules yt_dlp_plugins"', 1)
    if s2 != s: s = s2; n += 1
    if n: p.write_text(s, encoding="utf-8")
print("  ✓ run.sh collects yt_dlp_plugins" if n else "  · run.sh already collects it")

y = pathlib.Path("src-tauri/python/providers/youtube.py"); t = y.read_text(encoding="utf-8")
if "D3KHAN_COOKIES" not in t:
    add = '''    # Optional: share a real browser session (this is what makes
    # "watch a video in your browser" actually count) and back off on 429.
    br = os.environ.get("D3KHAN_COOKIES_BROWSER")
    if br:
        opts["cookiesfrombrowser"] = (br, None, None, None)
    cf = os.environ.get("D3KHAN_COOKIES")
    if cf and os.path.isfile(cf):
        opts["cookiefile"] = cf
    opts.setdefault("retry_sleep_functions", {"http": lambda n: min(30, 2 ** n)})
'''
    t2, k = re.subn(r'(\n[ \t]*)(url = os\.environ\.get\("YTDLP_POT_URL"\))',
                    lambda m: "\n" + add + m.group(1) + m.group(2), t, count=1)
    if k:
        y.write_text(t2, encoding="utf-8")
        import py_compile; py_compile.compile(str(y), doraise=True)
        print("  ✓ cookies + 429 backoff added to runtime_opts()")
    else:
        print("  ! runtime_opts anchor not found — cookies not added")
else:
    print("  · cookie options already present")
PYEOF

  if [ $BUILD -eq 1 ]; then
    echo
    echo "── 5. Rebuild searcher with the plugin ──"
    local COL="--collect-all yt_dlp --collect-submodules yt_dlp_plugins"
    for m in ytmusicapi spotify_scraper httpx httpcore anyio; do
      if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
        COL="$COL --collect-all $m"
      elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
    done
    if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level WARN \
        --name searcher $COL --exclude-module gi --exclude-module tkinter \
        --exclude-module spotify_scraper.cli src-tauri/python/searcher.py; then
      cp -f dist/searcher "$SB"; chmod +x "$SB"; touch "$SB"
      rm -rf build dist searcher.spec
      echo "  ✓ rebuilt"
    else echo "  ✗ build failed"; return 2; fi

    echo
    echo "── 6. Re-test PO usage ──"
    local B2=0 A2=0
    [ -f "$LOG" ] && B2=$(wc -c < "$LOG")
    "$SB" --formats "https://www.youtube.com/watch?v=dQw4w9WgXcQ" best >/dev/null 2>&1
    sleep 1
    [ -f "$LOG" ] && A2=$(wc -c < "$LOG")
    [ "$A2" -gt "$B2" ] && echo "  ✓ PO tokens now requested by the frozen binary" \
                        || echo "  ✗ still no PO requests — paste section 2 output"
  fi

  echo
  echo "downloader needs the same rebuild:  ./run.sh"
  echo "To share your browser session (fixes the 'watch a video' advice):"
  echo "  D3KHAN_COOKIES_BROWSER=firefox cargo tauri dev"
  return 0
}
main "$@"
