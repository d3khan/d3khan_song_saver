"""Spotify provider — track / album / playlist.

Works with spotifyscraper v2 (plain dicts) and v3 (typed frozen models that
expose .to_dict()). Every entity is normalised to a dict before use.
"""
import os
import sys
import re
from dataclasses import is_dataclass, asdict

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from core.events import warn
from .base import make_track

try:
    from spotify_scraper import SpotifyClient
    AVAILABLE = True
except Exception as e:
    warn("spotify_scraper not available: %s" % e)
    AVAILABLE = False


def _d(obj):
    """dict | typed model | dataclass -> plain dict."""
    if obj is None:
        return {}
    if isinstance(obj, dict):
        return obj
    # v3 typed models expose to_dict()
    fn = getattr(obj, "to_dict", None)
    if callable(fn):
        try:
            out = fn()
            if isinstance(out, dict):
                return out
        except Exception:
            pass
    if is_dataclass(obj):
        try:
            return asdict(obj)
        except Exception:
            pass
    # last resort: __dict__
    if hasattr(obj, "__dict__"):
        return {k: v for k, v in vars(obj).items() if not k.startswith("_")}
    return {}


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
    for src in (d, _d(d.get("album"))):
        imgs = src.get("images") or src.get("covers") or src.get("thumbnails") or []
        if isinstance(imgs, list) and imgs:
            u = _d(imgs[0]).get("url")
            if u:
                return u
        for k in ("cover_url", "cover", "thumbnail", "image"):
            v = src.get(k)
            if isinstance(v, str) and v.startswith("http"):
                return v
    return fallback


def _duration(d):
    for k in ("duration_ms", "durationMs"):
        if d.get(k):
            return int(d[k])
    if d.get("duration_seconds"):
        return int(float(d["duration_seconds"]) * 1000)
    return 0


def _link(d):
    u = _d(d.get("external_urls")).get("spotify") or d.get("url") or d.get("uri") or ""
    if isinstance(u, str) and u.startswith("spotify:"):
        p = u.split(":")
        if len(p) >= 3:
            return "https://open.spotify.com/%s/%s" % (p[1], p[2])
    if isinstance(u, str) and u.startswith("http"):
        return u
    i = d.get("id")
    return "https://open.spotify.com/track/%s" % i if i else ""


def _items(container):
    raw = container.get("tracks") or []
    if isinstance(raw, dict):
        raw = raw.get("items") or raw.get("tracks") or []
    out = []
    for entry in raw or []:
        d = _d(entry)
        if d.get("track") is not None:
            d = _d(d["track"])
        if d.get("name") or d.get("title"):
            out.append(d)
    return out


def _normalise(url):
    u = (url or "").strip().split("?")[0]
    if u.startswith("spotify:"):
        p = u.split(":")
        if len(p) >= 3:
            return "https://open.spotify.com/%s/%s" % (p[1], p[2])
    return u


def _close(client):
    fn = getattr(client, "close", None)
    if callable(fn):
        try:
            fn()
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
            return []
        u = _normalise(url)
        client = None
        try:
            client = SpotifyClient()
            if "/track/" in u:
                d = _d(client.get_track(u))
                return [self._to_track(d)] if d else []
            if "/album/" in u:
                a = _d(client.get_album(u))
                name = a.get("name") or "Album"
                cover = _cover(a)
                artists = _names(a.get("artists"))
                return [self._to_track(t, i, name, cover, artists, u)
                        for i, t in enumerate(_items(a))]
            if "/playlist/" in u:
                pl = _d(client.get_playlist(u))
                name = pl.get("name") or "Playlist"
                return [self._to_track(t, i, name, _cover(pl), None, u)
                        for i, t in enumerate(_items(pl))]
            warn("unrecognised Spotify URL: %s" % u)
        except Exception as e:
            warn("Spotify resolve failed: %s" % e)
        finally:
            _close(client)
        return []

    def _to_track(self, t, index=None, folder=None, cover=None,
                  fallback_artists=None, playlist_url=None):
        d = _d(t)
        artists = _names(d.get("artists")) or fallback_artists or ["Spotify"]
        return make_track(
            id=_link(d),
            title=d.get("name") or d.get("title") or "",
            artists=artists,
            cover_url=_cover(d, cover),
            duration_ms=_duration(d),
            track_number=(index + 1) if index is not None else d.get("track_number"),
            folder_name=folder,
            playlist_url=playlist_url,
            source_kind="spotify",
        )


PROVIDER = SpotifyProvider()


def search(query, limit=20):
    if not AVAILABLE:
        return []
    client = None
    try:
        client = SpotifyClient()
        res = client.search(query, types=("track",), limit=limit)
        tracks = getattr(res, "tracks", None)
        if tracks is None:
            tracks = _d(res).get("tracks") or []
        return [PROVIDER._to_track(t) for t in list(tracks)[:limit]]
    except Exception as e:
        warn("Spotify search failed: %s" % e)
        return []
    finally:
        _close(client)
