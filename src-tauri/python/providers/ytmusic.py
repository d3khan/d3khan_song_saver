"""YouTube Music catalogue matcher - prefers the official studio art track."""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from core.events import warn
from .base import make_track

try:
    from ytmusicapi import YTMusic
    AVAILABLE = True
except Exception as e:
    warn(f"ytmusicapi not available: {e}")
    AVAILABLE = False

BAD_WORDS = ("live", "remix", "cover", "sped up", "slowed", "instrumental")

def search(query: str, limit: int = 20):
    """Search YouTube Music and return a list of track dicts."""
    if not AVAILABLE:
        return []
    try:
        ytm = YTMusic()
        results = ytm.search(query, filter="songs", limit=limit)
    except Exception as e:
        warn(f"ytmusic search failed: {e}")
        return []
    
    tracks = []
    for r in results:
        vid = r.get("videoId")
        if not vid:
            continue
        title = r.get("title", "")
        artists = [a.get("name", "") for a in (r.get("artists") or [])]
        duration_s = r.get("duration_seconds") or 0
        duration_ms = int(duration_s * 1000)
        
        # Prefer MUSIC_VIDEO_TYPE_ATV (official studio track)
        video_type = r.get("videoType", "")
        if video_type == "MUSIC_VIDEO_TYPE_ATV" or not any(w in title.lower() for w in BAD_WORDS):
            thumb_list = r.get("thumbnails") or []
            cover_url = thumb_list[-1].get("url") if thumb_list else None
            
            tracks.append(make_track(
                id=f"https://music.youtube.com/watch?v={vid}",
                title=title,
                artists=artists if artists else ["YouTube Music"],
                cover_url=cover_url,
                duration_ms=duration_ms,
                source_kind="ytmusic"
            ))
            
    return tracks[:limit]

def find_video_id(query, artist="", song="", duration_s=None):
    if not AVAILABLE or not query:
        return None
    try:
        results = YTMusic().search(query, filter="songs", limit=10)
    except Exception as e:
        warn(f"ytmusic search failed: {e}")
        return None
    if not results:
        return None

    def score(r):
        s = 0
        vt = r.get("videoType", "")
        s += 4 if vt == "MUSIC_VIDEO_TYPE_ATV" else (1 if vt == "MUSIC_VIDEO_TYPE_OMV" else 0)
        title = (r.get("title") or "").lower()
        if song and song.lower() in title:
            s += 2
        if any(w in title for w in BAD_WORDS):
            s -= 3
        names = " ".join(a.get("name", "") for a in (r.get("artists") or [])).lower()
        if artist and artist.split(",")[0].strip().lower() in names:
            s += 2
        ds = r.get("duration_seconds")
        if duration_s and ds and abs(ds - duration_s) <= 3:
            s += 2
        return s

    best = max(results, key=score)
    return best.get("videoId") if best else None
