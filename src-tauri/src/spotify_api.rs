//! Spotify Web API access via Client Credentials flow.
//! Credentials are baked in at compile time by build.rs (SPOTIFY_CLIENT_ID /
//! SPOTIFY_CLIENT_SECRET). Client Credentials can only read PUBLIC playlists
//! and albums; the embed-page parser in the Python sidecar remains the
//! fallback for anything else.

use crate::metadata::TrackMeta;
use once_cell::sync::Lazy;
use reqwest::Client;
use serde::Deserialize;
use std::sync::Mutex;
use std::time::{Duration, Instant};

static TOKEN_CACHE: Lazy<Mutex<Option<(String, Instant)>>> = Lazy::new(|| Mutex::new(None));
static HTTP: Lazy<Client> = Lazy::new(Client::new);

#[derive(Deserialize)]
struct TokenResponse {
    access_token: String,
    expires_in: u64,
}

#[derive(Deserialize)]
struct PlaylistTracksResponse {
    items: Vec<PlaylistTrackItem>,
    next: Option<String>,
}

#[derive(Deserialize)]
struct PlaylistTrackItem {
    track: Option<TrackObject>,
}

#[derive(Deserialize)]
struct AlbumTracksResponse {
    items: Vec<TrackObject>,
    next: Option<String>,
}

#[derive(Deserialize)]
struct TrackObject {
    id: String,
    name: String,
    artists: Vec<ArtistObject>,
    duration_ms: u64,
    album: Option<AlbumObject>,
    external_urls: Option<ExternalUrls>,
}

#[derive(Deserialize)]
struct AlbumObject {
    name: String,
    images: Vec<ImageObject>,
}

#[derive(Deserialize)]
struct ImageObject {
    url: Option<String>,
}

#[derive(Deserialize)]
struct ArtistObject {
    name: String,
}

#[derive(Deserialize)]
struct ExternalUrls {
    spotify: String,
}

#[derive(Deserialize)]
struct EntityMeta {
    name: Option<String>,
    images: Option<Vec<ImageObject>>,
    artists: Option<Vec<ArtistObject>>,
}

#[derive(Deserialize)]
struct BatchTracksResponse {
    tracks: Vec<TrackObject>,
}

/// Batch-fetch track objects (up to 50 ids per call) — works with Client
/// Credentials, unlike playlist-items. Returns map of track id -> album cover URL.
pub async fn cover_map_for_track_ids(ids: &[String]) -> std::collections::HashMap<String, Option<String>> {
    use std::collections::HashMap;
    let mut map: HashMap<String, Option<String>> = HashMap::new();
    if ids.is_empty() {
        return map;
    }
    let token = match fetch_token().await {
        Ok(t) => t,
        Err(_) => return map,
    };
    for chunk in ids.chunks(50) {
        let joined = chunk.join(",");
        let url = format!(
            "https://api.spotify.com/v1/tracks?ids={}&fields=tracks(id,album(images))",
            urlencoding::encode(&joined)
        );
        if let Ok(resp) = get_json::<BatchTracksResponse>(&url, &token).await {
            for t in resp.tracks {
                let cover = t
                    .album
                    .as_ref()
                    .and_then(|a| a.images.first())
                    .and_then(|i| i.url.clone());
                map.insert(t.id, cover);
            }
        }
    }
    map
}

fn client_id() -> &'static str {
    option_env!("SPOTIFY_CLIENT_ID").unwrap_or("")
}

fn client_secret() -> &'static str {
    option_env!("SPOTIFY_CLIENT_SECRET").unwrap_or("")
}

pub async fn fetch_token() -> Result<String, String> {
    {
        let cache = TOKEN_CACHE.lock().unwrap();
        if let Some((token, exp)) = cache.as_ref() {
            if *exp > Instant::now() {
                return Ok(token.clone());
            }
        }
    }
    let body = format!(
        "grant_type=client_credentials&client_id={}&client_secret={}",
        urlencoding::encode(client_id()),
        urlencoding::encode(client_secret())
    );
    let resp = HTTP
        .post("https://accounts.spotify.com/api/token")
        .header("Content-Type", "application/x-www-form-urlencoded")
        .body(body)
        .send()
        .await
        .map_err(|e| format!("token request failed: {e}"))?;
    if !resp.status().is_success() {
        let code = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(format!("token request HTTP {code}: {text}"));
    }
    let tr: TokenResponse = resp
        .json()
        .await
        .map_err(|e| format!("token parse failed: {e}"))?;
    let exp = Instant::now() + Duration::from_secs(tr.expires_in.saturating_sub(60));
    let mut cache = TOKEN_CACHE.lock().unwrap();
    *cache = Some((tr.access_token.clone(), exp));
    Ok(tr.access_token)
}

async fn get_json<T: serde::de::DeserializeOwned>(url: &str, token: &str) -> Result<T, String> {
    let resp = HTTP
        .get(url)
        .bearer_auth(token)
        .send()
        .await
        .map_err(|e| format!("GET {url} failed: {e}"))?;
    if !resp.status().is_success() {
        let code = resp.status();
        let text = resp.text().await.unwrap_or_default();
        return Err(format!("GET {url} HTTP {code}: {text}"));
    }
    resp.json()
        .await
        .map_err(|e| format!("GET {url} parse failed: {e}"))
}

fn track_to_meta(t: TrackObject, index: usize, folder: Option<String>, page_url: Option<String>, collection_cover: Option<String>) -> TrackMeta {
    let album = t.album.as_ref();
    TrackMeta {
        id: t
            .external_urls
            .as_ref()
            .map(|u| u.spotify.clone())
            .unwrap_or_else(|| format!("https://open.spotify.com/track/{}", t.id)),
        title: t.name,
        artists: t.artists.into_iter().map(|a| a.name).collect(),
        album: album.map(|a| a.name.clone()).unwrap_or_default(),
        cover_url: album
            .and_then(|a| a.images.first())
            .and_then(|i| i.url.clone()),
        duration_ms: t.duration_ms,
        track_number: index as u32 + 1,
        folder_name: folder,
        playlist_url: page_url,
        playlist_cover_url: collection_cover,
        ..Default::default()
    }
}

/// Full paginated track list for a public playlist, with folder name and
/// playlist cover taken from the playlist metadata.
pub async fn resolve_playlist_full(playlist_id: &str) -> Result<Vec<TrackMeta>, String> {
    let token = fetch_token().await?;
    let meta: EntityMeta = get_json(
        &format!(
            "https://api.spotify.com/v1/playlists/{}?fields=name,images",
            playlist_id
        ),
        &token,
    )
    .await?;
    let folder = meta.name.clone();
    let cover = meta
        .images
        .as_ref()
        .and_then(|v| v.first())
        .and_then(|i| i.url.clone());
    let page_url = format!("https://open.spotify.com/playlist/{}", playlist_id);

    let mut url = format!(
        "https://api.spotify.com/v1/playlists/{}/tracks?limit=100&fields=items(track(id,name,artists(name),duration_ms,album(name,images),external_urls(spotify))),next",
        playlist_id
    );
    let mut out = Vec::new();
    loop {
        let page: PlaylistTracksResponse = get_json(&url, &token).await?;
        for item in page.items {
            if let Some(t) = item.track {
                out.push(track_to_meta(t, out.len(), folder.clone(), Some(page_url.clone()), cover.clone()));
            }
        }
        match page.next {
            Some(n) => url = n,
            None => break,
        }
    }
    Ok(out)
}

/// Full paginated track list for a public album, with folder name and album
/// cover taken from the album metadata.
pub async fn resolve_album_full(album_id: &str) -> Result<Vec<TrackMeta>, String> {
    let token = fetch_token().await?;
    let meta: EntityMeta = get_json(
        &format!(
            "https://api.spotify.com/v1/albums/{}?fields=name,images,artists(name)",
            album_id
        ),
        &token,
    )
    .await?;
    let album_name = meta.name.clone().unwrap_or_default();
    let artist = meta
        .artists
        .as_ref()
        .and_then(|v| v.first())
        .map(|a| a.name.clone())
        .unwrap_or_default();
    let folder = if artist.is_empty() {
        album_name.clone()
    } else {
        format!("{} - {}", artist, album_name)
    };
    let cover = meta
        .images
        .as_ref()
        .and_then(|v| v.first())
        .and_then(|i| i.url.clone());
    let page_url = format!("https://open.spotify.com/album/{}", album_id);

    let mut url = format!(
        "https://api.spotify.com/v1/albums/{}/tracks?limit=50&fields=items(id,name,artists(name),duration_ms,external_urls(spotify)),next",
        album_id
    );
    let mut out = Vec::new();
    loop {
        let page: AlbumTracksResponse = get_json(&url, &token).await?;
        for t in page.items {
            let mut meta = track_to_meta(t, out.len(), Some(folder.clone()), Some(page_url.clone()), cover.clone());
            meta.album = album_name.clone();
            out.push(meta);
        }
        match page.next {
            Some(n) => url = n,
            None => break,
        }
    }
    Ok(out)
}
