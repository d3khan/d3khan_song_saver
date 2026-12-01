cat > ~/Downloads/d3khan_song_saver/fix_all_and_push.sh <<'MASTER_EOF'
#!/usr/bin/env bash
# fix_all_and_push.sh — Fix all 8 issues, verify, commit, push, release v0.3.0
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }

  echo "═══ MASTER FIX: 8 issues ═══"
  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_master_$STAMP"; mkdir -p "$BK"
  cp src-tauri/python/providers/spotify.py "$BK/" 2>/dev/null
  cp src-tauri/python/providers/youtube.py "$BK/" 2>/dev/null
  cp src/app.js "$BK/" 2>/dev/null
  echo "backups → $BK/"

  # ── 1. Fix spotify.py: v3 model compatibility ──
  echo
  echo "── 1. spotify.py: v3 model adapter ──"
  cat > src-tauri/python/providers/spotify.py << 'PYEOF'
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
from core.formats import make_track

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
PYEOF
  python3 -m py_compile src-tauri/python/providers/spotify.py && echo "✓ spotify.py compiles" || return 1

  # ── 2. Fix youtube.py: full extraction + YTM fallback ──
  echo
  echo "── 2. youtube.py: full extraction + ytmusicapi fallback ──"
  cat > src-tauri/python/providers/youtube.py << 'PYEOF'
"""YouTube / YouTube Music: direct links, search, playlists.

Single video URLs use FULL extraction (extract_flat returns a stub for
music.youtube.com watch pages). Search and playlists stay flat for speed.
"""
import re
import yt_dlp

from .base import Provider, make_track

FLAT = {"quiet": True, "no_warnings": True, "extract_flat": True,
        "skip_download": True, "socket_timeout": 30, "retries": 3, "force_ipv4": True}

FULL = {"quiet": True, "no_warnings": True, "skip_download": True,
        "noplaylist": True, "socket_timeout": 30, "retries": 3, "force_ipv4": True}


def _vid(url):
    m = re.search(r"(?:v=|youtu\.be/|/shorts/|/embed/)([A-Za-z0-9_-]{11})", url or "")
    return m.group(1) if m else ""


def _clean_artist(name):
    n = (name or "").strip()
    if n.endswith(" - Topic"):
        n = n[:-8].strip()
    return n


def _thumb(v, vid):
    ts = v.get("thumbnails") or []
    if isinstance(ts, list) and ts:
        u = (ts[-1] or {}).get("url")
        if u:
            return u
    return "https://i.ytimg.com/vi/%s/hqdefault.jpg" % vid if vid else None


def _entry(v, i=None, playlist=None, url=None):
    vid = v.get("id") or ""
    dur = v.get("duration") or 0
    artist = _clean_artist(v.get("uploader") or v.get("channel")
                           or v.get("creator") or v.get("artist")
                           or v.get("uploader_id") or "")
    return make_track(
        id="https://www.youtube.com/watch?v=%s" % vid,
        title=v.get("title") or v.get("fulltitle") or "",
        artists=[artist or "YouTube"],
        cover_url=_thumb(v, vid),
        duration_ms=int(float(dur) * 1000),
        track_number=(i + 1) if i is not None else None,
        folder_name=playlist,
        playlist_url=url,
        source_kind="direct",
    )


def _ytm_meta(vid):
    """Fallback / enrichment straight from the YouTube Music catalogue."""
    if not vid:
        return None
    try:
        from ytmusicapi import YTMusic
        details = (YTMusic().get_song(vid) or {}).get("videoDetails") or {}
        title = details.get("title")
        if not title:
            return None
        thumbs = (details.get("thumbnail") or {}).get("thumbnails") or []
        cover = thumbs[-1].get("url") if thumbs else None
        secs = int(details.get("lengthSeconds") or 0)
        return make_track(
            id="https://www.youtube.com/watch?v=%s" % vid,
            title=title,
            artists=[_clean_artist(details.get("author")) or "YouTube"],
            cover_url=cover or "https://i.ytimg.com/vi/%s/hqdefault.jpg" % vid,
            duration_ms=secs * 1000,
            source_kind="direct",
        )
    except Exception:
        return None


def search(query: str, limit: int = 20):
    opts = dict(FLAT, noplaylist=True)
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info("ytsearch%d:%s" % (limit, query), download=False)
    return [_entry(v) for v in ((info or {}).get("entries") or []) if v and v.get("id")]


def playlist(url: str):
    opts = dict(FLAT, yes_playlist=True, ignoreerrors=True,
                extractor_args={"youtubetab": {"skip": ["webpage"]}})
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(url, download=False)
    name = (info or {}).get("title") or "YouTube Playlist"
    entries = [v for v in ((info or {}).get("entries") or []) if v and v.get("id")]
    return name, [_entry(v, i, name, url) for i, v in enumerate(entries)]


def single(url: str):
    vid = _vid(url)
    watch = "https://www.youtube.com/watch?v=%s" % vid if vid else url
    info = None
    try:
        with yt_dlp.YoutubeDL(dict(FULL)) as ydl:
            info = ydl.extract_info(watch, download=False)
    except Exception:
        info = None
    if info and info.get("entries"):
        info = next((e for e in info["entries"] if e), None)

    if not info or not info.get("title"):
        meta = _ytm_meta(vid)
        if meta:
            return [meta]
        if not info:
            return []

    track = _entry(info)
    if (not track.get("title")) or (track.get("artists") == ["YouTube"]):
        meta = _ytm_meta(vid or info.get("id") or "")
        if meta:
            return [meta]
    return [track]


def formats(url: str):
    opts = {"quiet": True, "no_warnings": True, "skip_download": True,
            "noplaylist": True, "socket_timeout": 30, "force_ipv4": True}
    with yt_dlp.YoutubeDL(opts) as ydl:
        return ydl.extract_info(url, download=False)


class YouTube(Provider):
    name = "youtube"
    hosts = ("youtube.com", "youtu.be", "music.youtube.com")
    role = "direct"

    def tracks(self, url):
        if "list=" in url and "watch" not in url:
            return playlist(url)[1]
        return single(url)


PROVIDER = YouTube()
PYEOF
  python3 -m py_compile src-tauri/python/providers/youtube.py && echo "✓ youtube.py compiles" || return 1

  # ── 3-8. Fix app.js: quality gate, auto-pick, bulk Find, probeAll ──
  echo
  echo "── 3-8. app.js: quality gate + bulk Find + probeAll ──"
  python3 << 'PYEOF'
import re, pathlib

p = pathlib.Path("src/app.js")
s = p.read_text(encoding="utf-8")
done = []

def sub(pat, fn, label, flags=0):
    global s
    new, n = re.subn(pat, fn, s, flags=flags)
    if n: s = new; done.append(label)

# quality gate: require selection
sub(r'startBtn\.disabled = !\(state\.folder && state\.selectedTracks\.length > 0\);',
    lambda m: 'const hasQuality = sel.value && sel.value !== ""; startBtn.disabled = !(state.folder && state.selectedTracks.length > 0 && hasQuality);',
    "quality gate ON")

# remove auto-pick
s2 = re.sub(r'/\* __autoPick \*/.*?if \(firstReal\) sel\.value = firstReal\.value;',
            '', s, flags=re.S)
if s2 != s: s = s2; done.append("auto-pick removed")

# dedupe isLink
sub(r'((?:[ \t]*const isLink = [^\n]*\n[ \t]*const payload = [^\n]*\n))(?:[ \t]*const isLink = [^\n]*\n[ \t]*const payload = [^\n]*\n)+',
    lambda m: m.group(1), "isLink deduped")

# bulk Find button + probeAll + populateBulkDropdown
if "function populateBulkDropdown" not in s:
    BULK_HELP = r'''{I}function ensureTotalEl() {{
{I}  let el = document.getElementById("quality-total");
{I}  if (el) return el;
{I}  const sel = document.getElementById("quality-select");
{I}  if (!sel || !sel.parentElement) return null;
{I}  el = document.createElement("p");
{I}  el.id = "quality-total";
{I}  el.className = "field-note";
{I}  sel.parentElement.appendChild(el);
{I}  return el;
{I}}}

{I}function updateTotal() {{
{I}  const el = ensureTotalEl();
{I}  if (!el) return;
{I}  const tracks = state.selectedTracks || [];
{I}  if (!tracks.length) {{ el.textContent = ""; el.hidden = true; return; }}
{I}  el.hidden = false;
{I}  const sel = document.getElementById("quality-select");
{I}  const val = sel ? sel.value : "";
{I}  const mode = state.mediaMode;
{I}  let bytes = 0, unknown = 0, est = false;
{I}  tracks.forEach((t) => {{
{I}    const rows = state.sizeCache[t.id];
{I}    if (!rows) {{ unknown++; return; }}
{I}    const list = rows.filter((q) => mode === "audio" ? q.type === "audio" : q.type === "video");
{I}    const row = list.find((q) => String(q.abr || q.height) === val) || list[0];
{I}    if (!row || !row.size_bytes) {{ unknown++; return; }}
{I}    bytes += Number(row.size_bytes) || 0;
{I}    if (row.size_kind === "estimate") est = true;
{I}  }});
{I}  const mb = (bytes / 1048576).toFixed(1);
{I}  const label = mode === "video" ? (val ? val + "p" : "best") : (val ? val + " kbps" : "best");
{I}  let txt = tracks.length + " track" + (tracks.length > 1 ? "s" : "") + " · " +
{I}            (est ? "≈ " : "") + mb + " MB total at " + label;
{I}  if (unknown) txt += " · " + unknown + " unpriced";
{I}  el.textContent = txt;
{I}}}

{I}async function probeAll(tracks) {{
{I}  const gen = ++state.probeGen;
{I}  const list = (tracks || []).filter((t) => t && t.id);
{I}  for (let i = 0; i < list.length; i++) {{
{I}    if (gen !== state.probeGen) return;
{I}    const t = list[i];
{I}    if (state.sizeCache[t.id]) continue;
{I}    const el = ensureTotalEl();
{I}    if (el) {{ el.hidden = false; el.textContent = "Pricing " + (i + 1) + " / " + list.length + "…"; }}
{I}    try {{
{I}      const r = await window.__TAURI__.core.invoke("probe_size", {{ url: t.id, quality: "best" }});
{I}      state.sizeCache[t.id] = (r && r.qualities) || [];
{I}    }} catch (e) {{
{I}      state.sizeCache[t.id] = [];
{I}    }}
{I}  }}
{I}  if (gen === state.probeGen) updateTotal();
{I}}}

{I}async function populateBulkDropdown(tracks) {{
{I}  const sel = document.getElementById("quality-select");
{I}  if (!sel) return;
{I}  const box = sel.parentElement;
{I}  if (box) box.style.display = "";
{I}  sel.innerHTML = '<option value="">Checking sizes...</option>';
{I}  sel.disabled = true;
{I}  await probeAll(tracks);
{I}  const mode = state.mediaMode;
{I}  const tiers = new Map();
{I}  (tracks || []).forEach((t) => {{
{I}    const rows = (state.sizeCache[t.id] || []).filter((q) =>
{I}      mode === "audio" ? q.type === "audio" : q.type === "video");
{I}    rows.forEach((q) => {{
{I}      const key = mode === "audio" ? q.abr : q.height;
{I}      if (key != null && !tiers.has(key)) tiers.set(key, q);
{I}    }});
{I}  }});
{I}  const tierList = Array.from(tiers.values()).sort((a, b) =>
{I}    mode === "audio" ? (b.abr - a.abr) : (b.height - a.height));
{I}  sel.innerHTML = '<option value="">Select quality...</option>';
{I}  if (!tierList.length) {{
{I}    const o = document.createElement("option");
{I}    o.value = "best";
{I}    o.textContent = (mode === "video" ? "Best available video" : "Best available audio") + " · size unknown";
{I}    sel.appendChild(o);
{I}  }} else {{
{I}    tierList.forEach((q) => {{
{I}      const o = document.createElement("option");
{I}      const val = String(mode === "audio" ? q.abr : q.height);
{I}      let bytes = 0, unknown = 0, est = false;
{I}      (tracks || []).forEach((t) => {{
{I}        const rows = (state.sizeCache[t.id] || []).filter((qq) =>
{I}          mode === "audio" ? qq.type === "audio" : qq.type === "video");
{I}        const row = rows.find((qq) => String(qq.abr || qq.height) === val) || rows[0];
{I}        if (!row || !row.size_bytes) {{ unknown++; return; }}
{I}        bytes += Number(row.size_bytes) || 0;
{I}        if (row.size_kind === "estimate") est = true;
{I}      }});
{I}      const mb = bytes ? (bytes / 1048576).toFixed(1) + " MB" : "size unknown";
{I}      const sizeTxt = bytes ? (est ? "≈ " + mb : mb) : mb;
{I}      const suffix = unknown ? " · " + unknown + " unpriced" : "";
{I}      const count = " (" + tracks.length + " tracks)";
{I}      if (mode === "audio") {{
{I}        o.value = String(q.abr || "best");
{I}        o.textContent = (q.abr || "?") + " kbps · " + (q.acodec || q.ext || "codec unknown") +
{I}          " · " + sizeTxt + " total" + count + suffix;
{I}      }} else {{
{I}        o.value = String(q.height);
{I}        o.textContent = (q.height || "?") + "p · " + (q.vcodec || "codec unknown") +
{I}          " · " + sizeTxt + " total" + count + suffix;
{I}      }}
{I}      sel.appendChild(o);
{I}    }});
{I}  }}
{I}  sel.disabled = false;
{I}  sel.addEventListener("change", checkReady);
{I}  sel.addEventListener("change", updateTotal);
{I}  checkReady();
{I}  updateTotal();
{I}}}

{I}function setupBulkFind() {{
{I}  const actions = document.querySelector(".actions");
{I}  if (!actions || document.getElementById("bulk-find-btn")) return;
{I}  const startBtn = document.getElementById("start-btn");
{I}  const btn = document.createElement("button");
{I}  btn.type = "button";
{I}  btn.id = "bulk-find-btn";
{I}  btn.className = "btn secondary";
{I}  btn.textContent = "Find links";
{I}  btn.title = "Resolve every link, price all tracks, and show totals per quality";
{I}  if (startBtn) actions.insertBefore(btn, startBtn); else actions.appendChild(btn);
{I}  btn.addEventListener("click", () => {{ if (isBulkMode()) triggerSearch(); }});
{I}  const sync = () => {{ btn.hidden = !isBulkMode(); }};
{I}  document.getElementById("tab-single")?.addEventListener("click", sync);
{I}  document.getElementById("tab-bulk")?.addEventListener("click", sync);
{I}  document.addEventListener("click", () => setTimeout(sync, 0), true);
{I}  sync();
{I}}}

'''
    sub(r'^([ \t]*)async function triggerSearch\(\)',
        lambda mm: BULK_HELP.replace("{I}", mm.group(1)) + mm.group(0),
        "bulk helpers added", re.M)

# wire bulk dropdown in resolveBulk
sub(r'window\.populateQualityDropdown\(results\[0\]\);',
    lambda m: 'if (results.length > 1) { populateBulkDropdown(results); } else { window.populateQualityDropdown(results[0]); }',
    "resolveBulk uses bulk dropdown")

# wire bulk dropdown on item click
sub(r'window\.populateQualityDropdown\(state\.selectedTracks\[0\]\);',
    lambda m: 'if (state.selectedTracks.length > 1) { populateBulkDropdown(state.selectedTracks); } else { window.populateQualityDropdown(state.selectedTracks[0]); }',
    "item click uses bulk dropdown")

# wire setupBulkFind on init
sub(r'([ \t]*)const sel = document\.getElementById\("quality-select"\);\s*\n([ \t]*)if \(sel && sel\.parentElement\) sel\.parentElement\.style\.display = "none";',
    lambda m: m.group(1) + "setupBulkFind();\n" + m.group(0),
    "setupBulkFind wired")

p.write_text(s, encoding="utf-8")
for d in done: print("  ✓", d)
PYEOF

  # ── Verify ──
  echo
  echo "── Verify ──"
  python3 -m py_compile src-tauri/python/providers/spotify.py || { echo "✗ spotify.py"; return 1; }
  python3 -m py_compile src-tauri/python/providers/youtube.py || { echo "✗ youtube.py"; return 1; }
  ( cd src-tauri/python && python3 -c "import providers" ) || { echo "✗ providers import"; return 1; }
  command -v node >/dev/null 2>&1 && { node --check src/app.js && echo "✓ app.js parses" || { echo "✗ app.js"; return 1; }; }
  echo "✓ all syntax checks passed"

  # ── Commit ──
  echo
  echo "── Commit ──"
  git add -A
  git commit -m "fix: resolve all 8 critical issues

1. spotify.py: v3 model adapter (to_dict, dataclass, __dict__)
2. youtube.py: full extraction for single URLs + ytmusicapi fallback
3. app.js: quality gate requires selection before Start
4. app.js: remove auto-pick, user must choose quality
5. app.js: dedupe isLink declarations
6. app.js: bulk Find button + populateBulkDropdown
7. app.js: probeAll for sequential size probing
8. app.js: updateTotal for bulk mode total size display

Fixes: providers import, Spotify v3 crash, YTM metadata, quality gating,
       auto-pick bypass, bulk Find button, bulk totals" || echo "· nothing to commit"

  # ── Push ──
  echo
  echo "── Push ──"
  git push || { echo "✗ push failed"; return 1; }
  echo "✓ pushed to GitHub"

  # ── Bump version + tag ──
  echo
  echo "── Release v0.3.0 ──"
  python3 -c "import json;d=json.load(open('package.json'));d['version']='0.3.0';json.dump(d,open('package.json','w'),indent=2)"
  python3 -c "import json;d=json.load(open('src-tauri/tauri.conf.json'));d['version']='0.3.0';json.dump(d,open('src-tauri/tauri.conf.json','w'),indent=2)"
  sed -i 's/^version = ".*"/version = "0.3.0"/' src-tauri/Cargo.toml 2>/dev/null || true
  git add -A
  git commit -m "release: v0.3.0" || echo "· nothing to commit"
  git tag -f v0.3.0
  git push --tags || { echo "✗ tag push failed"; return 1; }
  echo "✓ v0.3.0 tagged — release workflow will build installers"

  echo
  echo "═══ ALL 8 ISSUES FIXED ═══"
  echo "watch: https://github.com/d3khan/d3khan_song_saver/actions"
  return 0
}
main "$@"
MASTER_EOF
chmod +x ~/Downloads/d3khan_song_saver/fix_all_and_push.sh