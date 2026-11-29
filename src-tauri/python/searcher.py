"""Search/resolve sidecar."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from core.events import fail, success, warn
from providers import youtube, ytmusic, resolve_input

def cmd_search(query, limit, mode="audio"):
    try:
        if mode == "audio": tracks = ytmusic.search(f"{query} Official Audio", limit)
        else: tracks = youtube.search(f"{query} Official Video", limit)
        if not tracks: fail(f"No results for '{query}'")
        else: success(tracks=tracks)
    except Exception as e: fail(e)

def cmd_resolve(url, mode="audio"):
    try:
        tracks = resolve_input(url, mode)
        if not tracks: fail(f"No tracks for '{url}'")
        else: success(tracks=tracks)
    except Exception as e: fail(e)

def cmd_playlist(url):
    try:
        name, tracks = youtube.playlist(url)
        success(playlist_name=name, tracks=tracks)
    except Exception as e: fail(e)

def main():
    a = sys.argv[1:]
    if not a: return
    if a[0] == "--search": cmd_search(a[1] if len(a)>1 else "", int(a[2]) if len(a)>2 else 20, a[3] if len(a)>3 else "audio")
    elif a[0] == "--resolve": cmd_resolve(a[1] if len(a)>1 else "", a[2] if len(a)>2 else "audio")
    elif a[0] == "--playlist": cmd_playlist(a[1] if len(a)>1 else "")

if __name__ == "__main__": main()
