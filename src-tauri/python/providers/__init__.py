from core.events import warn
from .base import Provider, make_track
from . import youtube, ytmusic, spotify

REGISTRY = [youtube.PROVIDER, spotify.PROVIDER]

def find(url):
    for p in REGISTRY:
        if p.matches(url):
            return p
    return None

def resolve_input(url, media_mode="audio"):
    """Mode-aware resolve.
    - Direct YT/YTM links: used as-is (both modes).
    - Meta links (Spotify, etc.): parsed for metadata, then searched.
    - Plain queries: searched directly.
    Audio mode → YTM search with "Official Audio" suffix.
    Video mode → yt-dlp search with "Official Video" suffix.
    """
    p = find(url)
    
    # Direct link (YouTube, YouTube Music) — use as-is
    if p is not None and p.role == "direct":
        return p.tracks(url)
    
    # Meta link (Spotify, etc.) — parse metadata, then search
    query = url
    if p is not None and p.role == "meta":
        try:
            collection, tracks = p.tracks_with_meta(url)
            if tracks:
                t = tracks[0]
                query = f"{t['title']} {' '.join(t['artists'])}"
        except Exception as e:
            warn(f"meta parse failed: {e}")
    
    # Plain query or metadata-extracted query — search by mode
    if media_mode == "audio":
        return ytmusic.search(f"{query} Official Audio", 20)
    else:
        return youtube.search(f"{query} Official Video", 20)


def resolve_download_target(query, song="", artist="", media_mode="audio", duration_s=None):
    """Returns (target_url, is_direct) for the downloader.
    - Direct YT/YTM links: used as-is.
    - Audio mode: YTM match if possible, else "Official Audio" search.
    - Video mode: "Official Video" search query.
    """
    q = (query or "").strip()
    p = find(q)
    if p is not None and p.role == "direct":
        return q, True
    human = f"{artist} {song}".strip() if (artist or song) else q
    if media_mode == "video":
        return f"{human} Official Video", False
    # Audio mode: try YTM catalog match first
    vid = ytmusic.find_video_id(human, artist, song, duration_s)
    if vid:
        return f"https://music.youtube.com/watch?v={vid}", True
    return f"{human} Official Audio", False
