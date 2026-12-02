#!/usr/bin/env bash
# isolate_cookies.sh — are cookies actually reaching the frozen downloader?
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local U="https://www.youtube.com/watch?v=5l2NIw1GKlc"
  local CFG="$HOME/.config/d3khan-song-saver/cookies.json"
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  mkdir -p ".backups_iso_$STAMP"
  cp src-tauri/python/downloader.py ".backups_iso_$STAMP/" 2>/dev/null
  echo "backup -> .backups_iso_$STAMP/"

  echo
  echo "── 1. Make the silent failure loud + dump effective opts ──"
  "$PY" - <<'PYEOF'
import re, pathlib, py_compile
p = pathlib.Path("src-tauri/python/downloader.py"); s = p.read_text(encoding="utf-8")

if "RUNTIME_OPTS_FAILED" not in s:
    pat = r'([ \t]*)try:\s*\n[ \t]*opts\.update\(youtube\.runtime_opts\(\)\)\s*\n[ \t]*except Exception:\s*\n[ \t]*pass'
    def loud(m):
        i = m.group(1)
        return (i + "try:\n" + i + "    opts.update(youtube.runtime_opts())\n"
                + i + "except Exception as _e:\n" + i + "    import sys as _s\n"
                + i + '    _s.stderr.write("RUNTIME_OPTS_FAILED %r\\n" % (_e,))')
    s, n = re.subn(pat, loud, s, count=1)
    print("  ✓ silent except now reports" if n else "  ! try-block not matched")

if "OPTS_DUMP" not in s:
    def dump(m):
        i = m.group(1)
        return (i + "import os as _o, sys as _sy, json as _j\n"
                + i + 'if _o.environ.get("D3KHAN_DEBUG_OPTS"):\n'
                + i + '    _keys = ("cookiesfrombrowser", "cookiefile", "js_runtimes", "extractor_args", "format")\n'
                + i + '    _sy.stderr.write("OPTS_DUMP " + _j.dumps({k: str(opts.get(k)) for k in _keys}) + "\\n")\n'
                + m.group(0))
    s, n = re.subn(r'^([ \t]*)with yt_dlp\.YoutubeDL\(opts\) as ydl:', dump, s, count=1, flags=re.M)
    print("  ✓ opts dump added" if n else "  ! YoutubeDL anchor not matched")

p.write_text(s, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
PYEOF

  echo
  echo "── 2. Rebuild downloader only ──"
  local COL="--collect-all yt_dlp --collect-submodules yt_dlp_plugins --collect-all jeepney --collect-all secretstorage"
  local m
  for m in ytmusicapi spotify_scraper httpx httpcore anyio Cryptodome; do
    if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
      COL="$COL --collect-all $m"
    elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
  done
  if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level ERROR \
      --name downloader $COL --exclude-module gi --exclude-module tkinter \
      --exclude-module spotify_scraper.cli src-tauri/python/downloader.py >/dev/null 2>&1; then
    cp -f dist/downloader "src-tauri/binaries/downloader-${TRIPLE}"
    chmod +x "src-tauri/binaries/downloader-${TRIPLE}"; touch "src-tauri/binaries/downloader-${TRIPLE}"
    rm -rf build dist downloader.spec
    echo "  ✓ rebuilt"
  else echo "  ✗ build failed"; return 2; fi

  echo
  echo "── 3. A/B: does the searcher need cookies at all? ──"
  local SB="src-tauri/binaries/searcher-${TRIPLE}"
  local O; O=$(mktemp)
  "$SB" --formats "$U" best > "$O" 2>&1
  grep -q '"qualities"' "$O" && echo "  WITH cookies.json   : ✓ qualities" || echo "  WITH cookies.json   : ✗ blocked"
  grep -ic 'cookie' "$O" | sed 's/^/    cookie mentions: /'
  if [ -f "$CFG" ]; then
    mv "$CFG" "$CFG.off"
    "$SB" --formats "$U" best > "$O" 2>&1
    grep -q '"qualities"' "$O" && echo "  WITHOUT cookies.json: ✓ qualities  ← cookies were never the reason" \
                               || echo "  WITHOUT cookies.json: ✗ blocked  ← cookies ARE doing the work"
    mv "$CFG.off" "$CFG"
  else
    echo "  · no cookies.json to toggle"
  fi

  echo
  echo "── 4. Frozen downloader: effective opts + full trail ──"
  local T; T=$(mktemp -d)
  D3KHAN_DEBUG_OPTS=1 "src-tauri/binaries/downloader-${TRIPLE}" "$U" "$T/t" \
    "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}" "" "" audio 0 best > "$T/log" 2>&1
  grep -E 'OPTS_DUMP|RUNTIME_OPTS_FAILED' "$T/log" | sed 's/^/  /'
  grep -inE 'cookie|secretstorage|jeepney|keyring|javascript runtime' "$T/log" | head -8 | sed 's/^/  /'
  if find "$T" -name 't.*' ! -name '*.part' | grep -q .; then
    echo "  ✓ DOWNLOAD WORKED"
  else
    echo "  ✗ blocked — first error:"; grep -m1 'ERROR' "$T/log" | cut -c1-160 | sed 's/^/    /'
  fi
  rm -rf "$T" "$O"

  echo
  echo "Read it like this:"
  echo "  OPTS_DUMP shows cookiesfrombrowser=None  → runtime_opts isn't applying it (see RUNTIME_OPTS_FAILED)"
  echo "  OPTS_DUMP shows the chrome tuple + still blocked → cookies load but YouTube wants PO tokens"
  echo "  Step 3 'without cookies: ✓' → searcher success was luck, cookies broken in both"
  return 0
}
main "$@"
