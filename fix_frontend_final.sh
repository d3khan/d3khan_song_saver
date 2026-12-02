#!/usr/bin/env bash
# fix_frontend_final.sh — Fix the mangled app.js so the UI actually works.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src/app.js ] || { echo "FATAL: run from repo root"; return 1; }

  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  mkdir -p ".backups_fe_$STAMP"
  cp src/app.js ".backups_fe_$STAMP/"
  echo "backup -> .backups_fe_$STAMP/"

  echo "── Fixing app.js ──"
  python3 - <<'PYEOF'
import re, pathlib
p = pathlib.Path("src/app.js")
s = p.read_text()

# 1. Fix window.TAURI -> window.__TAURI__
s = re.sub(r'window\.\s*TAURI', 'window.__TAURI__', s)
# 2. Fix & & -> &&
s = s.replace('& &', '&&')
# 3. Fix = > -> =>
s = s.replace('= >', '=>')
# 4. Fix $( "id " ) -> $("id")
s = re.sub(r'\$\(\s*"([a-zA-Z0-9-]+)\s*"\s*\)', r'$("\1")', s)
# 5. Fix event names with trailing spaces
events = ['DOMContentLoaded', 'click', 'change', 'keypress', 'input', 
          'download-progress', 'download-bytes', 'download-error', 
          'download-log', 'batch-paused', 'sync-deletion-prompt']
for ev in events:
    s = s.replace(f'"{ev} "', f'"{ev}"')
# 6. Fix triple const isLink -> single
pattern = r'([ \t]*const isLink = /\^\(https\?:\\\/\\\/\|spotify:\)/i\.test\(query\);\s*\n[ \t]*const payload = isLink \? query : `d3k:\$\{state\.mediaMode\}:\$\{query\}`;\s*\n){2,}'
s = re.sub(pattern, r'\1', s)

p.write_text(s)
print("  ✓ app.js repaired")
PYEOF

  echo "── Verify ──"
  if command -v node >/dev/null 2>&1; then
    if node --check src/app.js; then
      echo "  ✓ app.js parses successfully"
    else
      echo "  ✗ app.js still has syntax errors. Restore from .backups_fe_$STAMP/"
      return 1
    fi
  fi
  [ "$(grep -c 'const isLink =' src/app.js)" -eq 1 ] && echo "  ✓ isLink declared once" || echo "  ✗ isLink still duplicated"
  grep -q 'window.__TAURI__' src/app.js && echo "  ✓ __TAURI__ correct" || echo "  ✗ __TAURI__ missing"

  echo
  echo "DONE. Launch the app now:"
  echo "  cargo tauri dev"
  return 0
}
main "$@"
