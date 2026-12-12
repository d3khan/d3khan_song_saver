"""Spotify provider — track / album / playlist metadata via Spotify's public
embed pages. yt-dlp cannot extract open.spotify.com (DRM-flagged, no
extractor), so we read the __NEXT_DATA__ JSON from open.spotify.com/embed/*
which needs no auth."""
import json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from core.events import warn
from .base import make_track

try:
    import httpx
    AVAILABLE = True
except Exception as e:
    warn("httpx not available for Spotify: %s" % e)
    AVAILABLE = False

UA = {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"}
KINDS = ("track", "album", "playlist", "artist", "episode", "show")
RE_URL = re.compile(r"open\.spotify\.com/(%s)/([A-Za-z0-9]+)" % "|".join(KINDS))
RE_NEXT = re.compile(r'<script id="__NEXT_DATA__" type="application/json">(.*?)</script>', re.S)

_CLIENT = None
def _client():
    """Shared httpx client with connection pooling (one per sidecar process)."""
    global _CLIENT
    if _CLIENT is None:
        _CLIENT = httpx.Client(follow_redirects=True, timeout=30, headers=UA)
    return _CLIENT


def _normalise(url):
    u = (url or "").strip().split("?")[0]
    if u.startswith("spotify:"):
        p = u.split(":")
        if len(p) >= 3:
            u = "https://open.spotify.com/%s/%s" % (p[1], p[2])
    return u


def _parse_kind_id(url):
    u = _normalise(url)
    if "spotify.link" in u:
        try:
            u = str(_client().get(u).url)
        except Exception as e:
            warn("spotify.link resolve failed: %s" % e)
    m = RE_URL.search(u)
    if not m:
        return None, None, u
    return m.group(1), m.group(2), u


def _embed_entity(kind, sid):
    r = _client().get("https://open.spotify.com/embed/%s/%s" % (kind, sid))
    if r.status_code != 200:
        raise RuntimeError("Spotify embed HTTP %s for %s/%s" % (r.status_code, kind, sid))
    m = RE_NEXT.search(r.text)
    if not m:
        raise RuntimeError("Spotify embed page has no __NEXT_DATA__ (kind=%s id=%s)" % (kind, sid))
    nd = json.loads(m.group(1))
    data = ((nd.get("props") or {}).get("pageProps") or {}).get("state", {}).get("data", {}) or {}
    return data.get("entity") or {}


def _cover(ent):
    # 1. Track's own album cover (primary for playlist track items)
    album = ent.get("album") or {}
    imgs = album.get("images") or []
    if isinstance(imgs, list) and imgs:
        best = max(imgs, key=lambda s: (s.get("width") or s.get("maxWidth") or 0))
        if best.get("url"):
            return best["url"]
    # 2. Entity visual identity (single tracks / album entities)
    vi = ent.get("visualIdentity") or {}
    for key in ("avatarImage", "image"):
        node = vi.get(key)
        sources = node.get("sources") if isinstance(node, dict) else node
        if isinstance(sources, list) and sources:
            best = max(sources, key=lambda s: (s.get("maxWidth") or s.get("width") or 0))
            if best.get("url"):
                return best["url"]
    # 3. Cover art sources (fallback)
    for s in (ent.get("coverArt") or {}).get("sources") or []:
        if s.get("url"):
            return s["url"]
    return None


def _artists_of(item):
    sub = item.get("subtitle")
    if sub:
        return [a.strip() for a in sub.split(",") if a.strip()]
    return [a.get("name") for a in (item.get("artists") or []) if a.get("name")]


def _preview_url(item):
    ap = item.get("audioPreview") or {}
    return ap.get("url") if isinstance(ap, dict) else None


def _to_track(item, i, folder, page_url, cover_fallback, collection_cover=None):
    uri = item.get("uri") or ""
    tid = uri.split(":")[-1] if uri.startswith("spotify:track:") else ""
    page = "https://open.spotify.com/track/%s" % tid if tid else page_url
    track_cover = _cover(item)
    return make_track(
        id=page,
        title=item.get("title") or item.get("name") or "Unknown",
        artists=_artists_of(item) or ["Spotify"],
        cover_url=track_cover,
        duration_ms=int(item.get("duration") or 0),
        track_number=(i + 1) if i is not None else None,
        folder_name=folder,
        playlist_url=page_url if folder else None,
        album=(item.get("album") or {}).get("name") if isinstance(item.get("album"), dict) else None,
        source_kind="spotify",
        playlist_cover_url=collection_cover if folder else None,
        preview_url=_preview_url(item),
    )


class SpotifyProvider:
    name = "spotify"
    hosts = ("open.spotify.com", "spotify.link")
    role = "resolve"

    def matches(self, url):
        u = (url or "").lower()
        return "open.spotify.com" in u or "spotify.link" in u or u.startswith("spotify:")

    def tracks(self, url):
        if not AVAILABLE:
            return []
        kind, sid, page = _parse_kind_id(url)
        if not kind or not sid:
            warn("Unrecognised Spotify URL: %s" % url)
            return []
        try:
            ent = _embed_entity(kind, sid)
        except Exception as e:
            warn("Spotify resolve failed for %s: %s" % (url, e))
            return []
        if not ent:
            warn("Spotify returned no entity for %s" % url)
            return []
        track_list = ent.get("trackList")
        if kind == "track" or not track_list:
            return [_to_track(ent, None, None, page, None)]
        name = ent.get("title") or ent.get("name") or "Spotify"
        cover = _cover(ent)
        out = []
        for i, item in enumerate(track_list):
            if not item or item.get("entityType") not in (None, "track"):
                continue
            out.append(_to_track(item, i, name, page, None, collection_cover=cover))
        if kind == "playlist" and len(out) >= 100:
            warn("Spotify embed caps playlists at 100 tracks — '%s' may be truncated "
                 "(Web API playlist-items needs user auth, client-credentials gets 403)" % name)
        return out


PROVIDER = SpotifyProvider()
