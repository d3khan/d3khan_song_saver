use std::fs;
use std::path::Path;

fn main() {
    // Hardcoded Spotify credentials (baked into binary at compile time)
    println!("cargo:rustc-env=SPOTIFY_CLIENT_ID=87ed79c00306488c9d955bcb2ad11a46");
    println!("cargo:rustc-env=SPOTIFY_CLIENT_SECRET=20f144f903bb435781b748956bcd9693");

    // Keep existing .env reading for other vars if needed
    let env_path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join(".env");
    println!("cargo:rerun-if-changed={}", env_path.display());

    if let Ok(contents) = fs::read_to_string(&env_path) {
        for line in contents.lines() {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let Some((key, value)) = line.split_once('=') else {
                continue;
            };
            let key = key.trim();
            let value = value.trim().trim_matches('"').trim_matches('\'').trim();
            if value.is_empty() {
                continue;
            }
            if key == "SPOTIFY_CLIENT_ID" || key == "SPOTIFY_CLIENT_SECRET" {
                // Already set above, skip
                continue;
            }
            println!("cargo:rustc-env={key}={value}");
        }
    }

    tauri_build::build()
}
