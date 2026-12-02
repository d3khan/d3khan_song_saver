#!/usr/bin/env bash
# final_touches.sh — bulk Find button + probeAll totals, restore expiry gate, bump to 0.3.0
#   ./final_touches.sh            apply + verify + commit
#   ./final_touches.sh --push     also push
# No cargo check/build — this is frontend + config only. Rust compiles on next dev launch.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }
  local PUSH=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --push) PUSH=1; shift ;;
      *) shift ;;
    esac
  done

  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_ft_$STAMP"; mkdir -p "$BK"
  cp src/app.js "$BK/" 2>/dev/null || echo "  · (no src/app.js to back up)"
  cp src-tauri/src/lib.rs "$BK/" 2>/dev/null || echo "  · (no src-tauri/src/lib.rs to back up)"
  if [ -f src/app.js ] && [ ! -f "$BK/app.js" ]; then
    echo "FATAL: could not back up src/app.js"; return 1; fi
  if [ -f src-tauri/src/lib.rs ] && [ ! -f "$BK/lib.rs" ]; then
    echo "FATAL: could not back up lib.rs"; return 1; fi
  echo "backups -> $BK/"

  echo
  echo "── 1. app.js: probeAll + totals + bulk Find button ──"
  python3 - <<'PYEOF'
import re, pathlib, sys
p = pathlib.Path("src/app.js"); s = p.read_text(encoding="utf-8")
done, skip, critical_missing = [], [], []
def sub(pat, fn, label, flags=0, critical=False):
    global s
    new, n = re.subn(pat, fn, s, flags=flags)
    if n: s = new; done.append(label)
    else:
        skip.append(label)
        if critical: critical_missing.append(label)

if "sizeCache" not in s:
    sub(r'(isBulkRunning:\s*false,)', lambda m: m.group(1) + "\n    sizeCache: {},\n    probeGen: 0,",
        "state.sizeCache + probeGen", critical=True)
else: skip.append("state fields present")

HELP = r'''{I}function ensureTotalEl() {
{I}  let el = document.getElementById("quality-total");
{I}  if (el) return el;
{I}  const sel = document.getElementById("quality-select");
{I}  if (!sel || !sel.parentElement) return null;
{I}  el = document.createElement("p");
{I}  el.id = "quality-total";
{I}  el.className = "field-note";
{I}  sel.parentElement.appendChild(el);
{I}  return el;
{I}}
{I}function setTotalText(t) {
{I}  const el = ensureTotalEl();
{I}  if (el) { el.hidden = false; el.textContent = t; }
{I}}
{I}function pickRow(rows, mode, value) {
{I}  const list = (rows || []).filter((q) => mode === "audio" ? q.type === "audio" : q.type === "video");
{I}  if (!list.length) return null;
{I}  const n = parseInt(value, 10);
{I}  if (!isNaN(n)) {
{I}    const key = mode === "audio" ? "abr" : "height";
{I}    const exact = list.find((q) => q[key] === n);
{I}    if (exact) return exact;
{I}    const lower = list.filter((q) => q[key] <= n).sort((a, b) => b[key] - a[key])[0];
{I}    if (lower) return lower;
{I}  }
{I}  return list.slice().sort((a, b) => (mode === "audio" ? (b.abr - a.abr) : (b.height - a.height)))[0];
{I}}
{I}function updateTotal() {
{I}  const el = ensureTotalEl();
{I}  if (!el) return;
{I}  const tracks = state.selectedTracks || [];
{I}  if (!tracks.length) { el.textContent = ""; el.hidden = true; return; }
{I}  el.hidden = false;
{I}  const sel = document.getElementById("quality-select");
{I}  const val = sel ? sel.value : "";
{I}  const mode = state.mediaMode;
{I}  let bytes = 0, unknown = 0, est = false;
{I}  tracks.forEach((t) => {
{I}    const row = pickRow(state.sizeCache[t.id], mode, val);
{I}    if (!row || !row.size_bytes) { unknown++; return; }
{I}    bytes += Number(row.size_bytes) || 0;
{I}    if (row.size_kind === "estimate") est = true;
{I}  });
{I}  const mb = (bytes / 1048576).toFixed(1);
{I}  const label = mode === "video" ? (val ? val + "p" : "best") : (val ? val + " kbps" : "best");
{I}  let txt = tracks.length + " track" + (tracks.length > 1 ? "s" : "") + " · " +
{I}            (est ? "≈ " : "") + mb + " MB total at " + label;
{I}  if (unknown) txt += " · " + unknown + " unpriced";
{I}  el.textContent = txt;
{I}}
{I}async function probeAll(tracks) {
{I}  const gen = ++state.probeGen;
{I}  const list = (tracks || []).filter((t) => t && t.id);
{I}  for (let i = 0; i < list.length; i++) {
{I}    if (gen !== state.probeGen) return;
{I}    const t = list[i];
{I}    if (state.sizeCache[t.id]) continue;
{I}    setTotalText("Pricing " + (i + 1) + " / " + list.length + "…");
{I}    try {
{I}      const r = await window.__TAURI__.core.invoke("probe_size", { url: t.id, quality: "best" });
{I}      state.sizeCache[t.id] = (r && r.qualities) || [];
{I}    } catch (e) {
{I}      state.sizeCache[t.id] = [];
{I}      addLog("Size probe failed for " + (t.title || t.id), "warn");
{I}    }
{I}  }
{I}  if (gen === state.probeGen) updateTotal();
{I}}
{I}function setupBulkFind() {
{I}  const actions = document.querySelector(".actions");
{I}  if (!actions || document.getElementById("bulk-find-btn")) return;
{I}  const startBtn = document.getElementById("start-btn");
{I}  const btn = document.createElement("button");
{I}  btn.type = "button";
{I}  btn.id = "bulk-find-btn";
{I}  btn.className = "btn secondary";
{I}  btn.textContent = "Find links";
{I}  btn.title = "Resolve every link, price all tracks, and show totals per quality";
{I}  if (startBtn) actions.insertBefore(btn, startBtn); else actions.appendChild(btn);
{I}  btn.addEventListener("click", () => { if (isBulkMode()) triggerSearch(); });
{I}  const sync = () => { btn.hidden = !isBulkMode(); };
{I}  document.getElementById("tab-single")?.addEventListener("click", sync);
{I}  document.getElementById("tab-bulk")?.addEventListener("click", sync);
{I}  document.addEventListener("click", () => setTimeout(sync, 0), true);
{I}  sync();
{I}}
'''
if "function probeAll" not in s:
    sub(r'^([ \t]*)async function triggerSearch\(\)',
        lambda mm: HELP.replace("{I}", mm.group(1)) + mm.group(0),
        "probeAll/updateTotal/setupBulkFind added", flags=re.M, critical=True)
else: skip.append("probeAll already present")

if "function populateBulkDropdown" in s and "await probeAll(tracks)" not in s:
    sub(r"(sel\.innerHTML = '<option value=\"\">Checking sizes\.\.\.</option>';\s*\n[ \t]*sel\.disabled = true;)",
        lambda m: m.group(1) + "\n  await probeAll(tracks);", "populateBulkDropdown prices all tracks")

if 'addEventListener("change", updateTotal)' not in s:
    sub(r'sel\.addEventListener\("change", checkReady\);',
        lambda m: m.group(0) + '\n  sel.addEventListener("change", updateTotal);',
        "total refreshes on quality change")

if "setupBulkFind();" not in s:
    sub(r'([ \t]*)const sel = document\.getElementById\("quality-select"\);\s*\n([ \t]*)if \(sel && sel\.parentElement\) sel\.parentElement\.style\.display = "none";',
        lambda m: m.group(1) + "setupBulkFind();\n" + m.group(0),
        "bulk Find button wired on init", critical=True)
else: skip.append("setupBulkFind already wired")

if critical_missing:
    print("  ✗ CRITICAL: required app.js changes not applied: " + ", ".join(critical_missing))
    sys.exit(2)

p.write_text(s, encoding="utf-8")
for d in done: print("  ✓", d)
for k in skip: print("  ·", k)
PYEOF
  local PYRC=$?
  if [ $PYRC -ne 0 ]; then
    echo "  ✗ app.js patch failed (rc=$PYRC) — restoring backup"
    [ -f "$BK/app.js" ] && cp "$BK/app.js" src/app.js
    return 1
  fi
  if command -v node >/dev/null 2>&1; then
    if ! node --check src/app.js; then
      echo "  ✗ JS syntax broken — restoring backup"
      [ -f "$BK/app.js" ] && cp "$BK/app.js" src/app.js
      return 1
    fi
    echo "  ✓ app.js parses"
  fi

  echo
  echo "── 2. lib.rs: restore expiry gate (2027-01-01) ──"
  if grep -qE '1_?798_?761_?600|EXPIRY' src-tauri/src/lib.rs; then
    echo "  · expiry already present"
  else
    if ! python3 - <<'PYEOF'
import pathlib, re, sys
p = pathlib.Path("src-tauri/src/lib.rs"); s = p.read_text(encoding="utf-8")
CALL = "    expiry_gate();\n"
new, n = re.subn(r'(pub fn run\(\) \{\n)', lambda m: m.group(1) + CALL, s, count=1)
if not n:
    new, n = re.subn(r'(fn run\(\) \{\n)', lambda m: m.group(1) + CALL, s, count=1)
if not n:
    print("  ! run() not found in lib.rs — cannot insert expiry_gate() call", file=sys.stderr)
    sys.exit(3)
FN = '''
/// Beta-build expiry gate: stops working after 2027-01-01 and points at releases.
fn expiry_gate() {
    const EXPIRY_UNIX: i64 = 1_798_761_600; // 2027-01-01T00:00:00Z
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    if now < EXPIRY_UNIX {
        return;
    }
    eprintln!("This build of d3khan song saver expired on 2027-01-01.");
    let url = "https://github.com/d3khan/d3khan_song_saver/releases";
    let opened = if cfg!(target_os = "windows") {
        std::process::Command::new("cmd").args(["/C", "start", "", url]).spawn()
    } else if cfg!(target_os = "macos") {
        std::process::Command::new("open").arg(url).spawn()
    } else {
        std::process::Command::new("xdg-open").arg(url).spawn()
    };
    if opened.is_err() {
        eprintln!("Update manually: {url}");
    }
    std::process::exit(1);
}
'''
p.write_text(new + FN, encoding="utf-8")
print("  ✓ expiry gate restored (hard-exit + releases link)")
PYEOF
    then
      echo "  ✗ lib.rs patch failed"; return 1
    fi
  fi

  echo
  echo "── 3. Version 0.2.13 -> 0.3.0 ──"
  local OLD; OLD=$(python3 -c "import json;print(json.load(open('package.json'))['version'])" 2>/dev/null)
  if [ -z "${OLD:-}" ]; then
    echo "  ✗ could not read current version from package.json — aborting (would corrupt README via sed)"
    return 1
  fi
  echo "  current version: $OLD"
  python3 - "$OLD" <<'PY' || echo "  · version bump had warnings"
import json, re, sys
old, new = sys.argv[1], "0.3.0"
for f in ("package.json", "src-tauri/tauri.conf.json", "package-lock.json"):
    try: d = json.load(open(f))
    except Exception: continue
    if isinstance(d, dict) and d.get("version") == old:
        d["version"] = new
        with open(f, "w") as fh: json.dump(d, fh, indent=2); fh.write("\n")
        print("  ✓", f)
for f, pat in (("src-tauri/Cargo.toml", r'^version = "%s"' % re.escape(old)),):
    try: s = open(f).read()
    except FileNotFoundError: continue
    s2 = re.sub(pat, 'version = "%s"' % new, s, flags=re.M)
    if s2 != s: open(f, "w").write(s2); print("  ✓", f)
try:
    s = open("src-tauri/Cargo.lock").read()
    pat = re.compile(r'(\[\[package\]\]\s*\nname = "(?:d3khan-song-saver|d3khan_song_saver)"\s*\nversion = ")%s(")' % re.escape(old))
    s2, n = pat.subn(lambda m: m.group(1) + new + m.group(2), s)
    if n: open("src-tauri/Cargo.lock", "w").write(s2); print("  ✓ src-tauri/Cargo.lock")
except FileNotFoundError:
    print("  · no Cargo.lock (self-updates on build)")
PY
  local ESC; ESC=$(printf '%s' "$OLD" | sed 's/\./\\./g')
  if [ -n "$ESC" ] && [ -f README.md ]; then
    sed -i "s/${ESC}/0.3.0/g" README.md && echo "  ✓ README.md"
  fi

  echo
  echo "── 4. Commit ──"
  git add -A
  if git diff --cached --quiet; then
    echo "  · nothing to commit"
  else
    if ! git commit -m "feat: bulk Find button + probeAll totals; restore expiry gate; bump to 0.3.0"; then
      echo "  ✗ commit failed"; return 1
    fi
  fi
  if [ $PUSH -eq 1 ]; then
    if git push && git push --tags 2>/dev/null; then
      echo "  ✓ pushed"
    else
      echo "  ✗ push failed"; return 1
    fi
  else
    echo "  not pushed — run: git push && git push --tags"
  fi

  echo
  echo "── 5. Re-audit ──"
  if [ -x ./audit_now.sh ]; then
    ./audit_now.sh | tail -12 || echo "  · audit_now.sh exited non-zero"
  else
    echo "  (audit_now.sh not found)"
  fi
  echo
  echo "Frontend + config only — no Rust compilation triggered."
  echo "Next dev launch (cargo tauri dev) will compile once to pick up lib.rs changes."
  echo "WARNING: expiry gate hard-exits on 2027-01-01 (~30 days). Bump EXPIRY_UNIX when ready."
  return 0
}
main "$@"
