// ==UserScript==
// @name         Instagram Web Max-Quality Lock (1440p/1080p)
// @namespace    ig-maxq
// @description  Locks Instagram web video to the highest representation its DASH manifest offers: prefers 1440p, else 1080p, else the top available (tweak-parity tiers). Logged in, reels are 1080p or 1440p; the script pins the best one and stops ABR dropping lower.
// @match        https://www.instagram.com/*
// @match        https://instagram.com/*
// @run-at       document-start
// @grant        none
// @version      3.0
// ==/UserScript==

/*
 * VERIFIED by live inspection of instagram.com (2026-12):
 *  - Reels play via MSE: <video>.src is a blob; bytes arrive as byte-range MP4 segments
 *    (fbcdn.net/o1/v/t2/...mp4?bytestart=..&byteend=..). No .mpd file, no service worker.
 *  - The rendition ladder ships as a DASH MPD *string* in `video_dash_manifest`, carried in
 *      (a) the /api/graphql fetch JSON (reels loaded by scrolling), and
 *      (b) a server-rendered inline <script type="application/json"> (the first/direct reel).
 *  - Logged OUT, a sampled reel's ladder was 7x 720p VP9 (no 1080/1440). Logged IN, reels carry
 *    1080p and sometimes 1440p reps — that is what this script locks to. (1440p is best case;
 *    there is no way to conjure a resolution the manifest does not contain.)
 *
 * WHAT IT DOES: rewrites video_dash_manifest to keep only the single best video Representation
 * (tier: >=1440, else >=1080, else highest; top bitrate within the chosen tier) so the player can't
 * adapt down. DOMParser only (regex pruning strips namespaces/timelines and stalls the player).
 * Two hooks cover both delivery paths: JSON.parse (inline bootstrap + text-parsed responses) and
 * fetch (native res.json()). In-place and idempotent, so running on an already-trimmed manifest is a no-op.
 */
(function () {
  'use strict';
  var TAG = '[IG-MaxQ]';

  // Highest-bandwidth element of a rep list.
  function topByBandwidth(list) {
    var best = list[0], score = -1;
    for (var i = 0; i < list.length; i++) {
      var s = list[i].bw || (list[i].w * list[i].h);
      if (s > score) { score = s; best = list[i]; }
    }
    return best;
  }

  // Tweak-parity tiers: Tier1 >=1440, else Tier2 >=1080, else highest available. Top bitrate within the tier.
  function pickBestRep(reps) {
    var t1 = reps.filter(function (r) { return Math.max(r.w, r.h) >= 1440; });
    if (t1.length) return topByBandwidth(t1).el;
    var t2 = reps.filter(function (r) { return Math.max(r.w, r.h) >= 1080; });
    if (t2.length) return topByBandwidth(t2).el;
    return topByBandwidth(reps).el;
  }

  // Keep only the best video <Representation> per video AdaptationSet. Audio sets untouched.
  function lockManifestToMax(mpd) {
    try {
      if (typeof mpd !== 'string' || mpd.indexOf('<MPD') === -1) return mpd;
      var doc = new DOMParser().parseFromString(mpd, 'application/xml');
      if (doc.getElementsByTagName('parsererror').length) return mpd;
      var sets = doc.getElementsByTagName('AdaptationSet');
      for (var i = 0; i < sets.length; i++) {
        var repEls = sets[i].getElementsByTagName('Representation');
        var reps = [], audio = false;
        for (var j = 0; j < repEls.length; j++) {
          var el = repEls[j];
          var mime = (el.getAttribute('mimeType') || sets[i].getAttribute('mimeType') || '');
          if (/audio/i.test(mime)) { audio = true; break; }
          reps.push({ el: el, w: +el.getAttribute('width') || 0, h: +el.getAttribute('height') || 0, bw: +el.getAttribute('bandwidth') || 0 });
        }
        if (audio || reps.length < 2) continue;
        var keep = pickBestRep(reps);
        for (var k = 0; k < reps.length; k++) {
          if (reps[k].el !== keep && reps[k].el.parentNode) reps[k].el.parentNode.removeChild(reps[k].el);
        }
        if (keep) console.log(TAG, 'locked video rep', keep.getAttribute('width') + 'x' + keep.getAttribute('height'), 'bw=' + keep.getAttribute('bandwidth'));
      }
      return new XMLSerializer().serializeToString(doc);
    } catch (e) { console.log(TAG, 'manifest error', e); return mpd; }
  }

  // Progressive fallback (feed videos without DASH): keep the largest rendition.
  function trimVideoVersions(arr) {
    if (!Array.isArray(arr) || arr.length < 2) return arr;
    var best = arr[0];
    for (var i = 1; i < arr.length; i++) {
      if ((arr[i].width || 0) * (arr[i].height || 0) > (best.width || 0) * (best.height || 0)) best = arr[i];
    }
    return [best];
  }

  // Rewrite every manifest / video_versions found at any depth. In-place, idempotent.
  function processJSON(obj, depth) {
    if (!obj || typeof obj !== 'object' || depth > 50) return;
    if (typeof obj.video_dash_manifest === 'string') obj.video_dash_manifest = lockManifestToMax(obj.video_dash_manifest);
    if (Array.isArray(obj.video_versions)) obj.video_versions = trimVideoVersions(obj.video_versions);
    for (var k in obj) { var v = obj[k]; if (v && typeof v === 'object') processJSON(v, depth + 1); }
  }

  // Hook JSON.parse — catches the server-rendered inline bootstrap AND any text-then-parse responses.
  var OJP = JSON.parse;
  JSON.parse = function (text, reviver) {
    var out = OJP.call(this, text, reviver);
    try {
      if (typeof text === 'string' && (text.indexOf('video_dash_manifest') !== -1 || text.indexOf('video_versions') !== -1)) processJSON(out, 0);
    } catch (e) {}
    return out;
  };

  // Hook fetch — catches responses the app reads via native res.json() (not window.JSON.parse).
  var OF = window.fetch;
  window.fetch = function () {
    var a = arguments;
    return OF.apply(this, a).then(function (res) {
      try {
        var ct = res.headers.get('content-type') || '';
        if (ct.indexOf('json') === -1 && ct.indexOf('javascript') === -1) return res;
        return res.clone().text().then(function (t) {
          if (t.indexOf('video_dash_manifest') === -1 && t.indexOf('video_versions') === -1) return res;
          var data; try { data = OJP(t); } catch (e) { return res; }
          processJSON(data, 0);
          var h = new Headers(res.headers); h.delete('content-length'); h.delete('content-encoding');
          return new Response(JSON.stringify(data), { status: res.status, statusText: res.statusText, headers: h });
        }).catch(function () { return res; });
      } catch (e) { return res; }
    });
  };

  console.log(TAG, 'active - prefers 1440p, else 1080p, else highest the web manifest offers');
})();
