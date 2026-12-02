#!/usr/bin/env bash
# fix_auto_browser.sh — replace "auto" with the detected browser name.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  mkdir -p ".backups_auto_$STAMP"
  cp src-tauri/python/providers/youtube.py ".backups_auto_$STAMP/" 2>/dev/null
  echo "backup -> .backups_auto_$STAMP/"

  echo
  echo "── 1. Fix: when config says 'auto', use _detect_browser() result ──"
  "$PY" - <<'PYEOF'
import pathlib, re, py_compile
p = pathlib.Path("src-tauri/python/providers/youtube.py"); s = p.read_text(encoding="utf-8")

# The broken block looks like:
#   _b = cc.get("browser")
#   if _b == "auto":
#       _b, _p = _detect_browser()
#   else:
#       _p = cc.get("profile")
#   if _b:
#       opts["cookiesfrombrowser"] = (_b, _p, None, None)
#
# But the actual code is passing "auto" directly. Find and replace it.

old = r'[ \t]*_b = cc\.get\("browser"\)\s*\n[ \t]*if _b == "auto":\s*\n[ \t]*_b, _p = _detect_browser\(\)\s*\n[ \t]*else:\s*\n[ \t]*_p = cc\.get\("profile"\)\s*\n[ \t]*if _b:\s*\n[ \t]*opts\["cookiesfrombrowser"\] = \(_b, _p, None, None\)'

new = '''            _b = cc.get("browser")
            if _b == "auto":
                _b, _p = _detect_browser()
            else:
                _p = cc.get("profile")
            if _b:
                opts["cookiesfrombrowser"] = (_b, _p, None, None)'''

s2, n = re.subn(old, new, s, count=1)
if n:
    p.write_text(s2, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
    print("  ✓ auto→detected browser logic fixed")
else:
    print("  ! pattern not matched — checking what's actually there...")
    # Find the cookie block
    m = re.search(r'if cc\.get\("browser"\):.*?(?=\n[ \t]*if cc\.get\("cookiefile"\)|\Z)', s, re.S)
    if m:
        print("  Current cookie block:")
        for line in m.group(0).split('\n')[:10]:
            print("   ", line)
    else:
        print("  ! cookie block not found")
PYEOF

  echo
  echo "── 2. Verify BEFORE building ──"
  ( cd src-tauri/python && "$PY" -c "
from providers import youtube as y
o = y.runtime_opts()
cb = o.get('cookiesfrombrowser')
print('  cookiesfrombrowser:', cb)
assert cb and cb[0] != 'auto', 'still auto — do not build'
print('  ✓ browser name resolved')
" ) || { echo "  ✗ verification failed"; return 1; }

  echo
  echo "── 3. Rebuild BOTH ──"
  local COL="--collect-all yt_dlp --collect-submodules yt_dlp_plugins --collect-all jeepney --collect-all secretstorage"
  local m
  for m in ytmusicapi spotify_scraper httpx httpcore anyio Cryptodome; do
    if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
      COL="$COL --collect-all $m"
    elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
  done
  local sc
  for sc in searcher downloader; do
    if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level ERROR \
        --name "$sc" $COL --exclude-module gi --exclude-module tkinter \
        --exclude-module spotify_scraper.cli "src-tauri/python/${sc}.py" >/dev/null 2>&1; then
      cp -f "dist/$sc" "src-tauri/binaries/${sc}-${TRIPLE}"
      chmod +x "src-tauri/binaries/${sc}-${TRIPLE}"; touch "src-tauri/binaries/${sc}-${TRIPLE}"
      echo "  ✓ $sc rebuilt"
    else echo "  ✗ $sc build failed"; return 2; fi
  done
  rm -rf build dist ./*.spec

  echo
  echo "── 4. Prove it ──"
  local T; T=$(mktemp -d)
  D3KHAN_DEBUG_OPTS=1 "src-tauri/binaries/downloader-${TRIPLE}" \
    "https://www.youtube.com/watch?v=5l2NIw1GKlc" "$T/t" \
    "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}" "" "" audio 0 best > "$T/log" 2>&1
  grep -E 'OPTS_DUMP|RUNTIME_OPTS_FAILED' "$T/log" | sed 's/^/  /'
  if find "$T" -name 't.*' ! -name '*.part' | grep -q .; then
    echo "  ✓ DOWNLOAD WORKED — $(du -h "$T"/t.* | cut -f1)"
  else
    echo "  ✗ still blocked:"; grep -m1 ERROR "$T/log" | cut -c1-140 | sed 's/^/    /'
  fi
  rm -rf "$T"
  return 0
}
main "$@"
