// InstagramHighResImages.m
// "Images: Max" mode. Hook targets verified in FBSharedFramework (IG V2.6.0) ObjC method tables:
//   -[IGPhoto imageURLForWidth:]                 @24@0:8d16
//   -[IGPhoto imageTypedURLForWidth:]            @24@0:8d16
//   -[IGPhoto coverImageTypedURLForWidth:]       @24@0:8d16
//   -[IGPhoto imageURLForSize:]                  @32@0:8{CGSize=dd}16
//   -[IGPhoto imageTypedURLForSize:]             @32@0:8{CGSize=dd}16
//   -[IGPhoto size]                              {CGSize=dd}16@0:8   (original media size, px)
//   -[IGPhoto _smartfetchImageURLForContainerWidth:scaleFactor:cdnAllowList:qplLogger:
//             loggingRequestId:allowedLevelOfLinearUnderfetch:] @64@0:8d16d24@32@40q48d56
//   -[IGImageURL scansProfile] / -[IGImageBaseURL scansProfile]   @16@0:8
// All arguments of every hooked method fit in registers (no stack args → no ABI risk, CLAUDE.md bug #2).
// Every hook passes straight through to the original when the mode is OFF.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <pthread.h>
#import <stdatomic.h>
#import "InstagramHighResImages.h"

static NSString * const kHighResDefaultsKey = @"InstagramHighResImages_enabled";
static volatile BOOL g_hiResEnabled = NO;

// Upper bound we ask Instagram's own pickers for. Larger than any candidate IG serves today
// (1080 / 1440 wide), so the picker returns its largest variant; bounded so we never send
// absurd sizes to the CDN.
static const double kMaxRequestPx = 2160.0;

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

BOOL InstagramHighResImages_IsEnabled(void) { return g_hiResEnabled; }

void InstagramHighResImages_SetEnabled(BOOL enabled) {
    g_hiResEnabled = enabled;
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kHighResDefaultsKey];
}

NSString *InstagramHighResImages_GetStatsString(void) {
    return [NSString stringWithFormat:@"img %@ got=%lldx%lld orig=%lld sf=%lld w=%lld sz=%lld scan=%lld",
            g_hiResEnabled ? @"MAX" : @"std",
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

// ---------------------------------------------------------------------------
// Fix 1: SmartFetch — no underfetch, request a box at least as wide as the original upload.
// ---------------------------------------------------------------------------
typedef id (*SmartFetchIMP)(id, SEL, double, double, id, id, NSInteger, double);
static SmartFetchIMP orig_smartfetch = NULL;
static id Hook_SmartFetch(id self, SEL _cmd, double containerWidth, double scaleFactor,
                          id cdnAllowList, id qplLogger, NSInteger loggingRequestId, double underfetch) {
    if (g_hiResEnabled && containerWidth > 0.0) {
        double scale = scaleFactor > 0.0 ? scaleFactor : 3.0;
        double targetPx = MAX(containerWidth * scale, OriginalWidthPx(self));
        containerWidth = targetPx / scale;
        underfetch = 0.0;
        atomic_fetch_add(&g_cntSmartFetch, 1);
    }
    return RecordResult(orig_smartfetch(self, _cmd, containerWidth, scaleFactor, cdnAllowList, qplLogger, loggingRequestId, underfetch));
}

// ---------------------------------------------------------------------------
// Fix 3: candidate pickers — ask for the max so Instagram's own picker returns its largest
// image_versions2 candidate (we never build URLs ourselves).
// ---------------------------------------------------------------------------
typedef id (*WidthIMP)(id, SEL, double);
static WidthIMP orig_imageURLForWidth = NULL;
static WidthIMP orig_imageTypedURLForWidth = NULL;
static WidthIMP orig_coverImageTypedURLForWidth = NULL;

static inline double HiResWidth(id self, double width) {
    if (!g_hiResEnabled) return width;
    atomic_fetch_add(&g_cntWidth, 1);
    return MaxTargetWidth(self, width);
}
static id Hook_ImageURLForWidth(id self, SEL _cmd, double w) {
    return RecordResult(orig_imageURLForWidth(self, _cmd, HiResWidth(self, w)));
}
static id Hook_ImageTypedURLForWidth(id self, SEL _cmd, double w) {
    return RecordResult(orig_imageTypedURLForWidth(self, _cmd, HiResWidth(self, w)));
}
static id Hook_CoverImageTypedURLForWidth(id self, SEL _cmd, double w) {
    return RecordResult(orig_coverImageTypedURLForWidth(self, _cmd, HiResWidth(self, w)));
}

typedef id (*SizeIMP)(id, SEL, CGSize);
static SizeIMP orig_imageURLForSize = NULL;
static SizeIMP orig_imageTypedURLForSize = NULL;

static inline CGSize HiResSize(id self, CGSize s) {
    if (!g_hiResEnabled || s.width <= 0.0 || s.height <= 0.0) return s;
    atomic_fetch_add(&g_cntSize, 1);
    double k = MaxTargetWidth(self, s.width) / s.width;   // keep aspect ratio
    return CGSizeMake(s.width * k, s.height * k);
}
static id Hook_ImageURLForSize(id self, SEL _cmd, CGSize s) {
    return RecordResult(orig_imageURLForSize(self, _cmd, HiResSize(self, s)));
}
static id Hook_ImageTypedURLForSize(id self, SEL _cmd, CGSize s) {
    return RecordResult(orig_imageTypedURLForSize(self, _cmd, HiResSize(self, s)));
}

// ---------------------------------------------------------------------------
// Fix 2: no scans profile → the progressive JPEG is not cut off at an intermediate scan.
// A nil profile is a normal state (-[IGImageBaseURL initWithURL:] never sets one).
// ---------------------------------------------------------------------------
typedef id (*GetterIMP)(id, SEL);
static GetterIMP orig_imageURL_scansProfile = NULL;
static GetterIMP orig_imageBaseURL_scansProfile = NULL;

static id Hook_ImageURL_ScansProfile(id self, SEL _cmd) {
    if (g_hiResEnabled) { atomic_fetch_add(&g_cntScans, 1); return nil; }
    return orig_imageURL_scansProfile(self, _cmd);
}
static id Hook_ImageBaseURL_ScansProfile(id self, SEL _cmd) {
    if (g_hiResEnabled) { atomic_fetch_add(&g_cntScans, 1); return nil; }
    return orig_imageBaseURL_scansProfile(self, _cmd);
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
    Swizzle(photo, "_smartfetchImageURLForContainerWidth:scaleFactor:cdnAllowList:qplLogger:loggingRequestId:allowedLevelOfLinearUnderfetch:",
            (IMP)Hook_SmartFetch, (IMP *)&orig_smartfetch);
    Swizzle(photo, "imageURLForWidth:", (IMP)Hook_ImageURLForWidth, (IMP *)&orig_imageURLForWidth);
    Swizzle(photo, "imageTypedURLForWidth:", (IMP)Hook_ImageTypedURLForWidth, (IMP *)&orig_imageTypedURLForWidth);
    Swizzle(photo, "coverImageTypedURLForWidth:", (IMP)Hook_CoverImageTypedURLForWidth, (IMP *)&orig_coverImageTypedURLForWidth);
    Swizzle(photo, "imageURLForSize:", (IMP)Hook_ImageURLForSize, (IMP *)&orig_imageURLForSize);
    Swizzle(photo, "imageTypedURLForSize:", (IMP)Hook_ImageTypedURLForSize, (IMP *)&orig_imageTypedURLForSize);

    Swizzle(objc_getClass("IGImageURL"), "scansProfile", (IMP)Hook_ImageURL_ScansProfile, (IMP *)&orig_imageURL_scansProfile);
    Swizzle(objc_getClass("IGImageBaseURL"), "scansProfile", (IMP)Hook_ImageBaseURL_ScansProfile, (IMP *)&orig_imageBaseURL_scansProfile);

    pthread_mutex_unlock(&mtx);
}

__attribute__((constructor))
static void InstagramHighResImagesInit(void) {
    g_hiResEnabled = [[NSUserDefaults standardUserDefaults] boolForKey:kHighResDefaultsKey];
    ApplyHighResImageSwizzles();
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification * _Nonnull note) {
        ApplyHighResImageSwizzles();
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ApplyHighResImageSwizzles();
    });
}
