"""Sidecar entry point for searching. CLI contract:
  searcher --search <query> <limit>
  searcher --playlist <url>
  searcher --formats <url> [quality]
  searcher --resolve <url> [mode]
"""
import os
import sys
import urllib.request
import json

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from core import formats
from core.events import fail, success
from providers import resolve_input, youtube

def get_exact_size(url):
    """Sends a 1KB range request to get the exact total file size from the server."""
    if not url:
        return 0
    try:
        req = urllib.request.Request(
            url, 
            headers={'User-Agent': 'Mozilla/5.0', 'Range': 'bytes=0-1023'}
        )
        with urllib.request.urlopen(req, timeout=5) as response:
            content_range = response.headers.get('Content-Range')
            if content_range:
                # Content-Range format: bytes 0-1023/1234567
                return int(content_range.split('/')[-1])
            
            content_length = response.headers.get('Content-Length')
            if content_length and content_length != '1024':
                return int(content_length)
    except Exception:
        pass
    return 0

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
        dur = info.get("duration") or 0
        cap = formats.height_cap(quality)
        
        video_rows, seen_video = [], set()
        audio_rows, seen_audio = [], set()
        
        for f in info.get("formats") or []:
            h = f.get("height")
            vcodec = f.get("vcodec")
            acodec = f.get("acodec")
            ext = f.get("ext")
            stream_url = f.get("url")
            
            # Video: only accept mp4 (AVC1)
            if vcodec not in (None, "none") and h and ext == 'mp4':
                if h > cap: continue
                if h in seen_video: continue
                seen_video.add(h)
                
                size = get_exact_size(stream_url)
                if size == 0: size = formats.size_of(f, dur)
                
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
                
                size = get_exact_size(stream_url)
                if size == 0: size = formats.size_of(f, dur)
                
                audio_rows.append({
                    "type": "audio", "height": 0, "abr": abr,
                    "ext": ext, "size_bytes": size
                })
                
        video_rows.sort(key=lambda r: r["height"], reverse=True)
        audio_rows.sort(key=lambda r: r["abr"], reverse=True)
        all_qualities = audio_rows + video_rows

        v = next((f for f in info.get("formats") or [] if (f.get("vcodec") or "").startswith("avc") and (f.get("height") or 0) <= cap), None)
        a = next((f for f in info.get("formats") or [] if f.get("vcodec") in (None, "none") and (f.get("acodec") or "") != "none"), None)
        
        v_size = get_exact_size(v.get("url")) if v else 0
        a_size = get_exact_size(a.get("url")) if a else 0
        if v_size == 0 and v: v_size = formats.size_of(v, dur)
        if a_size == 0 and a: a_size = formats.size_of(a, dur)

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
