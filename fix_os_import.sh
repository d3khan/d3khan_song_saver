#!/usr/bin/env bash
# fix_os_import.sh — module-level `import os` so _detect_browser() works.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  mkdir -p ".backups_os_$STAMP"
  cp src-tauri/python/providers/youtube.py ".backups_os_$STAMP/" 2>/dev/null
  echo "backup -> .backups_os_$STAMP/"

  echo
  echo "── 1. Add module-level import os ──"
  "$PY" - <<'PYEOF'
import pathlib, re, py_compile
p = pathlib.Path("src-tauri/python/providers/youtube.py")
s = p.read_text(encoding="utf-8")
if re.search(r'^import os\s*$', s, re.M):
    print("  · already imported at module level")
else:
    s2, n = re.subn(r'^import (?:re|sys|yt_dlp)\b',
                    lambda m: "import os\n" + m.group(0), s, count=1, flags=re.M)
    if not n:
        s2 = "import os\n" + s
    p.write_text(s2, encoding="utf-8")
    py_compile.compile(str(p), doraise=True)
    print("  ✓ import os added at module level")
PYEOF

  echo
  echo "── 2. Verify BEFORE building (this is what was silently failing) ──"
  ( cd src-tauri/python && "$PY" -c "
from providers import youtube as y
print('  _detect_browser():', y._detect_browser())
o = y.runtime_opts()
print('  cookiesfrombrowser:', o.get('cookiesfrombrowser'))
print('  js_runtimes      :', o.get('js_runtimes'))
assert o.get('cookiesfrombrowser'), 'cookies still None — do not build'
assert o.get('js_runtimes'), 'js_runtimes still None — do not build'
print('  ✓ both present')
" ) || { echo "  ✗ verification failed — nothing rebuilt"; return 1; }

  echo
  echo "── 3. Rebuild BOTH (youtube.py is in both) ──"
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
  echo "── 4. Prove it: frozen downloader, real file ──"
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
