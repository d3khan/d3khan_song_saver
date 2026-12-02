#!/usr/bin/env bash
# fix_downloader_import.sh — the NameError that blocked every download.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  mkdir -p ".backups_imp_$STAMP"
  cp src-tauri/python/downloader.py src-tauri/python/providers/youtube.py ".backups_imp_$STAMP/" 2>/dev/null
  echo "backups -> .backups_imp_$STAMP/"

  echo
  echo "── 1. downloader.py: import the module it calls ──"
  grep -n 'youtube\.' src-tauri/python/downloader.py | sed 's/^/  uses: /'
  "$PY" - <<'PYEOF'
import pathlib, re, py_compile
p = pathlib.Path("src-tauri/python/downloader.py"); s = p.read_text(encoding="utf-8")
if "from providers import youtube as _yt" not in s:
    s2, n = re.subn(r'([ \t]*)opts\.update\(youtube\.runtime_opts\(\)\)',
        lambda m: (m.group(1) + "from providers import youtube as _yt\n"
                 + m.group(1) + "opts.update(_yt.runtime_opts())"), s, count=1)
    if n:
        p.write_text(s2, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
        print("  ✓ local import added — NameError gone")
    else:
        print("  ! call site not matched")
else:
    print("  · already imported")
PYEOF

  echo
  echo "── 2. youtube.py: per-user browser auto-detection ──"
  "$PY" - <<'PYEOF'
import pathlib, re, py_compile
p = pathlib.Path("src-tauri/python/providers/youtube.py"); s = p.read_text(encoding="utf-8")

if "def _detect_browser" not in s:
    H = '''def _detect_browser():
    """First installed browser with a cookie DB. Used when config says "auto",
    so a released build works on any user's machine, not just the dev's."""
    import glob
    home = os.path.expanduser("~")
    cands = [
        ("chrome",   os.path.join(home, ".config", "google-chrome", "*", "Cookies")),
        ("chromium", os.path.join(home, ".config", "chromium", "*", "Cookies")),
        ("brave",    os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "*", "Cookies")),
        ("edge",     os.path.join(home, ".config", "microsoft-edge", "*", "Cookies")),
        ("firefox",  os.path.join(home, ".mozilla", "firefox", "*", "cookies.sqlite")),
        ("firefox",  os.path.join(home, "snap", "firefox", "common", ".mozilla", "firefox", "*", "cookies.sqlite")),
    ]
    for name, pat in cands:
        for hit in glob.glob(pat):
            return name, (os.path.dirname(hit) if name == "firefox" else None)
    return None, None


'''
    m = re.search(r'^def runtime_opts\(', s, re.M)
    if m:
        s = s[:m.start()] + H + s[m.start():]
        print("  ✓ _detect_browser added")
    else:
        print("  ! runtime_opts not found")

if '_b == "auto"' not in s:
    old = r'[ \t]*if cc\.get\("browser"\):\s*\n[ \t]*opts\["cookiesfrombrowser"\] = \(cc\["browser"\], cc\.get\("profile"\), None, None\)'
    new_fn = lambda m: (
        '            _b = cc.get("browser")\n'
        '            if _b == "auto":\n'
        '                _b, _p = _detect_browser()\n'
        '            else:\n'
        '                _p = cc.get("profile")\n'
        '            if _b:\n'
        '                opts["cookiesfrombrowser"] = (_b, _p, None, None)')
    s, n = re.subn(old, new_fn, s, count=1)
    print("  ✓ auto resolution wired" if n else "  ! cookie block not matched")

p.write_text(s, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
PYEOF

  echo
  echo "── 3. Set your config to auto (works for any user) ──"
  mkdir -p "$HOME/.config/d3khan-song-saver"
  "$PY" - <<'PY'
import json, os, pathlib, sys
sys.path.insert(0, "src-tauri/python")
p = pathlib.Path(os.path.expanduser("~/.config/d3khan-song-saver/cookies.json"))
p.write_text(json.dumps({"browser": "auto", "profile": None}, indent=2) + "\n")
from providers import youtube as y
print("  detected on this machine:", y._detect_browser())
print("  runtime_opts cookies:", y.runtime_opts().get("cookiesfrombrowser"))
PY

  echo
  echo "── 4. Rebuild downloader ──"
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
  echo "── 5. Prove it ──"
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
