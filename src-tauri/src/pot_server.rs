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
        // background readiness: Node can take >10s on old CPUs.
        std::thread::spawn(move || {
            for _ in 0..480 {
                if listening(port) {
                    if let Ok(mut g) = LIVE_PORT.lock() { *g = port; }
                    eprintln!("[pot_server] listener ready on :{port}");
                    return;
                }
                std::thread::sleep(Duration::from_millis(250));
            }
            eprintln!("[pot_server] never listened on {port}");
        });
        eprintln!("[pot_server] spawned; waiting for listener in background");
        Some(Self { port })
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
