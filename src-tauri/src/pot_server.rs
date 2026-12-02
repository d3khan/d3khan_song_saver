//! PO-token server supervisor (bgutil-ytdlp-pot-provider) for Tauri v2.
//!
//! Spawns the bundled Node runtime against the bundled bgutil server script and
//! keeps it alive for the whole app lifetime. The child is parked in a static so
//! that `let _pot = PotServer::start(...)` dropping at the end of `setup` does
//! NOT kill the server. Token HTTP is done by the yt-dlp plugin, not here —
//! this module only supervises the process and reports readiness.

use std::fs::File;
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use std::time::Duration;
use tauri::{AppHandle, Manager};

/// Parked child: lives until `shutdown()` or process exit.
static CHILD: Mutex<Option<Child>> = Mutex::new(None);
/// Port the server is listening on (0 = not running).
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
    std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|p| p.to_path_buf()))
}

fn dev_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn resource_dir(app: &AppHandle) -> Option<PathBuf> {
    app.path().resource_dir().ok()
}

/// Sidecars from `externalBin` sit next to the executable (with triple suffix),
/// not in resource_dir. In dev they live in src-tauri/binaries.
fn find_node(app: &AppHandle) -> Option<PathBuf> {
    let triple = target_triple();
    let ext = if cfg!(target_os = "windows") { ".exe" } else { "" };
    let names = [
        format!("d3khan-node-{triple}{ext}"),
        format!("d3khan-node{ext}"),
    ];
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Some(d) = exe_dir() {
        roots.push(d.clone());
        roots.push(d.join("binaries"));
    }
    roots.push(dev_dir().join("binaries"));
    if let Some(r) = resource_dir(app) {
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
    let rel = ["pot-server", "server", "build", "main.js"];
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Some(r) = resource_dir(app) {
        roots.push(r);
    }
    if let Some(d) = exe_dir() {
        roots.push(d.clone());
        roots.push(d.join("resources"));
    }
    roots.push(dev_dir().join("resources"));
    for root in roots {
        let mut p = root.clone();
        for part in rel {
            p = p.join(part);
        }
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
    /// Matches the call site in lib.rs: `PotServer::start(app.handle())`.
    /// Never panics; on any problem it logs and returns Err so the app still runs.
    pub fn start(app: &AppHandle) -> Result<Self, String> {
        let port = std::env::var("D3KHAN_POT_PORT")
            .ok()
            .and_then(|v| v.parse::<u16>().ok())
            .unwrap_or(DEFAULT_PORT);

        if listening(port) {
            if let Ok(mut g) = LIVE_PORT.lock() {
                *g = port;
            }
            println!("[pot_server] already listening on 127.0.0.1:{port}");
            return Ok(Self { port });
        }

        let node = match find_node(app) {
            Some(p) => p,
            None => {
                let m = "bundled d3khan-node not found".to_string();
                println!("[pot_server] not started ({m})");
                return Err(m);
            }
        };
        let script = match find_script(app) {
            Some(p) => p,
            None => {
                let m = "bgutil server script not found".to_string();
                println!("[pot_server] not started ({m})");
                return Err(m);
            }
        };

        let log_path = std::env::temp_dir().join("d3khan-pot-server.log");
        let log = File::create(&log_path).ok();
        let cwd = script
            .parent()
            .and_then(|p| p.parent())
            .map(|p| p.to_path_buf())
            .unwrap_or_else(|| dev_dir());

        let mut cmd = Command::new(&node);
        cmd.arg(&script)
            .current_dir(&cwd)
            .env("PORT", port.to_string())
            .stdin(Stdio::null());
        match (&log, log.as_ref()) {
            (_, Some(f)) => {
                if let Ok(dup) = f.try_clone() {
                    cmd.stdout(Stdio::from(dup));
                }
                if let Ok(dup) = f.try_clone() {
                    cmd.stderr(Stdio::from(dup));
                }
            }
            _ => {
                cmd.stdout(Stdio::null()).stderr(Stdio::null());
            }
        }

        let child = match cmd.spawn() {
            Ok(c) => c,
            Err(e) => {
                let m = format!("spawn failed: {e}");
                println!("[pot_server] not started ({m})");
                return Err(m);
            }
        };
        if let Ok(mut g) = CHILD.lock() {
            *g = Some(child);
        }

        // Wait up to ~10s for the HTTP listener.
        for _ in 0..40 {
            if listening(port) {
                if let Ok(mut g) = LIVE_PORT.lock() {
                    *g = port;
                }
                println!("[pot_server] started on http://127.0.0.1:{port}");
                return Ok(Self { port });
            }
            std::thread::sleep(Duration::from_millis(250));
        }

        let m = format!("did not listen on {port} within 10s; see {}", log_path.display());
        println!("[pot_server] not started ({m})");
        Err(m)
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    pub fn base_url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }
}

/// True when both bundled pieces exist (no AppHandle needed).
pub fn is_available() -> bool {
    let triple = target_triple();
    let ext = if cfg!(target_os = "windows") { ".exe" } else { "" };
    let node_dev = dev_dir().join("binaries").join(format!("d3khan-node-{triple}{ext}"));
    let script_dev = dev_dir()
        .join("resources")
        .join("pot-server")
        .join("server")
        .join("build")
        .join("main.js");
    node_dev.is_file() && script_dev.is_file()
}

/// Base URL of the running server, if any.
pub fn base_url() -> Option<String> {
    LIVE_PORT.lock().ok().and_then(|g| {
        if *g == 0 {
            None
        } else {
            Some(format!("http://127.0.0.1:{}", *g))
        }
    })
}

/// Kill the parked child (call on app exit if you want explicit cleanup).
pub fn shutdown() {
    if let Ok(mut g) = CHILD.lock() {
        if let Some(mut c) = g.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
    }
    if let Ok(mut g) = LIVE_PORT.lock() {
        *g = 0;
    }
}

#[tauri::command]
pub async fn pot_status() -> serde_json::Value {
    let url = base_url();
    serde_json::json!({
        "running": url.is_some(),
        "url": url,
        "available": is_available(),
        "log": std::env::temp_dir().join("d3khan-pot-server.log").display().to_string(),
    })
}
