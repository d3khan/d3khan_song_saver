"""Spotify provider — works with spotifyscraper v2 dicts AND v3 typed models."""
import os, sys, dataclasses
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from core.events import warn
from .base import make_track

try:
    from spotify_scraper import SpotifyClient
    AVAILABLE = True
except Exception as e:
    warn("spotify_scraper not available: %s" % e)
    AVAILABLE = False


def _d(o):
    """Any entity -> plain dict (v3 models expose to_dict())."""
    if o is None:
        return {}
    if isinstance(o, dict):
        return o
    f = getattr(o, "to_dict", None)
    if callable(f):
        try:
            r = f()
            if isinstance(r, dict):
                return r
        except Exception:
            pass
    if dataclasses.is_dataclass(o):
        try:
            return dataclasses.asdict(o)
        except Exception:
            pass
    return {k: v for k, v in vars(o).items() if not k.startswith("_")} if hasattr(o, "__dict__") else {}


def _names(lst):
    out = []
    for a in lst or []:
        if isinstance(a, str):
            out.append(a)
        else:
            d = _d(a)
            n = d.get("name") or d.get("title")
            if n:
                out.append(n)
    return out


def _cover(d, fallback=None):
    alb = _d(d.get("album"))
    for src in (d, alb):
        imgs = src.get("images") or src.get("covers") or src.get("thumbnails") or []
        if isinstance(imgs, list) and imgs:
            first = _d(imgs[0])
            u = first.get("url") or first.get("uri")
            if u:
                return u
        for k in ("cover_url", "cover", "thumbnail", "image"):
            v = src.get(k)
            if isinstance(v, str) and v.startswith("http"):
                return v
            if isinstance(v, dict) and v.get("url"):
                return v["url"]
    return fallback


def _dur(d):
    for k in ("duration_ms", "durationMs"):
        if d.get(k):
            return int(d[k])
    if d.get("duration_seconds"):
        return int(float(d["duration_seconds"]) * 1000)
    if d.get("duration"):
        v = float(d["duration"])
        return int(v * 1000) if v < 10000 else int(v)
    return 0


def _url(d):
    ext = _d(d.get("external_urls"))
    u = ext.get("spotify") or d.get("url") or d.get("uri") or ""
    if isinstance(u, str) and u.startswith("spotify:"):
        p = u.split(":")
        if len(p) >= 3:
            return "https://open.spotify.com/%s/%s" % (p[1], p[2])
    if isinstance(u, str) and u.startswith("http"):
        return u
    i = d.get("id")
    return "https://open.spotify.com/track/%s" % i if i else ""


def _items(container):
    """album.tracks / playlist.tracks -> list of track dicts."""
    t = container.get("tracks") or []
    if isinstance(t, dict):
        t = t.get("items") or t.get("tracks") or []
    out = []
    for it in t or []:
        d = _d(it)
        inner = d.get("track")
        if inner is not None:
            d = _d(inner)
        if d:
            out.append(d)
    return out


def _client():
    return SpotifyClient()


def _close(c):
    f = getattr(c, "close", None)
    if callable(f):
        try:
            f()
        except Exception:
            pass


class SpotifyProvider:
    name = "spotify"
    hosts = ("open.spotify.com", "spotify.link")
    role = "resolve"

    def __init__(self):
        self.role = "resolve"

    def matches(self, url):
        u = (url or "").lower()
        return "open.spotify.com" in u or "spotify.link" in u or u.startswith("spotify:")

    def tracks(self, url):
        if not AVAILABLE:
            warn("spotify unavailable")
            return []
        u = (url or "").split("?")[0]
        if u.startswith("spotify:"):
            p = u.split(":")
            if len(p) >= 3:
                u = "https://open.spotify.com/%s/%s" % (p[1], p[2])
        c = None
        try:
            c = _client()
            if "/track/" in u:
                d = _d(c.get_track(u))
                return [self._to_track(d)] if d else []
            if "/album/" in u:
                a = _d(c.get_album(u))
                name = a.get("name") or "Album"
                cover = _cover(a)
                alb_artists = _names(a.get("artists"))
                return [self._to_track(t, i, name, cover, alb_artists, u)
                        for i, t in enumerate(_items(a))]
            if "/playlist/" in u:
                p = _d(c.get_playlist(u))
                name = p.get("name") or "Playlist"
                cover = _cover(p)
                return [self._to_track(t, i, name, cover, None, u)
                        for i, t in enumerate(_items(p))]
            warn("unrecognised Spotify URL: %s" % u)
        except Exception as e:
            warn("Spotify resolve failed: %s" % e)
        finally:
            if c is not None:
                _close(c)
        return []

    def _to_track(self, t, i=None, folder=None, cover=None, fallback_artists=None, purl=None):
        d = _d(t)
        artists = _names(d.get("artists")) or fallback_artists or ["Spotify"]
        return make_track(
            id=_url(d),
            title=d.get("name") or d.get("title") or "",
            artists=artists,
            cover_url=_cover(d, cover),
            duration_ms=_dur(d),
            track_number=(i + 1) if i is not None else d.get("track_number"),
            folder_name=folder,
            playlist_url=purl,
            source_kind="spotify")


PROVIDER = SpotifyProvider()


def search(query, limit=20):
    if not AVAILABLE:
        return []
    c = None
    try:
        c = _client()
        res = c.search(query, types=("track",), limit=limit)
        tracks = getattr(res, "tracks", None)
        if tracks is None:
            tracks = _d(res).get("tracks") or []
        return [PROVIDER._to_track(_d(t)) for t in list(tracks)[:limit]]
    except Exception as e:
        warn("Spotify search failed: %s" % e)
        return []
    finally:
        if c is not None:
            _close(c)
