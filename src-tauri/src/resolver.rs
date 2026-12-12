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
        preview_url: t["preview_url"].as_str().map(String::from),
        ..Default::default()
    }).collect()
}

pub async fn resolve(app: &AppHandle, input: &str, media_mode: &str) -> Result<Vec<TrackMeta>, String> {
    let v = sidecar::call(app, "daver-searcher", &["--resolve", input, media_mode]).await?;
    let arr = v["tracks"].as_array().cloned().unwrap_or_default();
    let mapped = map_tracks(&arr);
    if mapped.is_empty() { return Err("No tracks found for that input.".into()); }
    Ok(mapped)
}

pub async fn search(app: &AppHandle, query: &str, limit: u32, media_mode: &str) -> Result<Vec<TrackMeta>, String> {
    let limit_str = limit.to_string();
    let v = sidecar::call(app, "daver-searcher", &["--search", query, limit_str.as_str(), media_mode]).await?;
    let arr = v["tracks"].as_array().cloned().unwrap_or_default();
    Ok(map_tracks(&arr))
}