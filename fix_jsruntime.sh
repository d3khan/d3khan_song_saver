#!/usr/bin/env bash
# fix_jsruntime.sh — correct js_runtimes dict, discovered from the installed yt-dlp.
#   ./fix_jsruntime.sh            discover + patch + rebuild searcher + probe
#   ./fix_jsruntime.sh --no-build discover + patch only
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/python/providers/youtube.py ] || { echo "FATAL: run from repo root"; return 1; }
  local BUILD=1; [ "${1:-}" = "--no-build" ] && BUILD=0
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')

  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_jsrt_$STAMP"; mkdir -p "$BK"
  cp src-tauri/python/providers/youtube.py "$BK/"
  echo "backup -> $BK/"

  echo
  echo "── 1. Discover schema + patch runtime_opts ──"
  "$PY" - <<'PYEOF'
import os, re, pathlib, sys
import yt_dlp

def find_node():
    try: arch = os.uname().machine
    except Exception: arch = "x86_64"
    for r in ("src-tauri/binaries", "binaries"):
        for n in ("d3khan-node-%s-unknown-linux-gnu" % arch, "d3khan-node"):
            p = os.path.join(r, n)
            if os.path.isfile(p) and os.access(p, os.X_OK):
                return os.path.abspath(p)
    return None

node = find_node()
print("  node:", node or "NOT FOUND")

root = pathlib.Path(yt_dlp.__file__).parent
val_src, val_file = "", None
for f in root.rglob("*.py"):
    try: t = f.read_text(errors="replace")
    except Exception: continue
    if "Invalid js_runtimes format" in t:
        val_file = f
        i = t.index("Invalid js_runtimes format")
        s = t.rfind("\ndef ", 0, i)
        e = t.find("\ndef ", i)
        val_src = t[s:(e if e > 0 else len(t))]
        break

if val_src:
    print("  validator:", val_file.relative_to(root))
    for line in val_src.splitlines()[:40]:
        print("   ", line)
else:
    print("  ! validator source not located")

def constructs(cfg):
    try:
        y = yt_dlp.YoutubeDL({"quiet": True, "no_warnings": True, "js_runtimes": cfg})
        y.close()
        return True
    except Exception as e:
        return "js_runtimes" not in str(e)

oracle = not constructs(["node:/bin/true"])
print("  construction validates js_runtimes:", oracle)

plausible = {"path", "location", "executable", "command", "bin", "exe", "binary", "filepath"}
src_keys = [k for k in re.findall(r"""\.get\(\s*['"]([a-z_]+)['"]""", val_src) if k in plausible]
cands, seen = [], set()
for k in src_keys + ["path", "location", "executable", "command", "bin"]:
    if k not in seen:
        seen.add(k); cands.append(k)

chosen = None
if node and oracle:
    for k in cands:
        if constructs({"node": {k: node}}):
            chosen = k; print("  ✓ accepted config key:", k); break
if chosen is None:
    chosen = src_keys[0] if src_keys else "path"
    print("  · using key from source:", chosen)

p = pathlib.Path("src-tauri/python/providers/youtube.py")
s = p.read_text(encoding="utf-8")
NEW = '''def runtime_opts():
    """Point yt-dlp at the bundled Node (EJS) and the PO-token server.

    js_runtimes must be a dict {runtime: {config}} — never the raw CLI list.
    """
    import os
    opts = {}
    node = _find_node()
    if node:
        opts["js_runtimes"] = {"node": {"__KEY__": node}}
    url = os.environ.get("YTDLP_POT_URL")
    if url:
        ea = opts.setdefault("extractor_args", {})
        ea.setdefault("youtubepot-bgutilhttp", {"base_url": [url]})
    return opts


'''.replace("__KEY__", chosen)

s2, n = re.subn(r'^def runtime_opts\(\).*?(?=^def |^class )', NEW, s, flags=re.M | re.S)
if not n:
    raise SystemExit("  ✗ runtime_opts() not matched — nothing changed")
p.write_text(s2, encoding="utf-8")
import py_compile; py_compile.compile(str(p), doraise=True)
print("  ✓ runtime_opts rewritten (parse_options fallback removed)")
PYEOF
  [ $? -eq 0 ] || { echo "  ✗ failed — restore from $BK/"; return 1; }

  echo
  echo "── 2. Verify ──"
  ( cd src-tauri/python && "$PY" -c "
from providers import youtube as y
o = y.runtime_opts()
print('  js_runtimes =', o.get('js_runtimes'))
print('  extractor_args =', o.get('extractor_args'))
import yt_dlp
yt_dlp.YoutubeDL(dict(o, quiet=True, no_warnings=True)).close()
print('  ✓ YoutubeDL accepts these opts')
" ) || { echo "  ✗ opts rejected"; return 1; }

  if [ $BUILD -eq 1 ]; then
    echo
    echo "── 3. Rebuild searcher ──"
    local COL="--collect-all yt_dlp"
    for m in ytmusicapi spotify_scraper httpx httpcore anyio bgutil_ytdlp_pot_provider; do
      if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
        COL="$COL --collect-all $m"
      elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
    done
    if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level WARN \
        --name searcher $COL --exclude-module gi --exclude-module tkinter \
        --exclude-module spotify_scraper.cli src-tauri/python/searcher.py; then
      mkdir -p src-tauri/binaries
      cp -f dist/searcher "src-tauri/binaries/searcher-${TRIPLE}"
      chmod +x "src-tauri/binaries/searcher-${TRIPLE}"; touch "src-tauri/binaries/searcher-${TRIPLE}"
      rm -rf build dist searcher.spec
      echo "  ✓ searcher rebuilt"
    else echo "  ✗ build failed"; return 2; fi
  fi

  echo
  echo "── 4. Live probe (real extraction this time) ──"
  local O; O=$(mktemp); local T0=$SECONDS
  YTDLP_POT_URL="http://127.0.0.1:4416" "$PY" src-tauri/python/searcher.py \
    --formats "https://www.youtube.com/watch?v=dQw4w9WgXcQ" best > "$O" 2>&1
  echo "  elapsed: $((SECONDS-T0))s"
  grep -q "No supported JavaScript runtime" "$O" && echo "  ✗ JS runtime still not used" || echo "  ✓ no JS-runtime warning"
  grep -q "Invalid js_runtimes" "$O" && echo "  ✗ format still rejected" || echo "  ✓ format accepted"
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
rows = err = None
for l in open(sys.argv[1]):
    l = l.strip()
    if l.startswith("{"):
        try:
            o = json.loads(l)
            rows = find(o, "qualities") or rows
            err = find(o, "message") or err
        except Exception: pass
if rows is None:
    print("  ✗ no qualities:", err or open(sys.argv[1]).read()[:300])
else:
    a = [q for q in rows if q.get("type") == "audio"]
    v = [q for q in rows if q.get("type") == "video"]
    print("  ✓ audio rows: %d   video rows: %d" % (len(a), len(v)))
    for q in v[:3] + a[:2]:
        b = q.get("size_bytes") or 0
        tag = (str(q.get("height")) + "p") if q.get("type") == "video" else (str(q.get("abr")) + "kbps")
        print("    %-6s %-9s %s" % (q.get("type"), tag, ("%.1f MB" % (b/1048576)) if b else "size unknown"))
PY
  rm -f "$O"
  echo
  echo "If sizes appear: launch with  cargo tauri dev"
  echo "downloader.py still needs its rebuild — next ./run.sh handles it."
  return 0
}
main "$@"
