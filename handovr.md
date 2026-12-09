# Handover — InstagramReverb tweak (as of 2026-12-04)

## What this project is
iOS Instagram tweak(s), sideloaded via **LiveContainer/TrollStore**. No Mac/Xcode locally — **GitHub Actions
(`build.sh` on a macOS runner) is the only compiler**; the user uploads changed files to the repo root (often
from `C:\devroot\ig\combined-changes-2.zip`, folder `InstagramDash1440p/`) and the Action builds +
releases the dylib. Rules: never run git unless told; **zero `.py` in the repo** (scratch only); the web
userscript mirrors the iOS logic.

## Dylibs / build outputs
- **`InstagramReverb.dylib`** (main) — `build.sh` / `Makefile` compile: `fishhook.c InstagramReverb.m
  InstagramReverbUI.m InstagramWifiSpoofer.m InstagramDash1440p.mm`. CI names it **`<repo>_<shortcommit>.dylib`**
  (build.sh computes it; `.github/workflows/build.yml` publishes it to the rolling `latest` release).
- **`InstagramHighResImages.dylib`** (SEPARATE, new this session) — `build-highres.sh`, single file
  `InstagramHighResImages.m`. Inject alongside the main dylib; remove to disable.
- **`InstagramImageProbe.dylib`** (standalone diagnostic) — `build-probe.sh`, `InstagramImageProbe.m`. Measures
  app-vs-web image candidate sizes (web client-id `936619743392459`, cookie auth). Not wired to CI.

## Modules (main dylib)
- `InstagramDash1440p.mm/.h` — FNF DASH reel engine + the 4-mode system + Stories-HD hook + network detection.
- `InstagramReverbUI.m/.h` — HUD (draggable modal, floating button, volume bar, dash pill, perf pill) + the
  action-button row + cache-cleaner.
- `InstagramReverb.m/.h` — audio reverb + log cleanup. `InstagramWifiSpoofer.m/.h` — Wi-Fi/cellular spoof +
  `InstagramWifiSpoofer_IsCellularData()` (REAL network via unhooked syscalls).
- `InstagramDash1440p.user.js` — web userscript (Tampermonkey), mirrors the selection logic.

## The 4 DASH modes (`InstagramDash1440pMode`, cycle on the dash pill)
0 **MaxResolution** (default): 1440p/1080p lock on Wi-Fi and cellular alike (no limits; cellular is spoofed to Wi-Fi).
1 **CellularSpoof1080p**: spoof cellular→Wi-Fi for 1080p.
2 **CellularLowStart**: Wi-Fi stock; cellular → forced LOWEST first segment, then free ABR (weak-signal data-saver).
3 **Disabled**: pure stock.
Gating funnels through `InstagramDash1440p_IsEnabled()` + `ShouldSpoofWifi()` (both read cached `g_isCellular`,
refreshed at launch + every foreground). Mode persisted under `InstagramDash1440p_mode_v2`.

## This session's changes (all landed, NOT yet compiled — CI is first build)
1. **Cellular-Low-Start mode added** (the 4th mode is the new Disabled; mode 2 is the new low-start).
2. **Quality-lock regression FIXED**: an earlier "instant start for non-1440p reels" change un-locked 1080p reels
   (they drifted to 720p). Reverted — every enabled mode except CellularLowStart now **collapses the rep list +
   forces chunk 0** again (guaranteed 1080p/1440p). `chosenIs1440p` gate removed.
3. **Badge** = fixed `CPU: % | GPU: % | Net: KB/s` (removed the [PROF]/compact tap-cycling). `[STORY]`/`[PROF]`
   counters now only go to `Documents/Instagram1440p.log`.
4. **Volume bar** given native-style physics (white fill, spring fill on hardware-button changes, grab-inflate
   spring). 1500 ms hold-to-drag already existed.
5. **Stories HD force**: `-[FNFPlayerAssetLoader _isProgressiveHD]` swizzled → YES only when
   `_videoPlaybackItem.HDPlaybackURL != nil` (RE-confirmed, fail-safe). Toggle `InstagramReverb_storiesMax`
   (default ON), HUD "Stories" button, `[STORY] prog/hdForced` counters.
6. **Dylib naming**: CI output is `<repo>_<shortcommit>.dylib` (build.sh + build.yml).
7. **High-res images feature** (see below) — SEPARATE dylib, in progress/testable.
8. **Userscript** (`InstagramDash1440p.user.js`, v3.2.0): added **Lowest (Data Saver)** mode; Stories now
   **hard-locked** (video_versions pruned to the chosen rendition, not just reordered).

## High-res images (SEPARATE `InstagramHighResImages.dylib`) — current + next
**Goal:** show source-resolution photos (up to 3072×4096), like the web/downloader. **RE finding
(FBSharedFramework):** `IGPhoto` has `_mediaID` + `_originalImageVersions`/`_processedImageVersions` (arrays of
`IGImageURL`, which have double `width`/`height`). The app may already HOLD the source-res URL and merely
*select* a smaller one — so the dylib hooks the `IGPhoto` image getters and **returns the largest existing
`IGImageURL`** (no network call), and **logs** each photo's available dims to `Documents/imglog/hires.log`.
- **Runtime knob** (NSUserDefaults `InstagramHighResImages_mode`): 0 Off / 1 Max (largest of both) / 2 Orig /
  3 Proc. The main HUD **"Img" button** (5-up row: Reset/Clean/Badges/Stories/Img) cycles the key; the separate
  dylib reads it live via `NSUserDefaultsDidChangeNotification`. No cross-dylib symbols (main builds without it).
- **Decisive test:** inject both dylibs, tap Img → "Img Max", scroll ~15 photos, read `hires.log`:
  - `orig/proc` contain a ~3072 entry → source-res is local; photos should sharpen (if not, the hooked getter
    isn't the display path → widen hooks).
  - they max ~1290–1440 → source-res NOT local → **next step: build the web-fetch fallback** (fetch
    `www.instagram.com/api/v1/media/{pk}/info/` per mediaID like `InstagramImageProbe.m`, build an `IGImageURL`
    via `-[IGImageURL initWithURL:width:height:imageURLType:imageContentType:scansProfile:imageLoggingInfo:]`,
    return it). pk = `_mediaID` split on `_`.
  - `hires.log` empty while scrolling photos → getters don't fire for the feed → different hook needed.

## Known open items / suspicions
- **Cache cleaner barely frees space** (~10 MB of ~1 GB): `InstagramCacheCleaner_PerformClean`
  (`InstagramReverbUI.m`) targets **hardcoded, wrong** cache subpaths (e.g. `Caches/com.burbn.instagram/
  fsCachedData`); the real `fsCachedData` is directly in `Library/Caches`. **Fix: sweep all of `Library/Caches`
  + `tmp` recursively** (keep a small age gate). NOT done yet.
- High-res: `_originalImageVersions` element type assumed `IGImageURL` (fail-safe if wrong). Web-fetch fallback
  not built (gated on the `hires.log` result above).
- Stories: `_isProgressiveHD`→YES assumed causal; fallback `_updateProgressiveVideoEncoding` if the counter
  climbs but quality doesn't.

## Build / test
- Main: push → Actions `build.sh` → `latest` release asset `<repo>_<shortcommit>.dylib`; sideload via LiveContainer.
- High-res: run `build-highres.sh` (its own CI not wired) → `InstagramHighResImages.dylib`; inject alongside.
- HUD: floating button → draggable modal; two-finger double-tap toggles it. Dash pill tap cycles the 4 modes.
- Logs in the app container `Documents/`: `Instagram1440p.log` ([PROF]/[STORY]), `imglog/hires.log`,
  `imglog/probe.log`, `InstagramBattery.log`.
