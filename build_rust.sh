#!/usr/bin/env bash
# build_rust.sh — compile Rust changes (pot_server module)
#   ./build_rust.sh            build only
#   ./build_rust.sh --run      build + launch app
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/Cargo.toml ] || { echo "FATAL: run from repo root"; return 1; }
  
  local RUN=0
  [ "${1:-}" = "--run" ] && RUN=1

  echo "── 1. Building Rust binary ──"
  cd src-tauri
  if cargo build 2>&1 | tee /tmp/rust_build.log; then
    echo "  ✓ Rust compiled successfully"
  else
    echo "  ✗ Rust build failed:"
    tail -20 /tmp/rust_build.log
    return 1
  fi
  cd ..

  echo
  echo "── 2. Verify pot_server module ──"
  if grep -q 'pub mod pot_server' src-tauri/src/lib.rs; then
    echo "  ✓ pot_server module declared in lib.rs"
  else
    echo "  ✗ pot_server not declared in lib.rs"
    return 1
  fi

  if [ -f src-tauri/src/pot_server.rs ]; then
    echo "  ✓ pot_server.rs exists"
  else
    echo "  ✗ pot_server.rs missing"
    return 1
  fi

  echo
  echo "── 3. Verify bundled binaries ──"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')
  [ -f "src-tauri/binaries/d3khan-node-${TRIPLE}" ] && echo "  ✓ node binary present" || echo "  ! node binary missing"
  [ -f "src-tauri/resources/pot-server/server/build/main.js" ] && echo "  ✓ bgutil script present" || echo "  ! bgutil script missing"

  if [ $RUN -eq 1 ]; then
    echo
    echo "── 4. Launching app ──"
    export WEBKIT_DISABLE_DMABUF_RENDERER=1 WEBKIT_DISABLE_COMPOSITING_MODE=1 LIBGL_ALWAYS_SOFTWARE=1
    cargo tauri dev
  else
    echo
    echo "✓ Rust build complete"
    echo "  Run with --run to launch the app, or: cargo tauri dev"
  fi
  return 0
}
main "$@"
