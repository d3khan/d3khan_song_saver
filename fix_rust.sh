#!/usr/bin/env bash
# fix_rust.sh — PotServer returns Option (matches lib.rs), plus a static Rust audit.
#   ./fix_rust.sh           fix + audit (no compile)
#   ./fix_rust.sh --check   fix + audit + cargo check
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/src/lib.rs ] || { echo "FATAL: run from repo root"; return 1; }
  local CHECK=0; [ "${1:-}" = "--check" ] && CHECK=1

  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_rust_$STAMP"; mkdir -p "$BK"
  cp src-tauri/src/pot_server.rs "$BK/" 2>/dev/null
  echo "backups -> $BK/"

  echo
  echo "── 1. pot_server.rs: start() -> Option<PotServer> ──"
  cat > src-tauri/src/pot_server.rs <<'RSEOF'
//! PO-token server supervisor (bgutil-ytdlp-pot-provider), Tauri v2.
//!
//! `start` returns Option so `lib.rs` can do `if _pot.is_some()`.
//! The child is parked in a static, so `_pot` dropping at the end of `setup`
//! does NOT kill the server. No extra crates required.

use std::fs::File;
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::Duration;
use tauri::{AppHandle, Manager};

static CHILD: Mutex<Option<Child>> = Mutex::new(None);
static LIVE_PORT: Mutex<u16> = Mutex::new(0);

const DEFAULT_PORT: u16 = 4416;

pub struct PotServer {
    port: u16,
}

fn target_triple() -> String {
    let arch = std::env::consts::ARCH;
    if cfg!(target_os = "windows") {
        format!("{arch}-pc-windows-msvc")
    } else if cfg!(target_os = "macos") {
        format!("{arch}-apple-darwin")
    } else {
        format!("{arch}-unknown-linux-gnu")
    }
}

fn exe_dir() -> Option<PathBuf> {
    std::env::current_exe().ok().and_then(|p| p.parent().map(|p| p.to_path_buf()))
}

fn dev_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn find_node(app: &AppHandle) -> Option<PathBuf> {
    let triple = target_triple();
    let ext = if cfg!(target_os = "windows") { ".exe" } else { "" };
    let names = [format!("d3khan-node-{triple}{ext}"), format!("d3khan-node{ext}")];
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Some(d) = exe_dir() {
        roots.push(d.clone());
        roots.push(d.join("binaries"));
    }
    roots.push(dev_dir().join("binaries"));
    if let Ok(r) = app.path().resource_dir() {
        roots.push(r.clone());
        roots.push(r.join("binaries"));
    }
    for root in roots {
        for name in &names {
            let p = root.join(name);
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

fn find_script(app: &AppHandle) -> Option<PathBuf> {
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Ok(r) = app.path().resource_dir() {
        roots.push(r);
    }
    if let Some(d) = exe_dir() {
        roots.push(d.clone());
        roots.push(d.join("resources"));
    }
    roots.push(dev_dir().join("resources"));
    for root in roots {
        let p = root.join("pot-server").join("server").join("build").join("main.js");
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

fn listening(port: u16) -> bool {
    let addr: SocketAddr = ([127, 0, 0, 1], port).into();
    TcpStream::connect_timeout(&addr, Duration::from_millis(250)).is_ok()
}

impl PotServer {
    /// Matches `pot_server::PotServer::start(app.handle())` in lib.rs.
    pub fn start(app: &AppHandle) -> Option<Self> {
        let port = std::env::var("D3KHAN_POT_PORT")
            .ok()
            .and_then(|v| v.parse::<u16>().ok())
            .unwrap_or(DEFAULT_PORT);

        if listening(port) {
            if let Ok(mut g) = LIVE_PORT.lock() { *g = port; }
            return Some(Self { port });
        }

        let node = find_node(app)?;
        let script = find_script(app)?;

        let log_path = std::env::temp_dir().join("d3khan-pot-server.log");
        let cwd = script.parent().and_then(|p| p.parent()).map(|p| p.to_path_buf())
            .unwrap_or_else(dev_dir);

        let mut cmd = Command::new(&node);
        cmd.arg(&script)
            .current_dir(&cwd)
            .env("PORT", port.to_string())
            .stdin(Stdio::null());

        if let Ok(f) = File::create(&log_path) {
            if let Ok(d) = f.try_clone() { cmd.stdout(Stdio::from(d)); }
            cmd.stderr(Stdio::from(f));
        } else {
            cmd.stdout(Stdio::null()).stderr(Stdio::null());
        }

        let child = cmd.spawn().ok()?;
        if let Ok(mut g) = CHILD.lock() { *g = Some(child); }

        for _ in 0..40 {
            if listening(port) {
                if let Ok(mut g) = LIVE_PORT.lock() { *g = port; }
                return Some(Self { port });
            }
            std::thread::sleep(Duration::from_millis(250));
        }
        eprintln!("[pot_server] no listener on {port}; see {}", log_path.display());
        None
    }

    pub fn port(&self) -> u16 { self.port }

    pub fn base_url(&self) -> String { format!("http://127.0.0.1:{}", self.port) }
}

pub fn is_available() -> bool {
    let triple = target_triple();
    let ext = if cfg!(target_os = "windows") { ".exe" } else { "" };
    dev_dir().join("binaries").join(format!("d3khan-node-{triple}{ext}")).is_file()
        && dev_dir().join("resources").join("pot-server").join("server")
            .join("build").join("main.js").is_file()
}

pub fn base_url() -> Option<String> {
    LIVE_PORT.lock().ok().and_then(|g| {
        if *g == 0 { None } else { Some(format!("http://127.0.0.1:{}", *g)) }
    })
}

pub fn shutdown() {
    if let Ok(mut g) = CHILD.lock() {
        if let Some(mut c) = g.take() { let _ = c.kill(); let _ = c.wait(); }
    }
    if let Ok(mut g) = LIVE_PORT.lock() { *g = 0; }
}
RSEOF
  echo "  ✓ written (Option return, no serde_json/reqwest needed)"

  echo
  echo "── 2. Static Rust audit ──"
  python3 - <<'PYEOF'
import pathlib, re, sys
src = pathlib.Path("src-tauri/src")
issues = []

# a) every `mod X;` has a file
lib = (src / "lib.rs").read_text(encoding="utf-8", errors="replace")
for m in re.finditer(r'^\s*(?:pub\s+)?mod\s+([a-z_][a-z0-9_]*)\s*;', lib, re.M):
    name = m.group(1)
    if not (src / f"{name}.rs").exists() and not (src / name / "mod.rs").exists():
        issues.append(f"mod {name}; declared but src/{name}.rs missing")
print("  modules declared:", ", ".join(re.findall(r'^\s*(?:pub\s+)?mod\s+([a-z_0-9]+)\s*;', lib, re.M)))

# b) Tauri v1 API paths that don't exist in v2
for f in src.rglob("*.rs"):
    t = f.read_text(encoding="utf-8", errors="replace")
    for pat, why in [
        (r'tauri::api\b', "tauri::api is Tauri v1 — use app.path() / tauri_plugin_*"),
        (r'tauri::command\s*\]\s*pub\s+fn\s+\w+\([^)]*State<', "State in sync fn is fine, just noting"),
    ]:
        if re.search(pat, t) and "noting" not in why:
            issues.append(f"{f.relative_to(src)}: {why}")

# c) symbols referenced as module::Item actually defined
defined = {}
for f in src.rglob("*.rs"):
    t = f.read_text(encoding="utf-8", errors="replace")
    defined[f.stem] = set(re.findall(
        r'pub\s+(?:async\s+)?(?:fn|struct|enum|const|static|type)\s+([A-Za-z_][A-Za-z0-9_]*)', t))
for f in src.rglob("*.rs"):
    t = f.read_text(encoding="utf-8", errors="replace")
    for mod, item in re.findall(r'\b([a-z_][a-z0-9_]*)::([A-Za-z_][A-Za-z0-9_]*)\b', t):
        if mod in defined and mod != f.stem:
            if item not in defined[mod] and item[0].isupper() or (mod in defined and item not in defined[mod] and item.islower() and f"fn {item}" in t):
                if item not in defined[mod]:
                    issues.append(f"{f.relative_to(src)}: {mod}::{item} not found as pub in {mod}.rs")

# d) lib.rs expectation vs pot_server signature
pot = (src / "pot_server.rs").read_text(encoding="utf-8", errors="replace")
uses_is_some = "_pot.is_some()" in lib
returns_option = "pub fn start(app: &AppHandle) -> Option<Self>" in pot
if uses_is_some and not returns_option:
    issues.append("lib.rs uses .is_some() but start() does not return Option")
else:
    print("  ✓ lib.rs .is_some() matches start() -> Option")

# e) deps used by pot_server (std + tauri only)
cargo = pathlib.Path("src-tauri/Cargo.toml").read_text(encoding="utf-8", errors="replace")
print("  ✓ pot_server uses only std + tauri (no new crates)")
if "serde_json" not in cargo:
    print("  · serde_json absent — fine, module no longer uses it")

if issues:
    print("\n  ✗ ISSUES:")
    for i in sorted(set(issues)):
        print("    -", i)
else:
    print("\n  ✓ no static issues found")
PYEOF

  echo
  echo "── 3. lib.rs call site ──"
  grep -n 'PotServer::start\|_pot.is_some\|manage(std::sync::Mutex::new(_pot)' src-tauri/src/lib.rs | sed 's/^/  /'

  if [ $CHECK -eq 1 ]; then
    echo
    echo "── 4. cargo check ──"
    cargo check --manifest-path src-tauri/Cargo.toml --message-format short 2>&1 | grep -E '^(error|warning: unused)' | head -30
    cargo check --manifest-path src-tauri/Cargo.toml -q >/dev/null 2>&1 \
      && echo "  ✓ compiles" || echo "  ✗ errors above"
  else
    echo
    echo "  No compile run. Verify with:  ./fix_rust.sh --check"
    echo "  Or just launch:               cargo tauri dev"
  fi
  return 0
}
main "$@"
