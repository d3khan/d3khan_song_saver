"""Sidecar entry point for downloading ONLY."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import yt_dlp

from core import ffmpeg, tagging, util
from core.events import fail, pp_hook, progress_hook, success, warn
from providers import resolve_download_target

def download(query, out_base, ffmpeg_path, song="", artist="",
             media_mode="audio", duration_ms=0, quality="best",
             playlist_cover=None, track_cover=None):
    media_mode = (media_mode or "audio").lower()
    is_video = media_mode == "video"
    duration_s = duration_ms / 1000.0 if duration_ms else None
    target, is_direct = resolve_download_target(query, song, artist, media_mode, duration_s)

    opts = {
        "noplaylist": True,
        "writethumbnail": True,
        "outtmpl": util.safe_outtmpl(out_base),
        "quiet": True, "noprogress": True,
        "socket_timeout": 30, "retries": 10,
        "force_ipv4": True, "nopart": False,
        "progress_hooks": [progress_hook],
        "postprocessor_hooks": [pp_hook],
    }
    
    if is_video:
        cap = quality if quality != "best" else "1080"
        # Strictly enforce video+audio merge, preventing single-image Art Tracks
        opts["format"] = (
            f"bestvideo[height<={cap}][vcodec^=avc1]+bestaudio[ext=m4a]/"
            f"bestvideo[height<={cap}][ext=mp4]+bestaudio[ext=m4a]/"
            f"best[height<={cap}][ext=mp4]/best[ext=mp4]/best"
        )
        opts["merge_output_format"] = "mp4"
    else:
        if quality != "best" and quality.isdigit():
            abr = int(quality)
            opts["format"] = f"bestaudio[abr<={abr}]/bestaudio/best"
        else:
            opts["format"] = "bestaudio/best"
            
    opts["postprocessors"] = [
        {"key": "FFmpegThumbnailsConvertor", "format": "jpg"}
    ]
    
    if not is_video:
        opts["postprocessors"].append(
            {"key": "FFmpegExtractAudio", "preferredcodec": "mp3", "preferredquality": "320"}
        )
        
    if not is_direct:
        opts["default_search"] = "ytsearch1"

    try:
        from providers import youtube as _yt
        opts.update(_yt.runtime_opts())
    except Exception as _e:
        import sys as _s
        _s.stderr.write("RUNTIME_OPTS_FAILED %r\n" % (_e,))

    staged = ffmpeg.prepare(ffmpeg_path)
    if staged:
        opts["ffmpeg_location"] = staged

    try:
        import os as _o, sys as _sy, json as _j
        if _o.environ.get("D3KHAN_DEBUG_OPTS"):
            _keys = ("cookiesfrombrowser", "cookiefile", "js_runtimes", "extractor_args", "format")
            _sy.stderr.write("OPTS_DUMP " + _j.dumps({k: str(opts.get(k)) for k in _keys}) + "\n")
        with yt_dlp.YoutubeDL(opts) as ydl:
            info = ydl.extract_info(target, download=True)
            if not info:
                util.cleanup_leftovers(out_base)
                return fail("No info returned")
            base = os.path.splitext(ydl.prepare_filename(info))[0]
            exts = ([".mp4", ".webm", ".mkv", ".m4a"] if is_video else [".mp3", ".m4a", ".opus", ".webm"])
            final = next((base + e for e in exts if os.path.exists(base + e)), None)
            if not final:
                util.cleanup_leftovers(out_base)
                return fail("Output file not found")
            size = os.path.getsize(final)
            if size < 10000:
                util.cleanup_leftovers(out_base)
                try: os.remove(final)
                except Exception: pass
                return fail("Output too small")
    except Exception as e:
        util.cleanup_leftovers(out_base)
        return fail(e)

    try:
        tagging.finalize(final, info, out_base, ffmpeg_path, song, artist,
                         playlist_cover=playlist_cover, track_cover=track_cover)
    except Exception as e:
        warn(f"tagging failed: {e}")

    util.cleanup_leftovers(out_base)
    success(path=final, size_bytes=size)

def main():
    a = sys.argv[1:]
    if len(a) >= 3:
        return download(
            a[0], a[1], a[2],
            a[3] if len(a) > 3 else "",
            a[4] if len(a) > 4 else "",
            a[5] if len(a) > 5 else "audio",
            int(a[6]) if len(a) > 6 else 0,
            a[7] if len(a) > 7 else "best",
            a[8] if len(a) > 8 else None,
            a[9] if len(a) > 9 else None,
        )
    print("Usage: downloader <query> <out_base> <ffmpeg> [song] [artist] [mode] [duration_ms] [quality] [playlist_cover] [track_cover]")

if __name__ == "__main__":
    main()
