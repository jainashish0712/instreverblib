// Instagram1440pAutoFallback.m
// ---------------------------------------------------------------------------
// SEPARATE, STANDALONE dylib — load it ALONGSIDE the main tweak to add automatic
// "never stuck" behaviour; REMOVE the file to disable. It does NOT modify the main
// dylib: it drives the DASH mode through the main tweak's already-exported C symbols.
//
// What it does: when a Reel STALLS while you're in Max (1440p) mode, it drops the
// global DASH mode to 1080p (CellularSpoof) and nudges the stalled player to re-buffer
// at the lower rep — so a weak-signal reel recovers WITHOUT a full close/reopen. It
// stays at 1080p afterwards (matching "try 1440p, drop to 1080p when it sticks"); bump
// back to Max yourself from the HUD when you have signal.
//
// Grounded in FBSharedFramework (verified this session):
//   -[IGFNFVideoPlayer _playerItemDidStall:]  — exact, event-driven stall callback (we hook it)
//   -[IGFNFVideoPlayer prepareToPlay]          — zero-arg reload nudge (we call it; no ABI risk)
//   -[IGFNFVideoPlayer videoView]              — on-screen gate (rescue only the reel you're watching)
// We deliberately AVOID currentTime/seekToTime: their return/arg is a SIMD struct
// (ARM64 struct-ABI hazard, CLAUDE.md bug #2) — prepareToPlay re-primes without that risk.
// ---------------------------------------------------------------------------

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

// InstagramDash1440pMode values (mirror of the main tweak's enum; kept as literals so this
// file stays header-free and truly standalone).
enum { kAFModeMax = 0, kAFMode1080 = 1, kAFModeLowest = 2, kAFModeDisabled = 3 };

// Main-tweak exported symbols (InstagramDash1440pMode is NS_ENUM(NSInteger) == long on arm64).
typedef long (*AFGetModeFn)(void);
typedef void (*AFSetModeFn)(long);

static AFGetModeFn g_getMode = NULL;
static AFSetModeFn g_setMode = NULL;
static BOOL g_resolved = NO;

static void AF_Resolve(void) {
    if (g_resolved) return;
    g_getMode = (AFGetModeFn)dlsym(RTLD_DEFAULT, "InstagramDash1440p_GetMode");
    g_setMode = (AFSetModeFn)dlsym(RTLD_DEFAULT, "InstagramDash1440p_SetMode");
    g_resolved = YES;   // resolve once; nil stays nil (main tweak not loaded) → we no-op safely
}

// ---------------------------------------------------------------------------
// Logging (Documents/autofallback.log) — doubles as the on-device self-check: a line is
// written when the hook installs and on every rescue, so you can confirm it actually fired.
// ---------------------------------------------------------------------------
static void AF_Log(NSString *line) {
    @try {
        NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *dir = paths.firstObject ?: NSTemporaryDirectory();
        NSString *path = [dir stringByAppendingPathComponent:@"autofallback.log"];
        NSString *stamped = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], line];
        FILE *f = fopen(path.UTF8String, "a");
        if (f) { fwrite(stamped.UTF8String, 1, strlen(stamped.UTF8String), f); fclose(f); }
    } @catch (...) {}
}

// Rescue only the reel actually on screen (a stalled prefetch player shouldn't drop everyone's quality).
// If the player can't tell us its view, allow the rescue (fail-open toward "never stuck").
static BOOL AF_IsOnScreen(id player) {
    SEL vvSel = sel_registerName("videoView");
    if (![player respondsToSelector:vvSel]) {
        vvSel = sel_registerName("viewabilityVideoView");
        if (![player respondsToSelector:vvSel]) return YES;
    }
    UIView *v = nil;
    @try { v = ((UIView *(*)(id, SEL))objc_msgSend)(player, vvSel); } @catch (...) { return YES; }
    if (![v isKindOfClass:[UIView class]]) return NO;
    return (v.window != nil && !v.hidden && v.alpha > 0.01f);
}

static void AF_OnStall(id player) {
    if (!player) return;
    AF_Resolve();
    if (!g_getMode || !g_setMode) return;          // main tweak not present → nothing to drive
    if (g_getMode() != kAFModeMax) return;         // only auto-drop FROM Max (1440p); other modes left alone
    if (!AF_IsOnScreen(player)) return;            // only the reel you're watching

    g_setMode(kAFMode1080);                         // drop to 1080p — this auto-invalidates the main tweak's
                                                    // per-playlist quality lock (cache is keyed by mode)
    SEL prep = sel_registerName("prepareToPlay");   // nudge the stalled player to re-buffer at the lower rep
    if ([player respondsToSelector:prep]) {
        @try { ((void (*)(id, SEL))objc_msgSend)(player, prep); } @catch (...) {}
    }
    AF_Log(@"[rescue] reel stalled in Max → dropped to 1080p + prepareToPlay");
}

// ---------------------------------------------------------------------------
// Hook -[IGFNFVideoPlayer _playerItemDidStall:]
// ---------------------------------------------------------------------------
static void (*g_orig_didStall)(id, SEL, id) = NULL;

static void AF_Hook_DidStall(id self, SEL _cmd, id item) {
    if (g_orig_didStall) g_orig_didStall(self, _cmd, item);   // never swallow Instagram's own handling
    AF_OnStall(self);
}

static void AF_InstallStallHook(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class cls = objc_getClass("IGFNFVideoPlayer");    // not loaded until FBSharedFramework is up → we retry
    if (!cls) return;
    SEL sel = sel_registerName("_playerItemDidStall:");
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP newImp = (IMP)AF_Hook_DidStall;
    IMP cur = method_getImplementation(m);
    if (cur == newImp) { installed = YES; return; }
    g_orig_didStall = (void (*)(id, SEL, id))cur;
    method_setImplementation(m, newImp);
    installed = YES;
    AF_Log(@"[init] stall hook installed on -[IGFNFVideoPlayer _playerItemDidStall:]");
}

__attribute__((constructor))
static void AutoFallbackInit(void) {
    AF_Log(@"[init] Instagram1440pAutoFallback.dylib loaded");
    AF_InstallStallHook();   // try immediately (usually too early — class not loaded yet)

    // Retry once the app/frameworks are up; idempotent (installs at most once).
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
        object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { AF_InstallStallHook(); }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { AF_InstallStallHook(); }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ AF_InstallStallHook(); });
}
