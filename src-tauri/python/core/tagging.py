import os, subprocess, tempfile, urllib.request

from .ffmpeg import exe

UA = {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"}


def fetch_to_temp(url, suffix=".img"):
    """Download a cover URL to a temp file; returns path or None."""
    if not url:
        return None
    try:
        req = urllib.request.Request(url, headers=UA)
        with urllib.request.urlopen(req, timeout=30) as r:
            data = r.read()
        if len(data) < 100:
            return None
        fd, dest = tempfile.mkstemp(suffix=suffix, prefix="daver_cover_")
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        return dest
    except Exception:
        return None


def cover_dir_for(out_base):
    """folder.jpg lives next to the audio files, not in the videos/ subfolder."""
    d = os.path.dirname(os.path.abspath(out_base))
    if os.path.basename(d) == "videos":
        d = os.path.dirname(d)
    return d


def write_folder_cover(playlist_cover, out_base, ffmpeg_path):
    """Download the playlist/album cover once as folder.jpg via the existing
    ffmpeg JPEG conversion pipeline."""
    if not playlist_cover:
        return
    d = cover_dir_for(out_base)
    dest = os.path.join(d, "folder.jpg")
    if os.path.exists(dest):
        return
    src = playlist_cover
    tmp = None
    if not os.path.exists(src):
        tmp = fetch_to_temp(playlist_cover)
        if not tmp:
            return
        src = tmp
    try:
        jpeg = to_jpeg_bytes(src, ffmpeg_path)
        if jpeg:
            with open(dest, "wb") as f:
                f.write(jpeg)
    except Exception:
        pass
    finally:
        if tmp:
            try: os.remove(tmp)
            except Exception: pass

try:
    from mutagen.id3 import ID3, APIC, TIT2, TPE1, TALB, TRCK, ID3NoHeaderError
    from mutagen.mp4 import MP4, MP4Cover
    HAVE_MUTAGEN = True
except Exception:
    HAVE_MUTAGEN = False

THUMB_EXTS = (".jpg", ".jpeg", ".png", ".webp", ".avif", ".jpe")

def find_thumbnail(out_base: str):
    for ext in THUMB_EXTS:
        p = out_base + ext
        if os.path.exists(p): return p
    return None

def to_jpeg_bytes(src, ffmpeg_path):
    if not src or not os.path.exists(src): return None
    fd, dest = tempfile.mkstemp(suffix=".jpg", prefix="daver_cover_")
    os.close(fd)
    cmd = [exe(ffmpeg_path), "-y", "-hide_banner", "-loglevel", "error",
           "-i", src, "-frames:v", "1",
           "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
           "-pix_fmt", "yuvj420p", "-c:v", "mjpeg", "-q:v", "2", dest]
    try:
        r = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
        if r.returncode == 0 and os.path.getsize(dest) > 100:
            with open(dest, "rb") as f: return f.read()
    except Exception: pass
    finally:
        try: os.remove(dest)
        except Exception: pass
    return None

def finalize(path, info, out_base, ffmpeg_path, song="", artist="", album=None, track_number=None,
             playlist_cover=None, track_cover=None):
    if not HAVE_MUTAGEN or not path or not os.path.exists(path): return False
    info = info or {}
    title = song or info.get("title") or ""
    artist_name = artist or info.get("artist") or info.get("uploader") or ""
    album_name = album or info.get("album") or ""
    track_no = track_number or info.get("track_number") or 0
    write_folder_cover(playlist_cover, out_base, ffmpeg_path)
    cover_src = find_thumbnail(out_base)
    tmp = None
    if track_cover:
        tmp = fetch_to_temp(track_cover)
        if tmp:
            cover_src = tmp
    jpeg = to_jpeg_bytes(cover_src, ffmpeg_path)
    if tmp:
        try: os.remove(tmp)
        except Exception: pass
    ext = os.path.splitext(path)[1].lower()

    if ext == ".mp3":
        try: tags = ID3(path)
        except ID3NoHeaderError: tags = ID3()
        except Exception: tags = ID3()
        if title: tags.delall("TIT2"); tags.add(TIT2(encoding=3, text=[title]))
        if artist_name: tags.delall("TPE1"); tags.add(TPE1(encoding=3, text=[artist_name]))
        if album_name: tags.delall("TALB"); tags.add(TALB(encoding=3, text=[album_name]))
        if track_no: tags.delall("TRCK"); tags.add(TRCK(encoding=3, text=[str(track_no)]))
        if jpeg:
            tags.delall("APIC")
            tags.add(APIC(encoding=3, mime="image/jpeg", type=3, desc="Cover", data=jpeg))
        tags.save(path, v2_version=3, v1=2)
        return True

    if ext in (".mp4", ".m4a", ".m4v"):
        f = MP4(path)
        if f.tags is None: f.add_tags()
        if title: f.tags["\xa9nam"] = [title]
        if artist_name: f.tags["\xa9ART"] = [artist_name]; f.tags["aART"] = [artist_name]
        if album_name: f.tags["\xa9alb"] = [album_name]
        if track_no: f.tags["trkn"] = [(int(track_no), 0)]
        if jpeg: f.tags["covr"] = [MP4Cover(jpeg, imageformat=MP4Cover.FORMAT_JPEG)]
        f.save()
        return True
    return False
