"""Search/resolve sidecar. Handles all search and metadata resolution."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from core.events import fail, success, warn
from providers import youtube, ytmusic, spotify, resolve_input

def cmd_search(query, limit, mode="audio"):
    """Search by mode: audio=YTM, video=yt-dlp."""
    try:
        if mode == "audio":
            tracks = ytmusic.search(f"{query} Official Audio", limit)
        else:
            tracks = youtube.search(f"{query} Official Video", limit)
        if not tracks:
            fail(f"No results found for '{query}' in {mode} mode")
        else:
            success(tracks=tracks)
    except Exception as e:
        fail(e)

def cmd_resolve(url, mode="audio"):
    """Resolve a URL or query to tracks."""
    try:
        tracks = resolve_input(url, mode)
        if not tracks:
            fail(f"No tracks found for '{url}'")
        else:
            success(tracks=tracks)
    except Exception as e:
        fail(e)

def cmd_playlist(url):
    """Expand a playlist URL to tracks."""
    try:
        name, tracks = youtube.playlist(url)
        success(playlist_name=name, tracks=tracks)
    except Exception as e:
        fail(e)

def main():
    a = sys.argv[1:]
    if not a:
        print("Usage: searcher --search <query> <limit> [mode]")
        print("       searcher --resolve <url> [mode]")
        print("       searcher --playlist <url>")
        return
    
    cmd = a[0]
    if cmd == "--search":
        query = a[1] if len(a) > 1 else ""
        limit = int(a[2]) if len(a) > 2 else 20
        mode = a[3] if len(a) > 3 else "audio"
        cmd_search(query, limit, mode)
    elif cmd == "--resolve":
        url = a[1] if len(a) > 1 else ""
        mode = a[2] if len(a) > 2 else "audio"
        cmd_resolve(url, mode)
    elif cmd == "--playlist":
        url = a[1] if len(a) > 1 else ""
        cmd_playlist(url)
    else:
        fail(f"Unknown command: {cmd}")

if __name__ == "__main__":
    main()
