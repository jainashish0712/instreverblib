// InstagramDash1440p.mm
// Ultra High-Definition (1440p / 2K) VP9 DASH Video Streaming Engine for Instagram
// Forces 1440p DASH video playback with strict 1080p fallback for active Reels & feed prefetchers

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <pthread.h>
#import <vector>
#import <string>
#import <cstring>
#import <fcntl.h>
#import <unistd.h>
#import <time.h>
#import <dlfcn.h>
#import <CoreMedia/CoreMedia.h>
#import <mach/mach_time.h>
#include <atomic>
#include <stdio.h>
#import "fishhook.h"
#import "InstagramDash1440p.h"
#import "InstagramWifiSpoofer.h"
#import "InstagramReverb.h"   // [PROF] reverb DSP load readout
// [PARKED: high-res image "Img Max" mode — held for future, do not compile into main dylib]
// #import "InstagramHighResImages.h"

NSString * const kInstagramDash1440pStateDidChangeNotification = @"kInstagramDash1440pStateDidChangeNotification";

// Boots NEUTRAL (Disabled = stock Instagram). The network policy now lives in the auto-fallback dylib, which
// sets the real mode (Max on Wi-Fi/5G, Cellular-ABR on LTE) right after launch. Without the fallback loaded the
// main enforces nothing on its own.
static InstagramDash1440pMode g_dashMode = InstagramDash1440pMode_Disabled;
// Cached REAL (un-spoofed) network type. true = cellular. Refreshed at launch and on every foreground.
// Still read for the Wi-Fi spoofer and the DASH log; mode selection no longer branches on it.
static std::atomic<bool> g_isCellular{false};
static BOOL g_isActual1440p = NO;
static NSString *g_currentQuality = @"1440p";
static NSString *g_currentResolution = @"";
static NSString *g_currentRepresentationId = @"ready";
static pthread_mutex_t g_stateMutex = PTHREAD_MUTEX_INITIALIZER;

// ============================================================================
// Zero-Overhead Logging Stub (Disabled for Stutter-Free 1440p Playback)
// ============================================================================

#define DashLog(...) do {} while(0)

// ============================================================================
// TEMPORARY CPU PROFILING  —  REMOVE AFTER MEASURING
// Times the selection path (all callers of SelectTargetRepresentation) and logs
// the real software/hardware decoder mode. One cumulative summary line is
// appended to InstagramDash1440p_GetLogFilePath() (Documents/Instagram1440p.log),
// at most once per 2s. Read the LAST line; counters are cumulative since launch.
// TO REMOVE: delete this block; rename SelectTargetRepresentation_impl back to
// SelectTargetRepresentation (drop its 8-line wrapper); delete the three lines
// marked "[PROF]" in the usesSoftwareDecoder and VTDecompressionSessionCreate hooks.
// ============================================================================
static std::atomic<long long> g_profSelectCalls{0};
static std::atomic<long long> g_profSelectTicks{0};
static std::atomic<long long> g_profSwDecYes{0};
static std::atomic<long long> g_profSwDecNo{0};
static std::atomic<long long> g_profVTCalls{0};
static std::atomic<long long> g_profVTErr{0};

// [STORY] progressive-path counters: prog = times the SD/HD gate was queried, hdForced = times we forced HD.
static std::atomic<long long> g_storyProg{0};
static std::atomic<long long> g_storyHDForced{0};

static mach_timebase_info_data_t g_profTB = {0, 0};
static inline uint64_t ProfTicks(void) {
    if (g_profTB.denom == 0) mach_timebase_info(&g_profTB);
    return mach_absolute_time();
}
static inline double ProfTicksToMs(long long ticks) {
    if (g_profTB.denom == 0) mach_timebase_info(&g_profTB);
    return (double)ticks * (double)g_profTB.numer / (double)g_profTB.denom / 1.0e6;
}
static NSString *ProfSummaryString(void) {
    long long sc = g_profSelectCalls.load(), st = g_profSelectTicks.load();
    long long swy = g_profSwDecYes.load(), swn = g_profSwDecNo.load();
    long long vt = g_profVTCalls.load(), vte = g_profVTErr.load();
    double revPct = 0.0, revMs = 0.0;
    int revStreams = 0;
    InstagramReverb_GetDSPLoad(&revPct, &revMs, &revStreams);  // reverb first: HUD truncates the tail
    return [NSString stringWithFormat:
        @"[PROF] rev=%.2f%% (%.0fms) streams=%d  select=%lld / %.0fms (%.3f ms/call)  swDec yes=%lld no=%lld  VT=%lld err=%lld  [STORY] prog=%lld hdForced=%lld",
        revPct, revMs, revStreams,
        sc, ProfTicksToMs(st), sc ? ProfTicksToMs(st) / (double)sc : 0.0,
        swy, swn, vt, vte,
        g_storyProg.load(), g_storyHDForced.load()];
}

// Appends one line to Documents/Instagram1440p.log, capped at ~1 MB (truncate instead of append).
static void AppendDashLogLine(NSString *text) {
    NSString *line = [text stringByAppendingString:@"\n"];
    NSString *path = InstagramDash1440p_GetLogFilePath();
    NSNumber *sz = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileSize];
    const char *mode = (sz && sz.unsignedLongLongValue > (1024ULL * 1024ULL)) ? "w" : "a";
    FILE *f = fopen(path.UTF8String, mode);
    if (f) { fputs(line.UTF8String, f); fclose(f); }
}

static void ProfFlushIfDue(void) {
    static std::atomic<long long> s_lastFlush{0};
    long long now = (long long)ProfTicks();
    long long last = s_lastFlush.load();
    long long twoSecTicks = 2000000000LL * (g_profTB.denom ? g_profTB.denom : 1) /
                            (g_profTB.numer ? g_profTB.numer : 1);
    if (now - last < twoSecTicks) return;
    if (!s_lastFlush.compare_exchange_strong(last, now)) return;

    AppendDashLogLine(ProfSummaryString());
}

// [PROF] Public accessor so the HUD can show the live summary without a file pull.
NSString *InstagramDash1440p_GetProfSummary(void) {
    return ProfSummaryString();
}

// [STORY] Live counts for the HUD Stories button (no file pull). prog = progressive-HD gate queries,
// forced = times an HD tier was actually forced. prog==0 → stories don't hit this path; prog>0 & forced==0
// → fires but the server only sent SD (can't improve); forced>0 → Stories HD is working.
void InstagramDash1440p_GetStoryCounts(long long *prog, long long *forced) {
    if (prog)   *prog   = g_storyProg.load();
    if (forced) *forced = g_storyHDForced.load();
}

// ============================================================================
// Public Control & Telemetry Interfaces
// ============================================================================

InstagramDash1440pMode InstagramDash1440p_GetMode(void) {
    pthread_mutex_lock(&g_stateMutex);
    InstagramDash1440pMode mode = g_dashMode;
    pthread_mutex_unlock(&g_stateMutex);
    return mode;
}

// Whether the Wi-Fi spoofer should be active. Kept separate from IsEnabled(): Lowest-Quality is
// enabled on every network yet must NOT spoof (it forces the lowest rep regardless, so spoofing is pointless).
static BOOL ShouldSpoofWifi(void) {
    switch (InstagramDash1440p_GetMode()) {
        case InstagramDash1440pMode_MaxResolution:      return YES;                   // no limits: cellular looks like Wi-Fi
        case InstagramDash1440pMode_CellularSpoof1080p: return YES;                   // its whole purpose
        case InstagramDash1440pMode_CellularABR1080:    return YES;                   // keep 1440p OFFERED on LTE; the engine caps the ladder to <=1080
        case InstagramDash1440pMode_CellularLowStart:   return NO;                    // forces lowest rep anyway; no spoof
        case InstagramDash1440pMode_Disabled:
        default:                                        return NO;
    }
}

void InstagramDash1440p_SetMode(InstagramDash1440pMode mode) {
    if (mode < 0 || mode > InstagramDash1440pMode_CellularABR1080) {
        mode = InstagramDash1440pMode_MaxResolution;
    }
    pthread_mutex_lock(&g_stateMutex);
    g_dashMode = mode;
    pthread_mutex_unlock(&g_stateMutex);

    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)mode forKey:@"InstagramDash1440p_mode_v2"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    InstagramWifiSpoofer_SetEnabled(ShouldSpoofWifi());  // per-mode + network aware

    DashLog(@"InstagramDash1440p Mode Changed: %ld (%@)", (long)mode, InstagramDash1440p_GetModeName(mode));
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:kInstagramDash1440pStateDidChangeNotification object:nil];
    });
}

InstagramDash1440pMode InstagramDash1440p_CycleMode(void) {
    pthread_mutex_lock(&g_stateMutex);
    InstagramDash1440pMode current = g_dashMode;
    InstagramDash1440pMode next = (InstagramDash1440pMode)((current + 1) % 4);
    g_dashMode = next;
    pthread_mutex_unlock(&g_stateMutex);

    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)next forKey:@"InstagramDash1440p_mode_v2"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    InstagramWifiSpoofer_SetEnabled(ShouldSpoofWifi());  // per-mode + network aware

    DashLog(@"InstagramDash1440p Mode Cycled: %ld (%@)", (long)next, InstagramDash1440p_GetModeName(next));
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:kInstagramDash1440pStateDidChangeNotification object:nil];
    });
    return next;
}

NSString *InstagramDash1440p_GetModeName(InstagramDash1440pMode mode) {
    switch (mode) {
        case InstagramDash1440pMode_MaxResolution:
            return @"Max Resolution (1440p / 1080p, No 720p)";
        case InstagramDash1440pMode_CellularSpoof1080p:
            return @"Cellular Spoofed to Wi-Fi (1080p for All)";
        case InstagramDash1440pMode_CellularLowStart:
            return @"Lowest Quality (Data Saver, All Networks)";
        case InstagramDash1440pMode_CellularABR1080:
            return @"Cellular ABR (≤1080, Adaptive)";
        case InstagramDash1440pMode_Disabled:
        default:
            return @"Disabled (Instagram Default)";
    }
}

BOOL InstagramDash1440p_IsEnabled(void) {
    pthread_mutex_lock(&g_stateMutex);
    InstagramDash1440pMode mode = g_dashMode;
    pthread_mutex_unlock(&g_stateMutex);
    switch (mode) {
        // Max: no limits, force 1440p/1080p on Wi-Fi AND cellular alike.
        case InstagramDash1440pMode_MaxResolution:      return YES;
        case InstagramDash1440pMode_CellularSpoof1080p: return YES;
        // Cellular ABR: enabled so the representationsForTrack hooks engage and cap the ladder to <=1080.
        case InstagramDash1440pMode_CellularABR1080:    return YES;
        // Lowest-Quality lock (data saver): force the lowest rep on ALL networks (true opposite of Max).
        case InstagramDash1440pMode_CellularLowStart:   return YES;
        case InstagramDash1440pMode_Disabled:
        default:                                        return NO;
    }
}

// Refresh the cached real-network type and keep the Wi-Fi spoofer in sync with the current mode/network.
// Called at launch and on each foreground.
static void InstagramDash1440p_RefreshNetwork(void) {
    g_isCellular.store(InstagramWifiSpoofer_IsCellularData() ? true : false);
    InstagramWifiSpoofer_SetEnabled(ShouldSpoofWifi());
}

void InstagramDash1440p_SetEnabled(BOOL enabled) {
    InstagramDash1440p_SetMode(enabled ? InstagramDash1440pMode_MaxResolution : InstagramDash1440pMode_Disabled);
}

BOOL InstagramDash1440p_ToggleEnabled(void) {
    InstagramDash1440p_CycleMode();
    return InstagramDash1440p_IsEnabled();
}

BOOL InstagramDash1440p_IsActual1440p(void) {
    pthread_mutex_lock(&g_stateMutex);
    BOOL is1440 = g_isActual1440p;
    pthread_mutex_unlock(&g_stateMutex);
    return is1440;
}

NSString *InstagramDash1440p_GetCurrentQuality(void) {
    pthread_mutex_lock(&g_stateMutex);
    NSString *q = [g_currentQuality copy];
    pthread_mutex_unlock(&g_stateMutex);
    return q;
}

NSString *InstagramDash1440p_GetCurrentResolution(void) {
    pthread_mutex_lock(&g_stateMutex);
    NSString *r = [g_currentResolution copy];
    pthread_mutex_unlock(&g_stateMutex);
    return r;
}

NSString *InstagramDash1440p_GetCurrentRepresentationId(void) {
    pthread_mutex_lock(&g_stateMutex);
    NSString *repId = [g_currentRepresentationId copy];
    pthread_mutex_unlock(&g_stateMutex);
    return repId;
}

NSString *InstagramDash1440p_GetLogFilePath(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docDir = paths.firstObject ?: NSTemporaryDirectory();
    return [docDir stringByAppendingPathComponent:@"Instagram1440p.log"];
}

// ============================================================================
// Representation Introspection Helpers & Unpacking
// ============================================================================

static id ExtractRepresentationFromObject(id obj) {
    if (!obj) return nil;

    // Check if obj itself is a representation
    if ([obj respondsToSelector:@selector(representationId)] ||
        [obj respondsToSelector:@selector(videoSize)] ||
        [obj respondsToSelector:@selector(bandwidth)]) {
        return obj;
    }

    // Check selection metadata wrappers
    static const SEL selectors[] = {
        sel_registerName("selectedRepresentation"),
        sel_registerName("selectedRep"),
        sel_registerName("representation"),
        sel_registerName("videoRepresentation")
    };
    for (size_t i = 0; i < sizeof(selectors)/sizeof(selectors[0]); i++) {
        if ([obj respondsToSelector:selectors[i]]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(obj, selectors[i]);
            if (inner && inner != obj) {
                id extracted = ExtractRepresentationFromObject(inner);
                if (extracted) return extracted;
            }
        }
    }

    // Safe KVC fallback
    static NSString * const keys[] = {@"selectedRepresentation", @"selectedRep", @"representation", @"videoRepresentation"};
    for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
        @try {
            id inner = [obj valueForKey:keys[i]];
            if (inner && inner != obj) {
                id extracted = ExtractRepresentationFromObject(inner);
                if (extracted) return extracted;
            }
        } @catch (NSException *e) {}
    }

    return obj;
}

static BOOL IsAudioRepresentation(id rep) {
    if (!rep) return NO;
    id actual = ExtractRepresentationFromObject(rep);
    if (!actual) actual = rep;

    if ([actual respondsToSelector:@selector(isAudio)]) {
        if (((BOOL (*)(id, SEL))objc_msgSend)(actual, @selector(isAudio))) return YES;
    }
    if ([actual respondsToSelector:@selector(track)]) {
        NSInteger tr = ((NSInteger (*)(id, SEL))objc_msgSend)(actual, @selector(track));
        if (tr == 1) return YES; // In FNF, track 1 is Audio, track 0 is Video
    }
    if ([actual respondsToSelector:@selector(representationId)]) {
        NSString *repId = ((NSString *(*)(id, SEL))objc_msgSend)(actual, @selector(representationId));
        if (repId && [repId hasSuffix:@"a"]) return YES;
    }
    return NO;
}

static CGSize GetRepresentationPixelDimensions(id rep) {
    if (!rep) return CGSizeZero;
    id actual = ExtractRepresentationFromObject(rep);
    if (!actual) actual = rep;

    CGSize sz = CGSizeZero;
    if ([actual respondsToSelector:@selector(videoSize)]) {
        sz = ((CGSize (*)(id, SEL))objc_msgSend)(actual, @selector(videoSize));
    }
    if (sz.width <= 0.0f || sz.height <= 0.0f) {
        CGFloat w = 0.0f, h = 0.0f;
        if ([actual respondsToSelector:@selector(videoWidth)]) {
            w = (CGFloat)((NSInteger (*)(id, SEL))objc_msgSend)(actual, @selector(videoWidth));
        } else if ([actual respondsToSelector:@selector(width)]) {
            w = (CGFloat)((uint32_t (*)(id, SEL))objc_msgSend)(actual, @selector(width));
        }
        if ([actual respondsToSelector:@selector(videoHeight)]) {
            h = (CGFloat)((NSInteger (*)(id, SEL))objc_msgSend)(actual, @selector(videoHeight));
        } else if ([actual respondsToSelector:@selector(height)]) {
            h = (CGFloat)((uint32_t (*)(id, SEL))objc_msgSend)(actual, @selector(height));
        }
        if (w > 0.0f && h > 0.0f) {
            sz = CGSizeMake(w, h);
        }
    }
    return sz;
}

static uint64_t GetRepresentationBitrate(id rep) {
    if (!rep) return 0;
    id actual = ExtractRepresentationFromObject(rep);
    if (!actual) actual = rep;

    if ([actual respondsToSelector:@selector(bandwidth)]) {
        return (uint64_t)((uint32_t (*)(id, SEL))objc_msgSend)(actual, @selector(bandwidth));
    }
    if ([actual respondsToSelector:@selector(bitrate)]) {
        return (uint64_t)((uint32_t (*)(id, SEL))objc_msgSend)(actual, @selector(bitrate));
    }
    return 0;
}


static NSString *GetRepresentationId(id rep) {
    if (!rep) return nil;
    id actual = ExtractRepresentationFromObject(rep);
    if (!actual) actual = rep;

    if ([actual respondsToSelector:@selector(representationId)]) {
        NSString *repId = ((NSString *(*)(id, SEL))objc_msgSend)(actual, @selector(representationId));
        if (repId && repId.length > 0) return repId;
    }
    if ([actual respondsToSelector:@selector(qualityLabel)]) {
        NSString *label = ((NSString *(*)(id, SEL))objc_msgSend)(actual, @selector(qualityLabel));
        if (label && label.length > 0) return label;
    }
    return nil;
}

static NSString *GetRepresentationEncodingTag(id rep) {
    if (!rep) return nil;
    id actual = ExtractRepresentationFromObject(rep);
    if (!actual) actual = rep;

    if ([actual respondsToSelector:@selector(encodingTag)]) {
        NSString *tag = ((NSString *(*)(id, SEL))objc_msgSend)(actual, @selector(encodingTag));
        if (tag && tag.length > 0) return tag;
    }
    return nil;
}

static NSString *GetRepresentationQualityLabel(id rep) {
    if (!rep) return nil;
    id actual = ExtractRepresentationFromObject(rep);
    if (!actual) actual = rep;

    static const SEL selectors[] = {
        sel_registerName("qualityLabel"),
        sel_registerName("FBQualityLabel"),
        sel_registerName("quality"),
        sel_registerName("resolution")
    };
    for (size_t i = 0; i < sizeof(selectors)/sizeof(selectors[0]); i++) {
        if ([actual respondsToSelector:selectors[i]]) {
            @try {
                id res = ((id (*)(id, SEL))objc_msgSend)(actual, selectors[i]);
                if (res && [res isKindOfClass:[NSString class]] && [(NSString *)res length] > 0) {
                    return (NSString *)res;
                }
            } @catch (...) {}
        }
    }
    static NSString * const keys[] = {@"qualityLabel", @"FBQualityLabel", @"quality"};
    for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
        @try {
            id val = [actual valueForKey:keys[i]];
            if (val && [val isKindOfClass:[NSString class]] && [(NSString *)val length] > 0) {
                return (NSString *)val;
            }
        } @catch (...) {}
    }
    return nil;
}

static BOOL IsRepresentation1440p(CGFloat width, CGFloat height, NSString *repId, NSString *tag, NSString *qLabel, uint64_t bw, NSString *desc = nil) {
    CGFloat minDim = MIN(width, height);
    CGFloat maxDim = MAX(width, height);
    uint64_t pixels = (uint64_t)(width * height);

    if (minDim >= 1200.0f || maxDim >= 2200.0f || pixels >= 2700000ULL) {
        return YES;
    }
    NSString *rLower = [repId lowercaseString] ?: @"";
    NSString *tLower = [tag lowercaseString] ?: @"";
    NSString *qLower = [qLabel lowercaseString] ?: @"";
    NSString *dLower = [desc lowercaseString] ?: @"";

    if ([rLower containsString:@"1539525017490074"] || [rLower containsString:@"968238693007748"] ||
        [rLower containsString:@"1440"] || [rLower containsString:@"2k"]) {
        return YES;
    }
    if ([tLower containsString:@"1440"] || [tLower containsString:@"2k"] || [tLower containsString:@"fdash-1440"]) {
        return YES;
    }
    if ([qLower containsString:@"1440"] || [qLower containsString:@"2k"] || [qLower containsString:@"fdash-1440"]) {
        return YES;
    }
    if ([dLower containsString:@"1440"] || [dLower containsString:@"2k"] || [dLower containsString:@"fdash-1440"]) {
        return YES;
    }
    // High bitrate VP9 stream heuristic for 1440p DASH reels
    if (bw >= 5500000ULL && ([tLower containsString:@"vp9"] || [rLower containsString:@"vp9"] || [qLower containsString:@"vp9"] || [dLower containsString:@"vp9"])) {
        return YES;
    }
    return NO;
}

static BOOL IsRepresentation1080p(CGFloat width, CGFloat height, NSString *repId, NSString *tag, NSString *qLabel, NSString *desc = nil) {
    CGFloat minDim = MIN(width, height);
    CGFloat maxDim = MAX(width, height);
    uint64_t pixels = (uint64_t)(width * height);

    if (minDim >= 960.0f || maxDim >= 1700.0f || pixels >= 1600000ULL) {
        return YES;
    }
    NSString *rLower = [repId lowercaseString] ?: @"";
    NSString *tLower = [tag lowercaseString] ?: @"";
    NSString *qLower = [qLabel lowercaseString] ?: @"";
    NSString *dLower = [desc lowercaseString] ?: @"";

    if ([rLower containsString:@"1080"]) return YES;
    if ([tLower containsString:@"1080"] || [tLower containsString:@"fdash-1080"]) return YES;
    if ([qLower containsString:@"1080"] || [qLower containsString:@"fdash-1080"]) return YES;
    if ([dLower containsString:@"1080"] || [dLower containsString:@"fdash-1080"]) return YES;
    return NO;
}

// --- Cellular-ABR (≤1080) helpers -------------------------------------------
// Longest side of a representation OR a selection wrapper (0 if unknown).
static CGFloat RepMaxDim(id obj) {
    CGSize s = GetRepresentationPixelDimensions(ExtractRepresentationFromObject(obj));
    return MAX(s.width, s.height);
}

// Video reps whose longest side is <= 1080, in original ladder order (audio removed) — the capped ABR ladder.
// If none qualify (reel only offers >1080), returns the single lowest-resolution rep so callers never get [].
static NSArray *RepsAtMost1080(NSArray *reps) {
    if (![reps isKindOfClass:[NSArray class]] || reps.count == 0) return reps;
    NSMutableArray *out = [NSMutableArray array];
    id lowest = nil; uint64_t lowestPixels = UINT64_MAX;
    for (id r in reps) {
        if (IsAudioRepresentation(r)) continue;
        CGSize s = GetRepresentationPixelDimensions(r);
        uint64_t px = (uint64_t)(s.width * s.height);
        if (px > 0 && px < lowestPixels) { lowestPixels = px; lowest = r; }
        if (MAX(s.width, s.height) <= 1080.0f) [out addObject:r];
    }
    if (out.count == 0 && lowest) [out addObject:lowest];
    return out;
}

// Largest rep within the capped ladder — used to clamp an Instagram ABR overshoot back down to <=1080.
static id SelectBestAtMost1080(NSArray *reps) {
    id best = nil; uint64_t bestPixels = 0;
    for (id r in RepsAtMost1080(reps)) {
        CGSize s = GetRepresentationPixelDimensions(r);
        uint64_t px = (uint64_t)(s.width * s.height);
        if (px >= bestPixels) { bestPixels = px; best = r; }
    }
    return best;
}

// ============================================================================
// Representation Metadata Cache & Active Reel Player Telemetry
// ============================================================================

static NSMutableDictionary *g_repMetadataCache = nil;
static pthread_mutex_t g_cacheMutex = PTHREAD_MUTEX_INITIALIZER;

static void CacheRepresentationMetadata(id rep) {
    if (!rep) return;
    id actual = ExtractRepresentationFromObject(rep);
    if (!actual || IsAudioRepresentation(actual)) return;

    NSString *repId = GetRepresentationId(actual);
    if (!repId || repId.length == 0) return;

    // Fast-path: Check if already cached under lock to avoid re-allocating identical NSDictionary
    pthread_mutex_lock(&g_cacheMutex);
    if (g_repMetadataCache && g_repMetadataCache[repId]) {
        pthread_mutex_unlock(&g_cacheMutex);
        return;
    }

    CGSize sz = GetRepresentationPixelDimensions(actual);
    NSString *tag = GetRepresentationEncodingTag(actual) ?: @"";
    NSString *qLabel = GetRepresentationQualityLabel(actual) ?: @"";
    uint64_t bw = GetRepresentationBitrate(actual);

    if (!g_repMetadataCache) {
        g_repMetadataCache = [[NSMutableDictionary alloc] init];
    }
    g_repMetadataCache[repId] = @{
        @"width": @(sz.width),
        @"height": @(sz.height),
        @"tag": tag,
        @"qualityLabel": qLabel,
        @"bw": @(bw)
    };
    pthread_mutex_unlock(&g_cacheMutex);
}

static __weak id g_activePlayingPlayer = nil;
static pthread_mutex_t g_playerMutex = PTHREAD_MUTEX_INITIALIZER;

static void UpdateActivePlaybackTelemetryFromPlayer(id player, NSString *overrideRepId, NSString *overrideTag) {
    if (!player) return;

    // Check if the player is currently playing
    BOOL isPlaying = NO;
    if ([player respondsToSelector:@selector(isPlaying)]) {
        @try {
            isPlaying = ((BOOL (*)(id, SEL))objc_msgSend)(player, @selector(isPlaying));
        } @catch (...) {}
    }

    // Check if the player's video view is in the visible window hierarchy
    BOOL isOnScreen = NO;
    if ([player respondsToSelector:@selector(videoView)]) {
        @try {
            UIView *vv = ((UIView * (*)(id, SEL))objc_msgSend)(player, @selector(videoView));
            if (vv && [vv isKindOfClass:[UIView class]] && vv.window != nil && !vv.hidden && vv.alpha > 0.01f) {
                isOnScreen = YES;
            }
        } @catch (...) {}
    }

    // Strict Guard: Badge must strictly show ONLY currently playing reel and NEVER next/offscreen reel.
    // If not playing and not on screen, this player is strictly offscreen/prefetch/idle. Reject!
    pthread_mutex_lock(&g_playerMutex);
    id active = g_activePlayingPlayer;

    if (isPlaying) {
        g_activePlayingPlayer = player;
    } else if (isOnScreen && active == player) {
        // Current visible reel is paused; retain active tracking
    } else {
        // Offscreen, prefetching, or non-active background player: STRICTLY REJECT!
        pthread_mutex_unlock(&g_playerMutex);
        return;
    }
    pthread_mutex_unlock(&g_playerMutex);

    // Extract representation ID
    NSString *repId = overrideRepId;
    if (!repId || repId.length == 0) {
        if ([player respondsToSelector:@selector(currentRepresentationId)]) {
            @try {
                repId = ((NSString * (*)(id, SEL))objc_msgSend)(player, @selector(currentRepresentationId));
            } @catch (...) {}
        }
    }
    if (!repId || repId.length == 0) return;

    // Extract video size
    CGSize sz = CGSizeZero;
    if ([player respondsToSelector:@selector(currentVideoSize)]) {
        @try {
            sz = ((CGSize (*)(id, SEL))objc_msgSend)(player, @selector(currentVideoSize));
        } @catch (...) {}
    }

    // Extract encoding tag
    NSString *tag = overrideTag;
    if (!tag && [player respondsToSelector:@selector(_currentVideoEncodingTag)]) {
        @try {
            tag = ((NSString * (*)(id, SEL))objc_msgSend)(player, @selector(_currentVideoEncodingTag));
        } @catch (...) {}
    }

    NSString *qLabel = nil;
    uint64_t bw = 0;
    // If size was not yet populated on player, lookup in representation metadata cache
    if (sz.width <= 0.0f || sz.height <= 0.0f) {
        pthread_mutex_lock(&g_cacheMutex);
        NSDictionary *dict = g_repMetadataCache[repId];
        if (dict) {
            CGFloat w = [dict[@"width"] doubleValue];
            CGFloat h = [dict[@"height"] doubleValue];
            sz = CGSizeMake(w, h);
            if (!tag || tag.length == 0) {
                tag = dict[@"tag"];
            }
            qLabel = dict[@"qualityLabel"];
            bw = [dict[@"bw"] unsignedLongLongValue];
        }
        pthread_mutex_unlock(&g_cacheMutex);
    }

    BOOL is1440 = IsRepresentation1440p(sz.width, sz.height, repId, tag, qLabel, bw);
    BOOL is1080 = !is1440 && IsRepresentation1080p(sz.width, sz.height, repId, tag, qLabel);
    CGFloat minDim = MIN(sz.width, sz.height);

    NSString *quality = is1440 ? @"1440p" : (is1080 ? @"1080p" : [NSString stringWithFormat:@"%.0fp", minDim > 0.0f ? minDim : 1080.0f]);
    NSString *resolution = (sz.width > 0.0f && sz.height > 0.0f) ? [NSString stringWithFormat:@"%.0fx%.0f", sz.width, sz.height] : (is1440 ? @"1440x2560" : @"1080x1920");

    BOOL changed = NO;
    pthread_mutex_lock(&g_stateMutex);
    if (g_isActual1440p != is1440 ||
        ![g_currentQuality isEqualToString:quality] ||
        ![g_currentResolution isEqualToString:resolution] ||
        ![g_currentRepresentationId isEqualToString:repId]) {
        g_isActual1440p = is1440;
        g_currentQuality = [quality copy];
        g_currentResolution = [resolution copy];
        g_currentRepresentationId = [repId copy];
        changed = YES;
    }
    pthread_mutex_unlock(&g_stateMutex);

    if (changed) {
        DashLog(@"[Active Playing Reel Telemetry] On-screen reel: Quality=%@ (%@, %@, %llu bps)", quality, resolution, repId, bw);
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:kInstagramDash1440pStateDidChangeNotification object:nil];
        });
    }
}


// ============================================================================
// Core Resolution-First Target Representation Selector
// ============================================================================

static id SelectTargetRepresentation_impl(NSArray *representations, BOOL isPrefetch) {
    if (!representations || ![representations isKindOfClass:[NSArray class]] || representations.count == 0) {
        return nil;
    }

    // Fast-path: If already a single-element representation array, return immediately
    if (representations.count == 1) {
        id single = representations.firstObject;
        CacheRepresentationMetadata(single);
        return single;
    }

    InstagramDash1440pMode mode = InstagramDash1440p_GetMode();
    if (mode == InstagramDash1440pMode_Disabled) {
        return representations.firstObject;
    }

    id rep1440p = nil;
    uint64_t maxBw1440p = 0;

    id rep1080p = nil;
    uint64_t maxBw1080p = 0;

    id repHighestUnder1440 = nil;
    uint64_t maxPixelsUnder1440 = 0;
    uint64_t maxBwUnder1440 = 0;

    id repHighest = nil;
    uint64_t maxPixelsGeneral = 0;
    uint64_t maxBwGeneral = 0;

    id repLowest = nil;
    uint64_t minPixelsGeneral = 0;
    uint64_t minBwGeneral = 0;

    for (id rep in representations) {
        if (!rep || IsAudioRepresentation(rep)) continue;

        CGSize sz = GetRepresentationPixelDimensions(rep);
        uint64_t pixels = (uint64_t)(sz.width * sz.height);
        uint64_t bw = GetRepresentationBitrate(rep);
        NSString *repId = GetRepresentationId(rep);
        NSString *encodingTag = GetRepresentationEncodingTag(rep);
        NSString *qualityLabel = GetRepresentationQualityLabel(rep);

        // Fast lightweight check first (zero description formatting)
        BOOL is1440 = IsRepresentation1440p(sz.width, sz.height, repId, encodingTag, qualityLabel, bw, nil);
        if (!is1440 && [rep respondsToSelector:@selector(description)]) {
            NSString *desc = [rep description];
            is1440 = IsRepresentation1440p(sz.width, sz.height, repId, encodingTag, qualityLabel, bw, desc);
        }

        BOOL is1080 = NO;
        if (!is1440) {
            is1080 = IsRepresentation1080p(sz.width, sz.height, repId, encodingTag, qualityLabel, nil);
            if (!is1080 && [rep respondsToSelector:@selector(description)]) {
                NSString *desc = [rep description];
                is1080 = IsRepresentation1080p(sz.width, sz.height, repId, encodingTag, qualityLabel, desc);
            }
        }

        DashLog(@"[Quality Selector] Candidate rep: %@ (%@, %.0fx%.0f, %llu bps, is1440=%d, is1080=%d)",
                repId, encodingTag, sz.width, sz.height, bw, is1440, is1080);

        // 1. Evaluate 1440p pool (strictly prioritize 1440p resolution)
        if (is1440) {
            if (!rep1440p || bw > maxBw1440p) {
                rep1440p = rep;
                maxBw1440p = bw;
            }
        }

        // 2. Evaluate 1080p fallback floor
        if (is1080) {
            if (!rep1080p || bw > maxBw1080p) {
                rep1080p = rep;
                maxBw1080p = bw;
            }
        }

        // 3. Track highest resolution under 1440p
        if (!is1440) {
            if (pixels > maxPixelsUnder1440) {
                maxPixelsUnder1440 = pixels;
                maxBwUnder1440 = bw;
                repHighestUnder1440 = rep;
            } else if (pixels == maxPixelsUnder1440 && bw > maxBwUnder1440) {
                maxBwUnder1440 = bw;
                repHighestUnder1440 = rep;
            }
        }

        // 4. Evaluate general max pool
        if (pixels > maxPixelsGeneral) {
            maxPixelsGeneral = pixels;
            maxBwGeneral = bw;
            repHighest = rep;
        } else if (pixels == maxPixelsGeneral && bw > maxBwGeneral) {
            maxBwGeneral = bw;
            repHighest = rep;
        }

        // 5. Evaluate general MIN pool (for Lowest-Quality: the smallest rep to lock onto — data saver)
        if (pixels > 0 && (repLowest == nil || pixels < minPixelsGeneral)) {
            minPixelsGeneral = pixels;
            minBwGeneral = bw;
            repLowest = rep;
        } else if (pixels == minPixelsGeneral && bw < minBwGeneral) {
            minBwGeneral = bw;
            repLowest = rep;
        }
    }

    id chosen = nil;
    if (mode == InstagramDash1440pMode_MaxResolution) {
        // Mode 1: Max resolution for all!
        // 1440p is STRICT priority: reels with 1440p available MUST play 1440p (no default 1080p on wifi).
        // 1080p is fallback floor if reel only has 1080p max. Strictly NO 720p.
        chosen = rep1440p ?: rep1080p ?: repHighestUnder1440 ?: repHighest ?: representations.firstObject;
        DashLog(@"[Quality Selector] Mode 1 (Max Resolution): Chosen=%@", chosen);
    } else if (mode == InstagramDash1440pMode_CellularSpoof1080p) {
        // Mode 2: Cellular data spoofed to Wi-Fi to get 1080p reels for all!
        // Capped at 1080p to prevent excessive cellular data usage, but strictly NO 720p.
        chosen = rep1080p ?: repHighestUnder1440 ?: rep1440p ?: representations.firstObject;
        DashLog(@"[Quality Selector] Mode 2 (Cellular Spoof 1080p): Chosen=%@", chosen);
    } else if (mode == InstagramDash1440pMode_CellularLowStart) {
        // Mode 3: LOCK the LOWEST rep (data saver) — stays low on every network, the opposite of Max.
        chosen = repLowest ?: representations.firstObject;
        DashLog(@"[Quality Selector] Mode 3 (Lowest Quality): Chosen=%@", chosen);
    } else if (mode == InstagramDash1440pMode_CellularABR1080) {
        // Cellular LTE: seed chunk 0 at the LOWEST rep (quality floor) so playback starts instantly and never
        // stalls on a weak cell; the <=1080 ladder (PlaylistCacheFor) lets Instagram's ABR climb up to 1080 as
        // bandwidth allows.
        chosen = repLowest ?: rep1080p ?: repHighestUnder1440 ?: representations.firstObject;
        DashLog(@"[Quality Selector] Cellular ABR (floor-start, <=1080): Chosen=%@", chosen);
    } else {
        chosen = representations.firstObject;
    }

    // Cache metadata ONLY for the chosen representation (avoids churning 10 dictionaries per query)
    if (chosen) {
        CacheRepresentationMetadata(chosen);
    }

    return chosen;
}

static id SelectTargetRepresentation(NSArray *representations, BOOL isPrefetch) {
    uint64_t t0 = ProfTicks();
    id r = SelectTargetRepresentation_impl(representations, isPrefetch);
    g_profSelectTicks.fetch_add((long long)(ProfTicks() - t0));
    g_profSelectCalls.fetch_add(1);
    ProfFlushIfDue();
    return r;
}

// ============================================================================
// Per-Playlist Selection Memoization
// Caches the chosen target representation on the playlist (or rep-array) via an
// associated object, keyed by mode, so SelectTargetRepresentation runs once per
// (owner, mode) instead of on every hooked getter / ABR tick. This restores the
// memoization the stable rewrite dropped (measured cost: ~219k scans / ~10.5s CPU).
// ============================================================================

static const char kDashTargetRepKey = 0;

@interface InstagramDashPlaylistCacheEntry : NSObject
@property (nonatomic, assign) InstagramDash1440pMode mode;
@property (nonatomic, strong) id targetRep;
@property (nonatomic, strong) NSArray *representations;  // == @[ targetRep ]
@property (nonatomic, strong) NSArray *sourceReps;       // the real ladder targetRep was chosen from
@end
@implementation InstagramDashPlaylistCacheEntry
@end

// YES if any element is a live DASH representation (class name contains "Live", e.g.
// FNFDashLiveRepresentation). Live/stitch content must not be force-overridden — FNF's live ABR
// expects a quality-selection wrapper, and returning our raw representation crashes it with
// "-[FNFDashLiveRepresentation selectedRepresentation]: unrecognized selector" (autopsy #4).
static BOOL ContainsLiveRepresentation(NSArray *reps) {
    for (id r in reps) {
        const char *cls = object_getClassName(r);
        if (cls && strstr(cls, "Live") != NULL) return YES;
    }
    return NO;
}

// Returns the memoized entry for `owner` (a playlist or a representations array),
// populating it from `origReps` on a miss. Never re-queries the owner — the caller
// passes the representations it already fetched, so no new hooked message sends are
// introduced (avoids the autopsy-#1 recursion). Thread-safe via associated objects:
// a concurrent populate just recomputes the same result.
// isSourceLadder: origReps is the playlist's REAL video ladder (only the _representationsForVideoTrack hook
// passes YES; every other caller sees the already-collapsed @[target]). FNF changes that ladder after the
// first pick: FNFDashPlaylistManager -manifestFetched: -> -[FNFDashPlaylist updateWithMediaPresentationDescription:
// playbackTime:], plus removeRepresentationWithId:/disableRepresentationWithId: (IG 445). A pick made from the
// old ladder (e.g. 720p, before the 1080p rep arrived) must not stay locked, so a changed ladder re-picks.
static InstagramDashPlaylistCacheEntry *PlaylistCacheFor(id owner, NSArray *origReps, BOOL isPrefetch, BOOL isSourceLadder) {
    if (!owner) return nil;
    InstagramDash1440pMode mode = InstagramDash1440p_GetMode();
    InstagramDashPlaylistCacheEntry *entry = objc_getAssociatedObject(owner, &kDashTargetRepKey);
    BOOL sameLadder = !isSourceLadder || ![origReps isKindOfClass:[NSArray class]] ||
                      origReps == entry.sourceReps || [origReps isEqualToArray:entry.sourceReps];
    if (entry && entry.mode == mode && sameLadder) {
        return entry;  // cache hit
    }
    if (!origReps || ![origReps isKindOfClass:[NSArray class]] || origReps.count == 0) {
        return entry;  // cannot (re)populate; return stale entry or nil
    }
    // Hands off live/stitch content (stories, live): forcing our raw rep crashes FNF's live ABR
    // (-[FNFDashLiveRepresentation selectedRepresentation]: unrecognized selector). Let FNF handle it.
    if (ContainsLiveRepresentation(origReps)) {
        return nil;
    }
    id chosen = SelectTargetRepresentation(origReps, isPrefetch);  // the one scan per (owner, mode)
    if (!chosen) {
        return entry;
    }
    BOOL repick = (entry != nil);
    entry = [[InstagramDashPlaylistCacheEntry alloc] init];
    entry.mode = mode;
    entry.targetRep = chosen;
    if (mode == InstagramDash1440pMode_CellularABR1080) {
        NSArray *capped = RepsAtMost1080(origReps);   // multi-rep <=1080 ladder → Instagram ABR adapts within it
        entry.representations = (capped.count > 0) ? capped : @[ chosen ];
    } else {
        entry.representations = @[ chosen ];           // quality lock (single rep)
    }
    entry.sourceReps = origReps;
    objc_setAssociatedObject(owner, &kDashTargetRepKey, entry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // One line per pick: the full ladder the reel offered and what was locked. If a reel still plays 720p,
    // this shows whether its manifest had a 1080p rep at all (server-side) or the lock missed it.
    NSMutableArray *ladder = [NSMutableArray array];
    for (id r in origReps) {
        if (IsAudioRepresentation(r)) continue;
        CGSize s = GetRepresentationPixelDimensions(r);
        [ladder addObject:[NSString stringWithFormat:@"%.0fx%.0f@%llukbps", s.width, s.height, GetRepresentationBitrate(r) / 1000]];
    }
    CGSize cs = GetRepresentationPixelDimensions(chosen);
    NSString *line = [NSString stringWithFormat:@"%@ [REEL] %@ mode=%ld cellular=%d ladder=[%@] chosen=%.0fx%.0f",
                      [NSDate date], repick ? @"repick" : @"pick", (long)mode, g_isCellular.load() ? 1 : 0,
                      [ladder componentsJoinedByString:@" "], cs.width, cs.height];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ AppendDashLogLine(line); });
    return entry;
}

// ============================================================================
// Objective-C Swizzle Helpers & Method Introspection
// ============================================================================

static void LogClassMethods(Class cls) {
    (void)cls;
}

static BOOL SafeSwizzleMethod(Class cls, SEL sel, IMP newImp, IMP *origImp) {
    if (!cls || !sel || !newImp) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        DashLog(@"[Swizzle FAILED] -[%s %s] does not exist!", class_getName(cls), sel_getName(sel));
        return NO;
    }

    IMP orig = method_getImplementation(m);
    if (orig == newImp) return YES;

    if (origImp && !*origImp) {
        *origImp = orig;
    }

    const char *types = method_getTypeEncoding(m);
    if (!class_addMethod(cls, sel, newImp, types)) {
        method_setImplementation(m, newImp);
    }
    DashLog(@"[Swizzle OK] Successfully swizzled -[%s %s]", class_getName(cls), sel_getName(sel));
    return YES;
}

// ============================================================================
// Quality Selector General Handler (Dispatches for any FNF Quality Selector)
// ============================================================================

static id WrapOrUpdateSelectionMetadata(id originalSelection, id targetRep) {
    if (!originalSelection || !targetRep) return targetRep;
    if (originalSelection == targetRep) return originalSelection;

    BOOL isWrapper = NO;
    static const SEL getterSelectors[] = {
        sel_registerName("selectedRepresentation"),
        sel_registerName("selectedRep"),
        sel_registerName("representation"),
        sel_registerName("videoRepresentation")
    };
    for (size_t i = 0; i < sizeof(getterSelectors)/sizeof(getterSelectors[0]); i++) {
        if ([originalSelection respondsToSelector:getterSelectors[i]]) {
            isWrapper = YES;
            break;
        }
    }

    if (!isWrapper) {
        return targetRep;
    }

    static const SEL setterSelectors[] = {
        sel_registerName("setSelectedRepresentation:"),
        sel_registerName("setSelectedRep:"),
        sel_registerName("setRepresentation:"),
        sel_registerName("setVideoRepresentation:")
    };
    BOOL set = NO;
    for (size_t i = 0; i < sizeof(setterSelectors)/sizeof(setterSelectors[0]); i++) {
        if ([originalSelection respondsToSelector:setterSelectors[i]]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(originalSelection, setterSelectors[i], targetRep);
                set = YES;
                break;
            } @catch (...) {}
        }
    }

    if (!set) {
        static NSString * const keys[] = {@"selectedRepresentation", @"selectedRep", @"representation", @"videoRepresentation"};
        for (size_t i = 0; i < sizeof(keys)/sizeof(keys[0]); i++) {
            @try {
                [originalSelection setValue:targetRep forKey:keys[i]];
                set = YES;
                break;
            } @catch (...) {}
        }
    }

    if (!set) {
        const char *ivars[] = {"_selectedRepresentation", "_selectedRep", "_representation", "_videoRepresentation"};
        for (size_t i = 0; i < sizeof(ivars)/sizeof(ivars[0]); i++) {
            Ivar ivar = class_getInstanceVariable([originalSelection class], ivars[i]);
            if (ivar) {
                object_setIvar(originalSelection, ivar, targetRep);
                set = YES;
                break;
            }
        }
    }

    return set ? originalSelection : targetRep;
}

static id HandleQualitySelection(id self, SEL _cmd, IMP origImp, const char *className) {
    id chosen = nil;
    if (origImp) {
        chosen = ((id (*)(id, SEL))origImp)(self, _cmd);
    }

    DashLog(@"[%s] selectQuality invoked, standard result: %@", className, chosen);

    if (!InstagramDash1440p_IsEnabled()) {
        if (chosen) CacheRepresentationMetadata(chosen);
        return chosen;
    }

    // Attempt to locate candidate representations from selector instance
    NSArray *reps = nil;
    if ([self respondsToSelector:@selector(representations)]) {
        @try {
            reps = [self valueForKey:@"representations"];
        } @catch (NSException *e) {}
    }
    if (!reps && [self respondsToSelector:@selector(playlist)]) {
        @try {
            id playlist = [self valueForKey:@"playlist"];
            if (playlist) {
                if ([playlist respondsToSelector:@selector(representationsForTrack:)]) {
                    reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(playlist, @selector(representationsForTrack:), 0);
                }
                if ((!reps || reps.count == 0) && [playlist respondsToSelector:@selector(allRepresentationsForTrack:)]) {
                    reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(playlist, @selector(allRepresentationsForTrack:), 0);
                }
                if ((!reps || reps.count == 0) && [playlist respondsToSelector:@selector(_representationsForVideoTrack)]) {
                    reps = ((NSArray *(*)(id, SEL))objc_msgSend)(playlist, @selector(_representationsForVideoTrack));
                }
            }
        } @catch (NSException *e) {}
    }
    if (!reps) {
        Ivar ivar = class_getInstanceVariable([self class], "_playlist");
        if (!ivar) ivar = class_getInstanceVariable([self class], "playlist");
        if (ivar) {
            id playlist = object_getIvar(self, ivar);
            if (playlist) {
                if ([playlist respondsToSelector:@selector(representationsForTrack:)]) {
                    reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(playlist, @selector(representationsForTrack:), 0);
                }
                if ((!reps || reps.count == 0) && [playlist respondsToSelector:@selector(allRepresentationsForTrack:)]) {
                    reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(playlist, @selector(allRepresentationsForTrack:), 0);
                }
                if ((!reps || reps.count == 0) && [playlist respondsToSelector:@selector(_representationsForVideoTrack)]) {
                    reps = ((NSArray *(*)(id, SEL))objc_msgSend)(playlist, @selector(_representationsForVideoTrack));
                }
            }
        }
    }
    if (!reps) {
        Ivar ivar = class_getInstanceVariable([self class], "_representations");
        if (!ivar) ivar = class_getInstanceVariable([self class], "representations");
        if (ivar) {
            reps = (NSArray *)object_getIvar(self, ivar);
        }
    }

    // Cellular ABR (<=1080): the ladder is already capped by the representationsForTrack hooks, so Instagram's
    // own pick (chosen) is an adaptive <=1080 choice — keep it; only clamp an overshoot back down. Never force a
    // single rep here (that would collapse ABR to a static 1080).
    if (InstagramDash1440p_GetMode() == InstagramDash1440pMode_CellularABR1080) {
        if (chosen && RepMaxDim(chosen) <= 1081.0f) { CacheRepresentationMetadata(chosen); return chosen; }
        id capped = (reps && [reps isKindOfClass:[NSArray class]] && reps.count > 0) ? SelectBestAtMost1080(reps) : nil;
        if (capped) return WrapOrUpdateSelectionMetadata(chosen, capped);
        if (chosen) CacheRepresentationMetadata(chosen);
        return chosen;
    }

    if (reps && [reps isKindOfClass:[NSArray class]] && reps.count > 0) {
        BOOL isPrefetch = (strstr(className, "Prefetch") != NULL);
        id targetRep = SelectTargetRepresentation(reps, isPrefetch);
        if (targetRep) {
            DashLog(@"[%s] Forcing target quality representation: %@", className, targetRep);
            return WrapOrUpdateSelectionMetadata(chosen, targetRep);
        }
    } else {
        DashLog(@"[%s] Could not extract candidate representations array; tracking standard result: %@", className, chosen);
        if (chosen) {
            CacheRepresentationMetadata(chosen);
        }
    }

    return chosen;
}

// Dedicated function pointers and hooks for each quality selector class
static id (*orig_ABRQualitySelector_selectQuality)(id self, SEL _cmd) = NULL;
static id Hook_ABRQualitySelector_SelectQuality(id self, SEL _cmd) {
    return HandleQualitySelection(self, _cmd, (IMP)orig_ABRQualitySelector_selectQuality, "FNFDashABRQualitySelector");
}

static id (*orig_DefaultQualitySelector_selectQuality)(id self, SEL _cmd) = NULL;
static id Hook_DefaultQualitySelector_SelectQuality(id self, SEL _cmd) {
    return HandleQualitySelection(self, _cmd, (IMP)orig_DefaultQualitySelector_selectQuality, "FNFDashDefaultQualitySelector");
}

static id (*orig_QualitySelector_selectQuality)(id self, SEL _cmd) = NULL;
static id Hook_QualitySelector_SelectQuality(id self, SEL _cmd) {
    return HandleQualitySelection(self, _cmd, (IMP)orig_QualitySelector_selectQuality, "FNFDashQualitySelector");
}

static id (*orig_PrefetchQualitySelector_selectQuality)(id self, SEL _cmd) = NULL;
static id Hook_PrefetchQualitySelector_SelectQuality(id self, SEL _cmd) {
    return HandleQualitySelection(self, _cmd, (IMP)orig_PrefetchQualitySelector_selectQuality, "FNFDashPrefetchQualitySelector");
}

static id (*orig_LiveQualitySelector_selectQuality)(id self, SEL _cmd) = NULL;
static id Hook_LiveQualitySelector_SelectQuality(id self, SEL _cmd) {
    return HandleQualitySelection(self, _cmd, (IMP)orig_LiveQualitySelector_selectQuality, "FNFDashLiveQualitySelector");
}

// Hook for FNFDashABRQualitySelector _selectQualityFromRepresentations:sequenceIndices:withAvailableBandwidth:
static id (*orig_ABR_selectQualitySeqIndices)(id self, SEL _cmd, NSArray *representations, std::vector<int> seqIndices, double bandwidth) = NULL;

static id Hook_ABR_SelectQualitySeqIndices(id self, SEL _cmd, NSArray *representations, std::vector<int> seqIndices, double bandwidth) {
    DashLog(@"[FNFDashABRQualitySelector] _selectQualityFromRepresentations:sequenceIndices:... called with %lu reps", (unsigned long)representations.count);
    // Lowest-Quality locks too, so force the pick for every enabled mode here.
    if (InstagramDash1440p_IsEnabled() &&
        representations && [representations isKindOfClass:[NSArray class]] && representations.count > 0) {
        // Prefer the playlist as cache owner (stable identity, shared with the getters' cache);
        // fall back to memoizing on the representations array itself.
        id owner = nil;
        Ivar plIvar = class_getInstanceVariable([self class], "_playlist");
        if (plIvar) {
            id pl = object_getIvar(self, plIvar);
            if (pl && [pl respondsToSelector:@selector(representationsForTrack:)]) {
                owner = pl;
            }
        }
        if (!owner) owner = representations;
        InstagramDashPlaylistCacheEntry *entry = PlaylistCacheFor(owner, representations, NO, NO);
        if (entry && entry.targetRep) {
            return entry.targetRep;
        }
    }
    if (orig_ABR_selectQualitySeqIndices) {
        return orig_ABR_selectQualitySeqIndices(self, _cmd, representations, seqIndices, bandwidth);
    }
    return representations.firstObject;
}

// Hook for FNFDashPlayerSizePruner
static NSArray * (*orig_sizePruner_pruneQualities)(id self, SEL _cmd, NSArray *qualities) = NULL;

static NSArray * Hook_PruneQualitiesNoOp(id self, SEL _cmd, NSArray *qualities) {
    DashLog(@"[FNFDashPlayerSizePruner] pruneQualities: called with %lu qualities", (unsigned long)qualities.count);
    if (!InstagramDash1440p_IsEnabled() && orig_sizePruner_pruneQualities) {
        return orig_sizePruner_pruneQualities(self, _cmd, qualities);
    }
    return qualities;
}

// Hook for FNFDashPlaylist representationsForTrack:
static NSArray * (*orig_playlist_representationsForTrack)(id self, SEL _cmd, NSInteger track) = NULL;

static NSArray * Hook_Playlist_RepresentationsForTrack(id self, SEL _cmd, NSInteger track) {
    NSArray *origReps = nil;
    if (orig_playlist_representationsForTrack) {
        origReps = orig_playlist_representationsForTrack(self, _cmd, track);
    }
    if (track != 0 || !InstagramDash1440p_IsEnabled() || !origReps || ![origReps isKindOfClass:[NSArray class]] || origReps.count <= 1) {
        return origReps;
    }

    InstagramDashPlaylistCacheEntry *entry = PlaylistCacheFor(self, origReps, NO, NO);
    // Collapse to the single target (quality lock) for every enabled mode, including Lowest-Quality
    // (locks the lowest rep so the reel stays low — a true data saver).
    if (entry && entry.representations) {
        return entry.representations;
    }
    return origReps;
}

// Hook for FNFDashPlaylist allRepresentationsForTrack:
static NSArray * (*orig_playlist_allRepresentationsForTrack)(id self, SEL _cmd, NSInteger track) = NULL;

static NSArray * Hook_Playlist_AllRepresentationsForTrack(id self, SEL _cmd, NSInteger track) {
    NSArray *origReps = nil;
    if (orig_playlist_allRepresentationsForTrack) {
        origReps = orig_playlist_allRepresentationsForTrack(self, _cmd, track);
    }
    if (track != 0 || !InstagramDash1440p_IsEnabled() || !origReps || ![origReps isKindOfClass:[NSArray class]] || origReps.count <= 1) {
        return origReps;
    }

    InstagramDashPlaylistCacheEntry *entry = PlaylistCacheFor(self, origReps, NO, NO);
    // Collapse to the single target (quality lock) for every enabled mode, including Lowest-Quality
    // (locks the lowest rep so the reel stays low — a true data saver).
    if (entry && entry.representations) {
        return entry.representations;
    }
    return origReps;
}

// Hook for FNFDashPlaylist _representationsForVideoTrack
static NSArray * (*orig_playlist_representationsForVideoTrack)(id self, SEL _cmd) = NULL;

static NSArray * Hook_Playlist_RepresentationsForVideoTrack(id self, SEL _cmd) {
    NSArray *origReps = nil;
    if (orig_playlist_representationsForVideoTrack) {
        origReps = orig_playlist_representationsForVideoTrack(self, _cmd);
    }
    if (!InstagramDash1440p_IsEnabled() || !origReps || ![origReps isKindOfClass:[NSArray class]] || origReps.count <= 1) {
        return origReps;
    }

    InstagramDashPlaylistCacheEntry *entry = PlaylistCacheFor(self, origReps, YES, YES);
    // Collapse to the single target (quality lock) for every enabled mode, including Lowest-Quality
    // (locks the lowest rep so the reel stays low — a true data saver).
    if (entry && entry.representations) {
        return entry.representations;
    }
    return origReps;
}

// Hook for FNFDashPlaylist defaultRepresentationForTrack:
static id (*orig_playlist_defaultRepresentationForTrack)(id self, SEL _cmd, NSInteger track) = NULL;

static id Hook_Playlist_DefaultRepresentationForTrack(id self, SEL _cmd, NSInteger track) {
    DashLog(@"[FNFDashPlaylist] defaultRepresentationForTrack:%ld invoked", (long)track);
    if (track == 0 && InstagramDash1440p_IsEnabled()) {
        NSArray *reps = nil;
        if ([self respondsToSelector:@selector(representationsForTrack:)]) {
            reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(self, @selector(representationsForTrack:), 0);
        }
        if ((!reps || reps.count == 0) && [self respondsToSelector:@selector(allRepresentationsForTrack:)]) {
            reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(self, @selector(allRepresentationsForTrack:), 0);
        }
        if ((!reps || reps.count == 0) && [self respondsToSelector:@selector(_representationsForVideoTrack)]) {
            reps = ((NSArray *(*)(id, SEL))objc_msgSend)(self, @selector(_representationsForVideoTrack));
        }
        if (reps && [reps isKindOfClass:[NSArray class]] && reps.count > 0) {
            InstagramDashPlaylistCacheEntry *entry = PlaylistCacheFor(self, reps, YES, NO);
            // Force Chunk 0 to the target for every enabled mode: Max/CellSpoof lock the high rep from the
            // first segment; Lowest-Quality locks the lowest rep (data saver, stays low).
            if (entry && entry.targetRep) {
                DashLog(@"[FNFDashPlaylist] defaultRepresentationForTrack:0 (Video) forced: %@", entry.targetRep);
                return entry.targetRep;
            }
        }
    }
    if (orig_playlist_defaultRepresentationForTrack) {
        return orig_playlist_defaultRepresentationForTrack(self, _cmd, track);
    }
    return nil;
}

// Hook for FNFDashPlaylist setDefaultRepresentation:track:
static void (*orig_playlist_setDefaultRepresentationTrack)(id self, SEL _cmd, id rep, NSInteger track) = NULL;

static void Hook_Playlist_SetDefaultRepresentationTrack(id self, SEL _cmd, id rep, NSInteger track) {
    if (track == 0 && InstagramDash1440p_IsEnabled()) {
        NSArray *reps = nil;
        if ([self respondsToSelector:@selector(representationsForTrack:)]) {
            reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(self, @selector(representationsForTrack:), 0);
        }
        if ((!reps || reps.count == 0) && [self respondsToSelector:@selector(allRepresentationsForTrack:)]) {
            reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(self, @selector(allRepresentationsForTrack:), 0);
        }
        if (reps && [reps isKindOfClass:[NSArray class]] && reps.count > 0) {
            InstagramDashPlaylistCacheEntry *entry = PlaylistCacheFor(self, reps, YES, NO);
            if (entry && entry.targetRep) {
                rep = entry.targetRep;  // override default rep to the target for every enabled mode
            }
        }
    }
    if (orig_playlist_setDefaultRepresentationTrack) {
        orig_playlist_setDefaultRepresentationTrack(self, _cmd, rep, track);
    }
}

// ============================================================================
// Hardware VP9 Decoding via VideoToolbox
// ============================================================================

typedef struct OpaqueVTDecompressionSession* VTDecompressionSessionRef;

static OSStatus (*orig_VTDecompressionSessionCreate)(
    CFAllocatorRef allocator,
    CMVideoFormatDescriptionRef videoFormatDescription,
    CFDictionaryRef videoDecoderSpecification,
    CFDictionaryRef destinationImageBufferAttributes,
    const void *outputCallback,
    VTDecompressionSessionRef *decompressionSessionOut) = NULL;

static OSStatus Hook_VTDecompressionSessionCreate(
    CFAllocatorRef allocator,
    CMVideoFormatDescriptionRef videoFormatDescription,
    CFDictionaryRef videoDecoderSpecification,
    CFDictionaryRef destinationImageBufferAttributes,
    const void *outputCallback,
    VTDecompressionSessionRef *decompressionSessionOut) {

    g_profVTCalls.fetch_add(1);   // [PROF]
    CFMutableDictionaryRef decoderSpec = NULL;
    if (videoDecoderSpecification) {
        decoderSpec = CFDictionaryCreateMutableCopy(allocator, 0, videoDecoderSpecification);
    } else {
        decoderSpec = CFDictionaryCreateMutable(allocator, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    }

    if (decoderSpec) {
        // Enforce Apple Silicon hardware video decoder specification for high-bitrate VP9 streams
        CFDictionarySetValue(decoderSpec, CFSTR("EnableHardwareAcceleratedVideoDecoder"), kCFBooleanTrue);
    }

    OSStatus status = noErr;
    if (orig_VTDecompressionSessionCreate) {
        status = orig_VTDecompressionSessionCreate(
            allocator,
            videoFormatDescription,
            decoderSpec ? decoderSpec : videoDecoderSpecification,
            destinationImageBufferAttributes,
            outputCallback,
            decompressionSessionOut);
    }
    if (status != noErr) g_profVTErr.fetch_add(1);   // [PROF] forced-HW first attempt failed

    // Resilient fallback: If forcing hardware decoder fails, retry with original specification
    // to prevent VideoToolbox from failing completely and dropping into software CPU decoding
    if (status != noErr && decoderSpec && orig_VTDecompressionSessionCreate) {
        status = orig_VTDecompressionSessionCreate(
            allocator,
            videoFormatDescription,
            videoDecoderSpecification,
            destinationImageBufferAttributes,
            outputCallback,
            decompressionSessionOut);
    }

    if (decoderSpec) {
        CFRelease(decoderSpec);
    }

    if (status == noErr && decompressionSessionOut && *decompressionSessionOut) {
        typedef OSStatus (*VTSessionSetPropertyFunc)(VTDecompressionSessionRef, CFStringRef, CFTypeRef);
        static VTSessionSetPropertyFunc s_setPropFunc = NULL;
        static dispatch_once_t propOnce;
        dispatch_once(&propOnce, ^{
            s_setPropFunc = (VTSessionSetPropertyFunc)dlsym(RTLD_DEFAULT, "VTSessionSetProperty");
        });

        if (s_setPropFunc) {
            // Guarantee real-time presentation deadlines to prevent frame dropping during 1440p DASH streaming
            s_setPropFunc(*decompressionSessionOut, CFSTR("RealTime"), kCFBooleanTrue);
        }
    }

    return status;
}

static void HookVTDecompressionSessionCreateOnce(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        struct rebinding rebindings[] = {
            {
                "VTDecompressionSessionCreate",
                (void *)Hook_VTDecompressionSessionCreate,
                (void **)&orig_VTDecompressionSessionCreate
            }
        };
        rebind_symbols(rebindings, 1);
    });
}

// ----------------------------------------------------------------------------
// FNF VP9 Session Decompression Hook
// ----------------------------------------------------------------------------

static id (*orig_vp9x_init)(id self, SEL _cmd, id delegate, void *formatDesc, CGSize videoSize, BOOL async, void *config, id pcm, NSError **error) = NULL;

static id Hook_FNFDecompressionSessionForVP9X_Init(id self, SEL _cmd, id delegate, void *formatDesc, CGSize videoSize, BOOL async, void *config, id pcm, NSError **error) {
    if (config) {
        uint8_t *cfg = (uint8_t *)config;
        // Verified FNFDecompressionConfig byte offsets from FBSharedFramework disassembly:
        // [0x59] enableVTForVP9: 1 -> Selects native VideoToolbox hardware decode path
        // [0x58] enableVTHWAcceleratedDetection: 1 -> Enables hardware engine probing
        // [0x74] fixVP9DecoderRegistrationRace: 1 -> Prevents concurrent decoder init race
        // [0x38] enableVP9VTDecodingDimensionCheck: 0 -> Bypass resolution cap for 1440p
        // [0x33] disableVTAsynchronousDecompression: 0 -> Keep async hardware decompression enabled
        // [0x34] disableVT1xRealTimePlayback: 0 -> Keep real-time 60fps presentation
        // [0x35] disableVTTemporalProcessing: 0
        cfg[0x59] = 1;
        cfg[0x58] = 1;
        cfg[0x74] = 1;
        cfg[0x38] = 0;
        cfg[0x33] = 0;
        cfg[0x34] = 0;
        cfg[0x35] = 0;
    }

    if (orig_vp9x_init) {
        return orig_vp9x_init(self, _cmd, delegate, formatDesc, videoSize, async, config, pcm, error);
    }
    return nil;
}

static BOOL (*orig_vp9x_usesSoftwareDecoder)(id self, SEL _cmd) = NULL;

static BOOL Hook_FNFDecompressionSessionForVP9X_UsesSoftwareDecoder(id self, SEL _cmd) {
    if (orig_vp9x_usesSoftwareDecoder) {   // [PROF] log the real (pre-override) decoder mode
        BOOL realSW = orig_vp9x_usesSoftwareDecoder(self, _cmd);
        (realSW ? g_profSwDecYes : g_profSwDecNo).fetch_add(1);
    }
    // Hardware accelerated via VideoToolbox
    return NO;
}

static BOOL Hook_ReturnNO(id self, SEL _cmd, id rep, BOOL isIntentional) {
    return NO;
}

// Hooks for IGFNFSelectedQualityProvider
static void (*orig_qualityProvider_videoQualitySelected)(id self, SEL _cmd, id rep, id meta, NSInteger track) = NULL;

static void Hook_QualityProvider_VideoQualitySelected(id self, SEL _cmd, id rep, id meta, NSInteger track) {
    DashLog(@"[IGFNFSelectedQualityProvider] videoQualitySelected: track=%ld rep=%@", (long)track, rep);
    if (track == 0 && rep) {
        id actualRep = ExtractRepresentationFromObject(rep);
        if (actualRep && !IsAudioRepresentation(actualRep)) {
            CacheRepresentationMetadata(actualRep);
        }
    }
    if (orig_qualityProvider_videoQualitySelected) {
        orig_qualityProvider_videoQualitySelected(self, _cmd, rep, meta, track);
    }
}

static void (*orig_qualityProvider_setVideoRep)(id self, SEL _cmd, id rep) = NULL;

static void Hook_QualityProvider_SetVideoRep(id self, SEL _cmd, id rep) {
    DashLog(@"[IGFNFSelectedQualityProvider] setVideoSelectedQualityRepresentation: %@", rep);
    if (rep) {
        id actualRep = ExtractRepresentationFromObject(rep);
        if (actualRep && !IsAudioRepresentation(actualRep)) {
            CacheRepresentationMetadata(actualRep);
        }
    }
    if (orig_qualityProvider_setVideoRep) {
        orig_qualityProvider_setVideoRep(self, _cmd, rep);
    }
}

static id (*orig_qualityProvider_videoSelectedQualityRepresentation)(id self, SEL _cmd) = NULL;

static id Hook_QualityProvider_VideoSelectedQualityRepresentation(id self, SEL _cmd) {
    id orig = nil;
    if (orig_qualityProvider_videoSelectedQualityRepresentation) {
        orig = orig_qualityProvider_videoSelectedQualityRepresentation(self, _cmd);
    }
    if (!InstagramDash1440p_IsEnabled()) {
        return orig;
    }

    if (orig) {
        CGSize sz = GetRepresentationPixelDimensions(orig);
        NSString *repId = GetRepresentationId(orig);
        NSString *tag = GetRepresentationEncodingTag(orig);
        NSString *qLabel = GetRepresentationQualityLabel(orig);
        uint64_t bw = GetRepresentationBitrate(orig);
        NSString *desc = [orig respondsToSelector:@selector(description)] ? [orig description] : @"";

        InstagramDash1440pMode mode = InstagramDash1440p_GetMode();
        if (mode == InstagramDash1440pMode_MaxResolution && IsRepresentation1440p(sz.width, sz.height, repId, tag, qLabel, bw, desc)) {
            return orig;
        }
        if (mode == InstagramDash1440pMode_CellularSpoof1080p && IsRepresentation1080p(sz.width, sz.height, repId, tag, qLabel, desc)) {
            return orig;
        }
    }

    NSArray *reps = nil;
    if ([self respondsToSelector:@selector(representations)]) {
        @try { reps = [self valueForKey:@"representations"]; } @catch (...) {}
    }
    if (!reps && [self respondsToSelector:@selector(playlist)]) {
        @try {
            id pl = [self valueForKey:@"playlist"];
            if (pl && [pl respondsToSelector:@selector(representationsForTrack:)]) {
                reps = ((NSArray *(*)(id, SEL, NSInteger))objc_msgSend)(pl, @selector(representationsForTrack:), 0);
            }
        } @catch (...) {}
    }
    if (reps && [reps isKindOfClass:[NSArray class]] && reps.count > 0) {
        id chosen = SelectTargetRepresentation(reps, NO);
        if (chosen) {
            return chosen;
        }
    }
    return orig;
}

// ============================================================================
// IGFNFVideoPlayer Hooks: Strictly Track Currently Playing On-Screen Reel
// ============================================================================

static void (*orig_FNFVideoPlayer_stateManagerTransitionToVideoStartedPlaying)(id self, SEL _cmd) = NULL;
static void Hook_FNFVideoPlayer_StateManagerTransitionToVideoStartedPlaying(id self, SEL _cmd) {
    if (orig_FNFVideoPlayer_stateManagerTransitionToVideoStartedPlaying) {
        orig_FNFVideoPlayer_stateManagerTransitionToVideoStartedPlaying(self, _cmd);
    }
    UpdateActivePlaybackTelemetryFromPlayer(self, nil, nil);
}

static void (*orig_FNFVideoPlayer_videoRepresentationIdChanged)(id self, SEL _cmd, id repId, id codec, id encodingTag, id audioRoleMetadata) = NULL;
static void Hook_FNFVideoPlayer_VideoRepresentationIdChanged(id self, SEL _cmd, id repId, id codec, id encodingTag, id audioRoleMetadata) {
    if (orig_FNFVideoPlayer_videoRepresentationIdChanged) {
        orig_FNFVideoPlayer_videoRepresentationIdChanged(self, _cmd, repId, codec, encodingTag, audioRoleMetadata);
    }
    NSString *repIdStr = [repId isKindOfClass:[NSString class]] ? repId : (repId ? [NSString stringWithFormat:@"%@", repId] : nil);
    NSString *tagStr = [encodingTag isKindOfClass:[NSString class]] ? encodingTag : (encodingTag ? [NSString stringWithFormat:@"%@", encodingTag] : nil);
    UpdateActivePlaybackTelemetryFromPlayer(self, repIdStr, tagStr);
}

static void (*orig_FNFVideoPlayer_playWithReason)(id self, SEL _cmd, NSInteger reason, id callsite) = NULL;
static void Hook_FNFVideoPlayer_PlayWithReason(id self, SEL _cmd, NSInteger reason, id callsite) {
    if (orig_FNFVideoPlayer_playWithReason) {
        orig_FNFVideoPlayer_playWithReason(self, _cmd, reason, callsite);
    }
    UpdateActivePlaybackTelemetryFromPlayer(self, nil, nil);
}

// ============================================================================
// Stories progressive-path HD force
// Progressive video is a two-tier SD/HD switch (no quality ladder). We force the HD tier by making
// -[FNFPlayerAssetLoader _isProgressiveHD] return YES — but ONLY when an HD tier actually exists
// (the loader's _videoPlaybackItem has a non-nil HDPlaybackURL), so SD-only stories never get a nil URL.
// ============================================================================

// Default ON. Read live from NSUserDefaults (registered default in the UI constructor); not a hot path.
static BOOL StoriesMaxEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_storiesMax"];
}

static BOOL (*orig__isProgressiveHD)(id, SEL) = NULL;
static BOOL Hook__isProgressiveHD(id self, SEL _cmd) {
    g_storyProg.fetch_add(1);
    ProfFlushIfDue();   // flush the [STORY] counters to the log even during story-only viewing (2s-throttled)
    if (StoriesMaxEnabled()) {
        Ivar iv = class_getInstanceVariable([self class], "_videoPlaybackItem");
        id item = iv ? object_getIvar(self, iv) : nil;   // ARC __strong id; never deref with ->
        if (item && [item respondsToSelector:@selector(HDPlaybackURL)]) {
            id hdURL = ((id (*)(id, SEL))objc_msgSend)(item, @selector(HDPlaybackURL));
            if (hdURL != nil) {                           // HD tier exists → force it
                g_storyHDForced.fetch_add(1);
                return YES;
            }
        }
    }
    return orig__isProgressiveHD ? orig__isProgressiveHD(self, _cmd) : NO;
}

// ============================================================================
// Swizzle Registration & Initialization
// ============================================================================

static void SwizzleDashClasses(void) {
    DashLog(@"Registering 1440p VP9 DASH hooks and analyzing runtime classes...");

    // 1. FNFDashPlayerSizePruner
    Class sizePrunerCls = objc_getClass("FNFDashPlayerSizePruner");
    if (sizePrunerCls) {
        LogClassMethods(sizePrunerCls);
        SafeSwizzleMethod(sizePrunerCls, sel_registerName("pruneQualities:"),
                          (IMP)Hook_PruneQualitiesNoOp, (IMP *)&orig_sizePruner_pruneQualities);
    } else {
        DashLog(@"[Warning] FNFDashPlayerSizePruner class not found");
    }

    // 2. FNFDashPlaylist
    Class playlistCls = objc_getClass("FNFDashPlaylist");
    if (playlistCls) {
        LogClassMethods(playlistCls);
        SafeSwizzleMethod(playlistCls, sel_registerName("representationsForTrack:"),
                          (IMP)Hook_Playlist_RepresentationsForTrack, (IMP *)&orig_playlist_representationsForTrack);
        SafeSwizzleMethod(playlistCls, sel_registerName("allRepresentationsForTrack:"),
                          (IMP)Hook_Playlist_AllRepresentationsForTrack, (IMP *)&orig_playlist_allRepresentationsForTrack);
        SafeSwizzleMethod(playlistCls, sel_registerName("_representationsForVideoTrack"),
                          (IMP)Hook_Playlist_RepresentationsForVideoTrack, (IMP *)&orig_playlist_representationsForVideoTrack);
        SafeSwizzleMethod(playlistCls, sel_registerName("defaultRepresentationForTrack:"),
                          (IMP)Hook_Playlist_DefaultRepresentationForTrack, (IMP *)&orig_playlist_defaultRepresentationForTrack);
        SafeSwizzleMethod(playlistCls, sel_registerName("setDefaultRepresentation:track:"),
                          (IMP)Hook_Playlist_SetDefaultRepresentationTrack, (IMP *)&orig_playlist_setDefaultRepresentationTrack);
    } else {
        DashLog(@"[Warning] FNFDashPlaylist class not found");
    }

    // 3. Multi-Class Quality Selectors: Hook selectQuality on all known selector variants
    struct QualitySelectorBinding {
        const char *name;
        IMP hook;
        IMP *orig;
    } selectors[] = {
        {"FNFDashABRQualitySelector", (IMP)Hook_ABRQualitySelector_SelectQuality, (IMP *)&orig_ABRQualitySelector_selectQuality},
        {"FNFDashDefaultQualitySelector", (IMP)Hook_DefaultQualitySelector_SelectQuality, (IMP *)&orig_DefaultQualitySelector_selectQuality},
        {"FNFDashQualitySelector", (IMP)Hook_QualitySelector_SelectQuality, (IMP *)&orig_QualitySelector_selectQuality},
        {"FNFDashPrefetchQualitySelector", (IMP)Hook_PrefetchQualitySelector_SelectQuality, (IMP *)&orig_PrefetchQualitySelector_selectQuality},
        {"FNFDashLiveQualitySelector", (IMP)Hook_LiveQualitySelector_SelectQuality, (IMP *)&orig_LiveQualitySelector_selectQuality}
    };

    for (size_t i = 0; i < sizeof(selectors) / sizeof(selectors[0]); i++) {
        Class qCls = objc_getClass(selectors[i].name);
        if (qCls) {
            LogClassMethods(qCls);
            SafeSwizzleMethod(qCls, sel_registerName("selectQuality"), selectors[i].hook, selectors[i].orig);
        } else {
            DashLog(@"[Notice] %s class not loaded in runtime", selectors[i].name);
        }
    }

    // 3b. FNFDashABRQualitySelector Sequence Indices variant
    Class abrCls = objc_getClass("FNFDashABRQualitySelector");
    if (abrCls) {
        SafeSwizzleMethod(abrCls, sel_registerName("_selectQualityFromRepresentations:sequenceIndices:withAvailableBandwidth:"),
                          (IMP)Hook_ABR_SelectQualitySeqIndices, (IMP *)&orig_ABR_selectQualitySeqIndices);
        SafeSwizzleMethod(abrCls, sel_registerName("_shouldAvoidOnABR:isIntentional:"),
                          (IMP)Hook_ReturnNO, NULL);
    }

    // 4. Force Apple VideoToolbox Hardware VP9 Decoder
    Class vp9xCls = objc_getClass("FNFDecompressionSessionForVP9X");
    if (vp9xCls) {
        SafeSwizzleMethod(vp9xCls,
                          sel_registerName("initWithDelegate:sampleBufferFormatDescription:videoSize:async:config:playerConfigManager:error:"),
                          (IMP)Hook_FNFDecompressionSessionForVP9X_Init,
                          (IMP *)&orig_vp9x_init);
        SafeSwizzleMethod(vp9xCls,
                          sel_registerName("usesSoftwareDecoder"),
                          (IMP)Hook_FNFDecompressionSessionForVP9X_UsesSoftwareDecoder,
                          (IMP *)&orig_vp9x_usesSoftwareDecoder);
    }

    // 5. Active Telemetry Observers
    Class qualityProviderCls = objc_getClass("IGFNFSelectedQualityProvider");
    if (qualityProviderCls) {
        LogClassMethods(qualityProviderCls);
        SafeSwizzleMethod(qualityProviderCls, sel_registerName("videoQualitySelected:playerMetadata:trackType:"),
                          (IMP)Hook_QualityProvider_VideoQualitySelected, (IMP *)&orig_qualityProvider_videoQualitySelected);
        SafeSwizzleMethod(qualityProviderCls, sel_registerName("setVideoSelectedQualityRepresentation:"),
                          (IMP)Hook_QualityProvider_SetVideoRep, (IMP *)&orig_qualityProvider_setVideoRep);
        SafeSwizzleMethod(qualityProviderCls, sel_registerName("videoSelectedQualityRepresentation"),
                          (IMP)Hook_QualityProvider_VideoSelectedQualityRepresentation, (IMP *)&orig_qualityProvider_videoSelectedQualityRepresentation);
    }

    // 6. Active On-Screen Reel Video Player (Strictly active playback only, no offscreen/prefetch)
    Class videoPlayerCls = objc_getClass("IGFNFVideoPlayer");
    if (videoPlayerCls) {
        SafeSwizzleMethod(videoPlayerCls, sel_registerName("_stateManagerTransitionToVideoStartedPlaying"),
                          (IMP)Hook_FNFVideoPlayer_StateManagerTransitionToVideoStartedPlaying,
                          (IMP *)&orig_FNFVideoPlayer_stateManagerTransitionToVideoStartedPlaying);
        SafeSwizzleMethod(videoPlayerCls, sel_registerName("videoRepresentationIdChanged:codec:encodingTag:audioRoleMetadata:"),
                          (IMP)Hook_FNFVideoPlayer_VideoRepresentationIdChanged,
                          (IMP *)&orig_FNFVideoPlayer_videoRepresentationIdChanged);
        SafeSwizzleMethod(videoPlayerCls, sel_registerName("playWithReason:callsiteContext:"),
                          (IMP)Hook_FNFVideoPlayer_PlayWithReason,
                          (IMP *)&orig_FNFVideoPlayer_playWithReason);
    }

    // 7. Stories progressive HD force: -[FNFPlayerAssetLoader _isProgressiveHD] (B16@0:8, register-only).
    // Guard on the exact type encoding so a renamed/changed private method degrades to "no effect", not a crash.
    Class loaderCls = objc_getClass("FNFPlayerAssetLoader");
    if (loaderCls) {
        Method m = class_getInstanceMethod(loaderCls, sel_registerName("_isProgressiveHD"));
        const char *enc = m ? method_getTypeEncoding(m) : NULL;
        if (m && enc && strcmp(enc, "B16@0:8") == 0) {
            SafeSwizzleMethod(loaderCls, sel_registerName("_isProgressiveHD"),
                              (IMP)Hook__isProgressiveHD, (IMP *)&orig__isProgressiveHD);
        } else {
            DashLog(@"[STORY] _isProgressiveHD missing or unexpected encoding (%s); skipping stories HD force", enc ? enc : "nil");
        }
    }

    DashLog(@"1440p VP9 DASH hook registration pass finished");
}

// ============================================================================
// Battery / Thermal Field Tracking  (TEMPORARY — remove after the 2-day track)
// Appends a timestamped thermal state + battery level to Documents/InstagramBattery.log
// on each thermal-state change plus a 5-minute heartbeat, so power/cooling can be tracked
// over days without a Mac. Self-contained (no dependency on the [PROF] instrumentation).
// ============================================================================

static NSString *BatteryLogPath(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docDir = paths.firstObject ?: NSTemporaryDirectory();
    return [docDir stringByAppendingPathComponent:@"InstagramBattery.log"];
}

static NSString *ThermalStateName(NSProcessInfoThermalState s) {
    switch (s) {
        case NSProcessInfoThermalStateNominal:  return @"nominal";
        case NSProcessInfoThermalStateFair:     return @"fair";
        case NSProcessInfoThermalStateSerious:  return @"serious";
        case NSProcessInfoThermalStateCritical: return @"critical";
    }
    return @"unknown";
}

static void BatteryLogSample(NSString *reason) {
    @autoreleasepool {
        NSProcessInfo *pi = [NSProcessInfo processInfo];
        UIDevice *dev = [UIDevice currentDevice];
        float level = dev.batteryLevel;  // -1.0 if unavailable
        UIDeviceBatteryState bs = dev.batteryState;
        NSString *bstate = (bs == UIDeviceBatteryStateCharging) ? @"charging" :
                           (bs == UIDeviceBatteryStateFull)     ? @"full" :
                           (bs == UIDeviceBatteryStateUnplugged)? @"unplugged" : @"unknown";
        NSString *line = [NSString stringWithFormat:
            @"%@  thermal=%@  battery=%@  state=%@  lowPower=%@  mode=%ld  [%@]\n",
            [[NSDate date] description],
            ThermalStateName(pi.thermalState),
            (level >= 0.0f) ? [NSString stringWithFormat:@"%.0f%%", level * 100.0f] : @"n/a",
            bstate,
            pi.isLowPowerModeEnabled ? @"YES" : @"NO",
            (long)InstagramDash1440p_GetMode(),
            reason];
        FILE *f = fopen(BatteryLogPath().UTF8String, "a");
        if (f) { fputs(line.UTF8String, f); fclose(f); }
    }
}

static void StartBatteryTracking(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [UIDevice currentDevice].batteryMonitoringEnabled = YES;
            BatteryLogSample(@"launch");
            [[NSNotificationCenter defaultCenter] addObserverForName:NSProcessInfoThermalStateDidChangeNotification
                                                              object:nil
                                                               queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(NSNotification * _Nonnull note) {
                BatteryLogSample(@"thermal-change");
            }];
            NSTimer *hb = [NSTimer timerWithTimeInterval:300.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
                BatteryLogSample(@"heartbeat");
            }];
            [[NSRunLoop mainRunLoop] addTimer:hb forMode:NSRunLoopCommonModes];
        });
    });
}

static void ApplyAllDash1440pSwizzles(void) {
    static pthread_mutex_t s_mutex = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&s_mutex);
    SwizzleDashClasses();
    pthread_mutex_unlock(&s_mutex);
}

void InstagramDash1440p_Init(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        DashLog(@"==================================================================");
        DashLog(@"Initializing Ultra-HD 1440p VP9 DASH Video Engine for Instagram");
        DashLog(@"Active Reels & Feed Prefetchers: 1440p Priority, 1080p Fallback Floor");
        DashLog(@"Apple VideoToolbox VP9 Hardware/Hybrid Decoder Enabled");
        DashLog(@"==================================================================");

        // Boot NETWORK-AWARE: on a Wi-Fi cold start, enforce Max (1440p) immediately so the very first reel is
        // 1440p without waiting for the fallback dylib. On cellular, boot neutral (Disabled); the auto-fallback
        // dylib sets the real cellular mode (5G→Max, LTE→ABR≤1080) right after launch. A persisted mode is
        // intentionally NOT restored. (IsCellularData is already the un-spoofed detector used by RefreshNetwork.)
        g_dashMode = InstagramWifiSpoofer_IsCellularData() ? InstagramDash1440pMode_Disabled
                                                           : InstagramDash1440pMode_MaxResolution;
        InstagramDash1440p_RefreshNetwork();   // stores cellular cache + syncs spoofer per the mode just set

        HookVTDecompressionSessionCreateOnce();
        ApplyAllDash1440pSwizzles();
        StartBatteryTracking();   // TEMP: 2-day battery/thermal field log → Documents/InstagramBattery.log

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                           object:nil
                                                            queue:[NSOperationQueue mainQueue]
                                                       usingBlock:^(NSNotification * _Nonnull note) {
            DashLog(@"UIApplicationDidFinishLaunchingNotification received, refreshing swizzles");
            ApplyAllDash1440pSwizzles();
        }];

        // Re-check real network on every foreground so Wi-Fi↔cellular switches take effect.
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                           object:nil
                                                            queue:[NSOperationQueue mainQueue]
                                                       usingBlock:^(NSNotification * _Nonnull note) {
            InstagramDash1440p_RefreshNetwork();
        }];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ApplyAllDash1440pSwizzles();
        });
    });
}

__attribute__((constructor))
static void InstagramDash1440pAutoInit(void) {
    InstagramDash1440p_Init();
}