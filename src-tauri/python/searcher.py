"""Sidecar entry point for searching."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from core import formats
from core.events import fail, success
from providers import resolve_input, youtube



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
def cmd_search(query, limit):
    try:
        success(tracks=youtube.search(query, limit))
    except Exception as e:
        fail(e)

def cmd_playlist(url):
    try:
        name, tracks = youtube.playlist(url)
        success(playlist_name=name, tracks=tracks)
    except Exception as e:
        fail(e)

def cmd_formats(url, quality="best"):
    try:
        info = youtube.formats(url)
        dur = info.get("duration")
        _audios = [f for f in (info.get("formats") or []) if f.get("vcodec") in (None, "none") and (f.get("acodec") or "") != "none"]
        _m4a = [f for f in _audios if f.get("ext") == "m4a"]
        _best_audio_size = _better_size(max(_m4a or _audios, key=lambda x: x.get("abr") or x.get("tbr") or 0), dur) if _audios else 0 or 0
        cap = formats.height_cap(quality)
        
        video_rows, seen_video = [], set()
        audio_rows, seen_audio = [], set()
        
        for f in info.get("formats") or []:
            h = f.get("height")
            vcodec = f.get("vcodec")
            acodec = f.get("acodec")
            ext = f.get("ext")
            
            # Get exact size directly from yt-dlp (no external requests)
            size = f.get("filesize") or f.get("filesize_approx") or 0
            if not size: size = _better_size(f, dur)
            
            if vcodec not in (None, "none"):
            
                size = size + _best_audio_size
# Video: only accept mp4 (AVC1)
            if vcodec not in (None, "none") and h and ext == 'mp4':
                if h > cap: continue
                if h in seen_video: continue
                seen_video.add(h)
                
                video_rows.append({
                    "type": "video", "height": h, "fps": f.get("fps"),
                    "vcodec": "avc1", "ext": ext, "size_bytes": size
                })
            # Audio: accept m4a and webm
            elif acodec not in (None, "none") and (vcodec in (None, "none")) and ext in ('m4a', 'webm'):
                abr = int(f.get("abr") or 128)
                key = (abr, ext)
                if key in seen_audio: continue
                seen_audio.add(key)
                
                audio_rows.append({
                    "type": "audio", "height": 0, "abr": abr,
                    "ext": ext, "size_bytes": size
                })
                
        video_rows.sort(key=lambda r: r["height"], reverse=True)
        audio_rows.sort(key=lambda r: r["abr"], reverse=True)
        all_qualities = audio_rows + video_rows

        v = next((f for f in info.get("formats") or [] if (f.get("vcodec") or "").startswith("avc") and (f.get("height") or 0) <= cap), None)
        a = next((f for f in info.get("formats") or [] if f.get("vcodec") in (None, "none") and (f.get("acodec") or "") != "none"), None)
        
        v_size = (v.get("filesize") or v.get("filesize_approx") or 0) if v else 0
        a_size = (a.get("filesize") or a.get("filesize_approx") or 0) if a else 0
        if v_size == 0 and v: v_size = _better_size(v, dur)
        if a_size == 0 and a: a_size = _better_size(a, dur)

        success(title=info.get("title"), duration_s=dur,
                estimated_bytes=v_size + a_size,
                qualities=all_qualities)
    except Exception as e:
        fail(e)

def main():
    a = sys.argv[1:]
    if not a:
        print("Usage: searcher --search <query> <limit> | --playlist <url> | --formats <url> [quality] | --resolve <url> [mode]")
        return

    if a[0] == "--resolve":
        try:
            success(tracks=resolve_input(a[1] if len(a) > 1 else "", a[2] if len(a) > 2 else "audio"))
        except Exception as e:
            fail(e)
    elif a[0] == "--search":
        cmd_search(a[1] if len(a) > 1 else "", int(a[2]) if len(a) > 2 else 20)
    elif a[0] == "--playlist":
        cmd_playlist(a[1] if len(a) > 1 else "")
    elif a[0] == "--formats":
        cmd_formats(a[1] if len(a) > 1 else "", a[2] if len(a) > 2 else "best")

if __name__ == "__main__":
    main()
