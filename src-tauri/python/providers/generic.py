"""Generic provider that passes any URL straight to yt‑dlp."""
from .base import Provider, make_track

class Generic(Provider):
    name = "generic"
    hosts = ()          # matches every host
    role = "direct"

    def matches(self, url):
        return False    # never claims to match; used only as fallback

    def tracks(self, url):
        return [make_track(id=url, title=url, artists=["Unknown"])]

PROVIDER = Generic()
