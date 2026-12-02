#!/usr/bin/env bash
# why_frozen.sh — why source works but the frozen binary doesn't.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  local U="https://www.youtube.com/watch?v=5l2NIw1GKlc"

  echo "── 1. jeepney present in venv? (secretstorage needs it) ──"
  "$PY" -c "import jeepney,secretstorage;print('  ✓ jeepney',jeepney.__version__,'secretstorage ok')" 2>&1 | head -3

  echo
  echo "── 2. downloader.py: is runtime_opts applied BEFORE YoutubeDL(opts)? ──"
  grep -n 'runtime_opts\|YoutubeDL(\|ffmpeg.prepare\|^    opts = \|opts\[' src-tauri/python/downloader.py | head -20
  local YL RO
  YL=$(grep -n 'YoutubeDL(' src-tauri/python/downloader.py | head -1 | cut -d: -f1)
  RO=$(grep -n 'runtime_opts' src-tauri/python/downloader.py | head -1 | cut -d: -f1)
  if [ -n "${YL:-}" ] && [ -n "${RO:-}" ]; then
    if [ "$RO" -lt "$YL" ]; then echo "  ✓ opts updated (line $RO) before YoutubeDL (line $YL)"
    else echo "  ✗ ORDER BUG: YoutubeDL line $YL comes before runtime_opts line $RO"; fi
  fi

  echo
  echo "── 3. Frozen searcher: full cookie/runtime trail ──"
  local O; O=$(mktemp)
  "src-tauri/binaries/searcher-${TRIPLE}" --formats "$U" best > "$O" 2>&1
  grep -inE 'cookie|secretstorage|jeepney|javascript runtime|not a bot|keyring' "$O" | head -12
  grep -q '"qualities"' "$O" && echo "  ✓ frozen searcher GOT qualities" || echo "  ✗ frozen searcher got none"

  echo
  echo "── 4. Same URL from source, for comparison ──"
  "$PY" src-tauri/python/searcher.py --formats "$U" best > "$O" 2>&1
  grep -inE 'cookie|secretstorage|jeepney|not a bot' "$O" | head -8
  grep -q '"qualities"' "$O" && echo "  ✓ source GOT qualities" || echo "  ✗ source got none"
  rm -f "$O"

  echo
  echo "── 5. Rebuild BOTH with jeepney + secretstorage fully collected ──"
  local COL="--collect-all yt_dlp --collect-submodules yt_dlp_plugins --collect-all jeepney --collect-all secretstorage"
  local m
  for m in ytmusicapi spotify_scraper httpx httpcore anyio Cryptodome; do
    if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
      COL="$COL --collect-all $m"
    elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
  done
  local sc
  for sc in searcher downloader; do
    if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level WARN \
        --name "$sc" $COL --exclude-module gi --exclude-module tkinter \
        --exclude-module spotify_scraper.cli "src-tauri/python/${sc}.py" 2>&1 | tail -2; then
      cp -f "dist/$sc" "src-tauri/binaries/${sc}-${TRIPLE}"
      chmod +x "src-tauri/binaries/${sc}-${TRIPLE}"; touch "src-tauri/binaries/${sc}-${TRIPLE}"
      echo "  ✓ $sc rebuilt"
    else echo "  ✗ $sc build failed"; return 2; fi
  done
  rm -rf build dist ./*.spec

  echo
  echo "── 6. Retest frozen downloader ──"
  local T; T=$(mktemp -d)
  "src-tauri/binaries/downloader-${TRIPLE}" "$U" "$T/t" \
    "src-tauri/binaries/d3khan-ffmpeg-${TRIPLE}" "" "" audio 0 best > "$T/log" 2>&1
  if find "$T" -name 't.*' ! -name '*.part' | grep -q .; then
    echo "  ✓ DOWNLOAD WORKED"
  else
    echo "  ✗ still blocked. Cookie trail:"
    grep -inE 'cookie|secretstorage|jeepney|keyring|not a bot' "$T/log" | head -10
  fi
  rm -rf "$T"
  return 0
}
main "$@"
