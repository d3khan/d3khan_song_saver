from core.events import warn
from .base import Provider, make_track
from . import youtube, ytmusic, spotify

REGISTRY = [youtube.PROVIDER, spotify.PROVIDER]

def find(url):
    for p in REGISTRY:
        if p.matches(url): return p
    return None

def resolve_input(url, media_mode="audio"):
    p = find(url)
    if p is not None and p.role == "direct": return p.tracks(url)
    query = url
    if p is not None and p.role == "meta":
        try:
            collection, tracks = p.tracks_with_meta(url)
            if tracks:
                t = tracks[0]
                query = f"{t['title']} {' '.join(t['artists'])}"
        except Exception as e: warn(f"meta parse failed: {e}")
    if media_mode == "audio": return ytmusic.search(f"{query} Official Audio", 20)
    else: return youtube.search(f"{query} Official Video", 20)

def resolve_download_target(query, song="", artist="", media_mode="audio", duration_s=None):
    q = (query or "").strip()
    p = find(q)
    if p is not None and p.role == "direct": return q, True
    human = f"{artist} {song}".strip() if (artist or song) else q
    if media_mode == "video": return f"{human} Official Video", False
    vid = ytmusic.find_video_id(human, artist, song, duration_s)
    if vid: return f"https://music.youtube.com/watch?v={vid}", True
    return f"{human} Official Audio", False
