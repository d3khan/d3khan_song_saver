#!/usr/bin/env bash
# fix_bulk_and_release.sh — Fix bulk totals, bump to 0.3.1, commit, tag, push.
set -uo pipefail

main() {
  cd "$(dirname "$0")" 2>/dev/null || { echo "FATAL: cannot cd"; return 1; }
  [ -f package.json ] || { echo "FATAL: run from repo root"; return 1; }

  local STAMP; STAMP=$(date +%Y%m%d_%H%M%S)
  local BK=".backups_bulk_rel_$STAMP"; mkdir -p "$BK"
  cp src/app.js "$BK/" 2>/dev/null
  echo "backup -> $BK/"

  echo "── 1. Fix app.js syntax + inject bulk totals ──"
  python3 - <<'PYEOF'
import re, pathlib
p = pathlib.Path("src/app.js")
s = p.read_text(encoding="utf-8")

# --- A. Fix syntax errors (idempotent) ---
s = re.sub(r'window\.\s*TAURI', 'window.__TAURI__', s)
s = s.replace('& &', '&&').replace('= >', '=>')
s = re.sub(r'\$\(\s*"([a-zA-Z0-9-]+)\s*"\s*\)', r'$("\1")', s)
for ev in ['DOMContentLoaded', 'click', 'change', 'keypress', 'input']:
    s = s.replace(f'"{ev} "', f'"{ev}"')
# Dedupe triple const isLink
pat = r'([ \t]*const isLink = /\^\(https\?:\\\/\\\/\|spotify:\)/i\.test\(query\);\s*\n[ \t]*const payload = isLink \? query : `d3k:\$\{state\.mediaMode\}:\$\{query\}`;\s*\n){2,}'
s = re.sub(pat, r'\1', s)

# --- B. Add state fields ---
if "sizeCache" not in s:
    s = re.sub(r'(isBulkRunning:\s*false,)', r'\1\n    sizeCache: {},\n    probeGen: 0,', s, count=1)

# --- C. Inject bulk helpers before triggerSearch ---
HELPERS = r'''{I}function ensureTotalEl() {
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
{I}    const rows = state.sizeCache[t.id] || [];
{I}    const list = rows.filter((q) => mode === "audio" ? q.type === "audio" : q.type === "video");
{I}    const row = list.find((q) => String(q.abr || q.height) === val) || list[0];
{I}    if (!row || !row.size_bytes) { unknown++; return; }
{I}    bytes += Number(row.size_bytes) || 0;
{I}    if (row.size_kind === "estimate") est = true;
{I}  });
{I}  const mb = (bytes / 1048576).toFixed(1);
{I}  const label = mode === "video" ? (val ? val + "p" : "best") : (val ? val + " kbps" : "best");
{I}  let txt = tracks.length + " track" + (tracks.length > 1 ? "s" : "") + " · " + (est ? "≈ " : "") + mb + " MB total at " + label;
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
{I}    const el = ensureTotalEl();
{I}    if (el) { el.hidden = false; el.textContent = "Pricing " + (i + 1) + " / " + list.length + "…"; }
{I}    try {
{I}      const r = await window.__TAURI__.core.invoke("probe_size", { url: t.id, quality: "best" });
{I}      state.sizeCache[t.id] = (r && r.qualities) || [];
{I}    } catch (e) { state.sizeCache[t.id] = []; }
{I}  }
{I}  if (gen === state.probeGen) updateTotal();
{I}}
{I}async function populateBulkDropdown(tracks) {
{I}  const sel = document.getElementById("quality-select");
{I}  if (!sel) return;
{I}  sel.innerHTML = '<option value="">Checking sizes...</option>';
{I}  sel.disabled = true;
{I}  await probeAll(tracks);
{I}  const mode = state.mediaMode;
{I}  const tiers = new Map();
{I}  (tracks || []).forEach((t) => {
{I}    (state.sizeCache[t.id] || []).forEach((q) => {
{I}      if (mode === "audio" && q.type !== "audio") return;
{I}      if (mode === "video" && q.type !== "video") return;
{I}      const key = mode === "audio" ? q.abr : q.height;
{I}      if (!key) return;
{I}      if (!tiers.has(key)) tiers.set(key, { codec: q.vcodec || q.acodec || q.ext || "?", bytes: 0, count: 0, est: false });
{I}      const tier = tiers.get(key);
{I}      tier.count++;
{I}      if (q.size_bytes) { tier.bytes += q.size_bytes; if (q.size_kind === "estimate") tier.est = true; }
{I}    });
{I}  });
{I}  sel.innerHTML = '<option value="">Select quality...</option>';
{I}  Array.from(tiers.entries()).sort((a, b) => b[0] - a[0]).forEach(([key, tier]) => {
{I}    const opt = document.createElement("option");
{I}    opt.value = String(key);
{I}    const mb = tier.bytes ? (tier.bytes / 1048576).toFixed(1) + " MB" : "size unknown";
{I}    const sizeStr = tier.bytes ? (tier.est ? "≈ " + mb : mb) : mb;
{I}    const label = mode === "audio" ? `${key} kbps · ${tier.codec} · ${sizeStr} total (${tier.count} tracks)` : `${key}p · ${tier.codec} · ${sizeStr} total (${tier.count} tracks)`;
{I}    opt.textContent = label;
{I}    sel.appendChild(opt);
{I}  });
{I}  sel.disabled = false;
{I}  sel.addEventListener("change", checkReady);
{I}  sel.addEventListener("change", updateTotal);
{I}  checkReady(); updateTotal();
{I}}
{I}function setupBulkFind() {
{I}  const actions = document.querySelector(".actions");
{I}  if (!actions || document.getElementById("bulk-find-btn")) return;
{I}  const startBtn = document.getElementById("start-btn");
{I}  const btn = document.createElement("button");
{I}  btn.type = "button"; btn.id = "bulk-find-btn"; btn.className = "btn secondary";
{I}  btn.textContent = "Find links";
{I}  if (startBtn) actions.insertBefore(btn, startBtn); else actions.appendChild(btn);
{I}  btn.addEventListener("click", () => { if (isBulkMode()) triggerSearch(); });
{I}  const sync = () => { btn.hidden = !isBulkMode(); };
{I}  document.getElementById("tab-single")?.addEventListener("click", sync);
{I}  document.getElementById("tab-bulk")?.addEventListener("click", sync);
{I}  sync();
{I}}
'''
if "function populateBulkDropdown" not in s:
    m = re.search(r'^([ \t]*)async function triggerSearch\(\)', s, flags=re.M)
    if m:
        s = s[:m.start()] + HELPERS.replace("{I}", m.group(1)) + s[m.start():]
        print("  ✓ bulk helpers injected")

# --- D. Wire setupBulkFind on init ---
if "setupBulkFind();" not in s:
    s = re.sub(r'([ \t]*)const sel = document\.getElementById\("quality-select"\);', 
               lambda m: m.group(1) + "setupBulkFind();\n" + m.group(0), s, count=1)

p.write_text(s, encoding="utf-8")
PYEOF

  echo
  echo "── 2. Verify ──"
  if command -v node >/dev/null 2>&1; then
    if node --check src/app.js; then echo "  ✓ app.js parses"; else echo "  ✗ syntax error"; return 1; fi
  fi
  grep -q 'function populateBulkDropdown' src/app.js && echo "  ✓ bulk dropdown present" || echo "  ✗ missing"

  echo
  echo "── 3. Bump version to 0.3.1 ──"
  python3 - <<'PY'
import json, re, pathlib
for f in ("package.json", "src-tauri/tauri.conf.json"):
    p = pathlib.Path(f)
    d = json.loads(p.read_text())
    if d.get("version") != "0.3.1":
        d["version"] = "0.3.1"
        p.write_text(json.dumps(d, indent=2) + "\n")
        print(f"  ✓ {f} -> 0.3.1")
p = pathlib.Path("src-tauri/Cargo.toml")
s = p.read_text()
s2 = re.sub(r'^version = ".*"', 'version = "0.3.1"', s, flags=re.M)
if s2 != s: p.write_text(s2); print("  ✓ Cargo.toml -> 0.3.1")
PY

  echo
  echo "── 4. Commit, Tag, Push ──"
  git add -A
  git commit -m "feat: bulk mode total sizes per quality; bump to 0.3.1" || echo "  · nothing to commit"
  git tag -f v0.3.1
  git push origin main --tags
  echo
  echo "✓ v0.3.1 pushed. Release workflow is building installers."
  echo "  Watch: https://github.com/d3khan/d3khan_song_saver/actions"
  return 0
}
main "$@"
