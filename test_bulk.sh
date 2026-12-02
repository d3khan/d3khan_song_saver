#!/usr/bin/env bash
# test_bulk.sh — simulate bulk-link mode with the frozen sidecars, audio + video.
#   ./test_bulk.sh              resolve + price all 6 links, both modes (no downloads)
#   ./test_bulk.sh --download   also download every track as audio
#   ./test_bulk.sh --video      also download every track as 360p video
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }
  local DL=0 VID=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --download) DL=1; shift ;;
      --video) VID=1; DL=1; shift ;;
      *) shift ;;
    esac
  done

  echo "── 0. Expiry: your date, untouched ──"
  python3 - <<'PY'
import pathlib, re
p = pathlib.Path("src-tauri/src/lib.rs")
s = p.read_text(encoding="utf-8")
m = re.search(r'EXPIRY_UNIX:\s*u64\s*=\s*([0-9_]+)', s)
want = "1_893_456_000"
if not m:
    print("  ! EXPIRY_UNIX not found — nothing touched")
elif m.group(1) != want:
    s = s[:m.start(1)] + want + s[m.end(1):]
    p.write_text(s, encoding="utf-8")
    print("  ✓ restored to your date:", want, "(2030-01-01)")
else:
    print("  ✓ already your date:", want, "(2030-01-01) — left alone")
PY

  echo
  echo "── 1. Frontend pieces bulk mode needs ──"
  grep -q 'function populateBulkDropdown' src/app.js && echo "  ✓ populateBulkDropdown" || echo "  ✗ populateBulkDropdown MISSING"
  grep -q 'function probeAll' src/app.js && echo "  ✓ probeAll" || echo "  ✗ probeAll MISSING"
  grep -q 'bulk-find-btn' src/app.js && echo "  ✓ bulk Find button" || echo "  ✗ bulk Find button MISSING"
  grep -q 'resolve_bulk_input' src/app.js && echo "  ✗ still using drop-links resolve_bulk_input" || echo "  ✓ per-link bulk resolve"
  grep -q '__timeout' src/app.js && echo "  ✓ probe watchdog" || echo "  ✗ no probe watchdog (can hang)"
  command -v node >/dev/null 2>&1 && { node --check src/app.js >/dev/null 2>&1 && echo "  ✓ app.js parses" || echo "  ✗ app.js SyntaxError"; }

  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')

  echo
  echo "── 2. Bulk simulation (frozen binaries) ──"
  "$PY" - "$TRIPLE" "$DL" "$VID" <<'PYEOF'
import json, os, subprocess, sys, tempfile, time

triple, do_dl, do_vid = sys.argv[1], sys.argv[2] == "1", sys.argv[3] == "1"
SB = "src-tauri/binaries/searcher-%s" % triple
DLB = "src-tauri/binaries/downloader-%s" % triple
FF = "src-tauri/binaries/d3khan-ffmpeg-%s" % triple
for p in (SB,):
    if not os.access(p, os.X_OK):
        print("  ✗ missing", p); sys.exit(1)

LINKS = [
 "https://www.youtube.com/watch?v=5l2NIw1GKlc",
 "https://www.youtube.com/watch?v=EKXLHI5m0JA",
 "https://open.spotify.com/track/7pBzCp7qNLlsH6rzEFkSwN?si=84323e4bf0d44864",
 "https://open.spotify.com/track/1UxZRq4SloZD0k7nQxD2EC?si=2f048f7960244745",
 "https://music.youtube.com/watch?v=pDddlvCfTiw&list=RDAMVMVj8QX3TICKQ",
 "https://music.youtube.com/watch?v=HPkjJmtUsXs&list=RDAMVMVj8QX3TICKQ",
]
ENV = dict(os.environ, YTDLP_POT_URL="http://127.0.0.1:4416")

def find(o, k):
    if isinstance(o, dict):
        if k in o: return o[k]
        for v in o.values():
            r = find(v, k)
            if r is not None: return r
    elif isinstance(o, list):
        for v in o:
            r = find(v, k)
            if r is not None: return r

def call(args, timeout):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout, env=ENV)
        return (p.stdout or "") + (p.stderr or ""), None
    except subprocess.TimeoutExpired:
        return "", "timed out after %ss" % timeout

def payload(text, key):
    out = None
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("{"):
            try: o = json.loads(line)
            except Exception: continue
            v = find(o, key)
            if v is not None: out = v
    return out

print("  resolving 6 links (one at a time, like the app):", flush=True)
tracks, seen, failed = [], set(), []
for i, link in enumerate(LINKS, 1):
    t0 = time.time()
    txt, err = call([SB, "--resolve", link], 90)
    tr = payload(txt, "tracks")
    dt = int(time.time() - t0)
    if err or not tr:
        failed.append(link)
        print("   %d) ✗ %ss  %s" % (i, dt, err or "no tracks"), flush=True)
        continue
    added = 0
    for t in tr:
        tid = t.get("id")
        if tid and tid not in seen:
            seen.add(tid); tracks.append(t); added += 1
    t = tr[0]
    print("   %d) ✓ %ss  +%d  %s — %s" % (
        i, dt, added, (t.get("title") or "?")[:38],
        ", ".join(t.get("artists") or [])[:26]), flush=True)

print("  resolved %d unique track(s) from %d/%d link(s)" % (len(tracks), len(LINKS)-len(failed), len(LINKS)))
if not tracks: sys.exit(1)

print("\n  pricing each track (Spotify ids skipped — not probecable):", flush=True)
cache = {}
for i, t in enumerate(tracks, 1):
    tid = t["id"]
    if "youtube.com" not in tid and "youtu.be" not in tid:
        cache[tid] = []
        print("   %d/%d · unpriced (non-YouTube source)" % (i, len(tracks)), flush=True)
        continue
    t0 = time.time()
    txt, err = call([SB, "--formats", tid, "best"], 30)
    qs = payload(txt, "qualities") or []
    cache[tid] = qs
    print("   %d/%d · %ss · %d rows%s" % (i, len(tracks), int(time.time()-t0), len(qs),
          ("  [" + err + "]") if err else ""), flush=True)

def pick(rows, mode, val):
    lst = [q for q in rows if (q.get("type") == mode)]
    if not lst: return None
    key = "abr" if mode == "audio" else "height"
    exact = [q for q in lst if q.get(key) == val]
    if exact: return exact[0]
    lower = sorted([q for q in lst if (q.get(key) or 0) <= val], key=lambda q: q.get(key) or 0, reverse=True)
    return lower[0] if lower else sorted(lst, key=lambda q: q.get(key) or 0, reverse=True)[0]

for mode in ("video", "audio"):
    key = "height" if mode == "video" else "abr"
    tiers = sorted({q.get(key) for rows in cache.values() for q in rows
                    if q.get("type") == mode and q.get(key) is not None}, reverse=True)
    print("\n  %s — what the bulk dropdown should show:" % mode.upper())
    if not tiers:
        print("    (no tiers returned)")
    for tv in tiers:
        total, unpriced, est = 0, 0, False
        for t in tracks:
            row = pick(cache.get(t["id"]) or [], mode, tv)
            if not row or not row.get("size_bytes"):
                unpriced += 1; continue
            total += row["size_bytes"]
            if row.get("size_kind") == "estimate": est = True
        codec = next((q.get("vcodec") or q.get("acodec") or q.get("ext")
                      for rows in cache.values() for q in rows
                      if q.get("type") == mode and q.get(key) == tv), "?")
        label = ("%sp" % tv) if mode == "video" else ("%skbps" % tv)
        print("    %-9s %-6s %s%.1f MB total (%d tracks)%s" % (
            label, codec, "≈ " if est else "", total/1048576, len(tracks),
            ("  · %d unpriced" % unpriced) if unpriced else ""))

if do_dl:
    if not (os.access(DLB, os.X_OK) and os.access(FF, os.X_OK)):
        print("\n  ✗ downloader/ffmpeg missing — skipping downloads"); sys.exit(0)
    tmp = tempfile.mkdtemp(prefix="bulkd_")
    print("\n  downloading into", tmp, flush=True)
    modes = [("audio", "best")] + ([("video", "360")] if do_vid else [])
    for mode, qual in modes:
        print("\n  === %s (quality %s) ===" % (mode, qual), flush=True)
        ok = bad = 0
        for i, t in enumerate(tracks, 1):
            base = os.path.join(tmp, "%s_%d" % (mode, i))
            song = t.get("title") or ""
            artist = ", ".join(t.get("artists") or [])
            dur = str(t.get("duration_ms") or 0)
            txt, err = call([DLB, t["id"], base, FF, song, artist, mode, dur, qual], 300)
            produced = [os.path.join(tmp, f) for f in os.listdir(tmp)
                        if f.startswith(os.path.basename(base))
                        and f.rsplit(".", 1)[-1].lower() in
                        ("mp3","m4a","opus","webm","mp4","mkv","ogg","flac")]
            if err or not produced:
                bad += 1
                print("   %d) ✗ %s" % (i, err or (txt.strip().splitlines() or ["no file"])[-1][:110]), flush=True)
                continue
            f = produced[0]
            v, _ = call([FF, "-v", "error", "-i", f, "-f", "null", "-"], 120)
            good = not (v or "").strip()
            ok += 1 if good else 0
            bad += 0 if good else 1
            print("   %d) %s %s  %.1f MB" % (i, "✓" if good else "✗ corrupt",
                  os.path.basename(f)[:44], os.path.getsize(f)/1048576), flush=True)
        print("   %s: %d ok, %d failed" % (mode, ok, bad), flush=True)
    print("\n  files kept at:", tmp)
else:
    print("\n  (no downloads — re-run with --download for audio, --video to add 360p video)")
PYEOF
  return 0
}
main "$@"
