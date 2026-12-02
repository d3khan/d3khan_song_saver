#!/usr/bin/env bash
# fix_auth.sh — find a browser cookie source that actually defeats the bot wall.
#   ./fix_auth.sh            discover + test + persist + patch (no rebuild)
#   ./fix_auth.sh --rebuild  also rebuild BOTH sidecars
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }
  local REBUILD=0; [ "${1:-}" = "--rebuild" ] && REBUILD=1
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_auth_$STAMP"; mkdir -p "$BK"
  cp src-tauri/python/providers/youtube.py src-tauri/python/downloader.py "$BK/" 2>/dev/null
  echo "backups -> $BK/   (lib.rs untouched — expiry stays 1_893_456_000)"

  echo
  echo "── 1. Where does the PO plugin actually live? (file-level) ──"
  "$PY" -m pip show -f bgutil-ytdlp-pot-provider 2>/dev/null | grep -E '^(Version|Location)|yt_dlp_plugins|\.py$' | head -20
  find venv -path '*yt_dlp_plugins*' -name '*.py' 2>/dev/null | head -10
  ls ~/.config/yt-dlp/plugins ~/.local/share/yt-dlp/plugins 2>/dev/null | head

  echo
  echo "── 2. Which browsers have a cookie DB? ──"
  local -a NAMES=() PROFILES=()
  add() { NAMES+=("$1"); PROFILES+=("$2"); echo "  ✓ $1  ${2:-<default profile>}"; }
  local d
  for d in "$HOME"/.mozilla/firefox/*/cookies.sqlite; do
    [ -f "$d" ] && add firefox "$(dirname "$d")" && break
  done
  for d in "$HOME"/snap/firefox/common/.mozilla/firefox/*/cookies.sqlite; do
    [ -f "$d" ] && add firefox "$(dirname "$d")" && break
  done
  for b in google-chrome chromium brave-browser; do
    case $b in
      google-chrome) p="$HOME/.config/google-chrome/Default/Cookies"; n=chrome ;;
      chromium)      p="$HOME/.config/chromium/Default/Cookies"; n=chromium ;;
      brave-browser) p="$HOME/.config/BraveSoftware/Brave-Browser/Default/Cookies"; n=brave ;;
    esac
    [ -f "$p" ] && add "$n" ""
  done
  [ ${#NAMES[@]} -eq 0 ] && echo "  ✗ no browser cookie DB found"

  echo
  echo "── 3. Test each against a video that was blocked ──"
  local WINNER="" WPROF=""
  local i
  for i in "${!NAMES[@]}"; do
    local n="${NAMES[$i]}" p="${PROFILES[$i]}"
    printf '  %-9s ' "$n"
    local R
    R=$("$PY" - "$n" "$p" <<'PY'
import os, sys, yt_dlp
browser, profile = sys.argv[1], sys.argv[2]
node = None
arch = os.uname().machine
for r in ("src-tauri/binaries", "binaries"):
    c = os.path.join(r, "d3khan-node-%s-unknown-linux-gnu" % arch)
    if os.access(c, os.X_OK):
        node = os.path.abspath(c); break
opts = {"quiet": True, "no_warnings": True, "skip_download": True, "noplaylist": True,
        "socket_timeout": 15, "retries": 1, "extractor_retries": 1}
if node:
    opts["js_runtimes"] = {"node": {"path": node}}
opts["cookiesfrombrowser"] = (browser, profile or None, None, None)
try:
    with yt_dlp.YoutubeDL(opts) as y:
        info = y.extract_info("https://www.youtube.com/watch?v=5l2NIw1GKlc", download=False)
    print("OK|%s|%d" % ((info.get("title") or "?")[:34], len(info.get("formats") or [])))
except Exception as e:
    print("FAIL|%s" % str(e).replace("\n", " ")[:120])
PY
)
    echo "$R" | cut -d'|' -f2-
    if [ "${R%%|*}" = "OK" ] && [ -z "$WINNER" ]; then WINNER="$n"; WPROF="$p"; fi
  done

  if [ -z "$WINNER" ]; then
    echo
    echo "  ✗ no browser worked. Export cookies manually instead:"
    echo "    install 'Get cookies.txt LOCALLY' in your browser, open youtube.com,"
    echo "    export to ~/yt-cookies.txt, then:  echo '{\"cookiefile\":\"'$HOME'/yt-cookies.txt\"}' > ~/.config/d3khan-song-saver/cookies.json"
    return 1
  fi
  echo "  ▶ winner: $WINNER ${WPROF:-<default>}"

  echo
  echo "── 4. Persist it where both sidecars will read it ──"
  mkdir -p "$HOME/.config/d3khan-song-saver"
  "$PY" - "$WINNER" "$WPROF" <<'PY'
import json, os, pathlib, sys
p = pathlib.Path(os.path.expanduser("~/.config/d3khan-song-saver/cookies.json"))
p.write_text(json.dumps({"browser": sys.argv[1], "profile": sys.argv[2] or None}, indent=2) + "\n")
print("  ✓ wrote", p)
PY

  echo
  echo "── 5. runtime_opts(): read that config (idempotent) ──"
  "$PY" - <<'PYEOF'
import pathlib, re, py_compile
y = pathlib.Path("src-tauri/python/providers/youtube.py"); s = y.read_text(encoding="utf-8")
if "d3khan-song-saver/cookies.json" not in s:
    block = '''    # Persistent cookie source chosen by fix_auth.sh — this is what actually
    # defeats "Sign in to confirm you're not a bot".
    try:
        import json
        cfgp = os.path.join(os.path.expanduser("~"), ".config",
                            "d3khan-song-saver", "cookies.json")
        if os.path.isfile(cfgp):
            with open(cfgp) as fh:
                cc = json.load(fh)
            if cc.get("browser"):
                opts["cookiesfrombrowser"] = (cc["browser"], cc.get("profile"), None, None)
            if cc.get("cookiefile") and os.path.isfile(cc["cookiefile"]):
                opts["cookiefile"] = cc["cookiefile"]
    except Exception:
        pass
'''
    s2, n = re.subn(r'(\n[ \t]*)(url = os\.environ\.get\("YTDLP_POT_URL"\))',
                    lambda m: "\n" + block + m.group(1) + m.group(2), s, count=1)
    if n:
        y.write_text(s2, encoding="utf-8"); py_compile.compile(str(y), doraise=True)
        print("  ✓ youtube.py reads cookies.json")
    else:
        print("  ! anchor missing — paste runtime_opts() and I'll pin it")
else:
    print("  · already reads cookies.json")

d = pathlib.Path("src-tauri/python/downloader.py"); t = d.read_text(encoding="utf-8")
if "runtime_opts" not in t:
    ins = "    try:\n        opts.update(youtube.runtime_opts())\n    except Exception:\n        pass\n\n"
    t2, n = re.subn(r'^([ \t]*)(staged = ffmpeg\.prepare\()',
                    lambda m: ins + m.group(1) + m.group(2), t, count=1, flags=re.M)
    if n:
        d.write_text(t2, encoding="utf-8"); py_compile.compile(str(d), doraise=True)
        print("  ✓ downloader.py now uses the same cookie/runtime opts")
    else:
        print("  ! downloader anchor missing")
else:
    print("  · downloader already runtime-aware")
PYEOF

  if [ $REBUILD -eq 1 ]; then
    echo
    echo "── 6. Rebuild BOTH sidecars ──"
    local COL="--collect-all yt_dlp --collect-submodules yt_dlp_plugins"
    for m in ytmusicapi spotify_scraper httpx httpcore anyio; do
      if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
        COL="$COL --collect-all $m"
      elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
    done
    local sc
    for sc in searcher downloader; do
      if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level WARN \
          --name "$sc" $COL --exclude-module gi --exclude-module tkinter \
          --exclude-module spotify_scraper.cli "src-tauri/python/${sc}.py"; then
        cp -f "dist/$sc" "src-tauri/binaries/${sc}-${TRIPLE}"
        chmod +x "src-tauri/binaries/${sc}-${TRIPLE}"; touch "src-tauri/binaries/${sc}-${TRIPLE}"
        echo "  ✓ $sc rebuilt"
      else echo "  ✗ $sc build failed"; return 2; fi
    done
    rm -rf build dist ./*.spec

    echo
    echo "── 7. Prove it: frozen downloader, one track ──"
    local T; T=$(mktemp -d)
    "src-tauri/binaries/downloader-${TRIPLE}" \
      "https://www.youtube.com/watch?v=5l2NIw1GKlc" "$T/t" \
      "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}" "" "" audio 0 best > "$T/log" 2>&1
    if find "$T" -name 't.*' ! -name '*.part' | grep -q .; then
      echo "  ✓ DOWNLOAD WORKED — bot wall defeated"
    else
      echo "  ✗ still blocked:"; tail -3 "$T/log" | sed 's/^/    /'
    fi
    rm -rf "$T"
  else
    echo
    echo "  Now run:  ./fix_auth.sh --rebuild"
  fi
  return 0
}
main "$@"
