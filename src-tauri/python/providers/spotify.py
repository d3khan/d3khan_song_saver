"""Spotify provider — track / album / playlist.

Works with spotifyscraper v2 (plain dicts) and v3 (typed frozen models that
expose .to_dict()). Every entity is normalised to a dict before use, so a
library upgrade cannot break resolution again.
"""
import os
import sys
import dataclasses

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
    fn = getattr(obj, "to_dict", None)
    if callable(fn):
        try:
            out = fn()
            if isinstance(out, dict):
                return out
        except Exception:
            pass
    if dataclasses.is_dataclass(obj):
        try:
            return dataclasses.asdict(obj)
        except Exception:
            pass
    if hasattr(obj, "__dict__"):
        return {k: v for k, v in vars(obj).items() if not k.startswith("_")}
    return {}


def _names(value):
    out = []
    for a in value or []:
        if isinstance(a, str):
            out.append(a)
            continue
        d = _d(a)
        n = d.get("name") or d.get("title")
        if n:
            out.append(n)
    return out


def _first_image(source):
    imgs = source.get("images") or source.get("covers") or source.get("thumbnails") or []
    if isinstance(imgs, list) and imgs:
        best = _d(imgs[0])
        url = best.get("url") or best.get("uri")
        if url:
            return url
    for key in ("cover_url", "cover", "thumbnail", "image"):
        v = source.get(key)
        if isinstance(v, str) and v.startswith("http"):
            return v
        if isinstance(v, dict) and v.get("url"):
            return v["url"]
    return None


def _cover(d, fallback=None):
    return _first_image(d) or _first_image(_d(d.get("album"))) or fallback


def _duration(d):
    for key in ("duration_ms", "durationMs"):
        if d.get(key):
            return int(d[key])
    if d.get("duration_seconds"):
        return int(float(d["duration_seconds"]) * 1000)
    if d.get("duration"):
        v = float(d["duration"])
        return int(v * 1000) if v < 10000 else int(v)
    return 0


def _link(d):
    url = _d(d.get("external_urls")).get("spotify") or d.get("url") or d.get("uri") or ""
    if isinstance(url, str) and url.startswith("spotify:"):
        parts = url.split(":")
        if len(parts) >= 3:
            return "https://open.spotify.com/%s/%s" % (parts[1], parts[2])
    if isinstance(url, str) and url.startswith("http"):
        return url
    ident = d.get("id")
    return "https://open.spotify.com/track/%s" % ident if ident else ""


def _track_items(container):
    raw = container.get("tracks") or []
    if isinstance(raw, dict):
        raw = raw.get("items") or raw.get("tracks") or []
    out = []
    for entry in raw or []:
        d = _d(entry)
        inner = d.get("track")
        if inner is not None:
            d = _d(inner)
        if d.get("name") or d.get("title"):
            out.append(d)
    return out


def _normalise(url):
    u = (url or "").strip().split("?")[0]
    if u.startswith("spotify:"):
        parts = u.split(":")
        if len(parts) >= 3:
            return "https://open.spotify.com/%s/%s" % (parts[1], parts[2])
    return u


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
        u = _normalise(url)
        client = None
        try:
            client = SpotifyClient()
            if "/track/" in u:
                d = _d(client.get_track(u))
                return [self._to_track(d)] if d else []
            if "/album/" in u:
                album = _d(client.get_album(u))
                name = album.get("name") or "Album"
                cover = _cover(album)
                artists = _names(album.get("artists"))
                return [self._to_track(t, i, name, cover, artists, u)
                        for i, t in enumerate(_track_items(album))]
            if "/playlist/" in u:
                pl = _d(client.get_playlist(u))
                name = pl.get("name") or "Playlist"
                cover = _cover(pl)
                return [self._to_track(t, i, name, cover, None, u)
                        for i, t in enumerate(_track_items(pl))]
            warn("unrecognised Spotify URL: %s" % u)
        except Exception as e:
            warn("Spotify resolve failed: %s" % e)
        finally:
            _close(client)
        return []

    def _to_track(self, track, index=None, folder=None, cover=None,
                  fallback_artists=None, playlist_url=None):
        d = _d(track)
        artists = _names(d.get("artists")) or fallback_artists or ["Spotify"]
        number = (index + 1) if index is not None else d.get("track_number")
        return make_track(
            id=_link(d),
            title=d.get("name") or d.get("title") or "",
            artists=artists,
            cover_url=_cover(d, cover),
            duration_ms=_duration(d),
            track_number=number,
            folder_name=folder,
            playlist_url=playlist_url,
            source_kind="spotify",
        )


def _close(client):
    if client is None:
        return
    fn = getattr(client, "close", None)
    if callable(fn):
        try:
            fn()
        except Exception:
            pass


PROVIDER = SpotifyProvider()


def search(query, limit=20):
    """Search Spotify for tracks (v3 returns a typed SearchResults)."""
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
