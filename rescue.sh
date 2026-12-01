#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------
# Helper: apply a patch only if it is not already present
# $1 = marker string to search for (e.g. "generic.PROVIDER")
# $2 = patch file
# ------------------------------------------------------------------
apply_patch_once() {
    local marker="$1"
    local patch_file="$2"

    if grep -rq "$marker" .; then
        echo "↩︎  Marker «$marker» found — skipping $patch_file"
        return 0
    fi

    if git apply --check "$patch_file" 2>/dev/null; then
        echo "✅ Applying $patch_file"
        git apply "$patch_file"
    else
        echo "⚠️  $patch_file cannot be applied cleanly — trying 3‑way merge"
        if ! git apply --3way "$patch_file"; then
            echo "❌ Failed to apply $patch_file — aborting"
            exit 1
        fi
    fi
}

# ------------------------------------------------------------------
# 1. Add a generic provider and update the registry
# ------------------------------------------------------------------
cat > add_generic_provider.patch <<'PATCH'
--- a/src-tauri/python/providers/__init__.py
+++ b/src-tauri/python/providers/__init__.py
@@ -4,7 +4,7 @@
 from .base import Provider, make_track
-from . import youtube, ytmusic, spotify
+from . import youtube, ytmusic, spotify, generic
 REGISTRY = [youtube.PROVIDER, spotify.PROVIDER]
 DEFAULT_LIMIT = 20
@@ -14,6 +14,9 @@
 def find(url):
     for p in REGISTRY:
         if p.matches(url):
             return p
+    # Fallback: treat any other URL as a direct yt‑dlp target
+    if url.startswith(("http://", "https://")):
+        return generic.PROVIDER
     return None
@@ -24,7 +27,7 @@
     kind = "videos" if media_mode == "video" else "songs"
     vid = ytmusic.find_video_id(human, artist, song, duration_s, kind=kind)
     if vid:
         return "https://www.youtube.com/watch?v=%s" % vid, True
-    return human, False
+    return human, False  # let yt‑dlp decide the extractor
PATCH

# Create the generic provider file if it does not exist
if [ ! -f src-tauri/python/providers/generic.py ]; then
    cat > src-tauri/python/providers/generic.py <<'PY'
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
PY
fi

apply_patch_once "generic.PROVIDER" add_generic_provider.patch

# ------------------------------------------------------------------
# 2. Clean up searcher.py (duplicate import, mode‑aware fallback)
# ------------------------------------------------------------------
cat > searcher_cleanup.patch <<'PATCH'
--- a/src-tauri/python/searcher.py
+++ b/src-tauri/python/searcher.py
@@ -6,7 +6,7 @@
 from providers import resolve_input, youtube, ytmusic, ytmusic, ytmusic
 try:
     import search_cache
     search_cache.install()
 except Exception:
     pass
-
-def cmd_search(query, limit=20, mode="audio"):
-    try:
-        tracks = ytmusic.search(query, limit=limit, mode=mode) or youtube.search(query, limit)
-        if tracks:
-            success(tracks=tracks)
-        else:
-            fail("No results found for that input.")
-    except Exception as e:
-        fail(e)
+from providers import resolve_input, youtube, ytmusic
+
+def cmd_search(query, limit=20, mode="audio"):
+    try:
+        tracks = ytmusic.search(query, limit=limit, mode=mode)
+        if not tracks:
+            # Only fall back to YouTube if YTMusic truly yields nothing,
+            # and preserve the requested mode as far as possible.
+            tracks = youtube.search(query, limit)
+        if tracks:
+            success(tracks=tracks)
+        else:
+            fail("No results found for that input.")
+    except Exception as e:
+        fail(e)
PATCH

apply_patch_once "from providers import resolve_input, youtube, ytmusic$" searcher_cleanup.patch

# ------------------------------------------------------------------
# 3. Frontend: bulk size estimation, Find button, quality gating
# ------------------------------------------------------------------
cat > frontend_bulk.patch <<'PATCH'
--- a/src/app.js
+++ b/src/app.js
@@ -190,7 +190,7 @@
   const startBtn = document.getElementById("start-btn");
   if (!startBtn) return;
-  startBtn.disabled = !(state.folder && state.selectedTracks.length > 0);
+  startBtn.disabled = !(state.folder && state.selectedTracks.length > 0 && document.getElementById("quality-select")?.value);
 }
@@ -222,6 +222,30 @@
   }
 }
 
+async function estimateBulkSizes() {
+  const sel = document.getElementById("quality-select");
+  const estimateEl = document.getElementById("bulk-size-estimate");
+  if (!sel || !estimateEl) return;
+  const quality = sel.value;
+  if (!quality) {
+    estimateEl.textContent = "Select a quality first.";
+    return;
+  }
+  estimateEl.textContent = "Estimating…";
+  let totalBytes = 0;
+  let totalKind = "exact";
+  try {
+    for (const track of state.selectedTracks) {
+      const r = await window.__TAURI__.core.invoke("probe_size", { url: track.id, quality });
+      const q = (r && r.qualities || []).find(x => x.height == quality || x.abr == quality);
+      if (q) {
+        totalBytes += Number(q.size_bytes) || 0;
+        if (q.size_kind === "estimate") totalKind = "estimate";
+      } else {
+        totalKind = "unknown";
+      }
+    }
+    const mb = (totalBytes / 1048576).toFixed(1);
+    estimateEl.textContent = `Total ≈ ${mb} MB` + (totalKind === "estimate" ? " (estimate)" : "");
+  } catch (e) {
+    estimateEl.textContent = "Estimation failed.";
+    console.warn(e);
+  }
+}
+
+// Wire the “Find” button
+document.addEventListener("DOMContentLoaded", () => {
+  const findBtn = document.getElementById("find-btn");
+  if (findBtn) findBtn.addEventListener("click", estimateBulkSizes);
+});
+
 /* __autoPick */
 const firstReal = Array.from(sel.options).find(o => o.value);
 if (firstReal) {
--- a/src/index.html
+++ b/src/index.html
@@ -45,6 +45,7 @@
   <label>Quality</label>
   <select id="quality-select" disabled>
     <option>Select quality...</option>
   </select>
+  <div id="bulk-size-estimate" class="size-estimate" style="display:none;"></div>
 
   <button id="start-sync-btn" class="btn primary">Start sync</button>
+  <button id="find-btn" class="btn secondary" style="display:none;">Find</button>
   <button id="cancel-job-btn" class="btn secondary" disabled>Cancel job</button>
PATCH

apply_patch_once "id=\"find-btn\"" frontend_bulk.patch

# ------------------------------------------------------------------
# 4. Commit & push if anything changed
# ------------------------------------------------------------------
if ! git diff --quiet; then
    git add -A
    git commit -m "feat: provider‑agnostic fallback, mode‑aware search, bulk size estimation, Find button"
    git push origin main
    echo "✅ Changes committed and pushed."
else
    echo "ℹ️  No changes detected — nothing to commit."
fi