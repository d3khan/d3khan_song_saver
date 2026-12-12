#!/usr/bin/env bash
# run.sh — incremental sidecar build, then launch
set -euo pipefail

main() {
  local MODE="dev" AUDIT=0 FORCE=0
  case "${1:-}" in
    --help|-h) sed -n '2,7p' "$0"; return 0 ;;
    --audit)   AUDIT=1 ;;
    --release) MODE="release" ;;
    --force)   FORCE=1 ;;
    "")        ;;
    *) echo "unknown option: $1"; return 1 ;;
  esac

  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/tauri.conf.json ] || { echo "FATAL: not the repo root"; return 1; }

  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  [ -n "$TRIPLE" ] || { echo "FATAL: rustc missing"; return 1; }

  local BIN="src-tauri/binaries" PYD="src-tauri/python"
  mkdir -p "$BIN"

  # Load .env if present
  if [[ -f .env ]]; then
    export $(grep -v '^#' .env | xargs)
  fi

  # Check if Python source changed since last build
  local SIDE_CARS=("daver-searcher-${TRIPLE}" "daver-downloader-${TRIPLE}")
  local NEEDS_BUILD=0
  for sc in "${SIDE_CARS[@]}"; do
    if [[ $FORCE -eq 1 ]]; then NEEDS_BUILD=1; break; fi
    if [[ ! -f "$BIN/$sc" ]]; then
      NEEDS_BUILD=1; break
    fi
    if find "$PYD" -name '*.py' -newer "$BIN/$sc" | grep -q .; then
      NEEDS_BUILD=1; break
    fi
  done

  if [[ $AUDIT -eq 1 ]]; then
    echo "[run.sh] audit: needs_build=$NEEDS_BUILD"
    return 0
  fi

  if [[ $NEEDS_BUILD -eq 1 ]]; then
    echo "[run.sh] Python source changed — rebuilding sidecars..."
    ./build-sidecars.sh
  else
    echo "[run.sh] Sidecars up to date — skipping Python build"
  fi

  if [ "$MODE" = "release" ]; then
    npm run build
  else
    cargo tauri dev
  fi
}
main "$@"
