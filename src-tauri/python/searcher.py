"""Sidecar entry point for searching."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from core import formats
from core.events import fail, success
from providers import resolve_input, youtube, ytmusic, ytmusic, ytmusic

def _better_size(f, duration):
    """Estimate stream size: filesize > approx > bitrate x duration.
    YouTube DASH streams often lack filesize/filesize_approx entirely,
    so bitrate x duration is the only way to get a useful number."""
    if not f:
        return 0
    sz = f.get("filesize") or f.get("filesize_approx") or 0
    if sz:
        return int(sz)
    br = f.get("tbr") or f.get("vbr") or f.get("abr")
    if br and duration:
        return int(br * 1000 / 8 * duration)
    return 0

try:
    import search_cache
    search_cache.install()
except Exception:
    pass

def cmd_search(query, limit=20, mode="audio"):
    try:
        tracks = ytmusic.search(query, limit=limit, mode=mode) or youtube.search(query, limit)
        if tracks:
            success(tracks=tracks)
        else:
            fail("No results found for that input.")
    except Exception as e:
        fail(e)


def cmd_playlist(url):
    try:
        name, tracks = youtube.playlist(url)
        success(playlist_name=name, tracks=tracks)
    except Exception as e:
        fail(e)

def _norm_vcodec(c):
    """avc1.640028 -> avc1 ; av01.0.08M.08 -> av01 ; vp09... -> vp9"""
    c = (c or "").lower()
    if c.startswith(("avc1", "h264")): return "avc1"
    if c.startswith("av01"):           return "av01"
    if c.startswith(("vp09", "vp9")):  return "vp9"
    if c.startswith(("hev1", "hvc1")): return "hevc"
    return c.split(".")[0] or "unknown"

def _norm_acodec(c):
    """mp4a.40.2 -> aac ; opus -> opus"""
    c = (c or "").lower()
    if c.startswith("mp4a"):   return "aac"
    if c.startswith("opus"):   return "opus"
    if c.startswith("vorbis"): return "vorbis"
    if c.startswith("ec-3"):   return "eac3"
    if c.startswith("ac-3"):   return "ac3"
    return c.split(".")[0] or "unknown"

def cmd_formats(url, quality="best"):
    try:
        info = youtube.formats(url)
        dur  = info.get("duration") or 0
        fmts = info.get("formats") or []
        cap  = formats.height_cap(quality)

        # Mirror the downloader's audio choice: bestaudio[ext=m4a] first
        audios = [f for f in fmts
                  if f.get("vcodec") in (None, "none")
                  and (f.get("acodec") or "none") != "none"]
        m4a  = [f for f in audios if f.get("ext") == "m4a"]
        pool = m4a or audios
        best_audio = max(pool, key=lambda x: x.get("abr") or x.get("tbr") or 0) if pool else None
        best_audio_size = _better_size(best_audio, dur) if best_audio else 0

        best_by_height = {}          # height -> (rank, row)
        audio_rows, seen_audio = [], set()
        codecs_seen, excluded = set(), set()

        for f in fmts:
            h   = f.get("height")
            vc  = f.get("vcodec")
            ac  = f.get("acodec")
            ext = f.get("ext")

            if vc not in (None, "none") and h:
                codec = _norm_vcodec(vc)
                codecs_seen.add(codec)
                # H.264 only — old GPU cannot decode AV1/VP9 and the
                # downloader never selects them, so do not list them.
                if codec != "avc1":
                    excluded.add(codec)
                    continue
                if h > cap:
                    continue
                size = _better_size(f, dur)
                # yt-dlp 'bestvideo' ranks fps then bitrate at equal height.
                rank = (f.get("fps") or 0, size)
                cur  = best_by_height.get(h)
                if cur is None or rank > cur[0]:
                    best_by_height[h] = (rank, {
                        "type": "video", "height": h, "fps": f.get("fps"),
                        "vcodec": codec, "ext": ext,
                        "size_bytes": size + best_audio_size,
                    })

            elif ac not in (None, "none") and vc in (None, "none") and ext in ("m4a", "webm"):
                codec = _norm_acodec(ac)
                abr   = int(f.get("abr") or f.get("tbr") or 0)
                key   = (abr, codec)
                if key in seen_audio:
                    continue
                seen_audio.add(key)
                audio_rows.append({
                    "type": "audio", "height": 0, "abr": abr,
                    "acodec": codec, "ext": ext,
                    "size_bytes": _better_size(f, dur),
                })

        video_rows = [v[1] for v in best_by_height.values()]
        video_rows.sort(key=lambda r: r["height"], reverse=True)
        audio_rows.sort(key=lambda r: r["abr"], reverse=True)

        best_v = video_rows[0] if video_rows else None
        success(title=info.get("title"), duration_s=dur,
                estimated_bytes=(best_v["size_bytes"] if best_v else best_audio_size),
                codecs_seen=sorted(codecs_seen),
                excluded_codecs=sorted(excluded),
                qualities=audio_rows + video_rows)
    except Exception as e:
        fail(e)


def main():
    a = sys.argv[1:]
    if not a:
        print("Usage: searcher --search <query> [limit] [mode] | --resolve <input> [mode] [limit] | --playlist <url> | --formats <url> [quality]")
        return
    if a[0] == "--resolve":
        try:
            success(tracks=resolve_input(a[1] if len(a) > 1 else "",
                                         a[2] if len(a) > 2 else "audio",
                                         int(a[3]) if len(a) > 3 else 20))
        except Exception as e:
            fail(e)
    elif a[0] == "--search":
        cmd_search(a[1] if len(a) > 1 else "",
                   int(a[2]) if len(a) > 2 else 20,
                   a[3] if len(a) > 3 else "audio")
    elif a[0] == "--playlist":
        cmd_playlist(a[1] if len(a) > 1 else "")
    elif a[0] == "--formats":
        cmd_formats(a[1] if len(a) > 1 else "", a[2] if len(a) > 2 else "best")

if __name__ == "__main__":
    main()
