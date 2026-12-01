# Plan: Stories in 1080p — measure first, then hook only what the data shows

> **Status: ON HOLD (parked 2026-11-30).** Not started — no code changes made for this yet.
> Resume by starting at Step 1.

## Context
User wants Instagram **Stories** to play at 1080p (Reels already get 1440p/1080p via the DASH hooks).
Research so far:
- **Web (low-authority blogs/forums, no technical sources):** Stories are served at most ~1080p; Instagram
  also lowers quality for low-engagement posts (Mosseri confirmed) — a server-side decision a client hook
  cannot override.
- **Binary (verified, V2.6.0):** each video model carries BOTH `videoVersions` (progressive MP4 candidates,
  `IGAPIVideoVersion`, each with width/height) AND `dashManifestData`. FNF has a **separate progressive
  path** our tweak never touches: `FNFProgressiveQualitySelector`, `FNFProgressiveRepresentation`,
  `progressiveRepresentations` (NSDictionary), `_progressiveQualitySelector`,
  `_selectPlaybackQualityStyleForProgressiveAsset`, `_isProgressiveHD`, `progressivePlaybackURL`.
  Live stories are intentionally handed off (`ContainsLiveRepresentation` crash fix) and stay that way.
- **Hard limit:** the client can only pick among renditions the server sends. If a story's top rendition is
  720p, 1080p is impossible client-side.
- **Unknown (must measure, not guess):** (1) do normal stories play via DASH or progressive? (2) what is the
  max resolution offered? (3) what is currently chosen?

## Step 1 — Measure (small, temporary, removable)
1. **Confirm progressive-path signatures read-only first** (avoid autopsy-#2 ABI crashes): dump the
   per-class method lists + type encodings for `FNFProgressiveQualitySelector` and the owner of
   `progressiveRepresentations` / `_isProgressiveHD` / `_selectPlaybackQualityStyleForProgressiveAsset`
   from the V2.6.0 binary, using the pure-Python Mach-O approach (script in scratchpad only — never a
   `.py` in the repo).
2. **Add `[STORY]` counters to `InstagramDash1440p.mm`:**
   - DASH: in `SelectTargetRepresentation_impl` (already sees every non-live ladder) record max offered
     dimensions vs chosen dimensions (reuse `GetRepresentationPixelDimensions`).
   - Progressive: a read-only observation hook on the progressive selection method confirmed in 1.1 that
     records how many progressive playbacks occur and the max offered vs chosen rendition. No behavior change.
3. **Surface it in the existing HUD** by appending to `ProfSummaryString` (tap-mode 2 already shows it;
   no `.h` change): e.g. `dash=N prog=N maxOffered=WxH chosen=WxH`.
4. User procedure: force-quit (resets counters) → watch ~15 normal stories only → read the HUD line.

## Step 2 — Decide from the data (only one branch gets implemented)
- **A — stories use DASH and chosen == max offered:** already maximal; 1080p appears whenever the server
  offers it. No code change; strip the `[STORY]` counters.
- **B — stories use progressive and a higher rendition exists than the one chosen:** hook the confirmed
  progressive selection to pick the highest rendition, respecting the mode (Max → highest; 1080p-cap mode
  → ≤1080p; Disabled → untouched), skipping live via the existing live guard, using `SafeSwizzleMethod`.
- **C — max offered < 1080p:** not achievable client-side; report back and remove the counters.

## Files
- `InstagramDash1440p.mm` — `[STORY]` counters (Step 1) and, only in branch B, the progressive hook.
- Reuse: `SelectTargetRepresentation_impl`, `GetRepresentationPixelDimensions`, `ProfSummaryString`
  (HUD tap-mode 2), `SafeSwizzleMethod`, `ContainsLiveRepresentation`. No new files, no `.h` changes.

## Verification
1. CI build (push → GitHub Actions `build.sh`), sideload.
2. Force-quit → watch ~15 stories → read HUD `[PROF]` line → pick branch A/B/C.
3. If B is implemented: rebuild → stories show `chosen == maxOffered`; stories and live do not crash;
   reels unaffected (`select` count still low, 1440p reels still read 1440p).
4. Remove the temporary `[STORY]` counters once decided.

## Risks
- The progressive hook (branch B) touches an untested code path — signatures must be confirmed from the
  binary before hooking; a wrong IMP cast crashes (autopsy #2).
- Engagement-based server downgrades cannot be overridden by any client hook.

## Sources (web claims)
- Engadget — Mosseri confirms Instagram reduces video quality for posts that aren't raking in views:
  https://www.engadget.com/social-media/mosseri-confirms-instagram-reduces-video-quality-for-posts-that-arent-raking-in-views-233033536.html
- Social Media Today — Instagram downgrades video quality for less-viewed clips:
  https://www.socialmediatoday.com/news/instagram-downgrades-video-quality-less-viewed-clips/731152/
- Beebom — Why are my Instagram Stories blurry: https://beebom.com/why-instagram-stories-blurry-how-fix
- digitbin guide (Stories compressed to 1080p max): https://www.digitbin.com/?p=67036
- Lilach Bullock — Story resolution / quality: https://www.lilachbullock.com/why-does-my-instagram-story-look-blurry/
