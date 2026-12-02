#!/usr/bin/env bash
# fix_tauri_conf.sh — remove erroneous nested "tauri" key from tauri.conf.json
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/tauri.conf.json ] || { echo "FATAL: missing tauri.conf.json"; return 1; }

  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  cp src-tauri/tauri.conf.json ".backups_tauri_conf_${STAMP}.json"
  echo "backup -> .backups_tauri_conf_${STAMP}.json"

  echo "── Fixing tauri.conf.json ──"
  python3 << 'PYEOF'
import json, pathlib

p = pathlib.Path("src-tauri/tauri.conf.json")
conf = json.loads(p.read_text())

# Check if there's an erroneous nested "tauri" key
if "tauri" in conf:
    print("  ✗ Found nested 'tauri' key — removing")
    # Move bundle contents to top level if they exist under tauri
    if "bundle" in conf["tauri"]:
        if "bundle" not in conf:
            conf["bundle"] = {}
        # Merge externalBin
        if "externalBin" in conf["tauri"]["bundle"]:
            if "externalBin" not in conf["bundle"]:
                conf["bundle"]["externalBin"] = []
            for bin_path in conf["tauri"]["bundle"]["externalBin"]:
                if bin_path not in conf["bundle"]["externalBin"]:
                    conf["bundle"]["externalBin"].append(bin_path)
                    print(f"    ✓ moved externalBin: {bin_path}")
        # Merge resources
        if "resources" in conf["tauri"]["bundle"]:
            if "resources" not in conf["bundle"]:
                conf["bundle"]["resources"] = []
            for res_path in conf["tauri"]["bundle"]["resources"]:
                if res_path not in conf["bundle"]["resources"]:
                    conf["bundle"]["resources"].append(res_path)
                    print(f"    ✓ moved resources: {res_path}")
    # Remove the erroneous nested key
    del conf["tauri"]
    print("  ✓ removed nested 'tauri' key")

# Ensure bundle exists at top level
if "bundle" not in conf:
    conf["bundle"] = {}

# Ensure externalBin includes d3khan-node
if "externalBin" not in conf["bundle"]:
    conf["bundle"]["externalBin"] = []
node_ref = "binaries/d3khan-node"
if node_ref not in conf["bundle"]["externalBin"]:
    conf["bundle"]["externalBin"].append(node_ref)
    print(f"  ✓ added {node_ref} to bundle.externalBin")

# Ensure resources includes pot-server
if "resources" not in conf["bundle"]:
    conf["bundle"]["resources"] = []
pot_res = "resources/pot-server/**/*"
if pot_res not in conf["bundle"]["resources"]:
    conf["bundle"]["resources"].append(pot_res)
    print(f"  ✓ added {pot_res} to bundle.resources")

p.write_text(json.dumps(conf, indent=2) + "\n")
print("  ✓ tauri.conf.json fixed")
PYEOF

  echo
  echo "── Verifying ──"
  if grep -q '"tauri":' src-tauri/tauri.conf.json; then
    echo "  ✗ still has nested 'tauri' key"
    return 1
  else
    echo "  ✓ no nested 'tauri' key"
  fi
  if grep -q '"externalBin"' src-tauri/tauri.conf.json; then
    echo "  ✓ externalBin present"
  else
    echo "  ✗ externalBin missing"
  fi

  echo
  echo "Next: cargo tauri dev"
  return 0
}
main "$@"
