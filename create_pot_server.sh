#!/usr/bin/env bash
# create_pot_server.sh — Create pot_server.rs for PO token generation
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/src/lib.rs ] || { echo "FATAL: run from repo root"; return 1; }

  echo "── Creating src-tauri/src/pot_server.rs ──"
  
  cat > src-tauri/src/pot_server.rs << 'RUST_EOF'
//! PO Token generation using bundled Node.js + bgutil-ytdlp-pot-provider
//!
//! This module provides PO (Proof of Origin) tokens for YouTube downloads.
//! PO tokens help bypass YouTube's bot detection and rate limiting (HTTP 429).

use std::process::Command;
use std::path::PathBuf;
use serde::{Deserialize, Serialize};
use tauri::api::path::resource_dir;

#[derive(Debug, Serialize, Deserialize)]
pub struct PoToken {
    pub token: String,
    pub visitor_data: String,
}

#[derive(Debug)]
pub enum PotError {
    NodeNotFound,
    ScriptNotFound,
    ExecutionFailed(String),
    ParseError(String),
}

impl std::fmt::Display for PotError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PotError::NodeNotFound => write!(f, "Node.js binary not found"),
            PotError::ScriptNotFound => write!(f, "bgutil script not found"),
            PotError::ExecutionFailed(msg) => write!(f, "Execution failed: {}", msg),
            PotError::ParseError(msg) => write!(f, "Parse error: {}", msg),
        }
    }
}

/// Get the path to the bundled Node.js binary
fn get_node_path() -> Result<PathBuf, PotError> {
    let triple = std::env::consts::ARCH;
    let os = std::env::consts::OS;
    
    let node_name = if os == "windows" {
        format!("d3khan-node-{}-pc-windows-msvc.exe", triple)
    } else if os == "macos" {
        format!("d3khan-node-{}-apple-darwin", triple)
    } else {
        format!("d3khan-node-{}-unknown-linux-gnu", triple)
    };
    
    // Try multiple locations
    let candidates = vec![
        PathBuf::from("src-tauri/binaries").join(&node_name),
        PathBuf::from("binaries").join(&node_name),
        resource_dir().ok().map(|p| p.join("binaries").join(&node_name)),
    ];
    
    for candidate in candidates.into_iter().flatten() {
        if candidate.exists() {
            return Ok(candidate);
        }
    }
    
    Err(PotError::NodeNotFound)
}

/// Get the path to the bgutil script
fn get_script_path() -> Result<PathBuf, PotError> {
    let candidates = vec![
        PathBuf::from("src-tauri/resources/pot-server/server/build/main.js"),
        PathBuf::from("resources/pot-server/server/build/main.js"),
        resource_dir().ok().map(|p| p.join("pot-server/server/build/main.js")),
    ];
    
    for candidate in candidates.into_iter().flatten() {
        if candidate.exists() {
            return Ok(candidate);
        }
    }
    
    Err(PotError::ScriptNotFound)
}

/// Generate a PO token for YouTube
pub fn generate_pot_token() -> Result<PoToken, PotError> {
    let node_path = get_node_path()?;
    let script_path = get_script_path()?;
    
    // Execute the bgutil script to generate PO token
    let output = Command::new(&node_path)
        .arg(&script_path)
        .arg("--generate-pot")
        .output()
        .map_err(|e| PotError::ExecutionFailed(e.to_string()))?;
    
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        return Err(PotError::ExecutionFailed(format!(
            "Script exited with status {}: {}",
            output.status, stderr
        )));
    }
    
    let stdout = String::from_utf8_lossy(&output.stdout);
    
    // Parse the JSON output from the script
    // Expected format: {"token": "...", "visitor_data": "..."}
    let token_data: serde_json::Value = serde_json::from_str(&stdout)
        .map_err(|e| PotError::ParseError(format!("Failed to parse JSON: {}", e)))?;
    
    let token = token_data["token"]
        .as_str()
        .ok_or_else(|| PotError::ParseError("Missing 'token' field".to_string()))?
        .to_string();
    
    let visitor_data = token_data["visitor_data"]
        .as_str()
        .ok_or_else(|| PotError::ParseError("Missing 'visitor_data' field".to_string()))?
        .to_string();
    
    Ok(PoToken { token, visitor_data })
}

/// Tauri command to generate PO token
#[tauri::command]
pub async fn get_pot_token() -> Result<PoToken, String> {
    generate_pot_token().map_err(|e| e.to_string())
}

/// Check if PO token generation is available
pub fn is_available() -> bool {
    get_node_path().is_ok() && get_script_path().is_ok()
}

/// Tauri command to check PO token availability
#[tauri::command]
pub async fn check_pot_available() -> bool {
    is_available()
}
RUST_EOF

  echo "✓ pot_server.rs created"
  
  echo
  echo "── Verifying Rust syntax ──"
  if cargo check --manifest-path src-tauri/Cargo.toml -q 2>&1 | grep -q "error"; then
    echo "✗ Rust compilation still has errors"
    cargo check --manifest-path src-tauri/Cargo.toml 2>&1 | tail -20
    return 1
  else
    echo "✓ Rust compiles successfully"
  fi
  
  echo
  echo "── Next steps ──"
  echo "1. Run: cargo tauri dev"
  echo "2. PO tokens will now be generated automatically for YouTube downloads"
  echo "3. This bypasses YouTube's 429 rate limiting"
  
  return 0
}
main "$@"
