// ==UserScript==
// @name         InstagramDash1440p
// @namespace    com.instagramreverb.dash1440p
// @version      3.2.0
// @description  Forces Instagram web Reels/feed video to 1440p (fallback: highest-bitrate 1080p, never 720p when better exists), plus a Lowest/Data-Saver mode for weak networks. Selection rules mirror the iOS tweak (InstagramDash1440p.mm).
// @author       InstagramReverb
// @match        https://www.instagram.com/*
// @match        https://instagram.com/*
// @grant        GM_setValue
// @grant        GM_getValue
// @grant        GM_registerMenuCommand
// @grant        unsafeWindow
// @run-at       document-start
// ==/UserScript==

(function () {
    'use strict';

    // ============================================================================
    // Page realm access
    // With any @grant, Tampermonkey/Violentmonkey run this script in a sandbox: patching `window` there only
    // patches the sandbox, and Instagram's own code never sees the hooks (the v2 "broken" behaviour).
    // All interception therefore targets the PAGE's globals via unsafeWindow.
    // ============================================================================
    const W = (typeof unsafeWindow !== 'undefined' && unsafeWindow) ? unsafeWindow : window;

    // Firefox content-script sandboxes need exportFunction for page-callable functions; elsewhere a no-op.
    function exportFn(fn) {
        try {
            if (typeof exportFunction === 'function') return exportFunction(fn, W);
        } catch (e) {}
        return fn;
    }

    // ============================================================================
    // Modes — mirror InstagramDash1440pMode in InstagramDash1440p.h
    // ============================================================================
    const MODE_MAX_RESOLUTION = 0; // 1440p priority, highest-bitrate 1080p fallback, no 720p
    const MODE_CAP_1080P      = 1; // best <= 1080p, no 720p when 1080p exists (web has no cellular spoof)
    const MODE_LOWEST         = 2; // data saver: lock to the LOWEST rendition (web analog of iOS Cellular-Low-Start, for weak networks)
    const MODE_DISABLED       = 3; // untouched: Instagram's native ABR

    const MODE_NAMES = {
        [MODE_MAX_RESOLUTION]: 'Max Resolution (1440p / 1080p, No 720p)',
        [MODE_CAP_1080P]:      '1080p Cap (No 720p)',
        [MODE_LOWEST]:         'Lowest (Data Saver)',
        [MODE_DISABLED]:       'Disabled (Instagram Default)',
    };

    // Bumped to v4: value 2 changed meaning (was Disabled, now Lowest/Data-Saver), so old stored modes aren't misread.
    const STORAGE_KEY = 'InstagramDash1440p_mode_v4';
    const HUD_POS_KEY = 'InstagramDash1440p_hud_pos';

    function getStoredValue(key, defaultVal) {
        if (typeof GM_getValue === 'function') {
            try { return GM_getValue(key, defaultVal); } catch (e) {}
        }
        try {
            const v = localStorage.getItem(key);
            return v !== null ? JSON.parse(v) : defaultVal;
        } catch (e) {
            return defaultVal;
        }
    }

    function setStoredValue(key, val) {
        if (typeof GM_setValue === 'function') {
            try { GM_setValue(key, val); } catch (e) {}
        }
        try { localStorage.setItem(key, JSON.stringify(val)); } catch (e) {}
    }

    // ============================================================================
    // State & telemetry
    // ============================================================================
    let g_mode = parseInt(getStoredValue(STORAGE_KEY, MODE_MAX_RESOLUTION), 10);
    if (isNaN(g_mode) || g_mode < 0 || g_mode > 3) g_mode = MODE_MAX_RESOLUTION;

    let g_isActual1440p     = false;
    let g_currentQuality    = '—';
    let g_currentResolution = '';

    function isEnabled() { return g_mode !== MODE_DISABLED; }

    function setMode(mode) {
        g_mode = mode;
        setStoredValue(STORAGE_KEY, mode);
        notifyStateDidChange();
        updateBadge();
        console.log(`[InstagramDash1440p] Mode set to: ${MODE_NAMES[mode]} (applies to videos loaded from now on)`);
    }

    function cycleMode() {
        const next = (g_mode + 1) % 4;
        setMode(next);
        return next;
    }

    function notifyStateDidChange() {
        try {
            const Ev = W.CustomEvent || CustomEvent;
            W.dispatchEvent(new Ev('InstagramDash1440pStateDidChange', {
                detail: {
                    mode: g_mode,
                    enabled: isEnabled(),
                    isActual1440p: g_isActual1440p,
                    quality: g_currentQuality,
                    resolution: g_currentResolution,
                },
            }));
        } catch (e) {}
    }

    // ============================================================================
    // Representation classification — same thresholds as IsRepresentation1440p/1080p in the .mm
    // ============================================================================
    const KNOWN_1440P_REP_IDS = ['1539525017490074', '968238693007748'];

    function is1440pRep(w, h, id, label) {
        const minDim = Math.min(w, h), maxDim = Math.max(w, h), px = w * h;
        if (minDim >= 1200 || maxDim >= 2200 || px >= 2700000) return true;
        const s = (String(id || '') + ' ' + String(label || '')).toLowerCase();
        return KNOWN_1440P_REP_IDS.some(k => s.includes(k)) || s.includes('1440') || s.includes('2k');
    }

    function is1080pRep(w, h, id, label) {
        if (is1440pRep(w, h, id, label)) return false;
        const minDim = Math.min(w, h), maxDim = Math.max(w, h), px = w * h;
        if (minDim >= 960 || maxDim >= 1700 || px >= 1600000) return true;
        return (String(id || '') + ' ' + String(label || '')).toLowerCase().includes('1080');
    }

    // Never force a rendition this browser can't decode (uses the ORIGINAL isTypeSupported, never overridden).
    const origIsTypeSupported = (W.MediaSource && typeof W.MediaSource.isTypeSupported === 'function')
        ? W.MediaSource.isTypeSupported.bind(W.MediaSource) : null;
    const g_canPlayCache = new Map();

    function canPlay(mime, codecs) {
        if (!origIsTypeSupported || !codecs) return true;
        const type = `${mime || 'video/mp4'}; codecs="${codecs}"`;
        if (!g_canPlayCache.has(type)) {
            let ok = true;
            try { ok = !!origIsTypeSupported(type); } catch (e) { ok = true; }
            g_canPlayCache.set(type, ok);
        }
        return g_canPlayCache.get(type);
    }

    // ============================================================================
    // Target selection — same pools and priority as SelectTargetRepresentation_impl in the .mm
    // reps: [{ width, height, bandwidth, id, label, codecs, mime, ... }]
    // ============================================================================
    function selectTargetRepresentation(reps) {
        if (!reps || !reps.length) return null;
        if (reps.length === 1) return reps[0];

        let pool = reps.filter(r => canPlay(r.mime, r.codecs));
        if (!pool.length) pool = reps;

        let rep1440p = null, bw1440 = -1;
        let rep1080p = null, bw1080 = -1;
        let repUnder = null, pxUnder = -1, bwUnder = -1;
        let repHigh  = null, pxHigh  = -1, bwHigh  = -1;
        let repLow   = null, pxLow   = Infinity, bwLow = Infinity;

        for (const r of pool) {
            const w = r.width || 0, h = r.height || 0, bw = r.bandwidth || 0, px = w * h;
            const is1440 = is1440pRep(w, h, r.id, r.label);
            const is1080 = !is1440 && is1080pRep(w, h, r.id, r.label);

            if (is1440 && (!rep1440p || bw > bw1440)) { rep1440p = r; bw1440 = bw; }
            if (is1080 && (!rep1080p || bw > bw1080)) { rep1080p = r; bw1080 = bw; }
            if (!is1440 && (px > pxUnder || (px === pxUnder && bw > bwUnder))) { repUnder = r; pxUnder = px; bwUnder = bw; }
            if (px > pxHigh || (px === pxHigh && bw > bwHigh)) { repHigh = r; pxHigh = px; bwHigh = bw; }
            if (px > 0 && (px < pxLow || (px === pxLow && bw < bwLow))) { repLow = r; pxLow = px; bwLow = bw; }
        }

        if (g_mode === MODE_LOWEST)   return repLow || pool[0];               // data saver: smallest rendition
        if (g_mode === MODE_CAP_1080P) return rep1080p || repUnder || rep1440p || pool[0];
        return rep1440p || rep1080p || repUnder || repHigh || pool[0];
    }

    // ============================================================================
    // DASH MPD pruning (DOMParser-based: keeps all structure, removes only the non-chosen video
    // Representations per AdaptationSet). Memoized per manifest so repeated parses cost nothing.
    // ============================================================================
    const g_pruneCache = new Map(); // xml -> { mode, out }
    const PRUNE_CACHE_MAX = 64;

    function looksLikeMpd(text) {
        return typeof text === 'string' && text.indexOf('<Representation') !== -1 &&
               /^\s*(<\?xml|<MPD)/i.test(text.slice(0, 256));
    }

    function pruneManifestXml(xml) {
        if (!isEnabled() || typeof xml !== 'string' || xml.indexOf('<Representation') === -1) return xml;
        const hit = g_pruneCache.get(xml);
        if (hit && hit.mode === g_mode) return hit.out;
        const out = pruneManifestXmlUncached(xml);
        if (g_pruneCache.size >= PRUNE_CACHE_MAX) g_pruneCache.delete(g_pruneCache.keys().next().value);
        g_pruneCache.set(xml, { mode: g_mode, out });
        return out;
    }

    function pruneManifestXmlUncached(xml) {
        try {
            const doc = new DOMParser().parseFromString(xml, 'application/xml');
            if (doc.getElementsByTagName('parsererror').length) return xml;

            const all = (parent, tag) => {
                const ns = parent.getElementsByTagNameNS ? parent.getElementsByTagNameNS('*', tag) : null;
                return Array.from(ns && ns.length ? ns : parent.getElementsByTagName(tag));
            };

            let modified = false;
            for (const adapt of all(doc, 'AdaptationSet')) {
                const setMime     = (adapt.getAttribute('mimeType') || '').toLowerCase();
                const contentType = (adapt.getAttribute('contentType') || '').toLowerCase();
                if (contentType === 'audio' || setMime.includes('audio')) continue;

                const reps = [];
                for (const el of all(adapt, 'Representation')) {
                    const mime   = (el.getAttribute('mimeType') || setMime || 'video/mp4').toLowerCase();
                    const codecs = el.getAttribute('codecs') || adapt.getAttribute('codecs') || '';
                    const id     = el.getAttribute('id') || '';
                    if (mime.includes('audio') || el.hasAttribute('audioSamplingRate') ||
                        codecs.includes('mp4a') || /a$/.test(id)) continue;

                    const width  = parseInt(el.getAttribute('width')  || adapt.getAttribute('width')  || '0', 10) || 0;
                    const height = parseInt(el.getAttribute('height') || adapt.getAttribute('height') || '0', 10) || 0;
                    if (!(width > 0 || height > 0 || mime.includes('video'))) continue;

                    reps.push({
                        element: el, width, height, id, codecs, mime,
                        bandwidth: parseInt(el.getAttribute('bandwidth') || '0', 10) || 0,
                        label: el.getAttribute('FBQualityLabel') || el.getAttribute('encodingTag') ||
                               el.getAttribute('FBEncodingTag') || '',
                    });
                }
                if (reps.length <= 1) continue;

                const chosen = selectTargetRepresentation(reps);
                if (!chosen) continue;

                for (const r of reps) {
                    if (r !== chosen && r.element.parentNode) {
                        r.element.parentNode.removeChild(r.element);
                        modified = true;
                    }
                }
                if (chosen.width > 0) adapt.setAttribute('maxWidth', String(chosen.width));
                if (chosen.height > 0) adapt.setAttribute('maxHeight', String(chosen.height));
            }

            return modified ? new XMLSerializer().serializeToString(doc) : xml;
        } catch (e) {
            console.error('[InstagramDash1440p] MPD prune error:', e);
            return xml;
        }
    }

    // Progressive video list (Stories + the Reels fallback path). Hard-lock it to the chosen rendition —
    // same philosophy as the DASH manifest pruning above — so the player CANNOT fall back to a lower one.
    // In Max mode the chosen rep is the highest available, giving guaranteed-max Stories. Keeps the array
    // in place (length 1). Note: this removes the lower-res fallbacks; all URLs come from the same fresh
    // response, so the top one is normally valid.
    function pruneVideoVersions(list) {
        const cands = list.map(v => ({
            ref: v, width: +(v && v.width) || 0, height: +(v && v.height) || 0,
            bandwidth: 0, id: (v && v.id) || '', label: '', codecs: '', mime: 'video/mp4',
        }));
        const chosen = selectTargetRepresentation(cands);
        if (!chosen) return;
        if (list.length > 1) list.splice(0, list.length, chosen.ref);
    }

    // Walks an already-parsed object in place. Never re-serializes JSON (no big-integer ID damage).
    function pruneObjectManifests(obj) {
        if (!obj || typeof obj !== 'object' || !isEnabled()) return obj;
        try {
            if (Array.isArray(obj)) {
                for (let i = 0; i < obj.length; i++) pruneObjectManifests(obj[i]);
                return obj;
            }
            for (const key of Object.keys(obj)) {
                const val = obj[key];
                if (!val) continue;
                if ((key === 'video_dash_manifest' || key === 'dash_manifest') && typeof val === 'string') {
                    obj[key] = pruneManifestXml(val);
                } else if (key === 'video_versions' && Array.isArray(val) && val.length > 1) {
                    pruneVideoVersions(val);
                } else if (typeof val === 'object') {
                    pruneObjectManifests(val);
                }
            }
        } catch (e) {}
        return obj;
    }

    // ============================================================================
    // Interception (page realm). Every path prunes AFTER the page's own parse or on raw MPD XML only —
    // no response rebuilding, no stream buffering, no JSON re-serialization, no binary decoding.
    // ============================================================================

    // 1. JSON.parse — catches text + JSON.parse consumers (incl. "for (;;);"-prefixed payloads the page strips).
    const origJsonParse = W.JSON.parse;
    W.JSON.parse = exportFn(function (text, reviver) {
        const result = origJsonParse.apply(this, arguments);
        if (isEnabled() && result && typeof result === 'object' && typeof text === 'string' &&
            (text.indexOf('dash_manifest') !== -1 || text.indexOf('video_versions') !== -1)) {
            try { pruneObjectManifests(result); } catch (e) {}
        }
        return result;
    });

    // 2. Response.prototype.json / .text — catches fetch consumers that bypass JSON.parse, and raw .mpd text.
    const RespProto = W.Response && W.Response.prototype;
    if (RespProto) {
        const origRespJson = RespProto.json;
        const origRespText = RespProto.text;
        if (typeof origRespJson === 'function') {
            RespProto.json = exportFn(function () {
                return origRespJson.call(this).then(obj => {
                    if (isEnabled() && obj && typeof obj === 'object') pruneObjectManifests(obj);
                    return obj;
                });
            });
        }
        if (typeof origRespText === 'function') {
            RespProto.text = exportFn(function () {
                return origRespText.call(this).then(t => (isEnabled() && looksLikeMpd(t)) ? pruneManifestXml(t) : t);
            });
        }
    }

    // 3. XMLHttpRequest — prototype getters (constructor, constants, instanceof and binary responses untouched).
    const XHRProto = W.XMLHttpRequest && W.XMLHttpRequest.prototype;
    if (XHRProto) {
        const dText = Object.getOwnPropertyDescriptor(XHRProto, 'responseText');
        const dResp = Object.getOwnPropertyDescriptor(XHRProto, 'response');
        const xhrTextCache = new WeakMap(); // xhr -> { src, out }
        const prunedJsonObjects = new WeakSet();

        const prunedXhrText = (xhr, raw) => {
            if (!isEnabled() || xhr.readyState !== 4 || !looksLikeMpd(raw)) return raw;
            const c = xhrTextCache.get(xhr);
            if (c && c.src === raw) return c.out;
            const out = pruneManifestXml(raw);
            xhrTextCache.set(xhr, { src: raw, out });
            return out;
        };

        if (dText && dText.get && dText.configurable) {
            Object.defineProperty(XHRProto, 'responseText', {
                configurable: true, enumerable: dText.enumerable,
                get: exportFn(function () { return prunedXhrText(this, dText.get.call(this)); }),
            });
        }
        if (dResp && dResp.get && dResp.configurable) {
            Object.defineProperty(XHRProto, 'response', {
                configurable: true, enumerable: dResp.enumerable,
                get: exportFn(function () {
                    const raw = dResp.get.call(this);
                    const rt = this.responseType;
                    if (rt === '' || rt === 'text') return prunedXhrText(this, raw);
                    if (rt === 'json' && isEnabled() && raw && typeof raw === 'object' && !prunedJsonObjects.has(raw)) {
                        prunedJsonObjects.add(raw);
                        pruneObjectManifests(raw);
                    }
                    return raw;
                }),
            });
        }
    }

    // NOTE: MediaSource.isTypeSupported is intentionally NOT overridden (v2 forced "VP9 supported", which
    // breaks playback on browsers without VP9-in-MSE and does nothing on browsers that have it).

    // ============================================================================
    // Telemetry — ground truth from the actually playing, on-screen <video> (never from prefetched
    // manifests). Throttled to 2/s.
    // ============================================================================
    function isVideoOnScreen(video) {
        if (!video || !video.isConnected || video.offsetWidth === 0 || video.offsetHeight === 0) return false;
        try {
            const style = getComputedStyle(video);
            if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) < 0.01) return false;
        } catch (e) {}
        const rect = video.getBoundingClientRect();
        const winH = innerHeight || document.documentElement.clientHeight;
        const winW = innerWidth || document.documentElement.clientWidth;
        const visibleH = Math.min(rect.bottom, winH) - Math.max(rect.top, 0);
        const visibleW = Math.min(rect.right, winW) - Math.max(rect.left, 0);
        return visibleH > 50 && visibleW > 50;
    }

    let g_lastTelemetry = 0;
    function updateTelemetryFromActiveVideo() {
        const now = Date.now();
        if (now - g_lastTelemetry < 500) return;
        g_lastTelemetry = now;

        const videos = document.querySelectorAll('video');
        if (!videos.length) return;

        const winH = innerHeight || document.documentElement.clientHeight;
        const winW = innerWidth || document.documentElement.clientWidth;
        let activeVideo = null, maxArea = 0;
        for (const v of videos) {
            const isPlaying = !v.paused && !v.ended && v.readyState >= 2;
            if (!isPlaying || !isVideoOnScreen(v)) continue;
            const r = v.getBoundingClientRect();
            const area = (Math.min(r.bottom, winH) - Math.max(r.top, 0)) * (Math.min(r.right, winW) - Math.max(r.left, 0));
            if (area > maxArea) { maxArea = area; activeVideo = v; }
        }
        if (!activeVideo) return;

        const w = activeVideo.videoWidth, h = activeVideo.videoHeight;
        if (w <= 0 || h <= 0) return;
        const is1440 = is1440pRep(w, h, '', '');
        const is1080 = !is1440 && is1080pRep(w, h, '', '');
        const quality = is1440 ? '1440p' : (is1080 ? '1080p' : `${Math.min(w, h)}p`);
        const resolution = `${w}x${h}`;

        if (g_isActual1440p !== is1440 || g_currentQuality !== quality || g_currentResolution !== resolution) {
            g_isActual1440p = is1440;
            g_currentQuality = quality;
            g_currentResolution = resolution;
            notifyStateDidChange();
            updateBadge();
        }
    }

    document.addEventListener('playing', updateTelemetryFromActiveVideo, true);
    document.addEventListener('timeupdate', updateTelemetryFromActiveVideo, true);
    document.addEventListener('loadedmetadata', updateTelemetryFromActiveVideo, true);
    addEventListener('scroll', updateTelemetryFromActiveVideo, { passive: true });
    addEventListener('resize', updateTelemetryFromActiveVideo, { passive: true });

    // ============================================================================
    // Draggable mini HUD
    // ============================================================================
    let hudEl = null;
    let isMinimized = false;

    function createHud() {
        if (hudEl || !document.body) return;

        hudEl = document.createElement('div');
        hudEl.id = 'ig-dash-1440p-hud';
        hudEl.title = 'InstagramDash1440p\n• Click the mode line or ⚙️ to cycle: Max Resolution → 1080p Cap → Lowest → Disabled\n' +
                      '• Quality shows the ACTUALLY playing video\n• Mode changes apply to videos loaded afterwards\n• Drag to reposition';

        const savedPos = getStoredValue(HUD_POS_KEY, { top: 12, right: 14 });
        Object.assign(hudEl.style, {
            position: 'fixed',
            top: `${savedPos.top || 12}px`,
            right: savedPos.left !== undefined ? 'auto' : `${savedPos.right || 14}px`,
            left: savedPos.left !== undefined ? `${savedPos.left}px` : 'auto',
            zIndex: '2147483647',
            background: 'rgba(18, 18, 18, 0.88)',
            color: '#f0f0f0',
            font: '11px/1.35 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, monospace',
            padding: '6px 10px',
            borderRadius: '8px',
            boxShadow: '0 4px 18px rgba(0, 0, 0, 0.55), 0 0 0 1px rgba(255, 255, 255, 0.12)',
            backdropFilter: 'blur(8px)',
            webkitBackdropFilter: 'blur(8px)',
            cursor: 'grab',
            userSelect: 'none',
            webkitUserSelect: 'none',
            transition: 'border-color 0.25s ease, opacity 0.2s',
            pointerEvents: 'auto',
            minWidth: '140px',
        });

        let isDragging = false, startX = 0, startY = 0, initLeft = 0, initTop = 0;
        hudEl.addEventListener('mousedown', function (e) {
            if (e.target.closest('.hud-btn')) return;
            isDragging = true;
            hudEl.style.cursor = 'grabbing';
            const rect = hudEl.getBoundingClientRect();
            startX = e.clientX; startY = e.clientY; initLeft = rect.left; initTop = rect.top;

            function onMouseMove(ev) {
                if (!isDragging) return;
                const newLeft = Math.max(4, Math.min(innerWidth - hudEl.offsetWidth - 4, initLeft + ev.clientX - startX));
                const newTop  = Math.max(4, Math.min(innerHeight - hudEl.offsetHeight - 4, initTop + ev.clientY - startY));
                hudEl.style.left = `${newLeft}px`;
                hudEl.style.top = `${newTop}px`;
                hudEl.style.right = 'auto';
            }
            function onMouseUp() {
                if (!isDragging) return;
                isDragging = false;
                hudEl.style.cursor = 'grab';
                removeEventListener('mousemove', onMouseMove);
                removeEventListener('mouseup', onMouseUp);
                const rect = hudEl.getBoundingClientRect();
                setStoredValue(HUD_POS_KEY, { left: Math.round(rect.left), top: Math.round(rect.top) });
            }
            addEventListener('mousemove', onMouseMove);
            addEventListener('mouseup', onMouseUp);
        });

        document.body.appendChild(hudEl);
        updateBadge();
    }

    function updateBadge() {
        if (!hudEl) return;
        const enabled = isEnabled();
        // Green = actually playing 1440p, orange = below 1440p, red = disabled.
        const accent = !enabled ? '#ff5555' : (g_isActual1440p ? '#1DB954' : '#ffb86c');
        hudEl.style.border = `1px solid ${accent}`;

        if (isMinimized) {
            hudEl.innerHTML = `
                <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">
                    <span style="color:${accent};font-weight:bold;cursor:pointer;" class="hud-btn hud-toggle-btn">
                        ● ${enabled ? g_currentQuality : 'OFF'}
                    </span>
                    <span class="hud-btn hud-expand-btn" style="cursor:pointer;opacity:0.6;font-size:12px;">+</span>
                </div>`;
        } else {
            const qualityDisplay = enabled
                ? `<span style="color:${accent};font-weight:bold;">▲ ${g_currentQuality}</span>`
                : `<span style="color:#ff5555;font-weight:bold;">OFF (IG Default)</span>`;
            hudEl.innerHTML = `
                <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:3px;">
                    <span style="color:${accent};font-weight:800;letter-spacing:0.5px;">1440p DASH</span>
                    <div style="display:flex;gap:6px;align-items:center;">
                        <span class="hud-btn hud-cycle-btn" style="cursor:pointer;font-size:10px;background:rgba(255,255,255,0.12);padding:1px 5px;border-radius:4px;" title="Cycle Mode">⚙️</span>
                        <span class="hud-btn hud-min-btn" style="cursor:pointer;opacity:0.65;font-size:11px;" title="Minimize HUD">—</span>
                    </div>
                </div>
                <div style="display:flex;align-items:baseline;gap:6px;margin-bottom:2px;">
                    ${qualityDisplay}
                    <span style="opacity:0.6;font-size:10px;">${g_currentResolution}</span>
                </div>
                <div class="hud-btn hud-mode-btn" style="cursor:pointer;opacity:0.85;font-size:9.5px;color:#a0a0a0;border-top:1px solid rgba(255,255,255,0.08);padding-top:3px;margin-top:2px;" title="Click to cycle mode">
                    ${MODE_NAMES[g_mode]}
                </div>`;
        }

        const bind = (sel, fn) => {
            const el = hudEl.querySelector(sel);
            if (el) el.onclick = (e) => { e.stopPropagation(); fn(); };
        };
        bind('.hud-min-btn',    () => { isMinimized = true;  updateBadge(); });
        bind('.hud-expand-btn', () => { isMinimized = false; updateBadge(); });
        bind('.hud-mode-btn',   cycleMode);
        bind('.hud-cycle-btn',  cycleMode);
        bind('.hud-toggle-btn', cycleMode);
    }

    if (document.body) {
        createHud();
    } else {
        document.addEventListener('DOMContentLoaded', createHud, { once: true });
    }

    // ============================================================================
    // Userscript manager menu
    // ============================================================================
    if (typeof GM_registerMenuCommand === 'function') {
        GM_registerMenuCommand('🎬 Cycle 1440p Mode', cycleMode);
        GM_registerMenuCommand('⚡ Max Resolution (1440p / 1080p)', () => setMode(MODE_MAX_RESOLUTION));
        GM_registerMenuCommand('📶 1080p Cap', () => setMode(MODE_CAP_1080P));
        GM_registerMenuCommand('🪫 Lowest (Data Saver)', () => setMode(MODE_LOWEST));
        GM_registerMenuCommand('❌ Disabled (IG Default)', () => setMode(MODE_DISABLED));
        GM_registerMenuCommand('👁️ Toggle HUD Visibility', () => {
            if (hudEl) hudEl.style.display = hudEl.style.display === 'none' ? 'block' : 'none';
        });
    }

    // ============================================================================
    // Public console API (page realm) — mirrors the C interface in InstagramDash1440p.h
    // ============================================================================
    const api = {
        isEnabled,
        setEnabled: (en) => setMode(en ? MODE_MAX_RESOLUTION : MODE_DISABLED),
        toggleEnabled: () => { cycleMode(); return isEnabled(); },
        getMode: () => g_mode,
        setMode,
        cycleMode,
        getModeName: () => MODE_NAMES[g_mode],
        isActual1440p: () => g_isActual1440p,
        getCurrentQuality: () => g_currentQuality,
        getCurrentResolution: () => g_currentResolution,
        selectTargetRepresentation,
        pruneManifestXml,
        pruneObjectManifests,
        MODE_MAX_RESOLUTION,
        MODE_CAP_1080P,
        MODE_LOWEST,
        MODE_DISABLED,
    };
    try {
        W.InstagramDash1440p = (typeof cloneInto === 'function') ? cloneInto(api, W, { cloneFunctions: true }) : api;
    } catch (e) {
        W.InstagramDash1440p = api;
    }

    console.log(`[InstagramDash1440p] Engine active (page realm). Mode: ${MODE_NAMES[g_mode]}`);
})();
