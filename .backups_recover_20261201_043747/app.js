(function () {
  "use strict";

  const state = {
    isTauri: Boolean(window.__TAURI__ && window.__TAURI__.core),
    folder: null,
    selectedTracks: [],
    mode: "download",
    mediaMode: "audio",
    isBulkRunning: false,
    sizeCache: {},
    probeGen: 0,
  };

  let syncDeleteCountdown = null;
  let pendingDeletionFiles = [];
  let pendingDeletionStatePath = "";

  const $ = (id) => document.getElementById(id);

  function addLog(message, type = "info") {
    const list = $("log-lines");
    const empty = $("log-empty");
    if (empty) empty.hidden = true;
    if (!list) return;
    const time = new Date().toLocaleTimeString([], { hour12: false });
    const line = document.createElement("div");
    line.className = `log-line log-${type}`;
    let icon = "i";
    if (type === "error") icon = "×";
    if (type === "success") icon = "✓";
    if (type === "warn") icon = "!";
    line.innerHTML = `${time} ${icon} ${message}`;
    list.appendChild(line);
    const body = $("log-body");
    if (body) body.scrollTop = body.scrollHeight;
  }

  if (window.__TAURI__ && window.__TAURI__.event) {
    window.__TAURI__.event.listen("download-progress", (event) => {
      const { percent, status } = event.payload;
      const barFill = $("bar-fill");
      if (barFill) { barFill.style.width = `${percent}%`; barFill.classList.remove("is-indeterminate"); }
      const progressTitle = $("progress-title");
      if (progressTitle) progressTitle.textContent = status;
      if (status.includes("Waiting") || status.includes("Starting")) addLog(status, "info");
      if (status.includes("Retrying")) addLog(status, "warn");
      if (status.includes("Skipped") || status.includes("Tagging")) addLog(status, "info");
      if (status.includes("Finished") || status.includes("All done")) addLog(status, "success");
    });

    window.__TAURI__.event.listen("download-bytes", (event) => {
      const p = event.payload || {};
      const mb = (n) => ((Number(n) || 0) / 1048576).toFixed(1);
      const el = document.getElementById("progress-title");
      if (el) el.textContent = `${p.title || "Downloading"} — ${mb(p.downloaded)} / ${mb(p.total)} MB (${p.percent || 0}%)`;
    });

    window.__TAURI__.event.listen("download-error", (event) => addLog(event.payload.error, "error"));
    window.__TAURI__.event.listen("download-log", (event) => addLog(event.payload.message, "warn"));

    window.__TAURI__.event.listen("batch-paused", (event) => {
      const message = (event.payload && event.payload.message) || "YouTube is asking for verification.";
      const modal = document.getElementById("batch-pause-modal");
      const msgEl = document.getElementById("batch-pause-msg");
      if (msgEl) msgEl.textContent = message;
      if (modal) modal.style.display = "flex";
      addLog("⏸ Batch paused: " + message, "warn");
    });

    window.__TAURI__.event.listen("sync-deletion-prompt", (event) => {
      const { files, timeout_ms, state_path } = event.payload;
      pendingDeletionFiles = files;
      pendingDeletionStatePath = state_path;
      const modal = document.getElementById("sync-delete-modal");
      const msgEl = document.getElementById("sync-delete-msg");
      const timerEl = document.getElementById("sync-delete-timer");
      if (msgEl) msgEl.textContent = `${files.length} track(s) are no longer in the playlist. Delete them from your device?`;
      if (modal) modal.style.display = "flex";
      let seconds = Math.floor(timeout_ms / 1000);
      if (timerEl) timerEl.textContent = seconds;
      if (syncDeleteCountdown) clearInterval(syncDeleteCountdown);
      syncDeleteCountdown = setInterval(() => {
        seconds--;
        if (timerEl) timerEl.textContent = seconds;
        if (seconds <= 0) {
          clearInterval(syncDeleteCountdown);
          closeSyncDeleteModal();
          addLog("Sync: Kept old files (auto-dismissed).", "info");
        }
      }, 1000);
    });
  }

  function updateFolderUi(path) {
    const placeholder = $("folder-placeholder");
    const value = $("folder-value");
    if (placeholder && value) {
      placeholder.hidden = true;
      value.textContent = path;
      value.hidden = false;
    }
  }

  async function loadSettings() {
    if (!state.isTauri) return;
    try {
      const s = await window.__TAURI__.core.invoke("get_settings");
      if (s.outputDir) { state.folder = s.outputDir; updateFolderUi(s.outputDir); }
      if (s.mediaMode === "video") setMediaMode("video"); else setMediaMode("audio");
      if (typeof s.overwrite === "boolean") state.mode = s.overwrite ? "download" : "sync";
      const savedRadio = $(s.overwrite ? "mode-download" : "mode-sync");
      if (savedRadio) savedRadio.checked = true;
    } catch (e) {
      addLog("Could not load settings: " + e, "warn");
    }
  }

  async function persistSettings() {
    if (!state.isTauri) return;
    try {
      await window.__TAURI__.core.invoke("save_settings", {
        settings: { 
          source: "none", 
          outputDir: state.folder || null, 
          mediaMode: state.mediaMode, 
          quality: (document.getElementById("quality-select")?.value || ""), 
          overwrite: state.mode === "download" 
        },
      });
    } catch (e) { console.warn("save_settings failed", e); }
  }

  async function browseFolder() {
    if (!state.isTauri) return alert("Folder picker works only in the Tauri app.");
    try {
      const path = await window.__TAURI__.core.invoke("pick_folder");
      if (path) { state.folder = path; updateFolderUi(path); checkReady(); persistSettings(); }
    } catch (e) { addLog("Could not open folder picker: " + e, "error"); }
  }

  function isBulkMode() { return !$("panel-bulk").hidden; }

  function setupTabs() {
    const tabSingle = $("tab-single");
    const tabBulk = $("tab-bulk");
    const panelSingle = $("panel-single");
    const panelBulk = $("panel-bulk");
    const syncCard = $("mode-sync-card");
    if (!tabSingle || !tabBulk) return;

    tabSingle.addEventListener("click", () => {
      tabSingle.classList.add("is-active");
      tabBulk.classList.remove("is-active");
      panelSingle.hidden = false;
      panelBulk.hidden = true;
      if (syncCard) syncCard.style.display = "";
    });

    tabBulk.addEventListener("click", () => {
      tabBulk.classList.add("is-active");
      tabSingle.classList.remove("is-active");
      panelBulk.hidden = false;
      panelSingle.hidden = true;
      if (syncCard) syncCard.style.display = "none";
      const dl = $("mode-download");
      if (dl) dl.checked = true;
      setMode();
    });
  }

  async function resolveSingle(query) {
    const container = $("search-results");
    if (!container) return [];
    
    container.innerHTML = `<div style="padding: 16px;">Searching...</div>`;
    container.hidden = false;
    try {
      // yt-dlp natively handles both raw text queries and full URLs
      const isLink = /^(https?:\/\/|spotify:)/i.test(query);
      const payload = isLink ? query : `d3k:${state.mediaMode}:${query}`;
      const results = await window.__TAURI__.core.invoke("resolve_input", {
        input: payload, mode: state.mediaMode, limit: 20
      });
        
      if (!results || results.length === 0) {
        container.innerHTML = `<div style="padding: 16px;">No results found.</div>`;
        addLog("No results found.", "warn");
        return [];
      }
      addLog(`Found ${results.length} matches.`, "success");
      renderResults(results);
      if (results.length > 0) {
        window.populateQualityDropdown(results[0]);
      }
      return results;
    } catch (e) {
      container.innerHTML = `<div style="padding: 16px;">Search error: ${e}</div>`;
      addLog(`Search error: ${e}`, "error");
      return [];
    }
  }

  async function resolveBulk() {
    const textarea = $("urls-input");
    const container = $("search-results");
    if (!textarea || !container) return [];
    const links = Array.from(new Set(
      textarea.value.split("\n").map((l) => l.trim()).filter(Boolean)
    ));
    if (!links.length) return [];
    container.hidden = false;
    addLog("Resolving " + links.length + " link(s)...", "info");
    const all = [];
    const seen = new Set();
    let failed = 0;
    for (let i = 0; i < links.length; i++) {
      container.innerHTML = '<div style="padding:16px;">Resolving ' + (i + 1) + ' / ' + links.length + '…</div>';
      try {
        const r = await window.__TAURI__.core.invoke("resolve_input", {
          input: links[i], mode: state.mediaMode, limit: 20
        });
        if (Array.isArray(r) && r.length) {
          let added = 0;
          r.forEach((t) => {
            if (t && t.id && !seen.has(t.id)) { seen.add(t.id); all.push(t); added++; }
          });
          addLog("Link " + (i + 1) + ": " + added + " track(s)", "success");
        } else {
          failed++;
          addLog("Link " + (i + 1) + " returned nothing: " + links[i], "warn");
        }
      } catch (e) {
        failed++;
        addLog("Link " + (i + 1) + " failed: " + e, "error");
      }
    }
    if (!all.length) {
      container.innerHTML = '<div style="padding:16px;">No results found for any link.</div>';
      addLog("No tracks resolved from " + links.length + " link(s).", "warn");
      return [];
    }
    addLog("Resolved " + all.length + " track(s) from " + (links.length - failed) +
           " / " + links.length + " link(s).", "success");
    renderResults(all);
    state.selectedTracks = all;
    checkReady();
    await populateBulkDropdown(all);
    return all;
  }



  function ensureTotalEl() {
    let el = document.getElementById("quality-total");
    if (el) return el;
    const sel = document.getElementById("quality-select");
    if (!sel || !sel.parentElement) return null;
    el = document.createElement("p");
    el.id = "quality-total";
    el.className = "field-note";
    sel.parentElement.appendChild(el);
    return el;
  }

  function setTotalText(t) {
    const el = ensureTotalEl();
    if (el) { el.hidden = false; el.textContent = t; }
  }

  function pickRow(rows, mode, value) {
    const list = (rows || []).filter((q) => mode === "audio" ? q.type === "audio" : q.type === "video");
    if (!list.length) return null;
    const n = parseInt(value, 10);
    if (!isNaN(n)) {
      const key = mode === "audio" ? "abr" : "height";
      const exact = list.find((q) => q[key] === n);
      if (exact) return exact;
      const lower = list.filter((q) => q[key] <= n).sort((a, b) => b[key] - a[key])[0];
      if (lower) return lower;
    }
    return list.slice().sort((a, b) => (mode === "audio" ? (b.abr - a.abr) : (b.height - a.height)))[0];
  }

  function updateTotal() {
    const el = ensureTotalEl();
    if (!el) return;
    const tracks = state.selectedTracks || [];
    if (!tracks.length) { el.textContent = ""; el.hidden = true; return; }
    el.hidden = false;
    const sel = document.getElementById("quality-select");
    const val = sel ? sel.value : "";
    const mode = state.mediaMode;
    let bytes = 0, unknown = 0, est = false;
    tracks.forEach((t) => {
      const rows = state.sizeCache[t.id];
      if (!rows) { unknown++; return; }
      const row = pickRow(rows, mode, val);
      if (!row || !row.size_bytes) { unknown++; return; }
      bytes += Number(row.size_bytes) || 0;
      if (row.size_kind === "estimate") est = true;
    });
    const mb = (bytes / 1048576).toFixed(1);
    const label = mode === "video" ? (val ? val + "p" : "best") : (val ? val + " kbps" : "best");
    let txt = tracks.length + " track" + (tracks.length > 1 ? "s" : "") + " · " +
              (est ? "≈ " : "") + mb + " MB total at " + label;
    if (unknown) txt += " · " + unknown + " unpriced";
    el.textContent = txt;
  }

  async function probeAll(tracks) {
    const gen = ++state.probeGen;
    const list = (tracks || []).filter((t) => t && t.id);
    for (let i = 0; i < list.length; i++) {
      if (gen !== state.probeGen) return;
      const t = list[i];
      if (state.sizeCache[t.id]) continue;
      setTotalText("Pricing " + (i + 1) + " / " + list.length + "…");
      try {
        const r = await window.__TAURI__.core.invoke("probe_size", { url: t.id, quality: "best" });
        state.sizeCache[t.id] = (r && r.qualities) || [];
      } catch (e) {
        state.sizeCache[t.id] = [];
        addLog("Size probe failed for " + (t.title || t.id), "warn");
      }
    }
    if (gen === state.probeGen) updateTotal();
  }

  function ensureTotalEl() {
    let el = document.getElementById("quality-total");
    if (el) return el;
    const sel = document.getElementById("quality-select");
    if (!sel || !sel.parentElement) return null;
    el = document.createElement("p");
    el.id = "quality-total";
    el.className = "field-note";
    sel.parentElement.appendChild(el);
    return el;
  }

  function setTotalText(t) {
    const el = ensureTotalEl();
    if (el) { el.hidden = false; el.textContent = t; }
  }

  function pickRow(rows, mode, value) {
    const list = (rows || []).filter((q) => mode === "audio" ? q.type === "audio" : q.type === "video");
    if (!list.length) return null;
    const n = parseInt(value, 10);
    if (!isNaN(n)) {
      const key = mode === "audio" ? "abr" : "height";
      const exact = list.find((q) => q[key] === n);
      if (exact) return exact;
      const lower = list.filter((q) => q[key] <= n).sort((a, b) => b[key] - a[key])[0];
      if (lower) return lower;
    }
    return list.slice().sort((a, b) => (mode === "audio" ? (b.abr - a.abr) : (b.height - a.height)))[0];
  }

  function updateTotal() {
    const el = ensureTotalEl();
    if (!el) return;
    const tracks = state.selectedTracks || [];
    if (!tracks.length) { el.textContent = ""; el.hidden = true; return; }
    el.hidden = false;
    const sel = document.getElementById("quality-select");
    const val = sel ? sel.value : "";
    const mode = state.mediaMode;
    let bytes = 0, unknown = 0, est = false;
    tracks.forEach((t) => {
      const row = pickRow(state.sizeCache[t.id], mode, val);
      if (!row || !row.size_bytes) { unknown++; return; }
      bytes += Number(row.size_bytes) || 0;
      if (row.size_kind === "estimate") est = true;
    });
    const mb = (bytes / 1048576).toFixed(1);
    const label = mode === "video" ? (val ? val + "p" : "best") : (val ? val + " kbps" : "best");
    let txt = tracks.length + " track" + (tracks.length > 1 ? "s" : "") + " · " +
              (est ? "≈ " : "") + mb + " MB total at " + label;
    if (unknown) txt += " · " + unknown + " unpriced";
    el.textContent = txt;
  }

  async function probeAll(tracks) {
    const gen = ++state.probeGen;
    const list = (tracks || []).filter((t) => t && t.id);
    for (let i = 0; i < list.length; i++) {
      if (gen !== state.probeGen) return;
      const t = list[i];
      if (state.sizeCache[t.id]) continue;
      setTotalText("Pricing " + (i + 1) + " / " + list.length + "…");
      try {
        const r = await window.__TAURI__.core.invoke("probe_size", { url: t.id, quality: "best" });
        state.sizeCache[t.id] = (r && r.qualities) || [];
      } catch (e) {
        state.sizeCache[t.id] = [];
        addLog("Size probe failed for " + (t.title || t.id), "warn");
      }
    }
    if (gen === state.probeGen) updateTotal();
  }

  function collectTiers(tracks, mode) {
    const tiers = new Map();
    (tracks || []).forEach((t) => {
      const rows = (state.sizeCache[t.id] || []).filter((q) =>
        mode === "audio" ? q.type === "audio" : q.type === "video");
      rows.forEach((q) => {
        const key = mode === "audio" ? q.abr : q.height;
        if (key != null && !tiers.has(key)) tiers.set(key, q);
      });
    });
    return Array.from(tiers.values()).sort((a, b) =>
      mode === "audio" ? (b.abr - a.abr) : (b.height - a.height));
  }

  function sumTier(tracks, mode, tier) {
    const val = String(mode === "audio" ? tier.abr : tier.height);
    let bytes = 0, unknown = 0, est = false;
    (tracks || []).forEach((t) => {
      const row = pickRow(state.sizeCache[t.id], mode, val);
      if (!row || !row.size_bytes) { unknown++; return; }
      bytes += Number(row.size_bytes) || 0;
      if (row.size_kind === "estimate") est = true;
    });
    return { bytes: bytes, unknown: unknown, est: est };
  }

  async function populateBulkDropdown(tracks) {
    const sel = document.getElementById("quality-select");
    if (!sel) return;
    const box = sel.parentElement;
    if (box) box.style.display = "";
    sel.innerHTML = '<option value="">Checking sizes...</option>';
    sel.disabled = true;
    await probeAll(tracks);
    const mode = state.mediaMode;
    const tiers = collectTiers(tracks, mode);
    sel.innerHTML = '<option value="">Select quality...</option>';
    if (!tiers.length) {
      const o = document.createElement("option");
      o.value = "best";
      o.textContent = (mode === "video" ? "Best available video" : "Best available audio") + " · size unknown";
      sel.appendChild(o);
    } else {
      tiers.forEach((q) => {
        const o = document.createElement("option");
        const sm = sumTier(tracks, mode, q);
        const mb = sm.bytes ? (sm.bytes / 1048576).toFixed(1) + " MB" : "size unknown";
        const sizeTxt = sm.bytes ? (sm.est ? "≈ " + mb : mb) : mb;
        const suffix = sm.unknown ? " · " + sm.unknown + " unpriced" : "";
        const count = " (" + tracks.length + " tracks)";
        if (mode === "audio") {
          o.value = String(q.abr || "best");
          o.textContent = (q.abr || "?") + " kbps · " + (q.acodec || q.ext || "codec unknown") +
            " · " + sizeTxt + " total" + count + suffix;
        } else {
          o.value = String(q.height);
          o.textContent = (q.height || "?") + "p · " + (q.vcodec || "codec unknown") +
            " · " + sizeTxt + " total" + count + suffix;
        }
        sel.appendChild(o);
      });
    }
    sel.disabled = false;
    sel.addEventListener("change", checkReady);
    sel.addEventListener("change", updateTotal);
    checkReady();
    updateTotal();
  }

  function setupBulkFind() {
    const actions = document.querySelector(".actions");
    if (!actions || document.getElementById("bulk-find-btn")) return;
    const startBtn = document.getElementById("start-btn");
    const btn = document.createElement("button");
    btn.type = "button";
    btn.id = "bulk-find-btn";
    btn.className = "btn secondary";
    btn.textContent = "Find links";
    btn.title = "Resolve every link, price all tracks, and show totals per quality";
    if (startBtn) actions.insertBefore(btn, startBtn); else actions.appendChild(btn);
    btn.addEventListener("click", () => { if (isBulkMode()) triggerSearch(); });
    const sync = () => { btn.hidden = !isBulkMode(); };
    document.getElementById("tab-single")?.addEventListener("click", sync);
    document.getElementById("tab-bulk")?.addEventListener("click", sync);
    document.addEventListener("click", () => setTimeout(sync, 0), true);
    sync();
  }

  async function triggerSearch() {
    if (!state.isTauri) return alert("Search requires the Tauri app.");
    state.selectedTracks = [];
    checkReady();
    if (isBulkMode()) { await resolveBulk(); return; }
    const input = $("url-input");
    if (!input) return;
    const query = input.value.trim();
    if (!query) return;
    addLog(`Searching: "${query}"...`, "info");
    await resolveSingle(query);
  }

  function renderResults(results) {
    const container = $("search-results");
    if (!container) return;
    container.innerHTML = "";

    const bulk = isBulkMode();
    const isPlaylistSet = results.length > 0 && results.some((r) => Boolean(r.folderName || r.folder_name));

    results.forEach((track) => {
      const item = document.createElement("div");
      item.className = "search-result-item";
      item.style.cssText = "display:flex;align-items:center;gap:12px;padding:10px 12px;cursor:pointer;border-bottom:1px solid var(--border);";

      const imgSrc = track.coverUrl || "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='48' height='48' viewBox='0 0 24 24' fill='none' stroke='%23666' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M9 18V5l12-2v13'%3E%3C/path%3E%3Ccircle cx='6' cy='18' r='3'%3E%3C/circle%3E%3Ccircle cx='18' cy='16' r='3'%3E%3C/circle%3E%3C/svg%3E";

      const dur = track.durationMs ? `${Math.floor(track.durationMs / 60000)}:${String(Math.floor((track.durationMs % 60000) / 1000)).padStart(2, "0")}` : "";
      const metaParts = [track.artist];
      if (track.year) metaParts.push(track.year);
      if (dur) metaParts.push(dur);
      const metaStr = metaParts.filter(Boolean).join(" • ");

      item.innerHTML = `
        <img src="${imgSrc}" alt="" style="width:48px;height:48px;border-radius:8px;object-fit:cover;flex-shrink:0;">
        <div style="min-width:0;flex:1;">
          <div style="font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${track.title}</div>
          <div style="color:var(--text-dim);font-size:12px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${metaStr}</div>
        </div>
      `;

      item.addEventListener("click", () => {
        Array.from(container.children).forEach((c) => { c.style.background = "transparent"; c.style.borderLeft = "none"; });
        item.style.background = "var(--surface-3)";
        item.style.borderLeft = "3px solid var(--accent)";
        if (bulk || isPlaylistSet) state.selectedTracks = results; else state.selectedTracks = [track];
        const input = $("url-input");
        if (input) input.value = `${track.title} - ${track.artist}`;
        addLog(`Selected: ${track.title}`, "success");
        
        if (bulk) {
        populateBulkDropdown(state.selectedTracks);
        } else {
        window.populateQualityDropdown(state.selectedTracks[0]);
        }
        checkReady();
      });

      container.appendChild(item);
    });

    if (bulk || isPlaylistSet) {
      state.selectedTracks = results;
      addLog(`Selected all ${results.length} tracks for download.`, "success");
      checkReady();
    } else if (results.length === 1) {
      state.selectedTracks = results;
      checkReady();
    } else {
      addLog(`Found ${results.length} matches — click one to select it.`, "info");
    }

    container.hidden = false;
  }

  function hideResults() {
    const container = $("search-results");
    if (container) container.hidden = true;
  }

  function setMode() {
    const isSync = $("mode-sync")?.checked;
    state.mode = isSync ? "sync" : "download";
    const textEl = $("what-happens-text");
    const startBtn = $("start-btn");
    if (textEl) {
      if (isSync) {
        textEl.textContent = "Compares local files, skips existing tracks, downloads new ones.";
        if (startBtn) startBtn.textContent = "Start sync";
      } else {
        textEl.textContent = "Overwrites existing files and downloads every selected track.";
        if (startBtn) startBtn.textContent = "Start download";
      }
    }
    checkReady();
    persistSettings();
  }

  function setMediaMode(mode) {
    state.mediaMode = mode === "video" ? "video" : "audio";
    document.querySelectorAll("[data-media-mode]").forEach((btn) => {
      btn.classList.toggle("is-active", btn.dataset.mediaMode === state.mediaMode);
    });

    const qualityLabel = document.getElementById("quality-label");
    if (qualityLabel) {
      qualityLabel.textContent = state.mediaMode === "video" ? "Video quality" : "Audio quality";
    }

    const qualityField = document.getElementById("quality-select")?.parentElement;
    if (qualityField) {
      if (state.selectedTracks.length > 0) {
        qualityField.style.display = "";
      } else {
        qualityField.style.display = "none";
      }
    }

    if (state.selectedTracks.length > 1) {
      populateBulkDropdown(state.selectedTracks);
    } else if (state.selectedTracks.length > 0) {
      window.populateQualityDropdown(state.selectedTracks[0]);
    }
    
    persistSettings();
    const q = document.getElementById('url-input');
    if (q && q.value.trim() && !/^(https?:\/\/|spotify:)/i.test(q.value.trim())
        && !document.getElementById('search-results').hidden) { triggerSearch(); }
  }

  function checkReady() {
    const startBtn = $("start-btn");
    const sel = document.getElementById("quality-select");
    if (!startBtn) return;
    startBtn.disabled = !(state.folder && state.selectedTracks.length > 0);
  }

  async function startJob() {
    if (!state.folder) return addLog("Choose an output folder first.", "error");

    if (state.selectedTracks.length === 0) {
      if (isBulkMode()) { await resolveBulk(); } 
      else {
        const input = $("url-input");
        const query = input ? input.value.trim() : "";
        if (!query) return addLog("Search for and pick a song first.", "error");
        await resolveSingle(query);
      }
    }

    if (state.selectedTracks.length === 0) return addLog("Search for and pick a song first.", "error");
    
    const selectedQuality = document.getElementById("quality-select")?.value || "best";
    const btn = $("start-btn");
    if (btn) { btn.disabled = true; btn.textContent = "Processing..."; }
    /* __cancelShow */ const cBtn = $("cancel-btn");
    if (cBtn) { cBtn.hidden = false; cBtn.disabled = false; }

    const pill = $("status-pill");
    const pillText = $("status-text");
    if (pill && pillText) { pill.dataset.status = "running"; pillText.textContent = "Running"; }

    const bar = $("progress-bar");
    const barFill = $("bar-fill");
    if (bar && barFill) { bar.classList.remove("is-empty"); barFill.style.width = "0%"; }

    addLog(`Starting download for ${state.selectedTracks.length} track(s) [${state.mode} / ${state.mediaMode}]...`, "info");

    try {
      await window.__TAURI__.core.invoke("download_track", {
        tracks: state.selectedTracks,
        outputDir: state.folder,
        mode: state.mode,
        mediaMode: state.mediaMode,
        quality: selectedQuality
      });
      if (pill && pillText) { pill.dataset.status = "done"; pillText.textContent = "Done"; }
    } catch (e) {
      addLog("Download failed: " + e, "error");
      if (pill && pillText) { pill.dataset.status = "error"; pillText.textContent = "Error"; }
    } finally {
      if (btn) { btn.disabled = false; setMode(); }
      const cBtn2 = $("cancel-btn"); if (cBtn2) { cBtn2.hidden = true; cBtn2.disabled = false; }
    }
  }

  function closeSyncDeleteModal() {
    const modal = document.getElementById("sync-delete-modal");
    if (modal) modal.style.display = "none";
    if (syncDeleteCountdown) { clearInterval(syncDeleteCountdown); syncDeleteCountdown = null; }
    pendingDeletionFiles = [];
    pendingDeletionStatePath = "";
  }

  function sizeLabel(q) {
    const b = Number(q && q.size_bytes) || 0;
    if (!b) return "size unknown";
    const mb = (b / 1048576).toFixed(1) + " MB";
    return (q && q.size_kind === "estimate") ? "≈ " + mb : mb;
  }
  async function populateQualityDropdown(track) {
    const sel = document.getElementById("quality-select");
    if (!sel) return;
    const box = sel.parentElement;
    if (!track) { 
      if (box) box.style.display = "none"; 
      return; 
    }
    if (box) box.style.display = "";

    sel.innerHTML = '<option value="">Checking sizes...</option>';
    sel.disabled = true;
    
    try {
      // Tauri command routes this to searcher.py --formats
      const r = await window.__TAURI__.core.invoke("probe_size", { url: track.id, quality: "best" });
      const qs = (r && r.qualities) || [];
      
      sel.innerHTML = '<option value="">Select quality...</option>';
      
      const filteredQs = qs.filter(q => {
        if (state.mediaMode === "audio") {
          return q.type === "audio" || (!q.height && (q.vcodec === "none" || !q.vcodec));
        }
        return q.type === "video" || (q.height > 0);
      });

      if (!filteredQs.length) {
        const o = document.createElement("option");
        o.value = "best"; 
        o.textContent = (state.mediaMode === "video" ? "Best available video" : "Best available audio") + " · size unknown";
        sel.appendChild(o);
      } else {
        filteredQs.forEach((q) => {
          const o = document.createElement("option");
          const mb = sizeLabel(q);
          
          if (state.mediaMode === "audio") {
            o.value = String(q.abr || "best");
            o.textContent = `${q.abr || '?'} kbps · ${q.acodec || q.ext || 'codec unknown'} · ${mb}`;
          } else {
            o.value = String(q.height);
            o.textContent = `${q.height || '?'}p${q.fps > 30 ? q.fps : ''} · ${q.vcodec || 'codec unknown'} · ${mb}`;
          }
          sel.appendChild(o);
        });
      }
    } catch (e) {
      console.warn("probe_size failed:", e);
      sel.innerHTML = '<option value="best">Best available · size unknown</option>';
      addLog("Size probe failed — sizes and codecs unavailable: " + e, "warn");
    }
    
    /* __autoPick */ const firstReal = Array.from(sel.options).find(o => o.value);
    if (firstReal) sel.value = firstReal.value;
    sel.disabled = false;
    sel.addEventListener("change", checkReady);
    sel.addEventListener("change", updateTotal);
    checkReady();
    updateTotal();
    if (state.selectedTracks.length > 1) probeAll(state.selectedTracks);
  }
  async function cancelJob() {
    const btn = $("cancel-btn");
    if (btn) btn.disabled = true;
    addLog("Cancel requested…", "warn");
    let stopped = false;
    for (const cmd of ["cancel_batch", "cancel_download", "stop_batch"]) {
      try { await window.__TAURI__.core.invoke(cmd); stopped = true; break; } catch (e) { /* try next */ }
    }
    if (!stopped) addLog("No backend cancel command — the current file may finish.", "warn");
    const pill = $("status-pill"), pillText = $("status-text");
    if (pill && pillText) { pill.dataset.status = "cancelled"; pillText.textContent = "Cancelled"; }
    if (btn) { btn.hidden = true; btn.disabled = false; }
    const start = $("start-btn");
    if (start) start.disabled = false;
    setMode();
  }

  function wireUtilityControls() {
    const logBlock = document.getElementById("log-block");
    const collapseBtn = document.getElementById("log-collapse-btn");
    if (collapseBtn && logBlock) {
      collapseBtn.addEventListener("click", () => {
        const collapsed = logBlock.classList.toggle("is-collapsed");
        collapseBtn.textContent = collapsed ? "Expand" : "Collapse";
        collapseBtn.setAttribute("aria-expanded", String(!collapsed));
      });
    }
    const clearBtn = document.getElementById("log-clear-btn");
    if (clearBtn) {
      clearBtn.addEventListener("click", () => {
        const list = $("log-lines");
        if (list) list.innerHTML = "";
        const empty = $("log-empty");
        if (empty) empty.hidden = false;
      });
    }
    const cancelBtn = document.getElementById("cancel-btn");
    if (cancelBtn) cancelBtn.addEventListener("click", cancelJob);
  }

  window.populateQualityDropdown = populateQualityDropdown;

  document.addEventListener("DOMContentLoaded", () => {
    $("browse-btn")?.addEventListener("click", browseFolder);
    $("start-btn")?.addEventListener("click", startJob);
    $("find-btn")?.addEventListener("click", triggerSearch);

    $("url-input")?.addEventListener("keypress", (e) => { if (e.key === "Enter") triggerSearch(); });
    $("mode-download")?.addEventListener("change", setMode);
    $("mode-sync")?.addEventListener("change", setMode);

    document.querySelectorAll("[data-media-mode]").forEach((btn) => {
      btn.addEventListener("click", () => setMediaMode(btn.dataset.mediaMode));
    });

    setupTabs();
    setMode();
    loadSettings();
    wireUtilityControls();

    document.addEventListener("click", (e) => {
      const input = $("url-input");
      const results = $("search-results");
      const findBtn = $("find-btn");
      if (input && results && findBtn && !input.contains(e.target) && !results.contains(e.target) && !findBtn.contains(e.target)) {
        hideResults();
      }
    });

    document.getElementById("batch-resume-btn")?.addEventListener("click", async () => {
      const modal = document.getElementById("batch-pause-modal");
      if (modal) modal.style.display = "none";
      try { await window.__TAURI__.core.invoke("resume_batch"); addLog("Resuming batch…", "info"); }
      catch (e) { addLog("Could not resume batch: " + e, "error"); }
    });

    document.getElementById("sync-delete-cancel-btn")?.addEventListener("click", () => {
      closeSyncDeleteModal();
      addLog("Sync: Kept old files.", "info");
    });

    document.getElementById("sync-delete-confirm-btn")?.addEventListener("click", async () => {
      if (pendingDeletionFiles.length === 0) return;
      try {
        await window.__TAURI__.core.invoke("delete_orphaned_files", { files: pendingDeletionFiles, statePath: pendingDeletionStatePath });
        addLog(`Sync: Deleted ${pendingDeletionFiles.length} old file(s).`, "success");
      } catch (e) { addLog("Sync deletion failed: " + e, "error"); }
      closeSyncDeleteModal();
    });
    
    setupBulkFind();
    const sel = document.getElementById("quality-select");
    if (sel && sel.parentElement) sel.parentElement.style.display = "none";
  });
})();
