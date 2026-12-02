#!/usr/bin/env bash
# fix_sizes.sh — bounded size probes (both modes), bundled-node JS runtime, PO background readiness.
#   ./fix_sizes.sh          patch + verify + rebuild searcher
#   ./fix_sizes.sh --no-build   patch + verify only
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f src-tauri/python/searcher.py ] || { echo "FATAL: run from repo root"; return 1; }
  local BUILD=1; [ "${1:-}" = "--no-build" ] && BUILD=0
  local PY="python3"; [ -x venv/bin/python ] && PY="$(pwd)/venv/bin/python"
  local TRIPLE; TRIPLE=$(rustc -vV 2>/dev/null | awk '/^host:/{print $2}')

  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_sizes_$STAMP"; mkdir -p "$BK"
  cp src/app.js src-tauri/python/searcher.py src-tauri/python/providers/youtube.py \
     src-tauri/python/downloader.py src-tauri/src/pot_server.rs "$BK/" 2>/dev/null
  echo "backups -> $BK/"

  echo
  echo "── 1. youtube.py: bundled Node runtime + PO server + fast-fail formats ──"
  python3 - <<'PYEOF'
import re, pathlib, py_compile
p = pathlib.Path("src-tauri/python/providers/youtube.py"); s = p.read_text(encoding="utf-8")

HELP = '''def _find_node():
    """Locate the bundled Node runtime (dev tree or frozen sidecar)."""
    import os
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(os.path.dirname(here))
    try:
        arch = os.uname().machine
    except Exception:
        arch = "x86_64"
    names = ["d3khan-node-%s-unknown-linux-gnu" % arch, "d3khan-node"]
    exe_dir = os.path.dirname(os.path.abspath(sys.executable))
    roots = [os.path.join(root, "binaries"),
             os.path.join(os.getcwd(), "src-tauri", "binaries"),
             exe_dir, os.path.join(exe_dir, "binaries")]
    for r in roots:
        for n in names:
            p = os.path.join(r, n)
            if os.path.isfile(p) and os.access(p, os.X_OK):
                return p
    return None


def runtime_opts():
    """Point yt-dlp at the bundled Node (EJS) and the PO-token server."""
    import os
    opts = {}
    node = _find_node()
    if node:
        opts["js_runtimes"] = {"node": {"path": node}}
        # Let yt-dlp's own parser tell us the real param name, version-proof.
        try:
            parsed = yt_dlp.parse_options(["--js-runtimes", "node:%s" % node])
            if isinstance(parsed, tuple):
                parsed = parsed[1]
            for k, v in vars(parsed).items():
                if "js_runtime" in k and v:
                    opts[k] = v
        except Exception:
            pass
    url = os.environ.get("YTDLP_POT_URL")
    if url:
        ea = opts.setdefault("extractor_args", {})
        ea.setdefault("youtubepot-bgutilhttp", {"base_url": [url]})
    return opts


'''
if "def runtime_opts" not in s:
    if "import sys" not in s.split("def ")[0]:
        s = s.replace("import re\n", "import re\nimport sys\n", 1)
        if "import sys" not in s.split("def ")[0]:
            s = "import sys\n" + s
    m = re.search(r'^def search\(', s, re.M)
    if m:
        s = s[:m.start()] + HELP + s[m.start():]
        print("  ✓ runtime_opts() added")
else:
    print("  · runtime_opts already present")

NEWF = '''def formats(url: str):
    opts = {"quiet": True, "no_warnings": True, "skip_download": True,
            "noplaylist": True, "socket_timeout": 15, "retries": 2,
            "extractor_retries": 1, "force_ipv4": True}
    try:
        opts.update(runtime_opts())
    except Exception:
        pass
    with yt_dlp.YoutubeDL(opts) as ydl:
        return ydl.extract_info(url, download=False)


'''
s2, n = re.subn(r'^def formats\(.*?(?=^def |^class )', NEWF, s, flags=re.M | re.S)
if n: s = s2; print("  ✓ formats() bounded + runtime-aware")
else: print("  ! formats() not matched")
p.write_text(s, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
PYEOF
  [ $? -eq 0 ] || { echo "  ✗ youtube.py failed"; return 1; }

  echo
  echo "── 2. searcher.py: hard 25s ceiling on --formats ──"
  python3 - <<'PYEOF'
import re, pathlib, py_compile
p = pathlib.Path("src-tauri/python/searcher.py"); s = p.read_text(encoding="utf-8")
if "_formats_bounded" not in s:
    H = '''def _formats_bounded(url, quality="best", seconds=25):
    """Always emit a result or a failure within `seconds` so the UI never hangs."""
    import threading
    done = threading.Event()
    def work():
        try:
            cmd_formats(url, quality)
        except Exception as e:
            fail(e)
        finally:
            done.set()
    threading.Thread(target=work, daemon=True).start()
    if not done.wait(seconds):
        fail("size probe timed out after %ss (YouTube slow or rate-limited)" % seconds)
    try:
        sys.stdout.flush()
    except Exception:
        pass
    os._exit(0)


'''
    m = re.search(r'^def main\(', s, re.M)
    if not m: raise SystemExit("  ✗ main() not found")
    s = s[:m.start()] + H + s[m.start():]
    s = re.sub(r'(a\[0\] == "--formats":\s*\n[ \t]*)cmd_formats\(',
               lambda mm: mm.group(1) + "_formats_bounded(", s, count=1)
    s = re.sub(r'(a\[0\] == "--formats":\s*\n[ \t]*return )cmd_formats\(',
               lambda mm: mm.group(1) + "_formats_bounded(", s, count=1)
    if "_formats_bounded(" not in s.split("def main(")[-1]:
        raise SystemExit("  ✗ --formats branch not rewired")
    p.write_text(s, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
    print("  ✓ --formats now bounded to 25s")
else:
    print("  · already bounded")
PYEOF
  [ $? -eq 0 ] || { echo "  ✗ searcher.py failed"; return 1; }

  echo
  echo "── 3. downloader.py: same runtime (downloads use Node + PO too) ──"
  python3 - <<'PYEOF'
import pathlib, py_compile, re
p = pathlib.Path("src-tauri/python/downloader.py"); s = p.read_text(encoding="utf-8")
if "runtime_opts" not in s:
    ins = ("    try:\n        opts.update(youtube.runtime_opts())\n"
           "    except Exception:\n        pass\n\n")
    s2, n = re.subn(r'^([ \t]*)(staged = ffmpeg\.prepare\()',
                    lambda m: ins + m.group(1) + m.group(2), s, count=1, flags=re.M)
    if n:
        p.write_text(s2, encoding="utf-8"); py_compile.compile(str(p), doraise=True)
        print("  ✓ download opts now runtime-aware")
    else:
        print("  ! anchor not found — downloader unchanged")
else:
    print("  · already runtime-aware")
PYEOF

  echo
  echo "── 4. app.js: 30s watchdog, stale-guard, both modes, no Spotify hang ──"
  python3 - <<'PYEOF'
import re, pathlib
p = pathlib.Path("src/app.js"); s = p.read_text(encoding="utf-8")
if "probeGen" not in s:
    s = re.sub(r'(isBulkRunning:\s*false,)',
               lambda m: m.group(1) + "\n    probeGen: 0,\n    sizeCache: {},", s, count=1)

FN = r'''{I}async function populateQualityDropdown(track) {
{I}  const sel = document.getElementById("quality-select");
{I}  if (!sel) return;
{I}  const box = sel.parentElement;
{I}  if (!track || !track.id) { if (box) box.style.display = "none"; return; }
{I}  if (box) box.style.display = "";
{I}  const gen = ++state.probeGen;
{I}  const mode = state.mediaMode;
{I}  const label = mode === "video" ? "video" : "audio";
{I}  sel.innerHTML = '<option value="">Checking sizes...</option>';
{I}  sel.disabled = true;

{I}  const finish = (html) => {
{I}    if (gen !== state.probeGen) return;
{I}    sel.innerHTML = html;
{I}    sel.disabled = false;
{I}    sel.addEventListener("change", checkReady);
{I}    if (typeof updateTotal === "function") { sel.addEventListener("change", updateTotal); updateTotal(); }
{I}    checkReady();
{I}  };
{I}  const fallback = (why) => {
{I}    addLog("Size probe: " + why + " — best available " + label + " still downloadable.", "warn");
{I}    finish('<option value="best">Best available ' + label + ' · size unknown</option>');
{I}  };

{I}  if (!/^https?:\/\/([a-z0-9-]+\.)*(youtube\.com|youtu\.be)\//i.test(track.id)) {
{I}    fallback("source is not a YouTube link");
{I}    return;
{I}  }

{I}  const timer = new Promise((res) => setTimeout(() => res({ __timeout: true }), 30000));
{I}  let r;
{I}  try {
{I}    r = await Promise.race([
{I}      window.__TAURI__.core.invoke("probe_size", { url: track.id, quality: "best" }),
{I}      timer
{I}    ]);
{I}  } catch (e) { fallback("failed: " + e); return; }
{I}  if (gen !== state.probeGen) return;
{I}  if (r && r.__timeout) { fallback("timed out after 30s"); return; }

{I}  const qs = (r && r.qualities) || [];
{I}  const rows = qs.filter((q) => mode === "audio"
{I}    ? (q.type === "audio" || (!q.height && (q.vcodec === "none" || !q.vcodec)))
{I}    : (q.type === "video" || q.height > 0));
{I}  if (!rows.length) { fallback("no " + label + " formats returned"); return; }

{I}  let html = '<option value="">Select quality...</option>';
{I}  rows.forEach((q) => {
{I}    const bytes = Number(q.size_bytes) || 0;
{I}    const mb = bytes ? (bytes / 1048576).toFixed(1) + " MB" : "size unknown";
{I}    const size = (bytes && q.size_kind === "estimate") ? "≈ " + mb : mb;
{I}    if (mode === "audio") {
{I}      html += '<option value="' + String(q.abr || "best") + '">' + (q.abr || "?") +
{I}              " kbps · " + (q.acodec || q.ext || "codec unknown") + " · " + size + "</option>";
{I}    } else {
{I}      const fps = (q.fps || 0) > 30 ? String(q.fps) : "";
{I}      html += '<option value="' + String(q.height) + '">' + (q.height || "?") + "p" + fps +
{I}              " · " + (q.vcodec || "codec unknown") + " · " + size + "</option>";
{I}    }
{I}  });
{I}  if (state.sizeCache) state.sizeCache[track.id] = qs;
{I}  finish(html);
{I}}
'''
m = re.search(r'^([ \t]*)async function populateQualityDropdown\(track\) \{', s, re.M)
if not m: raise SystemExit("  ✗ populateQualityDropdown not found")
s, n = re.subn(r'^([ \t]*)async function populateQualityDropdown\(track\) \{.*?^\1\}',
               lambda mm: FN.replace("{I}", mm.group(1)), s, count=1, flags=re.M | re.S)
if not n: raise SystemExit("  ✗ function body not matched")
p.write_text(s, encoding="utf-8")
print("  ✓ watchdog + stale-guard + honest fallbacks for audio and video")
PYEOF
  [ $? -eq 0 ] || { echo "  ✗ app.js patch failed — restoring"; cp "$BK/app.js" src/app.js; return 1; }
  if command -v node >/dev/null 2>&1; then
    node --check src/app.js || { echo "  ✗ JS broken — restoring"; cp "$BK/app.js" src/app.js; return 1; }
    echo "  ✓ app.js parses"
  fi

  echo
  echo "── 5. pot_server.rs: don't block setup on a slow Node boot ──"
  python3 - <<'PYEOF'
import pathlib, re
p = pathlib.Path("src-tauri/src/pot_server.rs")
if not p.exists(): print("  · absent"); raise SystemExit(0)
s = p.read_text(encoding="utf-8")
if "background readiness" in s: print("  · already patched"); raise SystemExit(0)
old = '''        eprintln!("[pot_server] no listener on {port}; see {}", log_path.display());
        None'''
new = '''        // background readiness: Node can take >10s on old CPUs.
        std::thread::spawn(move || {
            for _ in 0..480 {
                if listening(port) {
                    if let Ok(mut g) = LIVE_PORT.lock() { *g = port; }
                    eprintln!("[pot_server] listener ready on :{port}");
                    return;
                }
                std::thread::sleep(Duration::from_millis(250));
            }
            eprintln!("[pot_server] never listened on {port}");
        });
        eprintln!("[pot_server] spawned; waiting for listener in background");
        Some(Self { port })'''
if old in s:
    p.write_text(s.replace(old, new, 1), encoding="utf-8")
    print("  ✓ returns Some after spawn; readiness polled up to 120s in background")
else:
    print("  ! tail not matched — pot_server unchanged")
PYEOF

  echo
  echo "── 6. Verify Python ──"
  for f in src-tauri/python/providers/youtube.py src-tauri/python/searcher.py src-tauri/python/downloader.py; do
    "$PY" -m py_compile "$f" || { echo "  ✗ $f"; return 1; }
  done
  ( cd src-tauri/python && "$PY" -c "import providers" ) && echo "  ✓ providers import" || return 1
  ( cd src-tauri/python && "$PY" -c "from providers import youtube as y; print('  node:', y._find_node()); print('  opts keys:', sorted(y.runtime_opts().keys()))" )

  if [ $BUILD -eq 1 ]; then
    echo
    echo "── 7. Rebuild searcher only ──"
    local COL="--collect-all yt_dlp"
    for m in ytmusicapi spotify_scraper httpx httpcore anyio bgutil_ytdlp_pot_provider; do
      if "$PY" -c "import importlib.util,sys;s=importlib.util.find_spec('$m');sys.exit(0 if s and s.submodule_search_locations else 1)" 2>/dev/null; then
        COL="$COL --collect-all $m"
      elif "$PY" -c "import $m" 2>/dev/null; then COL="$COL --hidden-import $m"; fi
    done
    if "$PY" -m PyInstaller --onefile --noupx --noconfirm --log-level WARN \
        --name searcher $COL --exclude-module gi --exclude-module tkinter \
        --exclude-module spotify_scraper.cli src-tauri/python/searcher.py; then
      mkdir -p src-tauri/binaries
      cp -f dist/searcher "src-tauri/binaries/searcher-${TRIPLE}"
      chmod +x "src-tauri/binaries/searcher-${TRIPLE}"; touch "src-tauri/binaries/searcher-${TRIPLE}"
      rm -rf build dist searcher.spec
      echo "  ✓ searcher rebuilt"
    else echo "  ✗ build failed"; return 2; fi
  fi

  echo
  echo "── 8. Live probe: does it settle, and is the JS runtime used? ──"
  local O; O=$(mktemp)
  local T0=$SECONDS
  YTDLP_POT_URL="http://127.0.0.1:4416" "$PY" src-tauri/python/searcher.py \
    --formats "https://www.youtube.com/watch?v=dQw4w9WgXcQ" best > "$O" 2>&1
  echo "  elapsed: $((SECONDS-T0))s (must be < 30)"
  grep -q "No supported JavaScript runtime" "$O" && echo "  ✗ still no JS runtime" || echo "  ✓ JS runtime warning gone"
  python3 - "$O" <<'PY'
import json, sys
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
rows = err = None
for l in open(sys.argv[1]):
    l = l.strip()
    if l.startswith("{"):
        try:
            o = json.loads(l)
            rows = find(o, "qualities") or rows
            err = find(o, "message") or err
        except Exception: pass
if rows is None:
    print("  ✗ no qualities:", (err or open(sys.argv[1]).read()[:200]))
else:
    a = [q for q in rows if q.get("type") == "audio"]
    v = [q for q in rows if q.get("type") == "video"]
    print("  ✓ audio rows: %d, video rows: %d" % (len(a), len(v)))
    for q in (v[:3] + a[:2]):
        b = q.get("size_bytes") or 0
        print("    %-6s %-9s %s" % (q.get("type"),
              (str(q.get("height")) + "p") if q.get("type") == "video" else (str(q.get("abr")) + "kbps"),
              ("%.1f MB" % (b/1048576)) if b else "size unknown"))
PY
  rm -f "$O"
  echo
  echo "downloader.py changed too — it rebuilds on your next ./run.sh"
  echo "launch:  cargo tauri dev"
  return 0
}
main "$@"
