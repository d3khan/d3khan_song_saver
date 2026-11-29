"""Provider registry."""
from .base import Provider, make_track
from . import youtube, ytmusic, spotify

REGISTRY = [
    youtube.PROVIDER,
    spotify.PROVIDER,
]

def find(url):
    for p in REGISTRY:
        if p.matches(url):
            return p
    return None

def resolve_input(url, mode="audio"):
    q = url.strip()
    # If a URL has a suffix appended (e.g. "https://... official audio"), strip it for parsing
    if q.startswith("http"):
        q = q.split(" ")[0]
        
    p = find(q)
    if p is not None:
        return p.tracks(q)
        
    if mode == "video":
        return youtube.search(url, 10)
    return ytmusic.search(url, 10)

def resolve_download_target(query, song, artist, media_mode, duration_s=None):
    """Returns (target, is_direct_url)."""
    q = (query or "").strip()
    p = find(q)
    if p is not None and p.role == "direct":
        return q, True
    human = f"{artist} {song}".strip() if (artist or song) else q
    if media_mode == "video":
        return f"{human} music video", False
    vid = ytmusic.find_video_id(human, artist, song, duration_s)
    if vid:
        return f"https://music.youtube.com/watch?v={vid}", True
    return f"{human} official audio", False
