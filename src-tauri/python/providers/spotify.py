"""Spotify provider — track / album / playlist via yt-dlp."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from core.events import warn
from .base import make_track

try:
    import yt_dlp
    AVAILABLE = True
except Exception as e:
    warn("yt-dlp not available for Spotify: %s" % e)
    AVAILABLE = False

def _normalise(url):
    u = (url or "").strip().split("?")[0]
    if u.startswith("spotify:"):
        p = u.split(":")
        if len(p) >= 3: return "https://open.spotify.com/%s/%s" % (p[1], p[2])
    return u

class SpotifyProvider:
    name = "spotify"
    hosts = ("open.spotify.com", "spotify.link")
    role = "resolve"
    def __init__(self): self.role = "resolve"
    def matches(self, url):
        u = (url or "").lower()
        return "open.spotify.com" in u or "spotify.link" in u or u.startswith("spotify:")
    def tracks(self, url):
        if not AVAILABLE: return []
        u = _normalise(url)
        opts = {"quiet": True, "no_warnings": True, "skip_download": True, "noplaylist": False, "ignoreerrors": True, "socket_timeout": 30, "retries": 3}
        try:
            with yt_dlp.YoutubeDL(opts) as ydl:
                info = ydl.extract_info(u, download=False)
            if not info: return []
            if not info.get("entries"):
                artists = [info["artist"]] if info.get("artist") else ([info["creators"]] if info.get("creators") else ([info["channel"]] if info.get("channel") else ["Spotify"]))
                return [make_track(id=info.get("webpage_url") or u, title=info.get("title") or info.get("name") or "Unknown", artists=artists, cover_url=info.get("thumbnail"), duration_ms=int(float(info.get("duration") or 0) * 1000), folder_name=None, playlist_url=None, source_kind="spotify")]
            name = info.get("title") or "Spotify Playlist"
            out = []
            for i, e in enumerate(info.get("entries") or []):
                if not e: continue
                artists = [e["artist"]] if e.get("artist") else ([e["creators"]] if e.get("creators") else ([e["channel"]] if e.get("channel") else ["Spotify"]))
                out.append(make_track(id=e.get("webpage_url") or u, title=e.get("name") or e.get("title") or "Unknown", artists=artists, cover_url=e.get("thumbnail") or info.get("thumbnail"), duration_ms=int(float(e.get("duration") or 0) * 1000), track_number=i+1, folder_name=name, playlist_url=u, source_kind="spotify"))
            return out
        except Exception as e:
            warn("Spotify resolve via yt-dlp failed: %s" % e)
            return []

PROVIDER = SpotifyProvider()
