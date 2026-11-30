"""Spotify provider — handles links and text search."""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from core.events import warn
from .base import make_track

try:
    from spotify_scraper import SpotifyClient
    AVAILABLE = True
except Exception as e:
    warn(f"spotify_scraper not available: {e}")
    AVAILABLE = False

class SpotifyProvider:
    def __init__(self):
        self.role = "resolve"
        
    def matches(self, url):
        return "open.spotify.com" in url
        
    def tracks(self, url):
        if not AVAILABLE:
            return []
        try:
            client = SpotifyClient()
            if "/track/" in url:
                t = client.get_track(url)
                return [self._to_track(t)]
            elif "/album/" in url:
                album = client.get_album(url)
                return [self._to_track(t) for t in album.get("tracks", [])]
            elif "/playlist/" in url:
                playlist = client.get_playlist(url)
                return [self._to_track(t) for t in playlist.get("tracks", [])]
        except Exception as e:
            warn(f"Spotify resolve failed: {e}")
        return []
        
    def _to_track(self, t):
        artists = [a.get("name", "") for a in t.get("artists", [])]
        return make_track(
            id=t.get("external_urls", {}).get("spotify", ""),
            title=t.get("name", ""),
            artists=artists if artists else ["Spotify"],
            cover_url=t.get("album", {}).get("images", [{}])[0].get("url"),
            duration_ms=t.get("duration_ms", 0),
            source_kind="spotify"
        )

PROVIDER = SpotifyProvider()

def search(query: str, limit: int = 10):
    """Search Spotify for tracks."""
    if not AVAILABLE:
        return []
    try:
        client = SpotifyClient()
        results = client.search(query, types=["track"], limit=limit)
        tracks = results.get("tracks", [])
        
        out = []
        for t in tracks:
            artists = [a.get("name", "") for a in t.get("artists", [])]
            out.append(make_track(
                id=t.get("external_urls", {}).get("spotify", ""),
                title=t.get("name", ""),
                artists=artists if artists else ["Spotify"],
                cover_url=t.get("album", {}).get("images", [{}])[0].get("url"),
                duration_ms=t.get("duration_ms", 0),
                source_kind="spotify"
            ))
        return out
    except Exception as e:
        warn(f"Spotify search failed: {e}")
        return []
