"""YouTube Music catalogue: filter='songs' (studio) or 'videos' (official MVs)."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from core.events import warn
from .base import make_track

try:
    from ytmusicapi import YTMusic
    AVAILABLE = True
except Exception as e:
    warn("ytmusicapi not available: %s" % e)
    AVAILABLE = False

BAD_WORDS = ("live", "remix", "cover", "sped up", "slowed", "instrumental")

def _thumbs(r):
    t = r.get("thumbnails") or []
    return t[-1].get("url") if t else None

def search(query, limit=20, mode="audio"):
    if not AVAILABLE or not query:
        return []
    filt = "videos" if mode == "video" else "songs"
    try:
        res = YTMusic().search(query, filter=filt, limit=limit)
    except Exception as e:
        warn("ytmusic search failed: %s" % e)
        return []
    want = "MUSIC_VIDEO_TYPE_ATV" if mode == "audio" else "MUSIC_VIDEO_TYPE_OMV"
    res = sorted(res or [], key=lambda r: 0 if r.get("videoType") == want else 1)
    if not res:
        warn("ytmusic filter=%s returned nothing — falling back to YouTube" % filt)
    out = []
    for r in res or []:
        vid = r.get("videoId")
        if not vid:
            continue
        artists = [a.get("name", "") for a in (r.get("artists") or []) if a.get("name")]
        out.append(make_track(
            id="https://www.youtube.com/watch?v=%s" % vid,
            title=r.get("title") or "",
            artists=artists or ["YouTube Music"],
            cover_url=_thumbs(r),
            duration_ms=int((r.get("duration_seconds") or 0) * 1000),
            source_kind="ytmusic"))
        if len(out) >= limit:
            break
    return out

def find_video_id(query, artist="", song="", duration_s=None, kind="songs"):
    if not AVAILABLE or not query:
        return None
    try:
        res = YTMusic().search(query, filter=kind, limit=10)
    except Exception as e:
        warn("ytmusic lookup failed: %s" % e)
        return None
    if not res:
        return None
    want = "MUSIC_VIDEO_TYPE_OMV" if kind == "videos" else "MUSIC_VIDEO_TYPE_ATV"
    def score(r):
        s = 4 if r.get("videoType") == want else 0
        title = (r.get("title") or "").lower()
        if song and song.lower() in title: s += 2
        if any(w in title for w in BAD_WORDS): s -= 3
        names = " ".join(a.get("name", "") for a in (r.get("artists") or [])).lower()
        if artist and artist.split(",")[0].strip().lower() in names: s += 2
        ds = r.get("duration_seconds")
        if duration_s and ds and abs(ds - duration_s) <= 3: s += 2
        return s
    best = max(res, key=score)
    return best.get("videoId")
