"""Spotify provider — handles tracks, albums, and playlists."""
import os
import sys
import re
from dataclasses import dataclass, asdict
from typing import List, Optional, Dict, Any

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from core.events import warn, success
from core.formats import make_track

try:
    from spotify_scraper import SpotifyClient
    AVAILABLE = True
except Exception as e:
    warn(f"spotify_scraper not available: {e}")
    AVAILABLE = False


class SpotifyProvider:
    def __init__(self):
        self.role = "resolve"
        self.client = None
    
    def matches(self, url: str) -> bool:
        return bool(re.search(r'open\.spotify\.com/(track|album|playlist)/', url))
    
    def _ensure_client(self):
        if not AVAILABLE:
            raise Exception("spotify_scraper not installed")
        if self.client is None:
            self.client = SpotifyClient()
        return self.client
    
    def resolve(self, url: str, mode: str = "audio") -> List[Dict[str, Any]]:
        try:
            client = self._ensure_client()
            
            if "/track/" in url:
                data = client.get_track(url)
                return [self._format_track(data)]
            
            elif "/album/" in url:
                album = client.get_album(url)
                tracks = album.get("tracks", [])
                return [self._format_track(t) for t in tracks]
            
            elif "/playlist/" in url:
                playlist = client.get_playlist(url)
                tracks = playlist.get("tracks", [])
                return [self._format_track(t) for t in tracks]
            
        except Exception as e:
            warn(f"Spotify resolve failed: {e}")
            return []
        
        return []
    
    def _format_track(self, t: Dict) -> Dict[str, Any]:
        artists = [a.get("name", "") for a in t.get("artists", [])]
        album = t.get("album", {})
        images = album.get("images", [])
        
        return make_track(
            id=t.get("external_urls", {}).get("spotify", ""),
            title=t.get("name", ""),
            artists=artists if artists else ["Spotify"],
            cover_url=images[0].get("url") if images else None,
            duration_ms=int(t.get("duration_ms", 0)),
            source_kind="spotify"
        )
    
    def search(self, query: str, limit: int = 10, mode: str = "audio") -> List[Dict[str, Any]]:
        try:
            client = self._ensure_client()
            results = client.search(query, types=["track"], limit=limit)
            tracks = results.get("tracks", [])
            
            return [self._format_track(t) for t in tracks]
        
        except Exception as e:
            warn(f"Spotify search failed: {e}")
            return []


PROVIDER = SpotifyProvider()
