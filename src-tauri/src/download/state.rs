use crate::metadata::TrackMeta;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::path::Path;

#[derive(Serialize, Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase")]
pub struct SaveStateV2 {
    #[serde(default)]
    pub version: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub playlist: Option<PlaylistInfo>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub album: Option<AlbumInfo>,
    #[serde(default)]
    pub tracks: Vec<TrackStateInfo>,
    #[serde(default)]
    pub downloads: HashMap<String, DownloadInfo>,
}

#[derive(Serialize, Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase")]
pub struct PlaylistInfo {
    pub name: String,
    pub url: String,
    pub cover_path: String,
}

#[derive(Serialize, Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase")]
pub struct AlbumInfo {
    pub name: String,
    pub url: String,
    pub artist: String,
    pub cover_path: String,
}

#[derive(Serialize, Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase")]
pub struct TrackStateInfo {
    pub name: String,
    pub url: String,
    #[serde(default)]
    pub artists: Vec<String>,
}

#[derive(Serialize, Deserialize, Default, Clone)]
#[serde(rename_all = "camelCase")]
pub struct DownloadInfo {
    pub path: String,
    #[serde(default)]
    pub track_index: usize,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub mtime: u64,
}

// Legacy v1 state for migration
#[derive(Serialize, Deserialize, Default, Clone)]
pub struct PlaylistStateV1 {
    pub playlist_name: String,
    pub downloaded_tracks: HashSet<String>,
    pub manifest: HashMap<String, String>,
}

pub fn sync_key(meta: &TrackMeta, mode: &str) -> String { format!("{}::{}", meta.id, mode) }

pub fn display_name(meta: &TrackMeta) -> String {
    match (meta.folder_name.as_deref(), meta.playlist_url.as_deref()) {
        (Some(n), Some(u)) if !n.is_empty() && !u.is_empty() => format!("{n} || {u}"),
        (Some(n), _) => n.to_string(),
        (None, Some(u)) if !u.is_empty() => format!(" || {u}"),
        _ => String::new(),
    }
}

impl SaveStateV2 {
    pub fn new() -> Self {
        SaveStateV2 { version: 2, ..Default::default() }
    }

    pub fn load_or_migrate(path: &Path, meta: &TrackMeta) -> Self {
        if path.exists() {
            if let Ok(text) = std::fs::read_to_string(path) {
                if let Ok(v2) = serde_json::from_str::<SaveStateV2>(&text) {
                    if v2.version == 2 { return v2; }
                }
                if let Ok(v1) = serde_json::from_str::<PlaylistStateV1>(&text) {
                    return Self::migrate_from_v1(v1, meta);
                }
            }
        }
        let mut st = Self::new();
        st.update_collection_from_meta(meta, None);
        st
    }

    fn migrate_from_v1(v1: PlaylistStateV1, meta: &TrackMeta) -> Self {
        let mut v2 = Self::new();
        v2.playlist = Some(PlaylistInfo {
            name: v1.playlist_name,
            url: meta.playlist_url.clone().unwrap_or_default(),
            cover_path: "folder.jpg".to_string(),
        });
        for track_id in v1.downloaded_tracks {
            if let Some(path) = v1.manifest.get(&track_id) {
                v2.downloads.insert(track_id, DownloadInfo {
                    path: path.clone(),
                    track_index: 0,
                    size: 0,
                    mtime: 0,
                });
            }
        }
        v2
    }

    pub fn save(&self, path: &Path) {
        let _ = std::fs::write(path, serde_json::to_string_pretty(self).unwrap_or_default());
    }

    /// Playlist and album are mutually exclusive in the state.
    /// `cover_path` is the local cover file written next to the tracks
    /// (tagging writes it as folder.jpg); the URL itself is not stored.
    pub fn update_collection_from_meta(&mut self, meta: &TrackMeta, _playlist_cover: Option<String>) {
        let url = meta.playlist_url.clone().unwrap_or_default();
        if url.is_empty() { return; }
        let is_album = url.contains("/album/");
        let cover_path = "folder.jpg".to_string();
        if is_album {
            if self.album.is_none() {
                self.album = Some(AlbumInfo {
                    name: meta.folder_name.clone().unwrap_or_default(),
                    url,
                    artist: meta.artists.join(", "),
                    cover_path,
                });
            }
        } else if self.playlist.is_none() {
            self.playlist = Some(PlaylistInfo {
                name: meta.folder_name.clone().unwrap_or_default(),
                url,
                cover_path,
            });
        }
    }

    /// Record a resolved track (idempotent on url) and the collection info.
    pub fn update_from_meta(&mut self, meta: &TrackMeta, playlist_cover: Option<String>) {
        self.update_collection_from_meta(meta, playlist_cover);
        if !self.tracks.iter().any(|t| t.url == meta.id) {
            self.tracks.push(TrackStateInfo {
                name: meta.title.clone(),
                url: meta.id.clone(),
                artists: meta.artists.clone(),
            });
        }
    }

    pub fn record_download(&mut self, key: &str, path: &Path, track_index: usize) {
        let (size, mtime) = std::fs::metadata(path)
            .map(|m| {
                let mt = m.modified().ok()
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                (m.len(), mt)
            })
            .unwrap_or((0, 0));
        self.downloads.insert(key.to_string(), DownloadInfo {
            path: path.to_string_lossy().to_string(),
            track_index,
            size,
            mtime,
        });
    }

    pub fn has(&self, key: &str) -> bool { self.downloads.contains_key(key) }

    pub fn orphans(&self, current: &HashSet<String>) -> Vec<String> {
        self.downloads.iter()
            .filter(|(id, d)| !current.contains(*id) && Path::new(&d.path).exists())
            .map(|(_, d)| d.path.clone())
            .collect()
    }

    pub fn remove_files(&mut self, files: &[String]) {
        self.downloads.retain(|_, d| !files.iter().any(|f| f == &d.path));
    }
}

pub fn load_or_new(path: &Path, meta: &TrackMeta) -> SaveStateV2 {
    SaveStateV2::load_or_migrate(path, meta)
}

pub fn save(path: &Path, state: &SaveStateV2) {
    state.save(path);
}

pub fn remove_files_from_manifest(state_path: &Path, files: &[String]) {
    if let Ok(text) = std::fs::read_to_string(state_path) {
        if let Ok(mut v2) = serde_json::from_str::<SaveStateV2>(&text) {
            if v2.version == 2 {
                v2.remove_files(files);
                v2.save(state_path);
                return;
            }
        }
        if let Ok(mut state) = serde_json::from_str::<PlaylistStateV1>(&text) {
            for p in files {
                state.manifest.retain(|_, v| v != p);
                state.downloaded_tracks.retain(|k| state.manifest.get(k).map(|v| v != p).unwrap_or(true));
            }
            let _ = std::fs::write(state_path, serde_json::to_string_pretty(&state).unwrap_or_default());
        }
    }
}

pub fn orphans(state: &SaveStateV2, current: &HashSet<String>) -> Vec<String> {
    state.orphans(current)
}
