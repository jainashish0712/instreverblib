// InstagramImageProbe.m
// STANDALONE diagnostic dylib — SEPARATE from InstagramReverb.dylib.
// Answers one question: for a photo post, does the WEB client-id (936619743392459) return a
// larger image_versions2 candidate (e.g. 3072x4096) than the iOS APP client-id (124024574287414)?
//
// How it works, with NO handling of your login/Bearer token:
//   app= : read passively from the app's OWN media/info JSON response (no new request is sent).
//   web= : one request we send to www.instagram.com/api/v1/media/{pk}/info/ with the WEB client-id,
//          authenticated only by the shared cookie jar the OS attaches automatically (same as a
//          webview / the Firefox "Downloader for Instagram" add-on). We read ONLY the csrftoken
//          cookie to echo it in the X-CSRFToken header (required, not a secret). sessionid and the
//          app's Bearer token are never read, never logged.
//
// Everything is written to Documents/imglog/probe.log, one line per post:
//   <time> pk=<id> app=<W>x<H> web=<W>x<H> webStatus=<code> cands(app)=[...]
//
// Build: produces InstagramImageProbe.dylib via build-probe.sh / .github/workflows/build-probe.yml.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <pthread.h>

static NSString * const kWebAppID = @"936619743392459";   // instagram.com web client-id
static const NSUInteger kMaxWebProbes = 25;               // cap outgoing probe requests per launch

// ---------------------------------------------------------------------------
// Logging → Documents/imglog/probe.log  (serial queue, created lazily)
// ---------------------------------------------------------------------------
static dispatch_queue_t LogQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("ig.imageprobe.log", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static NSString *LogPath(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docDir = paths.firstObject ?: NSTemporaryDirectory();
    NSString *dir = [docDir stringByAppendingPathComponent:@"imglog"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                                               attributes:nil error:NULL];
    return [dir stringByAppendingPathComponent:@"probe.log"];
}

static void ProbeLog(NSString *line) {
    NSString *stamped = [NSString stringWithFormat:@"%@  %@\n", [NSDate date], line];
    dispatch_async(LogQueue(), ^{
        FILE *f = fopen(LogPath().UTF8String, "a");
        if (f) { fputs(stamped.UTF8String, f); fclose(f); }
    });
}

// ---------------------------------------------------------------------------
// image_versions2.candidates → largest {w,h} by area
// ---------------------------------------------------------------------------
static void LargestCandidate(NSDictionary *mediaItem, long *outW, long *outH, NSString **outList) {
    *outW = 0; *outH = 0;
    NSDictionary *iv2 = [mediaItem isKindOfClass:[NSDictionary class]] ? mediaItem[@"image_versions2"] : nil;
    NSArray *cands = [iv2 isKindOfClass:[NSDictionary class]] ? iv2[@"candidates"] : nil;
    if (![cands isKindOfClass:[NSArray class]]) return;
    NSMutableArray<NSString *> *dims = [NSMutableArray array];
    long bestArea = 0;
    for (NSDictionary *c in cands) {
        if (![c isKindOfClass:[NSDictionary class]]) continue;
        long w = [c[@"width"] respondsToSelector:@selector(longValue)] ? [c[@"width"] longValue] : 0;
        long h = [c[@"height"] respondsToSelector:@selector(longValue)] ? [c[@"height"] longValue] : 0;
        if (w > 0 && h > 0) [dims addObject:[NSString stringWithFormat:@"%ldx%ld", w, h]];
        if ((long)(w * h) > bestArea) { bestArea = w * h; *outW = w; *outH = h; }
    }
    if (outList) *outList = [dims componentsJoinedByString:@","];
}

static NSString *MediaPK(NSDictionary *item) {
    id pk = item[@"pk"] ?: item[@"id"];
    if ([pk isKindOfClass:[NSNumber class]]) return [pk stringValue];
    if ([pk isKindOfClass:[NSString class]]) {
        NSRange us = [(NSString *)pk rangeOfString:@"_"];   // "pk_ownerid" → pk
        return us.location != NSNotFound ? [(NSString *)pk substringToIndex:us.location] : pk;
    }
    return nil;
}

// ---------------------------------------------------------------------------
// Dedup + cap so we never hammer the endpoint
// ---------------------------------------------------------------------------
static BOOL ShouldProbe(NSString *pk) {
    static NSMutableSet *seen; static NSUInteger count; static pthread_mutex_t mtx = PTHREAD_MUTEX_INITIALIZER;
    if (!pk.length) return NO;
    BOOL go = NO;
    pthread_mutex_lock(&mtx);
    if (!seen) seen = [NSMutableSet set];
    if (![seen containsObject:pk] && count < kMaxWebProbes) { [seen addObject:pk]; count++; go = YES; }
    pthread_mutex_unlock(&mtx);
    return go;
}

// ---------------------------------------------------------------------------
// The one request we send: web client-id + shared cookies. No token handling.
// ---------------------------------------------------------------------------
static NSString *CSRFTokenFromJar(void) {
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    for (NSHTTPCookie *c in jar.cookies) {
        if ([c.name isEqualToString:@"csrftoken"] &&
            [c.domain containsString:@"instagram.com"]) return c.value;
    }
    return @"";
}

static void FireWebProbe(NSString *pk, long appW, long appH) {
    NSString *urlStr = [NSString stringWithFormat:@"https://www.instagram.com/api/v1/media/%@/info/", pk];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    [req setValue:kWebAppID forHTTPHeaderField:@"X-IG-App-ID"];
    [req setValue:CSRFTokenFromJar() forHTTPHeaderField:@"X-CSRFToken"];
    [req setValue:@"https://www.instagram.com/" forHTTPHeaderField:@"Referer"];
    // sessionid etc. are attached automatically by the shared cookie jar; we never read them.

    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        long code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (long)[(NSHTTPURLResponse *)resp statusCode] : -1;
        long webW = 0, webH = 0; NSString *webList = @"";
        if (data) {
            // Parse with NSJSONSerialization (NOT the app's parser) so we never re-enter our own hook.
            NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            NSArray *items = [root isKindOfClass:[NSDictionary class]] ? root[@"items"] : nil;
            NSDictionary *item0 = [items isKindOfClass:[NSArray class]] && items.count ? items[0] : nil;
            if (item0) LargestCandidate(item0, &webW, &webH, &webList);
        }
        ProbeLog([NSString stringWithFormat:@"pk=%@  app=%ldx%ld  web=%ldx%ld  webStatus=%ld  cands(web)=[%@]",
                  pk, appW, appH, webW, webH, code, webList ?: @""]);
    }];
    [task resume];
}

// ---------------------------------------------------------------------------
// Passive capture: hook +[IGJSONSerialization JSONObjectWithData:options:error:]
// (the app's API JSON funnel, confirmed present in the executable). We only act on parsed
// results that look like a media payload (items[0] has image_versions2 + pk).
// ---------------------------------------------------------------------------
typedef id (*JSONImp)(id, SEL, NSData *, NSUInteger, NSError **);
static JSONImp g_origJSON = NULL;

static void InspectParsed(id result) {
    if (![result isKindOfClass:[NSDictionary class]]) return;
    NSArray *items = ((NSDictionary *)result)[@"items"];
    if (![items isKindOfClass:[NSArray class]]) return;
    for (NSDictionary *item in items) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        if (!item[@"image_versions2"]) continue;
        NSString *pk = MediaPK(item);
        if (!ShouldProbe(pk)) continue;          // dedup + cap
        long w = 0, h = 0; NSString *list = nil;
        LargestCandidate(item, &w, &h, &list);
        ProbeLog([NSString stringWithFormat:@"pk=%@  app=%ldx%ld  cands(app)=[%@]  -> firing web probe", pk, w, h, list ?: @""]);
        FireWebProbe(pk, w, h);
    }
}

static id Hook_JSONObjectWithData(id self, SEL _cmd, NSData *data, NSUInteger opt, NSError **err) {
    id result = g_origJSON(self, _cmd, data, opt, err);
    @try { InspectParsed(result); } @catch (__unused NSException *e) {}
    return result;
}

static void InstallHook(void) {
    Class cls = objc_getClass("IGJSONSerialization");
    if (!cls) { ProbeLog(@"[probe] IGJSONSerialization not found — Tigon may use a different parser; widen capture"); return; }
    Method m = class_getClassMethod(cls, sel_registerName("JSONObjectWithData:options:error:"));
    if (!m) { ProbeLog(@"[probe] JSONObjectWithData:options:error: not found"); return; }
    if (method_getImplementation(m) == (IMP)Hook_JSONObjectWithData) return;
    g_origJSON = (JSONImp)method_getImplementation(m);
    method_setImplementation(m, (IMP)Hook_JSONObjectWithData);
    ProbeLog([NSString stringWithFormat:@"[probe] installed. web-id=%@ cap=%lu/launch. Open photo posts to collect app= vs web=.",
              kWebAppID, (unsigned long)kMaxWebProbes]);
}

__attribute__((constructor))
static void InstagramImageProbeInit(void) {
    // Install now and again after launch, since IGJSONSerialization loads with FBSharedFramework.
    InstallHook();
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                      object:nil queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(__unused NSNotification *n) { InstallHook(); }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ InstallHook(); });
}
