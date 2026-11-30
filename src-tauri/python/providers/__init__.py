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
    # Strip any appended text if it was a URL
    if q.startswith("http"):
        q = q.split(" ")[0]
        p = find(q)
        if p is not None:
            return p.tracks(q)
        return []
        
    # For text queries, use Spotify as the primary search engine
    if spotify.AVAILABLE:
        res = spotify.search(q, 10)
        if res:
            return res
            
    # Fallback if Spotify fails
    if mode == "video":
        return youtube.search(q, 10)
    return ytmusic.search(q, 10)

def resolve_download_target(query, song, artist, media_mode, duration_s=None):
    """Returns (target, is_direct_url)."""
    q = (query or "").strip()
    p = find(q)
    if p is not None and p.role == "direct":
        return q, True
        
    # Use Artist + Song if provided, otherwise the raw query
    human = f"{artist} {song}".strip() if (artist or song) else q
    
    if media_mode == "video":
        # STRICT YOUTUBE: "music video" ensures we don't get Art Tracks (static images)
        return f"{human} music video", False
        
    # AUDIO: Use YTMusic for the best studio audio
    vid = ytmusic.find_video_id(human, artist, song, duration_s)
    if vid:
        return f"https://music.youtube.com/watch?v={vid}", True
        
    return f"{human} official audio", False
