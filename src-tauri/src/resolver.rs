use crate::metadata::TrackMeta;
use crate::sidecar;
use serde_json::Value;
use tauri::AppHandle;

fn map_tracks(arr: &[Value]) -> Vec<TrackMeta> {
    arr.iter().map(|t| TrackMeta {
        id: t["id"].as_str().unwrap_or("").to_string(),
        title: t["title"].as_str().unwrap_or("Unknown Title").to_string(),
        artists: t["artists"].as_array().unwrap_or(&vec![]).iter().filter_map(|a| a.as_str().map(String::from)).collect(),
        cover_url: t["cover_url"].as_str().map(String::from),
        duration_ms: t["duration_ms"].as_u64().unwrap_or(0),
        track_number: t["track_number"].as_u64().unwrap_or(0) as u32,
        folder_name: t["folder_name"].as_str().map(String::from),
        playlist_url: t["playlist_url"].as_str().map(String::from),
        playlist_cover_url: t["playlist_cover_url"].as_str().map(String::from),
        ..Default::default()
    }).collect()
}

fn extract_spotify_id(url: &str, kind: &str) -> Option<String> {
    let norm = url.trim().split('?').next().unwrap_or("");
    let re = regex::Regex::new(&format!(r"open\.spotify\.com/{}/([A-Za-z0-9]+)", kind)).ok()?;
    if let Some(c) = re.captures(norm) {
        return c.get(1).map(|m| m.as_str().to_string());
    }
    let prefix = format!("spotify:{kind}:");
    norm.strip_prefix(&prefix).map(|s| s.to_string())
}

pub async fn resolve(app: &AppHandle, input: &str, media_mode: &str) -> Result<Vec<TrackMeta>, String> {
    let v = sidecar::call(app, "daver-searcher", &["--resolve", input, media_mode]).await?;
    let arr = v["tracks"].as_array().cloned().unwrap_or_default();
    let mut mapped = map_tracks(&arr);

    // Spotify embed pages cap playlists at ~100 tracks; the Web API paginates
    // the full list. Albums via embed are complete, so only fall back when empty.
    let is_playlist = input.contains("open.spotify.com/playlist/") || input.starts_with("spotify:playlist:");
    let is_album = input.contains("open.spotify.com/album/") || input.starts_with("spotify:album:");
    if is_playlist && mapped.len() <= 100 {
        if let Some(id) = extract_spotify_id(input, "playlist") {
            if let Ok(tracks) = crate::spotify_api::resolve_playlist_full(&id).await {
                if !tracks.is_empty() { mapped = tracks; }
            }
        }
    } else if is_album && mapped.is_empty() {
        if let Some(id) = extract_spotify_id(input, "album") {
            if let Ok(tracks) = crate::spotify_api::resolve_album_full(&id).await {
                if !tracks.is_empty() { mapped = tracks; }
            }
        }
    }

    if mapped.is_empty() { return Err("No tracks found for that input.".into()); }
    Ok(mapped)
}

pub async fn search(app: &AppHandle, query: &str, limit: u32, media_mode: &str) -> Result<Vec<TrackMeta>, String> {
    let limit_str = limit.to_string();
    let v = sidecar::call(app, "daver-searcher", &["--search", query, limit_str.as_str(), media_mode]).await?;
    let arr = v["tracks"].as_array().cloned().unwrap_or_default();
    Ok(map_tracks(&arr))
}
