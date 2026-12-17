// InstagramHighResImagesB.m
// "Images: Max" mode. Hook targets verified in FBSharedFramework (IG V2.6.0) ObjC method tables:
//   -[IGPhoto imageTypedURLForWidth:]            @24@0:8d16
//   -[IGPhoto coverImageTypedURLForWidth:]       @24@0:8d16
//   -[IGPhoto imageTypedURLForSize:]             @32@0:8{CGSize=dd}16
//   (-imageURLForWidth: / -imageURLForSize: return NSURL = [typed url]; deliberately not hooked)
//   -[IGPhoto size]                              {CGSize=dd}16@0:8   (original media size, px)
//   -[IGPhoto _smartfetchImageURLForContainerWidth:scaleFactor:cdnAllowList:qplLogger:
//             loggingRequestId:allowedLevelOfLinearUnderfetch:] @64@0:8d16d24@32@40q48d56
//   -[IGImageURL scansProfile] / -[IGImageBaseURL scansProfile]   @16@0:8
// All arguments of every hooked method fit in registers (no stack args → no ABI risk, CLAUDE.md bug #2).
// Every hook passes straight through to the original when the mode is OFF.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Photos/Photos.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <pthread.h>
#import <stdatomic.h>
#import "InstagramHighResImagesB.h"

// Runtime source-strategy knob so we can A/B on-device without a rebuild:
//   0 = Off, 1 = Max (largest of both arrays), 2 = Orig (originalImageVersions only), 3 = Proc (processedImageVersions only)
static NSString * const kHighResDefaultsKey = @"InstagramHighResImagesB_mode";
static volatile int g_hiResMode = 0;
// Hooks are installed only after the user toggles Manual IN THIS SESSION — never from saved state at launch.
// This is what makes a launch unable to crash from a hook even if Manual was left on last time.
static volatile BOOL g_activated = NO;

// Upper bound we ask Instagram's own pickers for. Larger than any candidate IG serves today
// (1080 / 1440 wide), so the picker returns its largest variant; bounded so we never send
// absurd sizes to the CDN.
static const double kMaxRequestPx = 2160.0;

// Minimum requested width to act on. Excludes avatars / tiny UI images but catches the full-screen photo
// whether the app passes width in points (~393) or pixels (~1179). Manual mode only records (no download
// cost), so a low bar is safe; the photo you open loads last, so it wins over any grid thumbnails recorded
// earlier. (If Auto is re-enabled later, give it a separate higher bar to avoid upgrading grid thumbnails.)
static double MinUpgradeWidth(void) { return 200.0; }

static _Atomic long long g_cntSmartFetch = 0;
static _Atomic long long g_cntWidth = 0;
static _Atomic long long g_cntSize = 0;
static _Atomic long long g_cntScans = 0;
static _Atomic long long g_maxW = 0, g_maxH = 0;     // largest image variant Instagram actually handed back
static _Atomic long long g_maxOrigW = 0;             // largest original upload width seen (IGPhoto -size)

// Records the width x height of a returned image URL object (IGImageURL has -width/-height, @16@0:8 → d).
static id RecordResult(id url) {
    static SEL wSel, hSel;
    if (!wSel) { wSel = sel_registerName("width"); hSel = sel_registerName("height"); }
    Method wm = url ? class_getInstanceMethod(object_getClass(url), wSel) : NULL;
    const char *wt = wm ? method_getTypeEncoding(wm) : NULL;
    if (wt && wt[0] == 'd' && [url respondsToSelector:hSel]) {   // only trust double-returning getters
        long long w = (long long)((double (*)(id, SEL))objc_msgSend)(url, wSel);
        long long h = (long long)((double (*)(id, SEL))objc_msgSend)(url, hSel);
        if (w > atomic_load(&g_maxW)) { atomic_store(&g_maxW, w); atomic_store(&g_maxH, h); }
    }
    return url;
}

// ---------------------------------------------------------------------------
// Auto-upgrade + self-check: return the LARGEST image URL the app ALREADY holds for this photo
// (IGPhoto._originalImageVersions / _processedImageVersions, NSArrays of IGImageURL). If the app
// received the source-res (e.g. 3072-wide) URL but was merely *selecting* a smaller one, this
// surfaces it with NO network call. The log tells us whether source-res is actually present.
// ---------------------------------------------------------------------------
static double IGImageURLDim(id url, SEL sel) {
    if (!url || ![url respondsToSelector:sel]) return 0.0;
    Method m = class_getInstanceMethod(object_getClass(url), sel);
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    return (t && t[0] == 'd') ? ((double (*)(id, SEL))objc_msgSend)(url, sel) : 0.0;  // trust only double getters
}
static double IGImageURLWidth(id url)  { static SEL s; if (!s) s = sel_registerName("width");  return IGImageURLDim(url, s); }
static double IGImageURLHeight(id url) { static SEL s; if (!s) s = sel_registerName("height"); return IGImageURLDim(url, s); }

static NSArray *PhotoVersionsIvar(id photo, const char *name) {
    Ivar iv = class_getInstanceVariable(object_getClass(photo), name);
    id arr = iv ? object_getIvar(photo, iv) : nil;
    return [arr isKindOfClass:[NSArray class]] ? (NSArray *)arr : nil;
}

// Largest IGImageURL the app already holds (across both arrays).
static id LargestExistingImageURL(id photo) {
    id best = nil; double bestW = 0.0;
    const char *lists[2] = { "_originalImageVersions", "_processedImageVersions" };
    for (int i = 0; i < 2; i++) {
        for (id u in PhotoVersionsIvar(photo, lists[i])) {
            double w = IGImageURLWidth(u);
            if (w > bestW) { bestW = w; best = u; }
        }
    }
    return best;
}

// Largest IGImageURL for the last full-screen photo — used by the on-demand Fetch button (Manual mode).
// Stored strong (ARC) so it survives even if the owning IGPhoto is released. g_lastPk + g_lastLocalW feed the
// web-API fallback (fetch a bigger original than the app holds, only if it actually beats the local best).
static id g_lastHiResImageURL = nil;
static NSString *g_lastPk = nil;       // media pk of the last full-screen photo (web fallback target)
static double g_lastLocalW = 0.0;      // width of the largest IGImageURL the app already holds
static pthread_mutex_t g_lastURLMtx = PTHREAD_MUTEX_INITIALIZER;

static NSString * const kWebAppID = @"936619743392459";   // instagram.com web client-id

static NSString *PhotoMediaID(id photo) {
    static SEL s; if (!s) s = sel_registerName("mediaID");
    if (![photo respondsToSelector:s]) return nil;
    id v = ((id (*)(id, SEL))objc_msgSend)(photo, s);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

// Log file: Documents/imglog/hires.log
static NSString *HiResLogPath(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject ?: NSTemporaryDirectory();
    NSString *dir = [doc stringByAppendingPathComponent:@"imglogB"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return [dir stringByAppendingPathComponent:@"hiresB.log"];
}
static NSString *VersionsDims(NSArray *arr) {
    NSMutableArray *d = [NSMutableArray array];
    for (id u in arr) { double w = IGImageURLWidth(u), h = IGImageURLHeight(u); if (w > 0) [d addObject:[NSString stringWithFormat:@"%.0fx%.0f", w, h]]; }
    return [d componentsJoinedByString:@","];
}
// Log the available versions once per mediaID (capped) so we can see if source-res is present.
static void LogPhotoVersionsOnce(id photo) {
    static NSMutableSet *seen; static NSUInteger count; static pthread_mutex_t mtx = PTHREAD_MUTEX_INITIALIZER;
    NSString *mid = PhotoMediaID(photo); if (!mid.length) return;
    BOOL go = NO;
    pthread_mutex_lock(&mtx);
    if (!seen) seen = [NSMutableSet set];
    if (![seen containsObject:mid] && count < 80) { [seen addObject:mid]; count++; go = YES; }
    pthread_mutex_unlock(&mtx);
    if (!go) return;
    id best = LargestExistingImageURL(photo);
    NSString *line = [NSString stringWithFormat:@"%@  mediaID=%@  orig=[%@]  proc=[%@]  largest=%.0fx%.0f\n",
                      [NSDate date], mid, VersionsDims(PhotoVersionsIvar(photo, "_originalImageVersions")),
                      VersionsDims(PhotoVersionsIvar(photo, "_processedImageVersions")),
                      IGImageURLWidth(best), IGImageURLHeight(best)];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        NSString *p = HiResLogPath();
        NSNumber *sz = [[NSFileManager defaultManager] attributesOfItemAtPath:p error:nil][NSFileSize];
        FILE *f = fopen(p.UTF8String, (sz && sz.unsignedLongLongValue > (1024ULL * 1024ULL)) ? "w" : "a");
        if (f) { fputs(line.UTF8String, f); fclose(f); }
    });
}

// For every full-screen photo request (ALL modes): log once, record stats, and stash the largest URL so the
// Manual-mode Fetch button can upgrade it on demand. Returns the largest existing IGImageURL.
static id RecordFullScreenPhoto(id photo) {
    LogPhotoVersionsOnce(photo);
    id best = LargestExistingImageURL(photo);
    if (best) {
        double w = IGImageURLWidth(best), h = IGImageURLHeight(best);
        if ((long long)w > atomic_load(&g_maxW)) { atomic_store(&g_maxW, (long long)w); atomic_store(&g_maxH, (long long)h); }
        NSString *mid = PhotoMediaID(photo);                 // "pk_ownerid" → pk
        NSString *pk = mid;
        if (mid.length) { NSRange us = [mid rangeOfString:@"_"]; if (us.location != NSNotFound) pk = [mid substringToIndex:us.location]; }
        pthread_mutex_lock(&g_lastURLMtx);
        g_lastHiResImageURL = best; g_lastPk = pk; g_lastLocalW = w;
        pthread_mutex_unlock(&g_lastURLMtx);
    }
    return best;
}

BOOL InstagramHighResImagesB_IsEnabled(void) { return g_hiResMode != 0; }

int InstagramHighResImagesB_GetMode(void) { return g_hiResMode; }

void InstagramHighResImagesB_SetMode(int mode) {
    if (mode < 0 || mode > 2) mode = 0;
    g_hiResMode = mode;
    [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:kHighResDefaultsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

int InstagramHighResImagesB_CycleMode(void) {
    // Auto (1) disabled — manual on-click "view" only. Toggle Off(0) ↔ Manual(2).
    int next = (g_hiResMode == 2) ? 0 : 2;
    InstagramHighResImagesB_SetMode(next);
    return next;
}

void InstagramHighResImagesB_SetEnabled(BOOL enabled) { InstagramHighResImagesB_SetMode(enabled ? 1 : 0); }

NSString *InstagramHighResImagesB_GetModeName(int mode) {
    switch (mode) { case 1: return @"Img Auto"; case 2: return @"Img Manual"; default: return @"Img Off"; }
}

NSString *InstagramHighResImagesB_GetStatsString(void) {
    return [NSString stringWithFormat:@"img %@ got=%lldx%lld orig=%lld sf=%lld w=%lld sz=%lld scan=%lld",
            InstagramHighResImagesB_GetModeName(g_hiResMode),
            atomic_load(&g_maxW), atomic_load(&g_maxH), atomic_load(&g_maxOrigW),
            atomic_load(&g_cntSmartFetch), atomic_load(&g_cntWidth),
            atomic_load(&g_cntSize), atomic_load(&g_cntScans)];
}

// Original media width in pixels (0 if unknown).
static double OriginalWidthPx(id photo) {
    static SEL sizeSel;
    if (!sizeSel) sizeSel = sel_registerName("size");
    if (![photo respondsToSelector:sizeSel]) return 0.0;
    CGSize s = ((CGSize (*)(id, SEL))objc_msgSend)(photo, sizeSel);
    if (!(s.width > 0.0 && s.width < 100000.0)) return 0.0;
    if ((long long)s.width > atomic_load(&g_maxOrigW)) atomic_store(&g_maxOrigW, (long long)s.width);
    return s.width;
}

static double MaxTargetWidth(id photo, double requested) {
    return MAX(requested, MAX(OriginalWidthPx(photo), kMaxRequestPx));
}

// Auto-mode swap with a type guarantee: the largest URL replaces the original result only when it is the
// same class. Returning a different class crashed launch: -[IGPhoto imageURLForWidth:] returns an NSURL
// ([[self imageTypedURLForWidth:] url], 80 call sites in Instagram) and got an IGImageURL back.
static id UpgradeOrOriginal(id photo, id orig, _Atomic long long *counter) {
    id b = RecordFullScreenPhoto(photo);
    if (g_hiResMode != 1 || !b || !orig || ![b isKindOfClass:[orig class]]) return orig;
    atomic_fetch_add(counter, 1);
    return b;
}

// ---------------------------------------------------------------------------
// Fix 1: SmartFetch — no underfetch, request a box at least as wide as the original upload.
// ---------------------------------------------------------------------------
typedef id (*SmartFetchIMP)(id, SEL, double, double, id, id, NSInteger, double);
static SmartFetchIMP orig_smartfetch = NULL;
static id Hook_SmartFetch(id self, SEL _cmd, double containerWidth, double scaleFactor,
                          id cdnAllowList, id qplLogger, NSInteger loggingRequestId, double underfetch) {
    id o = RecordResult(orig_smartfetch(self, _cmd, containerWidth, scaleFactor, cdnAllowList, qplLogger, loggingRequestId, underfetch));
    return (g_hiResMode && containerWidth >= MinUpgradeWidth()) ? UpgradeOrOriginal(self, o, &g_cntSmartFetch) : o;
}

// ---------------------------------------------------------------------------
// Fix 3: typed candidate pickers. -imageURLForWidth: / -imageURLForSize: are NOT hooked: they return
// NSURL and call these typed getters through objc_msgSend, so they pick up the upgrade on their own.
// ---------------------------------------------------------------------------
typedef id (*WidthIMP)(id, SEL, double);
static WidthIMP orig_imageTypedURLForWidth = NULL;
static WidthIMP orig_coverImageTypedURLForWidth = NULL;

static inline double HiResWidth(id self, double width) {
    if (!g_hiResMode) return width;
    atomic_fetch_add(&g_cntWidth, 1);
    return MaxTargetWidth(self, width);
}
static id Hook_ImageTypedURLForWidth(id self, SEL _cmd, double w) {
    id o = RecordResult(orig_imageTypedURLForWidth(self, _cmd, w));
    return (g_hiResMode && w >= MinUpgradeWidth()) ? UpgradeOrOriginal(self, o, &g_cntWidth) : o;
}
static id Hook_CoverImageTypedURLForWidth(id self, SEL _cmd, double w) {
    id o = RecordResult(orig_coverImageTypedURLForWidth(self, _cmd, w));
    return (g_hiResMode && w >= MinUpgradeWidth()) ? UpgradeOrOriginal(self, o, &g_cntWidth) : o;
}

typedef id (*SizeIMP)(id, SEL, CGSize);
static SizeIMP orig_imageTypedURLForSize = NULL;

static inline CGSize HiResSize(id self, CGSize s) {
    if (!g_hiResMode || s.width <= 0.0 || s.height <= 0.0) return s;
    atomic_fetch_add(&g_cntSize, 1);
    double k = MaxTargetWidth(self, s.width) / s.width;   // keep aspect ratio
    return CGSizeMake(s.width * k, s.height * k);
}
static id Hook_ImageTypedURLForSize(id self, SEL _cmd, CGSize s) {
    id o = RecordResult(orig_imageTypedURLForSize(self, _cmd, s));
    return (g_hiResMode && s.width >= MinUpgradeWidth()) ? UpgradeOrOriginal(self, o, &g_cntSize) : o;
}

// ---------------------------------------------------------------------------
// Fix 2: no scans profile → the progressive JPEG is not cut off at an intermediate scan.
// A nil profile is a normal state (-[IGImageBaseURL initWithURL:] never sets one).
// ---------------------------------------------------------------------------
typedef id (*GetterIMP)(id, SEL);
static GetterIMP orig_imageURL_scansProfile = NULL;
static GetterIMP orig_imageBaseURL_scansProfile = NULL;

static id Hook_ImageURL_ScansProfile(id self, SEL _cmd) {
    // Auto mode only, and only for LARGE images; keep the cutoff for thumbnails (don't fetch their full JPEG).
    if (g_hiResMode == 1 && IGImageURLWidth(self) >= MinUpgradeWidth()) { atomic_fetch_add(&g_cntScans, 1); return nil; }
    return orig_imageURL_scansProfile(self, _cmd);
}
static id Hook_ImageBaseURL_ScansProfile(id self, SEL _cmd) {
    if (g_hiResMode == 1 && IGImageURLWidth(self) >= MinUpgradeWidth()) { atomic_fetch_add(&g_cntScans, 1); return nil; }
    return orig_imageBaseURL_scansProfile(self, _cmd);
}

// ---------------------------------------------------------------------------
// Manual mode: on-demand Fetch. Downloads the last full-screen photo's largest URL (tracked by the hooks)
// and swaps it onto the largest visible UIImageView. We can't RE the app's view→media map, so we use the
// recorded URL + a generic visible-image-view walk. Shown only in Manual mode via a small corner window.
// ---------------------------------------------------------------------------
static UIWindow *g_fetchWindow = nil;
static UIButton *g_fetchBtn = nil;

// Append one line to Documents/imglog/hires.log (same 1 MB-cap rotation as LogPhotoVersionsOnce).
static void HiResLogLine(NSString *line) {
    NSString *stamped = [NSString stringWithFormat:@"%@  %@\n", [NSDate date], line];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        NSString *p = HiResLogPath();
        NSNumber *sz = [[NSFileManager defaultManager] attributesOfItemAtPath:p error:nil][NSFileSize];
        FILE *f = fopen(p.UTF8String, (sz && sz.unsignedLongLongValue > (1024ULL * 1024ULL)) ? "w" : "a");
        if (f) { fputs(stamped.UTF8String, f); fclose(f); }
    });
}

#define kHiResMinDim 3000.0   // deliver (show + save) ONLY when a candidate's width OR height exceeds this

// Defined with the save machinery further below; needed by the delivery helpers.
static void SaveImageDataToPhotos(NSData *data, NSString *pk, double w, double h);

// (B approach) Present the downloaded source-res image in the dylib's OWN full-screen pinch-to-zoom overlay,
// instead of swapping Instagram's in-app view. Defined after HiResActiveWindowScene (which it uses).
static void PresentZoomOverlay(UIImage *img);

// RED badge on the HD button, showing the MAX resolution available, used ONLY when no true source-res
// (>3000px) exists. Auto-restores to "HD" after a few seconds. Success is silent — this is the only indicator.
// A monotonic token makes the latest badge win. Main-thread only.
static int g_badgeSeq = 0;
static void HiResRedBadge(NSString *res) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_fetchBtn) return;
        int seq = ++g_badgeSeq;
        [g_fetchBtn setTitle:res forState:UIControlStateNormal];
        g_fetchBtn.titleLabel.font = [UIFont boldSystemFontOfSize:(res.length > 5 ? 4.5 : 6.0)];
        g_fetchBtn.backgroundColor = [UIColor colorWithRed:0.85 green:0.0 blue:0.0 alpha:0.9];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (seq != g_badgeSeq || !g_fetchBtn) return;   // a newer badge replaced us
            [g_fetchBtn setTitle:@"HD" forState:UIControlStateNormal];
            g_fetchBtn.titleLabel.font = [UIFont boldSystemFontOfSize:8.0];
            g_fetchBtn.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.92];   // clearly visible over the feed (was 0.6, barely visible)
        });
    });
}

// NSURL for an IGImageURL object (-url), or nil if the selector/type is wrong.
static NSURL *IGImageURLNSURL(id imageURL) {
    static SEL urlSel; if (!urlSel) urlSel = sel_registerName("url");
    if (![imageURL respondsToSelector:urlSel]) return nil;
    NSURL *u = ((NSURL *(*)(id, SEL))objc_msgSend)(imageURL, urlSel);
    return [u isKindOfClass:[NSURL class]] ? u : nil;
}

// (B approach) Download the source-res image from its signed CDN URL and show it in the dylib's own zoomable
// overlay. No dependency on Instagram's view classes / _makeImageSpecifierWithURL: / setImageSpecifier: — it is
// standard UIKit rendering, so there is nothing for IG to revert on scroll. Safe no-op on any failure.
static void ApplyImageURL(NSURL *nurl) {
    // Take the raw signed CDN URL directly (no IGImageURL round-trip) so the overlay shows the web candidate
    // even if IGImageURL reflection fails on this build — matches the "no IG-class dependency" claim above.
    if (![nurl isKindOfClass:[NSURL class]]) return;
    NSURLSessionDataTask *t = [[NSURLSession sharedSession] dataTaskWithURL:nurl
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (!d.length) { HiResLogLine([NSString stringWithFormat:@"overlay dl-fail err=%@", e.localizedDescription ?: @"-"]); return; }
        UIImage *img = [UIImage imageWithData:d];
        if (img) PresentZoomOverlay(img);
        else HiResLogLine(@"overlay decode-fail");
    }];
    [t resume];
}

// Read ONLY the csrftoken cookie to echo in the X-CSRFToken header (required, not a secret). sessionid / the
// app's Bearer token are never read, never logged — the OS attaches session cookies automatically.
static NSString *HiRes_CSRFTokenFromJar(void) {
    for (NSHTTPCookie *c in [NSHTTPCookieStorage sharedHTTPCookieStorage].cookies) {
        if ([c.name isEqualToString:@"csrftoken"] && [c.domain containsString:@"instagram.com"]) return c.value;
    }
    return @"";
}

// image_versions2.candidates → the largest candidate dict (IG's own JSON schema) + its {w,h}.
static NSDictionary *WebLargestCandidate(NSDictionary *mediaItem, double *outW, double *outH) {
    *outW = 0; *outH = 0;
    NSDictionary *iv2 = [mediaItem isKindOfClass:[NSDictionary class]] ? mediaItem[@"image_versions2"] : nil;
    NSArray *cands = [iv2 isKindOfClass:[NSDictionary class]] ? iv2[@"candidates"] : nil;
    if (![cands isKindOfClass:[NSArray class]]) return nil;
    NSDictionary *best = nil; double bestArea = 0.0;
    for (NSDictionary *c in cands) {
        if (![c isKindOfClass:[NSDictionary class]]) continue;
        double w = [c[@"width"] respondsToSelector:@selector(doubleValue)] ? [c[@"width"] doubleValue] : 0.0;
        double h = [c[@"height"] respondsToSelector:@selector(doubleValue)] ? [c[@"height"] doubleValue] : 0.0;
        if (w * h > bestArea) { bestArea = w * h; best = c; *outW = w; *outH = h; }
    }
    return best;
}

// Download the chosen source-res URL and save it to Photos (after an add-only auth check). De-dupes per media
// pk so repeated HD taps on the same post don't pile up copies in the library. The CDN URL is signed, so no
// authenticated web session is needed for the download itself.
static void HiResDownloadAndSave(NSURL *nurl, NSString *pk, double w, double h) {
    if (![nurl isKindOfClass:[NSURL class]]) return;
    static NSMutableSet *savedPks; static pthread_mutex_t smtx = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&smtx);
    if (!savedPks) savedPks = [NSMutableSet set];
    BOOL dup = pk.length && [savedPks containsObject:pk];
    if (pk.length) [savedPks addObject:pk];
    pthread_mutex_unlock(&smtx);
    if (dup) return;                                   // already saved this post this session
    void (^dl)(void) = ^{
        NSURLSessionDataTask *t = [[NSURLSession sharedSession] dataTaskWithURL:nurl
            completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            if (d.length) SaveImageDataToPhotos(d, pk, w, h);
            else HiResLogLine([NSString stringWithFormat:@"HD dl-fail pk=%@ %.0fx%.0f err=%@", pk ?: @"?", w, h, e.localizedDescription ?: @"-"]);
        }];
        [t resume];
    };
    if (@available(iOS 14.0, *)) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus s) {
            if (s == PHAuthorizationStatusAuthorized || s == PHAuthorizationStatusLimited) dl();
        }];
    } else {
        [PHPhotoLibrary requestAuthorization:^(PHAuthorizationStatus s) { if (s == PHAuthorizationStatusAuthorized) dl(); }];
    }
}

// The agenda gate: if max(w,h) > 3000 → SHOW it in-app AND SAVE it; otherwise RED-BADGE the max res available,
// so you can cross-check against the web. Success is silent (no status); only the sub-3000 case shows anything.
static void HiResDeliverOrBadge(id igImageURL, NSURL *nurl, double w, double h, NSString *pk) {
    if (MAX(w, h) > kHiResMinDim) {
        if (nurl) ApplyImageURL(nurl);
        HiResDownloadAndSave(nurl, pk, w, h);
        HiResLogLine([NSString stringWithFormat:@"HD deliver %.0fx%.0f pk=%@", w, h, pk ?: @"?"]);
    } else {
        HiResRedBadge(w > 0 ? [NSString stringWithFormat:@"%.0fx%.0f", w, h] : @"—");
        HiResLogLine([NSString stringWithFormat:@"HD below-3000 max=%.0fx%.0f pk=%@", w, h, pk ?: @"?"]);
    }
}

// Last path component of a CDN url string (the image's stable filename, shared across its size variants) —
// mirrors fulres.user.js extractFilename(); used to match the on-screen slide to its carousel_media entry.
static NSString *HiResURLFilename(NSString *urlStr) {
    if (![urlStr isKindOfClass:[NSString class]] || !urlStr.length) return nil;
    return [[NSURL URLWithString:urlStr] lastPathComponent];
}

// Ask the authenticated web API for the authoritative largest candidate of the ON-SCREEN slide, then
// deliver-or-badge whichever source (local object vs web candidate) has the larger max dimension. For a
// carousel, descends into carousel_media[] and matches the visible image by filename (fulres.user.js); for
// a single post the item itself is the only slide. Fail-safe: on any web error/no-match, decides on local.
static void PerformWebBest(NSString *pk, id localURL, double localW, double localH) {
    if (!pk.length) { HiResDeliverOrBadge(localURL, IGImageURLNSURL(localURL), localW, localH, pk); return; }
    NSString *urlStr = [NSString stringWithFormat:@"https://www.instagram.com/api/v1/media/%@/info/", pk];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.HTTPShouldHandleCookies = YES;   // attach the app's instagram.com session automatically (= credentials:include); value never read
    [req setValue:kWebAppID forHTTPHeaderField:@"X-IG-App-ID"];
    [req setValue:HiRes_CSRFTokenFromJar() forHTTPHeaderField:@"X-CSRFToken"];
    [req setValue:@"https://www.instagram.com/" forHTTPHeaderField:@"Referer"];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        long code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (long)[(NSHTTPURLResponse *)resp statusCode] : -1;
        NSDictionary *cand = nil; double webW = 0.0, webH = 0.0;
        if (data) {
            NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            NSArray *items = [root isKindOfClass:[NSDictionary class]] ? root[@"items"] : nil;
            NSDictionary *item0 = ([items isKindOfClass:[NSArray class]] && items.count) ? items[0] : nil;
            // Carousel: each photo lives in carousel_media[]; single post: the item is the only slide.
            NSArray *carousel = [item0[@"carousel_media"] isKindOfClass:[NSArray class]] ? item0[@"carousel_media"] : nil;
            NSArray *slides = carousel.count ? carousel : (item0 ? @[item0] : @[]);
            NSDictionary *chosen = slides.count ? slides[0] : nil;   // default to the first slide
            NSString *localFile = [IGImageURLNSURL(localURL) lastPathComponent];
            if (localFile.length && slides.count > 1) {              // match the on-screen slide by filename
                for (NSDictionary *s in slides) {
                    if (![s isKindOfClass:[NSDictionary class]]) continue;
                    NSDictionary *iv2 = [s[@"image_versions2"] isKindOfClass:[NSDictionary class]] ? s[@"image_versions2"] : nil;
                    NSArray *cs = [iv2[@"candidates"] isKindOfClass:[NSArray class]] ? iv2[@"candidates"] : nil;
                    BOOL hit = NO;
                    for (NSDictionary *c in cs) { if ([HiResURLFilename([c isKindOfClass:[NSDictionary class]] ? c[@"url"] : nil) isEqualToString:localFile]) { hit = YES; break; } }
                    if (hit) { chosen = s; break; }
                }
            }
            cand = WebLargestCandidate(chosen, &webW, &webH);
        }
        HiResLogLine([NSString stringWithFormat:@"HD web pk=%@ web=%.0fx%.0f status=%ld local=%.0fx%.0f", pk, webW, webH, code, localW, localH]);
        if (cand && MAX(webW, webH) > MAX(localW, localH)) {   // web beats local → deliver/badge the web candidate
            Class igurl = objc_getClass("IGImageURL");
            SEL vSel = sel_registerName("valueWithJSONDictionary:error:");
            id webIG = (igurl && [igurl respondsToSelector:vSel]) ? ((id (*)(id, SEL, id, void *))objc_msgSend)(igurl, vSel, cand, NULL) : nil;
            NSString *us = [cand[@"url"] isKindOfClass:[NSString class]] ? cand[@"url"] : nil;
            NSURL *wurl = us.length ? [NSURL URLWithString:us] : nil;
            HiResDeliverOrBadge(webIG, wurl, webW, webH, pk);
        } else {
            HiResDeliverOrBadge(localURL, IGImageURLNSURL(localURL), localW, localH, pk);
        }
    }];
    [task resume];
}

// HD tap: deliver the >3000px original (show + save) or red-badge the max available. Fast path when the app
// already holds the source-res locally (no network/auth); otherwise the authenticated web API decides.
static void PerformHiResFetch(void) {
    id localURL = nil; NSString *pk = nil;
    pthread_mutex_lock(&g_lastURLMtx);
    localURL = g_lastHiResImageURL; pk = g_lastPk;
    pthread_mutex_unlock(&g_lastURLMtx);
    double localW = IGImageURLWidth(localURL), localH = IGImageURLHeight(localURL);
    if (MAX(localW, localH) > kHiResMinDim) {        // app already holds source-res → deliver now, no web/auth
        HiResDeliverOrBadge(localURL, IGImageURLNSURL(localURL), localW, localH, pk);
        return;
    }
    PerformWebBest(pk, localURL, localW, localH);
}

// ---------------------------------------------------------------------------
// Long-press SAVE: write the source-res photo(s) of the current post to the Photos library.
// Web API (media/<pk>/info) is the source of truth; saves the ORIGINAL JPEG bytes losslessly
// (PHAssetCreationRequest addResourceWithType:photo data:), iterating carousel_media so a
// multi-photo post saves every slide. Add-only Photos permission; videos (media_type 2) skipped.
// ---------------------------------------------------------------------------
static void SaveImageDataToPhotos(NSData *data, NSString *pk, double w, double h) {
    if (!data.length) return;
    [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
        PHAssetCreationRequest *req = [PHAssetCreationRequest creationRequestForAsset];
        [req addResourceWithType:PHAssetResourceTypePhoto data:data options:nil];
    } completionHandler:^(BOOL success, NSError *error) {
        HiResLogLine([NSString stringWithFormat:@"save pk=%@ %.0fx%.0f bytes=%lu ok=%d err=%@",
                      pk ?: @"?", w, h, (unsigned long)data.length, success, error.localizedDescription ?: @"-"]);
    }];
}

static void FetchAndSaveAll(NSString *pk) {
    if (!pk.length) return;
    NSString *urlStr = [NSString stringWithFormat:@"https://www.instagram.com/api/v1/media/%@/info/", pk];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    [req setValue:kWebAppID forHTTPHeaderField:@"X-IG-App-ID"];
    [req setValue:HiRes_CSRFTokenFromJar() forHTTPHeaderField:@"X-CSRFToken"];
    [req setValue:@"https://www.instagram.com/" forHTTPHeaderField:@"Referer"];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        long code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (long)[(NSHTTPURLResponse *)resp statusCode] : -1;
        NSDictionary *root = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSArray *items = [root isKindOfClass:[NSDictionary class]] ? root[@"items"] : nil;
        NSDictionary *item0 = ([items isKindOfClass:[NSArray class]] && items.count) ? items[0] : nil;
        if (![item0 isKindOfClass:[NSDictionary class]]) {
            HiResLogLine([NSString stringWithFormat:@"save fetch pk=%@ status=%ld no-item", pk, code]);
            return;
        }
        NSArray *carousel = item0[@"carousel_media"];
        NSArray *nodes = ([carousel isKindOfClass:[NSArray class]] && carousel.count) ? carousel : @[item0];
        HiResLogLine([NSString stringWithFormat:@"save fetch pk=%@ status=%ld nodes=%lu", pk, code, (unsigned long)nodes.count]);
        for (NSDictionary *node in nodes) {
            if (![node isKindOfClass:[NSDictionary class]]) continue;
            NSInteger mt = [node[@"media_type"] respondsToSelector:@selector(integerValue)] ? [node[@"media_type"] integerValue] : 1;
            if (mt == 2) continue;   // skip videos — photos only
            double w = 0.0, h = 0.0;
            NSDictionary *cand = WebLargestCandidate(node, &w, &h);
            NSString *u = [cand[@"url"] isKindOfClass:[NSString class]] ? cand[@"url"] : nil;
            NSURL *nurl = u.length ? [NSURL URLWithString:u] : nil;
            if (!nurl) continue;   // URLWithString: returns nil on a malformed URL → dataTaskWithURL:nil would throw
            NSURLSessionDataTask *dl = [[NSURLSession sharedSession] dataTaskWithURL:nurl
                completionHandler:^(NSData *imgData, NSURLResponse *r2, NSError *e2) {
                if (imgData.length) SaveImageDataToPhotos(imgData, pk, w, h);
                else HiResLogLine([NSString stringWithFormat:@"save dl-fail pk=%@ %.0fx%.0f err=%@", pk, w, h, e2.localizedDescription ?: @"-"]);
            }];
            [dl resume];
        }
    }];
    [task resume];
}

// Save the already-held source-res original straight from the CDN (signed URL — no authenticated web session
// needed), so Save works whenever the app locally holds the full-res image. Falls back to the web API when the
// local best is only a display-res (~1080) variant or has no usable URL.
static void SaveLocalOrWeb(NSString *pk) {
    id localURL = nil; double lw = 0.0;
    pthread_mutex_lock(&g_lastURLMtx); localURL = g_lastHiResImageURL; lw = g_lastLocalW; pthread_mutex_unlock(&g_lastURLMtx);
    static SEL urlSel; if (!urlSel) urlSel = sel_registerName("url");
    NSURL *nurl = (localURL && [localURL respondsToSelector:urlSel]) ? ((NSURL *(*)(id, SEL))objc_msgSend)(localURL, urlSel) : nil;
    if (lw >= 2000.0 && [nurl isKindOfClass:[NSURL class]]) {   // local already holds source-res → skip web/auth
        double w = lw;
        NSURLSessionDataTask *dl = [[NSURLSession sharedSession] dataTaskWithURL:nurl
            completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            if (d.length) SaveImageDataToPhotos(d, pk, w, 0.0);
            else { HiResLogLine([NSString stringWithFormat:@"save local dl-fail pk=%@ -> web", pk ?: @"?"]); FetchAndSaveAll(pk); }
        }];
        [dl resume];
    } else {
        FetchAndSaveAll(pk);   // local is only display-res (or no URL) → web API for the bigger original
    }
}

static void SaveSourcePhotosToLibrary(NSString *pk) {
    if (!pk.length) return;
    // LiveContainer (the host process) holds the Photos add-only permission, so the authorization call below is
    // safe. We deliberately DON'T pre-check [NSBundle mainBundle] for the usage key: under LiveContainer mainBundle
    // can resolve to the guest (Instagram) bundle and false-negative, skipping a save the host could perform.
    // requestAuthorizationForAccessLevel: is the authoritative gate — it returns a denied status rather than
    // crashing, and only SIGABRTs if the key is truly absent from the host (it isn't — LiveContainer ships it).
    if (@available(iOS 14.0, *)) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus status) {
            if (status == PHAuthorizationStatusAuthorized || status == PHAuthorizationStatusLimited) SaveLocalOrWeb(pk);
            else HiResLogLine([NSString stringWithFormat:@"save denied status=%ld pk=%@", (long)status, pk]);
        }];
    } else {
        [PHPhotoLibrary requestAuthorization:^(PHAuthorizationStatus status) {
            if (status == PHAuthorizationStatusAuthorized) SaveLocalOrWeb(pk);
            else HiResLogLine([NSString stringWithFormat:@"save denied(legacy) status=%ld pk=%@", (long)status, pk]);
        }];
    }
}

@interface HiResButtonHandler : NSObject
- (void)onLongPress:(UILongPressGestureRecognizer *)g;
@end
@implementation HiResButtonHandler
- (void)onLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSString *pk = nil;
    pthread_mutex_lock(&g_lastURLMtx); pk = g_lastPk; pthread_mutex_unlock(&g_lastURLMtx);
    if (@available(iOS 10.0, *)) {
        UINotificationFeedbackGenerator *fb = [[UINotificationFeedbackGenerator alloc] init];
        [fb notificationOccurred:UINotificationFeedbackTypeSuccess];
    }
    HiResLogLine([NSString stringWithFormat:@"long-press save pk=%@", pk ?: @"?"]);   // haptic above is the ack
    SaveSourcePhotosToLibrary(pk);
}
@end
static HiResButtonHandler *g_btnHandler = nil;

// Active foreground UIWindowScene (iOS 13+). A UIWindow with no scene never displays on a scene-based app like
// Instagram — that's why the HD button stayed invisible on iOS 18 despite hidden=NO. Mirrors the main tweak.
static UIWindowScene *HiResActiveWindowScene(void) API_AVAILABLE(ios(13.0)) {
    UIWindowScene *fallback = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        fallback = (UIWindowScene *)s;
        if (s.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
    }
    return fallback;
}

// ============================================================================
// (B approach) Full-screen pinch-to-zoom overlay — the dylib's OWN image viewer. Independent of Instagram's
// view hierarchy, so it can't be reverted on scroll and guarantees true zoom to the full source resolution.
// ============================================================================
static UIWindow *g_overlayWindow = nil;   // retained while the overlay is on screen

static void DismissZoomOverlay(void) {
    if (g_overlayWindow) {
        g_overlayWindow.hidden = YES;
        g_overlayWindow.rootViewController = nil;
        g_overlayWindow = nil;   // ARC releases window → controller → image
    }
}

@interface HiResOverlayController : UIViewController <UIScrollViewDelegate>
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIImageView *iv;
@property (nonatomic, strong) UIImage *image;
@end
@implementation HiResOverlayController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    CGRect b = self.view.bounds;

    self.scroll = [[UIScrollView alloc] initWithFrame:b];
    self.scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.scroll.delegate = self;
    self.scroll.minimumZoomScale = 1.0;
    self.scroll.maximumZoomScale = 6.0;
    self.scroll.showsHorizontalScrollIndicator = NO;
    self.scroll.showsVerticalScrollIndicator = NO;
    self.scroll.backgroundColor = [UIColor blackColor];
    [self.view addSubview:self.scroll];

    self.iv = [[UIImageView alloc] initWithFrame:b];
    self.iv.contentMode = UIViewContentModeScaleAspectFit;
    self.iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.iv.image = self.image;
    [self.scroll addSubview:self.iv];

    UITapGestureRecognizer *dbl = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onDoubleTap:)];
    dbl.numberOfTapsRequired = 2;
    [self.scroll addGestureRecognizer:dbl];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(b.size.width - 56.0, 44.0, 44.0, 44.0);
    close.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [close setTitle:@"✕" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont boldSystemFontOfSize:26.0];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [close addTarget:self action:@selector(onClose) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:close];
}
- (UIView *)viewForZoomingInScrollView:(UIScrollView *)sv { return self.iv; }
- (void)onDoubleTap:(UITapGestureRecognizer *)g {
    [self.scroll setZoomScale:(self.scroll.zoomScale > 1.0 ? 1.0 : 3.0) animated:YES];
}
- (void)onClose { DismissZoomOverlay(); }
@end

static void PresentZoomOverlay(UIImage *img) {
    if (!img) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect b = UIScreen.mainScreen.bounds;
        UIWindow *win = [[UIWindow alloc] initWithFrame:b];
        if (@available(iOS 13.0, *)) {
            UIWindowScene *scene = HiResActiveWindowScene();
            if (scene) win.windowScene = scene;   // a window with no scene never displays on iOS 13+
        }
        win.windowLevel = UIWindowLevelAlert + 1.0;   // above the HUD and the HD button
        HiResOverlayController *vc = [[HiResOverlayController alloc] init];
        vc.image = img;
        win.rootViewController = vc;
        DismissZoomOverlay();     // replace any existing overlay
        g_overlayWindow = win;    // retain so it isn't deallocated immediately
        win.hidden = NO;
    });
}

// Create (once) / show / hide the floating Fetch button on the main thread; visible only in Manual mode.
static void UpdateFetchButton(void) {
    if (g_hiResMode != 2) { g_fetchWindow.hidden = YES; return; }
    if (!g_fetchWindow) {
        CGRect scr = UIScreen.mainScreen.bounds;
        CGFloat size = 26.0;   // half of 52 (user: smaller button)
        g_fetchWindow = [[UIWindow alloc] initWithFrame:CGRectMake(14.0, scr.size.height - size - 120.0, size, size)];
        g_fetchWindow.windowLevel = UIWindowLevelNormal + 1001.0;
        g_fetchWindow.backgroundColor = [UIColor clearColor];
        g_fetchWindow.rootViewController = [[UIViewController alloc] init];
        g_fetchWindow.rootViewController.view.backgroundColor = [UIColor clearColor];   // no white square behind the round button
        g_fetchBtn = [UIButton buttonWithType:UIButtonTypeCustom];   // Custom, not System: no auto highlight-dim flash when a scroll touch crosses the button
        g_fetchBtn.frame = CGRectMake(0.0, 0.0, size, size);
        [g_fetchBtn setTitle:@"HD" forState:UIControlStateNormal];
        [g_fetchBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        g_fetchBtn.titleLabel.font = [UIFont boldSystemFontOfSize:8.0];
        g_fetchBtn.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.92];   // clearly visible over the feed (was 0.6, barely visible)
        g_fetchBtn.layer.cornerRadius = size / 2.0;
        g_fetchBtn.layer.borderWidth = 1.5;
        g_fetchBtn.layer.borderColor = [UIColor colorWithRed:0.0 green:0.9 blue:1.0 alpha:0.9].CGColor;
        if (@available(iOS 14.0, *)) {
            [g_fetchBtn addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
                [UIView animateWithDuration:0.1 animations:^{ g_fetchBtn.transform = CGAffineTransformMakeScale(0.85, 0.85); }
                                 completion:^(__unused BOOL f) { [UIView animateWithDuration:0.1 animations:^{ g_fetchBtn.transform = CGAffineTransformIdentity; }]; }];
                PerformHiResFetch();
            }] forControlEvents:UIControlEventTouchUpInside];
        }
        [g_fetchWindow.rootViewController.view addSubview:g_fetchBtn];

        // Long-press the "view" button → save every source-res photo of the current post to Photos.
        g_btnHandler = [[HiResButtonHandler alloc] init];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:g_btnHandler action:@selector(onLongPress:)];
        lp.minimumPressDuration = 0.5;
        [g_fetchBtn addGestureRecognizer:lp];
    }
    if (@available(iOS 13.0, *)) {                        // attach to a live scene or the window never appears
        UIWindowScene *scene = HiResActiveWindowScene();
        if (scene) g_fetchWindow.windowScene = scene;
    }
    g_fetchWindow.hidden = NO;
}

// ---------------------------------------------------------------------------
// Registration (idempotent: safe to run again once FBSharedFramework classes are loaded)
// ---------------------------------------------------------------------------
static void Swizzle(Class cls, const char *selName, IMP newImp, IMP *origImp) {
    if (!cls) return;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP cur = method_getImplementation(m);
    if (cur == newImp) return;                  // already ours
    if (!*origImp) *origImp = cur;
    if (!class_addMethod(cls, sel, newImp, method_getTypeEncoding(m))) {
        method_setImplementation(m, newImp);
    }
}

static void ApplyHighResImageSwizzles(void) {
    static pthread_mutex_t mtx = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&mtx);

    Class photo = objc_getClass("IGPhoto");
    // The 8-argument _smartfetch hook is the only hooked method whose ARM64 register layout isn't trivially
    // obvious (CLAUDE.md bug #2 territory — a wrong layout corrupts the frame and crashes). It is NOT needed
    // for the Manual feature: the typed-URL getters below already capture the on-screen photo's pk. So it stays
    // OFF unless explicitly turned on via the "InstagramHighResImagesB_smartfetch" default (flip without a
    // rebuild, per the least-roundtrips rule). Held off, the worst case when enabling the feature is "HD does
    // nothing", never a crash.
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramHighResImagesB_smartfetch"]) {
        Swizzle(photo, "_smartfetchImageURLForContainerWidth:scaleFactor:cdnAllowList:qplLogger:loggingRequestId:allowedLevelOfLinearUnderfetch:",
                (IMP)Hook_SmartFetch, (IMP *)&orig_smartfetch);
    }
    Swizzle(photo, "imageTypedURLForWidth:", (IMP)Hook_ImageTypedURLForWidth, (IMP *)&orig_imageTypedURLForWidth);
    Swizzle(photo, "coverImageTypedURLForWidth:", (IMP)Hook_CoverImageTypedURLForWidth, (IMP *)&orig_coverImageTypedURLForWidth);
    Swizzle(photo, "imageTypedURLForSize:", (IMP)Hook_ImageTypedURLForSize, (IMP *)&orig_imageTypedURLForSize);

    Swizzle(objc_getClass("IGImageURL"), "scansProfile", (IMP)Hook_ImageURL_ScansProfile, (IMP *)&orig_imageURL_scansProfile);
    Swizzle(objc_getClass("IGImageBaseURL"), "scansProfile", (IMP)Hook_ImageBaseURL_ScansProfile, (IMP *)&orig_imageBaseURL_scansProfile);

    pthread_mutex_unlock(&mtx);
}

__attribute__((constructor))
static void InstagramHighResImagesBInit(void) {
    // BOOT SAFETY (hard guarantee): never install the IGPhoto / IGImageURL hooks at launch — not even when
    // Manual was left enabled last session. Those hooks are the only code here that runs against Instagram's
    // own objects, and they fire during the first feed render (i.e. at boot). So we FORCE every launch to start
    // in Off and install the hooks ONLY from the UIApplicationDidBecomeActive handler below (post-launch, well
    // past the pre-main watchdog window), never during dyld init. A launch therefore can never crash from a
    // hook, whatever the saved state. The manual HD overlay auto-arms there each session — no toggle needed
    // (the HUD "Img" button was removed; the overlay is the whole images UI now).
    int m = (int)[[NSUserDefaults standardUserDefaults] integerForKey:kHighResDefaultsKey];
    if (m == 2) {   // persisted Manual would otherwise auto-arm at boot — reset so this launch starts clean (Off).
        [[NSUserDefaults standardUserDefaults] setInteger:0 forKey:kHighResDefaultsKey];
    }
    g_hiResMode = 0;

    // queue:nil (NOT mainQueue): a main-queue observer here deadlocks at boot. Meta's pre-main init posts this
    // notification from the IGUserDefaults background queue and waits on the main queue, which is itself wedged in
    // pre-main init -> 0x8BADF00D watchdog. The posting-thread block does nothing but dispatch_async to main, which
    // never blocks the poster, so the cycle can't form. (Crash log 2026-12-15: EXC_CRASH/SIGKILL, 0% app CPU.)
    [[NSNotificationCenter defaultCenter] addObserverForName:NSUserDefaultsDidChangeNotification
                                                      object:nil queue:nil
                                                  usingBlock:^(__unused NSNotification *n) {
        dispatch_async(dispatch_get_main_queue(), ^{
            int mm = (int)[[NSUserDefaults standardUserDefaults] integerForKey:kHighResDefaultsKey];
            g_hiResMode = (mm == 2) ? 2 : 0;
            if (g_hiResMode == 2) { g_activated = YES; ApplyHighResImageSwizzles(); }   // arm only on a live in-session toggle
            UpdateFetchButton();
        });
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification * _Nonnull note) {
        // Auto-arm Manual once, ~0.8s after the app is first interactive. This is well past the pre-main
        // watchdog window the boot guarantee protects; the Manual hooks are cheap record-only passthroughs
        // (no auto-upgrade). The overlay is the only images UI now, so it must arm itself every launch.
        static BOOL s_armed = NO;
        if (!s_armed) {
            s_armed = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[NSUserDefaults standardUserDefaults] setInteger:2 forKey:kHighResDefaultsKey];   // keep the defaults observer consistent
                g_hiResMode = 2;
                g_activated = YES;
                ApplyHighResImageSwizzles();   // idempotent (Swizzle skips if already ours)
                UpdateFetchButton();
            });
        } else {
            if (g_activated) ApplyHighResImageSwizzles();   // re-assert on later foregrounds
            UpdateFetchButton();
        }
    }];
}
