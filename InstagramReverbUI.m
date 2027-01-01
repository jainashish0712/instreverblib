// InstagramReverbUI.m - floating 🎛️ button + Reverb & Pitch panel (YTReverb Geode + IR + Preamp + EQ UI + Instagram action buttons & pills).
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <mach/task.h>
#import <sys/types.h>
#import <sys/socket.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "InstagramReverb.h"
#import "InstagramReverbUI.h"
#import "InstagramDash1440p.h"
#import "InstagramWifiSpoofer.h"

#define ACCENT_COLOR [UIColor colorWithRed:(29.0f / 255.0f) green:(185.0f / 255.0f) blue:(84.0f / 255.0f) alpha:1.0f]
static NSString *const kButtonCenterKey = @"InstagramReverb.ButtonCenter";
static NSString *const kRefreshButtonCenterKey = @"InstagramReverb.RefreshButtonCenter_v2";
static NSString *const kBadgesHiddenKey = @"InstagramReverb_badgesHidden";
static NSString *const kStoriesMaxKey = @"InstagramReverb_storiesMax";

static UIImage *CreateCompactThumb(CGFloat diameter) {
    CGFloat canvasSize = diameter + 4.0f;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(canvasSize, canvasSize), NO, 0.0f);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetShadowWithColor(ctx, CGSizeMake(0, 1.0f), 1.5f, [UIColor colorWithWhite:0 alpha:0.30f].CGColor);
    CGContextSetFillColorWithColor(ctx, [UIColor whiteColor].CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(2.0f, 2.0f, diameter, diameter));
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static UIButton *CreateTinyStepButton(NSString *title) {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor colorWithWhite:0.95f alpha:1.0f] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:11.0f weight:UIFontWeightBold];
    btn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.12f];
    btn.layer.cornerRadius = 3.5f;
    btn.layer.masksToBounds = YES;
    return btn;
}

// Frequencies are kept to readable values: 1 Hz below 1 kHz, 10 Hz below 10 kHz, 100 Hz above.
static float RoundFreq(float hz) {
    float step = hz < 1000.0f ? 1.0f : (hz < 10000.0f ? 10.0f : 100.0f);
    return roundf(hz / step) * step;
}

static NSString *FreqText(float hz) {
    if (hz < 1000.0f) return [NSString stringWithFormat:@"%.0f Hz", hz];
    return [NSString stringWithFormat:(hz < 10000.0f ? @"%.2f kHz" : @"%.1f kHz"), hz / 1000.0f];
}

static NSString *DBText(float dB) {
    return fabsf(dB) < 0.5f ? @"0 dB" : [NSString stringWithFormat:@"%+.0f dB", dB];
}

static CGPoint ClampCenter(CGPoint center, CGSize size, CGRect bounds, UIEdgeInsets margin) {
    CGFloat minX = size.width / 2.0f + margin.left, maxX = bounds.size.width - size.width / 2.0f - margin.right;
    CGFloat minY = size.height / 2.0f + margin.top, maxY = bounds.size.height - size.height / 2.0f - margin.bottom;
    CGFloat x = (minX <= maxX) ? MAX(minX, MIN(maxX, center.x)) : CGRectGetMidX(bounds);
    CGFloat y = (minY <= maxY) ? MAX(minY, MIN(maxY, center.y)) : CGRectGetMidY(bounds);
    return CGPointMake(x, y);
}

// ============================================================================
// Pass-through overlay window (never key; status bar and rotation follow app top screen)
// ============================================================================
@interface IGRevOverlayWindow : UIWindow
@end

@implementation IGRevOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    if (!hitView || hitView == self || hitView == self.rootViewController.view) return nil;
    return hitView;
}
- (BOOL)canBecomeKeyWindow {
    return NO;
}
@end

static UIViewController *AppTopViewController(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (!w.isKeyWindow || [w isKindOfClass:IGRevOverlayWindow.class]) continue;
            UIViewController *vc = w.rootViewController;
            for (int i = 0; i < 16 && vc.presentedViewController && !vc.presentedViewController.isBeingDismissed; i++)
                vc = vc.presentedViewController;
            return vc;
        }
    }
    return nil;
}

@interface IGRevOverlayViewController : UIViewController
@end

@implementation IGRevOverlayViewController
- (BOOL)shouldAutorotate {
    UIViewController *vc = AppTopViewController();
    return vc ? vc.shouldAutorotate : YES;
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *vc = AppTopViewController();
    return vc ? vc.supportedInterfaceOrientations : UIInterfaceOrientationMaskAll;
}
- (BOOL)prefersStatusBarHidden {
    UIViewController *vc = AppTopViewController();
    for (int i = 0; i < 16 && vc.childViewControllerForStatusBarHidden; i++) vc = vc.childViewControllerForStatusBarHidden;
    return vc.prefersStatusBarHidden;
}
- (UIStatusBarStyle)preferredStatusBarStyle {
    UIViewController *vc = AppTopViewController();
    for (int i = 0; i < 16 && vc.childViewControllerForStatusBarStyle; i++) vc = vc.childViewControllerForStatusBarStyle;
    return vc ? vc.preferredStatusBarStyle : UIStatusBarStyleDefault;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    Class hudCls = NSClassFromString(@"IGRevHUDView");
    for (UIView *v in self.view.subviews) {  // keep the button, pills, and panel on screen after rotation
        if (hudCls && [v isKindOfClass:hudCls] && CGAffineTransformIsIdentity(v.transform)) {
            CGFloat maxH = MAX(200.0f, self.view.bounds.size.height - 60.0f);
            CGFloat targetH = MIN(401.5f, maxH);
            if (fabs(v.bounds.size.height - targetH) > 0.5f) {
                CGRect b = v.bounds;
                b.size.height = targetH;
                v.bounds = b;
            }
        }
        v.center = ClampCenter(v.center, v.bounds.size, self.view.bounds, UIEdgeInsetsMake(40, 6, 25, 6));
    }
}
@end

// ============================================================================
// Floating draggable button (compact black & white)
// ============================================================================
@interface IGRevFloatingButton : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, copy) NSString *centerDefaultsKey;
@property (nonatomic, assign) BOOL tracksReverbEnabled;
@property (nonatomic, copy) void (^tapHandler)(void);
- (instancetype)initWithFrame:(CGRect)frame
                   symbolName:(NSString *)symbolName
                 fallbackText:(NSString *)fallbackText
           accessibilityLabel:(NSString *)a11yLabel
                    centerKey:(NSString *)centerKey
          tracksReverbEnabled:(BOOL)tracksReverbEnabled;
- (void)refreshAppearance;
- (void)playResetSpin;
@end

@implementation IGRevFloatingButton

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame
                    symbolName:@"slider.horizontal.3"
                  fallbackText:@"≡"
            accessibilityLabel:@"Reverb and pitch"
                     centerKey:kButtonCenterKey
           tracksReverbEnabled:YES];
}

- (instancetype)initWithFrame:(CGRect)frame
                   symbolName:(NSString *)symbolName
                 fallbackText:(NSString *)fallbackText
           accessibilityLabel:(NSString *)a11yLabel
                    centerKey:(NSString *)centerKey
          tracksReverbEnabled:(BOOL)tracksReverbEnabled {
    self = [super initWithFrame:frame];
    if (self) {
        _centerDefaultsKey = [centerKey copy] ?: kButtonCenterKey;
        _tracksReverbEnabled = tracksReverbEnabled;

        self.backgroundColor = [UIColor colorWithWhite:0.0f alpha:(tracksReverbEnabled ? 0.85f : 0.92f)];
        self.layer.cornerRadius = frame.size.width / 2.0f;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = tracksReverbEnabled ? 0.75f : 1.25f;
        self.accessibilityLabel = a11yLabel;
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;

        UIImage *sym = nil;
        if (@available(iOS 14.0, *)) {
            CGFloat pt = (frame.size.width >= 26.0f) ? 13.0f : 10.0f;
            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightBold];
            sym = [[UIImage systemImageNamed:symbolName withConfiguration:cfg] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
        if (sym) {
            _iconView = [[UIImageView alloc] initWithFrame:self.bounds];
            _iconView.image = sym;
            _iconView.tintColor = [UIColor whiteColor];
            _iconView.contentMode = UIViewContentModeCenter;
            _iconView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            _iconView.userInteractionEnabled = NO;
            [self addSubview:_iconView];
        } else {
            _label = [[UILabel alloc] initWithFrame:self.bounds];
            _label.text = fallbackText;
            _label.textColor = [UIColor whiteColor];
            _label.font = [UIFont systemFontOfSize:(frame.size.width >= 26.0f ? 14.0f : 11.0f) weight:UIFontWeightBold];
            _label.textAlignment = NSTextAlignmentCenter;
            _label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            _label.userInteractionEnabled = NO;
            [self addSubview:_label];
        }

        [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)]];
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)]];
        [self refreshAppearance];
    }
    return self;
}

- (void)refreshAppearance {  // bright white ring = processing on (or action button), dim grey ring = off
    BOOL on = self.tracksReverbEnabled ? InstagramReverb_IsEnabled() : YES;
    self.layer.borderColor = [UIColor colorWithWhite:(on ? 1.0f : 0.45f) alpha:(on ? 0.85f : 0.55f)].CGColor;
    if (_iconView) _iconView.alpha = on ? 1.0f : 0.65f;
    if (_label) _label.alpha = on ? 1.0f : 0.65f;
    if (self.tracksReverbEnabled) {
        self.accessibilityValue = on ? @"On" : @"Off";
    }
}

- (void)playResetSpin {
    UIView *target = _iconView ?: _label;
    if (!target) return;
    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.fromValue = @0.0;
    spin.toValue = @(M_PI * 2.0);
    spin.duration = 0.28;
    spin.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [target.layer addAnimation:spin forKey:@"igrev_resetSpin"];
}

- (void)handleTap:(UITapGestureRecognizer *)tap {
    if (self.tapHandler) self.tapHandler();
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;
    CGPoint t = [pan translationInView:superview];
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        self.center = ClampCenter(CGPointMake(self.center.x + t.x, self.center.y + t.y), self.bounds.size, superview.bounds,
                                  UIEdgeInsetsMake(40, 8, 40, 8));
        [pan setTranslation:CGPointZero inView:superview];
    } else if (pan.state == UIGestureRecognizerStateEnded) {
        [NSUserDefaults.standardUserDefaults setObject:NSStringFromCGPoint(self.center) forKey:(self.centerDefaultsKey ?: kButtonCenterKey)];
    }
}

@end

// ============================================================================
// EQ bar strip: one bar per band (up = boost, down = cut). Tap a bar or slide across to pick the band to edit.
// ============================================================================
@interface IGRevEQStrip : UIView
@property (nonatomic, assign) NSInteger selectedBand;
@property (nonatomic, copy) void (^bandPicked)(NSInteger band);
- (void)reload;
@end

@implementation IGRevEQStrip {
    NSArray<UIAccessibilityElement *> *_axBars;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.06f];
        self.layer.cornerRadius = 3.0f;
        self.contentMode = UIViewContentModeRedraw;
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTouch:)]];
        [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleTouch:)]];
    }
    return self;
}

- (void)handleTouch:(UIGestureRecognizer *)g {
    CGFloat w = self.bounds.size.width / INSTAGRAMREVERB_EQ_BANDS;
    if (w <= 0) return;
    NSInteger band = MAX(0, MIN(INSTAGRAMREVERB_EQ_BANDS - 1, (NSInteger)floor([g locationInView:self].x / w)));
    if (band == self.selectedBand) return;
    self.selectedBand = band;
    [self reload];
    if (self.bandPicked) self.bandPicked(band);
}

- (void)reload {
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGFloat w = self.bounds.size.width / INSTAGRAMREVERB_EQ_BANDS, mid = self.bounds.size.height / 2.0f;
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0f alpha:0.10f].CGColor);
    CGContextFillRect(ctx, CGRectMake(self.selectedBand * w, 0, w, self.bounds.size.height));
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0f alpha:0.25f].CGColor);
    CGContextFillRect(ctx, CGRectMake(0, mid - 0.25f, self.bounds.size.width, 0.5f));
    for (int i = 0; i < INSTAGRAMREVERB_EQ_BANDS; i++) {
        float g = InstagramReverb_GetEQGain(i);
        CGFloat h = MAX(1.0f, fabsf(g) / 12.0f * (mid - 1.0f));
        UIColor *c = i == self.selectedBand ? ACCENT_COLOR : [UIColor colorWithWhite:1.0f alpha:0.55f];
        CGContextSetFillColorWithColor(ctx, c.CGColor);
        CGContextFillRect(ctx, CGRectMake(i * w + 1.5f, g >= 0 ? mid - h : mid, MAX(1.0f, w - 3.0f), h));
    }
}

- (BOOL)isAccessibilityElement {
    return NO;
}

// Created once and updated on every query: rebuilding the elements would make VoiceOver lose its place.
- (NSArray *)accessibilityElements {
    if (!_axBars) {
        NSMutableArray *bars = [NSMutableArray array];
        for (int i = 0; i < INSTAGRAMREVERB_EQ_BANDS; i++)
            [bars addObject:[[UIAccessibilityElement alloc] initWithAccessibilityContainer:self]];
        _axBars = bars;
    }
    CGFloat w = self.bounds.size.width / INSTAGRAMREVERB_EQ_BANDS;
    for (int i = 0; i < INSTAGRAMREVERB_EQ_BANDS; i++) {
        UIAccessibilityElement *e = _axBars[i];
        e.accessibilityFrameInContainerSpace = CGRectMake(i * w, 0, w, self.bounds.size.height);
        e.accessibilityLabel = [NSString stringWithFormat:@"Band %d, %@", i + 1, FreqText(InstagramReverb_GetEQFreq(i))];
        e.accessibilityValue = DBText(InstagramReverb_GetEQGain(i));
        e.accessibilityTraits = UIAccessibilityTraitButton | (i == self.selectedBand ? UIAccessibilityTraitSelected : 0);
    }
    return _axBars;
}

@end

// ============================================================================
// Autonomous & Manual App Container Cache Cleaner
// ============================================================================
static void InstagramCacheCleaner_CheckpointDatabaseAtPath(NSString *dbPath) {
    if (!dbPath || dbPath.length == 0) return;

    typedef int (*sqlite3_open_v2_f)(const char *filename, void **ppDb, int flags, const char *zVfs);
    typedef int (*sqlite3_exec_f)(void *db, const char *sql, int (*callback)(void*,int,char**,char**), void *arg, char **errmsg);
    typedef int (*sqlite3_close_f)(void *db);

    static sqlite3_open_v2_f s_open = NULL;
    static sqlite3_exec_f s_exec = NULL;
    static sqlite3_close_f s_close = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/usr/lib/libsqlite3.dylib", RTLD_LAZY | RTLD_GLOBAL);
        if (!handle) handle = RTLD_DEFAULT;
        s_open = (sqlite3_open_v2_f)dlsym(handle, "sqlite3_open_v2");
        s_exec = (sqlite3_exec_f)dlsym(handle, "sqlite3_exec");
        s_close = (sqlite3_close_f)dlsym(handle, "sqlite3_close");
    });
    if (!s_open || !s_exec || !s_close) return;

    void *db = NULL;
    if (s_open([dbPath UTF8String], &db, 0x00000002, NULL) == 0 && db) {
        char *errmsg = NULL;
        s_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", NULL, NULL, &errmsg);
        s_close(db);
    }
}

void InstagramCacheCleaner_CheckpointSQLiteWAL(void) {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray *searchPaths = @[
            NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject ?: @"",
            NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject ?: @""
        ];
        for (NSString *dirPath in searchPaths) {
            if (dirPath.length == 0 || ![fm fileExistsAtPath:dirPath]) continue;
            NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:dirPath];
            NSString *file = nil;
            while ((file = [enumerator nextObject]) != nil) {
                if ([file hasSuffix:@".db"]) {
                    NSString *fullPath = [dirPath stringByAppendingPathComponent:file];
                    if ([fm fileExistsAtPath:[fullPath stringByAppendingString:@"-wal"]]) {
                        InstagramCacheCleaner_CheckpointDatabaseAtPath(fullPath);
                    }
                }
            }
        }
    }
}

static uint64_t SweepDirectoryForStaleFiles(NSString *dirPath, NSTimeInterval minAgeSeconds, NSFileManager *fm, NSDate *now) {
    if (!dirPath || dirPath.length == 0 || ![fm fileExistsAtPath:dirPath]) return 0;
    uint64_t freed = 0;
    NSArray *files = [fm contentsOfDirectoryAtPath:dirPath error:nil];
    if (!files) return 0;

    for (NSString *sub in files) {
        NSString *fullPath = [dirPath stringByAppendingPathComponent:sub];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:fullPath isDirectory:&isDir]) {
            if (isDir) {
                freed += SweepDirectoryForStaleFiles(fullPath, minAgeSeconds, fm, now);
                NSArray *remaining = [fm contentsOfDirectoryAtPath:fullPath error:nil];
                if (remaining && remaining.count == 0) [fm removeItemAtPath:fullPath error:nil];
            } else {
                NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
                NSDate *modDate = attrs[NSFileModificationDate];
                if (modDate && [now timeIntervalSinceDate:modDate] >= minAgeSeconds) {
                    uint64_t size = [attrs fileSize];
                    if ([fm removeItemAtPath:fullPath error:nil]) freed += size;
                }
            }
        }
    }
    return freed;
}

uint64_t InstagramCacheCleaner_PerformClean(NSTimeInterval minAgeSeconds) {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDate *now = [NSDate date];
        uint64_t totalFreed = 0;
        NSString *cachesDir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        if (cachesDir) {
            NSArray *targets = @[
                [cachesDir stringByAppendingPathComponent:@"com.burbn.instagram/VideoCache"],
                [cachesDir stringByAppendingPathComponent:@"com.burbn.instagram/fsCachedData"],
                [cachesDir stringByAppendingPathComponent:@"FNFVideoCache"],
                [cachesDir stringByAppendingPathComponent:@"VideoCache"],
                [cachesDir stringByAppendingPathComponent:@"FNF"],
                [cachesDir stringByAppendingPathComponent:@"IGDiskCache"],
                [cachesDir stringByAppendingPathComponent:@"WebKit"],
                [cachesDir stringByAppendingPathComponent:@"com.burbn.instagram"]
            ];
            for (NSString *target in targets) totalFreed += SweepDirectoryForStaleFiles(target, minAgeSeconds, fm, now);
        }
        NSString *tmpDir = NSTemporaryDirectory();
        if (tmpDir) totalFreed += SweepDirectoryForStaleFiles(tmpDir, minAgeSeconds, fm, now);
        return totalFreed;
    }
}

static NSString *FormatByteCount(uint64_t bytes) {
    if (bytes >= (1024ULL * 1024ULL * 1024ULL)) return [NSString stringWithFormat:@"%.1f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
    if (bytes >= (1024ULL * 1024ULL)) return [NSString stringWithFormat:@"%.0f MB", bytes / (1024.0 * 1024.0)];
    if (bytes >= 1024ULL) return [NSString stringWithFormat:@"%.0f KB", bytes / 1024.0];
    return [NSString stringWithFormat:@"%llu B", bytes];
}

void InstagramCacheCleaner_StartAutonomousMaintenance(void) {
    static NSTimeInterval s_lastAutoCleanTimestamp = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (s_lastAutoCleanTimestamp > 0 && (now - s_lastAutoCleanTimestamp) < (12.0 * 3600.0)) return;
    s_lastAutoCleanTimestamp = now;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        InstagramCacheCleaner_PerformClean(2.0 * 86400.0);
        InstagramCacheCleaner_CheckpointSQLiteWAL();
    });
}

// ============================================================================
// Floating Draggable 1440p DASH Quality Pill (compact black & white)
// ============================================================================
@interface InstagramDash1440pPill : UIView
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
- (void)updateAppearance;
@end

@implementation InstagramDash1440pPill

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.85f];
        self.layer.cornerRadius = 7.0f;
        self.layer.borderWidth = 0.75f;
        self.clipsToBounds = YES;

        _statusDot = [[UIView alloc] initWithFrame:CGRectMake(5.0f, 5.5f, 3.0f, 3.0f)];
        _statusDot.layer.cornerRadius = 1.5f;
        _statusDot.layer.masksToBounds = YES;
        _statusDot.userInteractionEnabled = NO;
        [self addSubview:_statusDot];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(11.0f, 0.0f, frame.size.width - 16.0f, 14.0f)];
        _titleLabel.font = [UIFont systemFontOfSize:7.0f weight:UIFontWeightBold];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.textAlignment = NSTextAlignmentLeft;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
        lp.minimumPressDuration = 0.45;
        [tap requireGestureRecognizerToFail:lp];
        [self addGestureRecognizer:tap];
        [self addGestureRecognizer:lp];
        [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)]];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onDashStateChanged:)
                                                     name:kInstagramDash1440pStateDidChangeNotification
                                                   object:nil];
        [self updateAppearance];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    InstagramDash1440p_CycleMode();
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    [self updateAppearance];
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    InstagramDash1440pMode cur = InstagramDash1440p_GetMode();
    InstagramDash1440p_SetMode(cur == InstagramDash1440pMode_MaxResolution
        ? InstagramDash1440pMode_Disabled
        : InstagramDash1440pMode_MaxResolution);
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    [self updateAppearance];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;
    CGPoint t = [pan translationInView:superview];
    self.center = ClampCenter(CGPointMake(self.center.x + t.x, self.center.y + t.y),
                              self.bounds.size, superview.bounds, UIEdgeInsetsMake(30, 6, 30, 6));
    [pan setTranslation:CGPointZero inView:superview];
}

- (void)onDashStateChanged:(NSNotification *)note {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf updateAppearance];
    });
}

- (void)updateAppearance {
    InstagramDash1440pMode mode = InstagramDash1440p_GetMode();
    NSString *quality = InstagramDash1440p_GetCurrentQuality() ?: @"1440p";
    NSString *repId = InstagramDash1440p_GetCurrentRepresentationId() ?: @"ready";

    NSString *text = nil;
    if (mode == InstagramDash1440pMode_Disabled) {
        text = [NSString stringWithFormat:@"[OFF] Stock (%@)", quality];
        self.layer.borderColor = [UIColor colorWithWhite:0.50f alpha:0.45f].CGColor;
        self.statusDot.backgroundColor = [UIColor colorWithWhite:0.55f alpha:0.80f];
        self.titleLabel.textColor = [UIColor colorWithWhite:0.70f alpha:1.0f];
    } else if (mode == InstagramDash1440pMode_CellularSpoof1080p) {
        text = [NSString stringWithFormat:@"[CELL 1080p] %@: %@", quality, repId];
        self.layer.borderColor = [UIColor colorWithWhite:0.85f alpha:0.75f].CGColor;
        self.statusDot.backgroundColor = [UIColor whiteColor];
        self.titleLabel.textColor = [UIColor whiteColor];
    } else if (mode == InstagramDash1440pMode_Cellular1440p) {
        text = [NSString stringWithFormat:@"[CELL 1440] %@: %@", quality, repId];
        self.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.85f].CGColor;
        self.statusDot.backgroundColor = [UIColor whiteColor];
        self.titleLabel.textColor = [UIColor whiteColor];
    } else if (mode == InstagramDash1440pMode_CellularLowStart) {
        text = [NSString stringWithFormat:@"[CELL LOW] %@: %@", quality, repId];
        self.layer.borderColor = [UIColor colorWithWhite:0.85f alpha:0.75f].CGColor;
        self.statusDot.backgroundColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
        self.titleLabel.textColor = [UIColor whiteColor];
    } else {
        text = [NSString stringWithFormat:@"[MAX] %@: %@", quality, repId];
        self.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.85f].CGColor;
        self.statusDot.backgroundColor = [UIColor whiteColor];
        self.titleLabel.textColor = [UIColor whiteColor];
    }
    self.titleLabel.text = text;

    CGSize fit = [self.titleLabel sizeThatFits:CGSizeMake(260.0f, 14.0f)];
    CGFloat targetWidth = MAX(80.0f, MIN(260.0f, fit.width + 17.0f));
    CGFloat superW = (self.superview && self.superview.bounds.size.width > 100.0f)
        ? self.superview.bounds.size.width
        : [UIScreen mainScreen].bounds.size.width;
    targetWidth = MIN(targetWidth, MAX(80.0f, superW - 18.0f));

    CGRect f = self.frame;
    f.size.width = targetWidth;
    f.size.height = 14.0f;
    CGFloat maxX = MAX(6.0f, superW - f.size.width - 12.0f);
    if (f.origin.x > maxX || f.origin.x < 6.0f) f.origin.x = maxX;
    self.frame = f;
    self.titleLabel.frame = CGRectMake(11.0f, 0.0f, targetWidth - 16.0f, 14.0f);
}

@end

// ============================================================================
// Real-Time System & Hardware Performance Telemetry Badge (2-Second Polling)
// ============================================================================
typedef struct {
    uint64_t wifiInBytes, wifiOutBytes, cellInBytes, cellOutBytes;
} PerfNetStats;

@interface InstagramPerfHUDPill : UIView
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, assign) PerfNetStats lastNetStats;
@property (nonatomic, assign) NSTimeInterval lastPollTimestamp;
@property (nonatomic, assign) BOOL isDimmed;
@property (nonatomic, assign) NSInteger displayMode;
- (void)startPolling;
- (void)stopPolling;
- (void)refreshMetrics;
@end

@implementation InstagramPerfHUDPill

static float QueryCurrentProcessCPU(void) {
    thread_array_t threadList = NULL;
    mach_msg_type_number_t threadCount = 0;
    if (task_threads(mach_task_self(), &threadList, &threadCount) != KERN_SUCCESS) return 0.0f;
    float totalCpu = 0.0f;
    for (mach_msg_type_number_t i = 0; i < threadCount; i++) {
        thread_info_data_t thInfo;
        mach_msg_type_number_t infoCount = THREAD_INFO_MAX;
        if (thread_info(threadList[i], THREAD_BASIC_INFO, (thread_info_t)thInfo, &infoCount) == KERN_SUCCESS) {
            thread_basic_info_t basicInfo = (thread_basic_info_t)thInfo;
            if (!(basicInfo->flags & TH_FLAGS_IDLE)) totalCpu += (basicInfo->cpu_usage / (float)TH_USAGE_SCALE) * 100.0f;
        }
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threadList, threadCount * sizeof(thread_t));
    return totalCpu;
}

static float ExtractGPUValueFromDict(CFDictionaryRef dict) {
    if (!dict || CFGetTypeID(dict) != CFDictionaryGetTypeID()) return -1.0f;
    const CFStringRef keys[] = {
        CFSTR("Device Utilization %"), CFSTR("GPU Core Utilization"), CFSTR("Renderer Utilization %"),
        CFSTR("Tiler Utilization %"), CFSTR("Device Utilization"), CFSTR("gpu-core-utilization"), CFSTR("device-utilization")
    };
    for (size_t k = 0; k < sizeof(keys)/sizeof(keys[0]); k++) {
        CFTypeRef num = CFDictionaryGetValue(dict, keys[k]);
        if (num && CFGetTypeID(num) == CFNumberGetTypeID()) {
            float val = 0.0f;
            if (CFNumberGetValue((CFNumberRef)num, kCFNumberFloatType, &val) && val >= 0.0f) return val;
        }
    }
    return -1.0f;
}

static float QueryCurrentGPU(void) {
    typedef void* io_iterator_t;
    typedef void* io_registry_entry_t;
    typedef CFMutableDictionaryRef (*IOServiceMatchingFunc)(const char *);
    typedef kern_return_t (*IOServiceGetMatchingServicesFunc)(mach_port_t, CFDictionaryRef, io_iterator_t *);
    typedef io_registry_entry_t (*IOIteratorNextFunc)(io_iterator_t);
    typedef kern_return_t (*IORegistryEntryCreateCFPropertiesFunc)(io_registry_entry_t, CFMutableDictionaryRef *, CFAllocatorRef, uint32_t);
    typedef kern_return_t (*IOObjectReleaseFunc)(void *);

    static IOServiceMatchingFunc s_match = NULL;
    static IOServiceGetMatchingServicesFunc s_get = NULL;
    static IOIteratorNextFunc s_next = NULL;
    static IORegistryEntryCreateCFPropertiesFunc s_props = NULL;
    static IOObjectReleaseFunc s_release = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_GLOBAL);
        void *h = iokit ? iokit : RTLD_DEFAULT;
        s_match = (IOServiceMatchingFunc)dlsym(h, "IOServiceMatching");
        s_get = (IOServiceGetMatchingServicesFunc)dlsym(h, "IOServiceGetMatchingServices");
        s_next = (IOIteratorNextFunc)dlsym(h, "IOIteratorNext");
        s_props = (IORegistryEntryCreateCFPropertiesFunc)dlsym(h, "IORegistryEntryCreateCFProperties");
        s_release = (IOObjectReleaseFunc)dlsym(h, "IOObjectRelease");
    });
    if (!s_match || !s_get || !s_next || !s_props || !s_release) return -1.0f;

    const char *names[] = { "AGXAccelerator", "IOGPU", "IOAccelerator", "AppleARMGPU", "IOAcceleratorES" };
    for (size_t s = 0; s < sizeof(names)/sizeof(names[0]); s++) {
        CFMutableDictionaryRef matchDict = s_match(names[s]);
        if (!matchDict) continue;
        io_iterator_t iterator = 0;
        if (s_get(0, matchDict, &iterator) != KERN_SUCCESS || !iterator) continue;
        float gpuUsage = -1.0f;
        io_registry_entry_t entry = 0;
        while ((entry = s_next(iterator)) != 0) {
            CFMutableDictionaryRef props = NULL;
            if (s_props(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                CFDictionaryRef perfStats = (CFDictionaryRef)CFDictionaryGetValue(props, CFSTR("PerformanceStatistics"));
                float val = ExtractGPUValueFromDict(perfStats);
                if (val < 0.0f) val = ExtractGPUValueFromDict(props);
                CFRelease(props);
                if (val >= 0.0f) { gpuUsage = val; s_release(entry); break; }
            }
            s_release(entry);
        }
        s_release(iterator);
        if (gpuUsage >= 0.0f) return gpuUsage;
    }
    return -1.0f;
}

static PerfNetStats QueryCurrentNetStats(void) {
    PerfNetStats stats = {0, 0, 0, 0};
    struct ifaddrs *interfaces = NULL;
    if (InstagramWifiSpoofer_GetRawIfAddrs(&interfaces) == 0 && interfaces) {
        for (struct ifaddrs *ifa = interfaces; ifa; ifa = ifa->ifa_next) {
            if (ifa->ifa_addr && ifa->ifa_addr->sa_family == AF_LINK) {
                struct if_data *ifData = (struct if_data *)ifa->ifa_data;
                if (ifData) {
                    if (strncmp(ifa->ifa_name, "en", 2) == 0) {
                        stats.wifiInBytes += ifData->ifi_ibytes;
                        stats.wifiOutBytes += ifData->ifi_obytes;
                    } else if (strncmp(ifa->ifa_name, "pdp_ip", 6) == 0) {
                        stats.cellInBytes += ifData->ifi_ibytes;
                        stats.cellOutBytes += ifData->ifi_obytes;
                    }
                }
            }
        }
        freeifaddrs(interfaces);
    }
    return stats;
}

static NSString *FormatDataRate(double bytesPerSec) {
    if (bytesPerSec >= 1024.0 * 1024.0) return [NSString stringWithFormat:@"%.1fM/s", bytesPerSec / (1024.0 * 1024.0)];
    if (bytesPerSec >= 1024.0) return [NSString stringWithFormat:@"%.0fK/s", bytesPerSec / 1024.0];
    return [NSString stringWithFormat:@"%.0fB/s", bytesPerSec];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _lastPollTimestamp = [NSDate timeIntervalSinceReferenceDate];
        _lastNetStats = QueryCurrentNetStats();

        self.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.85f];
        self.layer.cornerRadius = 7.0f;
        self.layer.borderWidth = 0.75f;
        self.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.85f].CGColor;
        self.clipsToBounds = YES;

        _statusDot = [[UIView alloc] initWithFrame:CGRectMake(5.0f, 5.5f, 3.0f, 3.0f)];
        _statusDot.layer.cornerRadius = 1.5f;
        _statusDot.layer.masksToBounds = YES;
        _statusDot.backgroundColor = [UIColor whiteColor];
        _statusDot.userInteractionEnabled = NO;
        [self addSubview:_statusDot];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(11.0f, 0.0f, frame.size.width - 16.0f, 14.0f)];
        _titleLabel.font = [UIFont systemFontOfSize:7.0f weight:UIFontWeightBold];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.textAlignment = NSTextAlignmentLeft;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.text = @"CPU: -- | GPU: -- | Net: --/s";
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)]];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
        lp.minimumPressDuration = 1.0;
        [self addGestureRecognizer:lp];
        [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)]];
    }
    return self;
}

- (void)startPolling {
    if (_pollTimer) return;
    __weak typeof(self) weakSelf = self;
    _pollTimer = [NSTimer timerWithTimeInterval:2.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        [weakSelf refreshMetrics];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_pollTimer forMode:NSRunLoopCommonModes];
}

- (void)stopPolling {
    [_pollTimer invalidate];
    _pollTimer = nil;
}

- (void)dealloc {
    [self stopPolling];
}

- (void)refreshMetrics {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSTimeInterval elapsed = now - self.lastPollTimestamp;
    if (elapsed <= 0.0) elapsed = 2.0;
    PerfNetStats prevStats = self.lastNetStats;
    NSInteger mode = self.displayMode;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSString *displayText = nil;
        PerfNetStats currentNet = prevStats;
        if (mode == 1) {
            displayText = InstagramDash1440p_GetProfSummary() ?: @"[MEAS] waiting...";
        } else {
            float cpu = QueryCurrentProcessCPU();
            float gpu = QueryCurrentGPU();
            currentNet = QueryCurrentNetStats();

            uint64_t deltaWifi = (currentNet.wifiInBytes + currentNet.wifiOutBytes) - (prevStats.wifiInBytes + prevStats.wifiOutBytes);
            uint64_t deltaCell = (currentNet.cellInBytes + currentNet.cellOutBytes) - (prevStats.cellInBytes + prevStats.cellOutBytes);
            NSString *netText = [NSString stringWithFormat:@"Net: %@", FormatDataRate(MAX((double)deltaWifi / elapsed, (double)deltaCell / elapsed))];
            displayText = (gpu >= 0.0f)
                ? [NSString stringWithFormat:@"CPU: %.0f%% | GPU: %.0f%% | %@", cpu, gpu, netText]
                : [NSString stringWithFormat:@"CPU: %.0f%% | GPU: -- | %@", cpu, netText];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.displayMode != mode) return;
            if (mode == 0) {
                strongSelf.lastNetStats = currentNet;
                strongSelf.lastPollTimestamp = now;
            }
            strongSelf.titleLabel.text = displayText;
            strongSelf.titleLabel.adjustsFontSizeToFitWidth = (mode == 1);
            strongSelf.titleLabel.minimumScaleFactor = (mode == 1) ? 0.60f : 1.0f;

            CGFloat superW = (strongSelf.superview && strongSelf.superview.bounds.size.width > 100.0f)
                ? strongSelf.superview.bounds.size.width
                : [UIScreen mainScreen].bounds.size.width;
            CGFloat maxWidth = (mode == 1) ? MAX(140.0f, superW - 18.0f) : 260.0f;
            CGFloat minWidth = (mode == 1) ? 140.0f : 84.0f;
            CGSize fit = [strongSelf.titleLabel sizeThatFits:CGSizeMake(maxWidth, 14.0f)];
            CGFloat targetWidth = MAX(minWidth, MIN(maxWidth, fit.width + (mode == 1 ? 18.0f : 17.0f)));
            targetWidth = MIN(targetWidth, MAX(84.0f, superW - 18.0f));

            CGRect f = strongSelf.frame;
            f.size.width = targetWidth;
            f.size.height = 14.0f;
            CGFloat maxX = MAX(6.0f, superW - targetWidth - 12.0f);
            if (f.origin.x > maxX || f.origin.x < 6.0f) f.origin.x = maxX;
            strongSelf.frame = f;
            strongSelf.titleLabel.frame = CGRectMake(11.0f, 0.0f, targetWidth - 16.0f, 14.0f);
        });
    });
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (self.isDimmed) {
        CGFloat targetAlpha = (self.displayMode == 1) ? 0.88f : 0.30f;
        [UIView animateWithDuration:0.25 animations:^{ self.alpha = targetAlpha; }];
        self.isDimmed = NO;
        return;
    }
    self.displayMode = (self.displayMode + 1) % 2;
    CGFloat targetAlpha = (self.displayMode == 1) ? 0.88f : 0.30f;
    [UIView animateWithDuration:0.2 animations:^{ self.alpha = targetAlpha; }];
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [self refreshMetrics];
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.isDimmed = !self.isDimmed;
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
        CGFloat activeAlpha = (self.displayMode == 1) ? 0.88f : 0.30f;
        [UIView animateWithDuration:0.25 animations:^{ self.alpha = self.isDimmed ? 0.15f : activeAlpha; }];
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;
    CGPoint t = [pan translationInView:superview];
    self.center = ClampCenter(CGPointMake(self.center.x + t.x, self.center.y + t.y),
                              self.bounds.size, superview.bounds, UIEdgeInsetsMake(30, 6, 30, 6));
    [pan setTranslation:CGPointZero inView:superview];
}

@end

@interface IGRevScrollView : UIScrollView
@end

@implementation IGRevScrollView
- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    if ([view isKindOfClass:UIControl.class] || [view isKindOfClass:IGRevEQStrip.class]) return NO;
    return [super touchesShouldCancelInContentView:view];
}
@end

// ============================================================================
// Reverb & Pitch panel
// ============================================================================
@interface IGRevHUDView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *contentContainer;
@property (nonatomic, strong) IGRevScrollView *controlsScroll;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *closeBtn;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, strong) UIView *separator;

@property (nonatomic, strong) UILabel *pitchTitleLabel;
@property (nonatomic, strong) UIButton *pitchMinusBtn;
@property (nonatomic, strong) UIButton *pitchPlusBtn;
@property (nonatomic, strong) UILabel *pitchValLabel;
@property (nonatomic, strong) UISlider *pitchSlider;

@property (nonatomic, strong) UILabel *mixTitleLabel;
@property (nonatomic, strong) UIButton *mixMinusBtn;
@property (nonatomic, strong) UIButton *mixPlusBtn;
@property (nonatomic, strong) UILabel *mixValLabel;
@property (nonatomic, strong) UISlider *mixSlider;

@property (nonatomic, strong) UILabel *roomTitleLabel;
@property (nonatomic, strong) UIButton *roomMinusBtn;
@property (nonatomic, strong) UIButton *roomPlusBtn;
@property (nonatomic, strong) UILabel *roomValLabel;
@property (nonatomic, strong) UISlider *roomSlider;

@property (nonatomic, strong) UILabel *distTitleLabel;
@property (nonatomic, strong) UIButton *distMinusBtn;
@property (nonatomic, strong) UIButton *distPlusBtn;
@property (nonatomic, strong) UILabel *distValLabel;
@property (nonatomic, strong) UISlider *distSlider;

@property (nonatomic, strong) UILabel *preampTitleLabel;
@property (nonatomic, strong) UIButton *preampMinusBtn;
@property (nonatomic, strong) UIButton *preampPlusBtn;
@property (nonatomic, strong) UILabel *preampValLabel;
@property (nonatomic, strong) UISlider *preampSlider;

@property (nonatomic, strong) UILabel *eqTitleLabel;
@property (nonatomic, strong) UIButton *flatBtn;
@property (nonatomic, strong) IGRevEQStrip *eqStrip;

@property (nonatomic, strong) UILabel *freqTitleLabel;
@property (nonatomic, strong) UIButton *freqMinusBtn;
@property (nonatomic, strong) UIButton *freqPlusBtn;
@property (nonatomic, strong) UILabel *freqValLabel;
@property (nonatomic, strong) UISlider *freqSlider;

@property (nonatomic, strong) UILabel *gainTitleLabel;
@property (nonatomic, strong) UIButton *gainMinusBtn;
@property (nonatomic, strong) UIButton *gainPlusBtn;
@property (nonatomic, strong) UILabel *gainValLabel;
@property (nonatomic, strong) UISlider *gainSlider;

@property (nonatomic, strong) UILabel *presetTitleLabel;
@property (nonatomic, strong) UISegmentedControl *presetControl;

@property (nonatomic, strong) UIButton *irToggleBtn;
@property (nonatomic, strong) UIButton *irImportBtn;
@property (nonatomic, strong) UIButton *irClearBtn;
@property (nonatomic, strong) UILabel *irStatusLabel;

@property (nonatomic, strong) UIButton *modeBtn;
@property (nonatomic, strong) UIButton *resetBtn;
@property (nonatomic, strong) UIButton *cleanCacheBtn;
@property (nonatomic, strong) UIButton *badgesBtn;
@property (nonatomic, strong) UIButton *storiesBtn;
@property (nonatomic, assign) CFTimeInterval lastModeLongPressTime;
@property (nonatomic, copy) void (^closeHandler)(void);
@property (nonatomic, copy) void (^enabledChanged)(void);
@property (nonatomic, copy) void (^importIRHandler)(void);

+ (CGFloat)preferredHeight;
- (void)refreshValues;
- (void)refreshIRStatus;
@end

@implementation IGRevHUDView

static const CGFloat kRowH = 14.0f, kSliderH = 14.0f, kRowSpacing = 2.0f, kBlockGap = 4.0f, kStripH = 22.0f,
                     kPresetH = 18.0f, kIRH = 20.0f, kIRStatusH = 12.0f, kResetH = 20.0f;

- (UILabel *)rowLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightMedium];
    l.textColor = [UIColor whiteColor];
    [_controlsScroll addSubview:l];
    return l;
}

- (UILabel *)valueLabel {
    UILabel *l = [[UILabel alloc] init];
    l.textAlignment = NSTextAlignmentRight;
    l.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightRegular];
    l.textColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.75f;
    [_controlsScroll addSubview:l];
    return l;
}

- (UIButton *)stepButton:(NSString *)title action:(SEL)action label:(NSString *)axLabel {
    UIButton *b = CreateTinyStepButton(title);
    b.accessibilityLabel = axLabel;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [_controlsScroll addSubview:b];
    return b;
}

- (UIButton *)actionButton:(NSString *)title action:(SEL)action label:(NSString *)axLabel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    if (title) [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightMedium];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.55f;
    b.titleLabel.lineBreakMode = NSLineBreakByClipping;
    b.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.07f];
    b.layer.cornerRadius = 4.5f;
    b.accessibilityLabel = axLabel;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [_controlsScroll addSubview:b];
    return b;
}

- (UISlider *)sliderFrom:(float)min to:(float)max action:(SEL)action thumb:(UIImage *)thumb label:(NSString *)axLabel {
    UISlider *s = [[UISlider alloc] init];
    s.minimumValue = min;
    s.maximumValue = max;
    s.minimumTrackTintColor = ACCENT_COLOR;
    s.accessibilityLabel = axLabel;
    [s setThumbImage:thumb forState:UIControlStateNormal];
    [s setThumbImage:thumb forState:UIControlStateHighlighted];
    [s addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [_controlsScroll addSubview:s];
    return s;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 12.0f;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 0.5f;
        self.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.18f].CGColor;
        self.backgroundColor = [UIColor colorWithWhite:0.08f alpha:0.62f];

        _blurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
        _blurView.frame = self.bounds;
        _blurView.alpha = 0.50f;
        _blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _blurView.userInteractionEnabled = NO;
        [self addSubview:_blurView];

        _contentContainer = [[UIView alloc] initWithFrame:self.bounds];
        _contentContainer.backgroundColor = [UIColor clearColor];
        _contentContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_contentContainer];

        _titleLabel = [[UILabel alloc] init];
        _titleLabel.text = @"Reverb & Pitch";
        _titleLabel.font = [UIFont boldSystemFontOfSize:10.5f];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.8f;
        [_contentContainer addSubview:_titleLabel];

        _closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        [_closeBtn setTitle:@"✕" forState:UIControlStateNormal];
        _closeBtn.accessibilityLabel = @"Close";
        _closeBtn.titleLabel.font = [UIFont systemFontOfSize:13.0f weight:UIFontWeightMedium];
        [_closeBtn setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
        [_closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_closeBtn];

        _enableSwitch = [[UISwitch alloc] init];
        _enableSwitch.onTintColor = ACCENT_COLOR;
        _enableSwitch.accessibilityLabel = @"Reverb and pitch on";
        _enableSwitch.transform = CGAffineTransformMakeScale(0.55f, 0.55f);
        [_enableSwitch addTarget:self action:@selector(enableToggled:) forControlEvents:UIControlEventValueChanged];
        [_contentContainer addSubview:_enableSwitch];

        _separator = [[UIView alloc] init];
        _separator.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.12f];
        [_contentContainer addSubview:_separator];

        _controlsScroll = [[IGRevScrollView alloc] init];
        _controlsScroll.backgroundColor = [UIColor clearColor];
        _controlsScroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
        _controlsScroll.delaysContentTouches = NO;
        _controlsScroll.alwaysBounceVertical = NO;
        [_contentContainer addSubview:_controlsScroll];

        UIImage *thumb = CreateCompactThumb(10.0f);

        // Pitch: -4.0 ... +4.0 semitones in 0.2 steps
        _pitchTitleLabel = [self rowLabel:@"Pitch"];
        _pitchMinusBtn = [self stepButton:@"-" action:@selector(pitchMinusTapped) label:@"Pitch down"];
        _pitchPlusBtn = [self stepButton:@"+" action:@selector(pitchPlusTapped) label:@"Pitch up"];
        _pitchValLabel = [self valueLabel];
        _pitchSlider = [self sliderFrom:-4.0f to:4.0f action:@selector(pitchChanged:) thumb:thumb label:@"Pitch"];

        // Mix: 0 ... 100% equal-power
        _mixTitleLabel = [self rowLabel:@"Mix"];
        _mixMinusBtn = [self stepButton:@"-" action:@selector(mixMinusTapped) label:@"Less mix"];
        _mixPlusBtn = [self stepButton:@"+" action:@selector(mixPlusTapped) label:@"More mix"];
        _mixValLabel = [self valueLabel];
        _mixSlider = [self sliderFrom:0.0f to:1.0f action:@selector(mixChanged:) thumb:thumb label:@"Mix"];

        // Space: 0.3 ... 8.0 s (Geode / FabFilter Pro-R Space)
        _roomTitleLabel = [self rowLabel:@"Space"];
        _roomMinusBtn = [self stepButton:@"-" action:@selector(roomMinusTapped) label:@"Smaller space"];
        _roomPlusBtn = [self stepButton:@"+" action:@selector(roomPlusTapped) label:@"Larger space"];
        _roomValLabel = [self valueLabel];
        _roomSlider = [self sliderFrom:0.3f to:8.0f action:@selector(roomChanged:) thumb:thumb label:@"Space"];

        // Decay rate: 25 ... 400% (Geode / FabFilter Pro-R Decay Rate)
        _distTitleLabel = [self rowLabel:@"Decay"];
        _distMinusBtn = [self stepButton:@"-" action:@selector(distMinusTapped) label:@"Shorter decay"];
        _distPlusBtn = [self stepButton:@"+" action:@selector(distPlusTapped) label:@"Longer decay"];
        _distValLabel = [self valueLabel];
        _distSlider = [self sliderFrom:25.0f to:400.0f action:@selector(distChanged:) thumb:thumb label:@"Decay rate"];

        // Preamp: -12 ... +12 dB in 0.5 dB steps
        _preampTitleLabel = [self rowLabel:@"Preamp"];
        _preampMinusBtn = [self stepButton:@"-" action:@selector(preampMinusTapped) label:@"Lower preamp"];
        _preampPlusBtn = [self stepButton:@"+" action:@selector(preampPlusTapped) label:@"Raise preamp"];
        _preampValLabel = [self valueLabel];
        _preampSlider = [self sliderFrom:-12.0f to:12.0f action:@selector(preampChanged:) thumb:thumb label:@"Preamp"];

        // EQ: strip picks the band; Freq moves it 1/12 octave per tap, Gain 1 dB per tap
        _eqTitleLabel = [self rowLabel:@"EQ"];
        _flatBtn = [self stepButton:@"Flat" action:@selector(flatTapped) label:@"Flat EQ"];
        _eqStrip = [[IGRevEQStrip alloc] init];
        __weak typeof(self) weakSelf = self;
        _eqStrip.bandPicked = ^(NSInteger band) {
            [weakSelf showBand];
        };
        [_controlsScroll addSubview:_eqStrip];

        _freqTitleLabel = [self rowLabel:@"Freq"];
        _freqMinusBtn = [self stepButton:@"-" action:@selector(freqMinusTapped) label:@"Lower frequency"];
        _freqPlusBtn = [self stepButton:@"+" action:@selector(freqPlusTapped) label:@"Higher frequency"];
        _freqValLabel = [self valueLabel];
        _freqSlider = [self sliderFrom:log2f(20.0f) to:log2f(18000.0f) action:@selector(freqChanged:) thumb:thumb label:@"Band frequency"];
        _freqSlider.minimumTrackTintColor = [UIColor colorWithWhite:1.0f alpha:0.35f];

        _gainTitleLabel = [self rowLabel:@"Gain"];
        _gainMinusBtn = [self stepButton:@"-" action:@selector(gainMinusTapped) label:@"Cut band"];
        _gainPlusBtn = [self stepButton:@"+" action:@selector(gainPlusTapped) label:@"Boost band"];
        _gainValLabel = [self valueLabel];
        _gainSlider = [self sliderFrom:-12.0f to:12.0f action:@selector(gainChanged:) thumb:thumb label:@"Band gain"];

        // EQ presets
        _presetTitleLabel = [self rowLabel:@"Preset"];
        _presetControl = [[UISegmentedControl alloc] initWithItems:@[@"1", @"2", @"3"]];
        _presetControl.accessibilityLabel = @"EQ preset";
        _presetControl.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.08f];
        _presetControl.selectedSegmentTintColor = ACCENT_COLOR;
        UIFont *segFont = [UIFont systemFontOfSize:9.0f weight:UIFontWeightSemibold];
        [_presetControl setTitleTextAttributes:@{NSFontAttributeName: segFont, NSForegroundColorAttributeName: [UIColor colorWithWhite:0.85f alpha:1.0f]}
                                      forState:UIControlStateNormal];
        [_presetControl setTitleTextAttributes:@{NSFontAttributeName: segFont, NSForegroundColorAttributeName: UIColor.whiteColor}
                                      forState:UIControlStateSelected];
        [_presetControl addTarget:self action:@selector(presetChanged:) forControlEvents:UIControlEventValueChanged];
        [_controlsScroll addSubview:_presetControl];

        _irToggleBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _irToggleBtn.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightBold];
        _irToggleBtn.layer.cornerRadius = 4.0f;
        _irToggleBtn.accessibilityLabel = @"Impulse response enabled";
        [_irToggleBtn addTarget:self action:@selector(irToggleTapped) forControlEvents:UIControlEventTouchUpInside];
        [_controlsScroll addSubview:_irToggleBtn];

        _irImportBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _irImportBtn.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightMedium];
        _irImportBtn.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [_irImportBtn setTitleColor:[UIColor colorWithWhite:0.90f alpha:1.0f] forState:UIControlStateNormal];
        _irImportBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.08f];
        _irImportBtn.layer.cornerRadius = 4.0f;
        _irImportBtn.accessibilityLabel = @"Import IRS impulse response";
        [_irImportBtn addTarget:self action:@selector(irImportTapped) forControlEvents:UIControlEventTouchUpInside];
        [_controlsScroll addSubview:_irImportBtn];

        _irClearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [_irClearBtn setTitle:@"✕" forState:UIControlStateNormal];
        [_irClearBtn setTitleColor:[UIColor colorWithWhite:0.80f alpha:1.0f] forState:UIControlStateNormal];
        _irClearBtn.titleLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightSemibold];
        _irClearBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.08f];
        _irClearBtn.layer.cornerRadius = 4.0f;
        _irClearBtn.accessibilityLabel = @"Clear impulse response";
        [_irClearBtn addTarget:self action:@selector(irClearTapped) forControlEvents:UIControlEventTouchUpInside];
        [_controlsScroll addSubview:_irClearBtn];

        _irStatusLabel = [[UILabel alloc] init];
        _irStatusLabel.font = [UIFont monospacedDigitSystemFontOfSize:7.5f weight:UIFontWeightRegular];
        _irStatusLabel.textColor = [UIColor colorWithWhite:0.75f alpha:1.0f];
        _irStatusLabel.adjustsFontSizeToFitWidth = YES;
        _irStatusLabel.minimumScaleFactor = 0.65f;
        _irStatusLabel.textAlignment = NSTextAlignmentLeft;
        [_controlsScroll addSubview:_irStatusLabel];

        _modeBtn = [self actionButton:nil action:@selector(modeTapped) label:@"Video quality mode"];
        _modeBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _modeBtn.titleLabel.minimumScaleFactor = 0.70f;
        _modeBtn.accessibilityHint = @"Tap to cycle modes; press and hold to switch Max and Off";
        UILongPressGestureRecognizer *modeLP = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(modeLongPressed:)];
        modeLP.minimumPressDuration = 0.45;
        [_modeBtn addGestureRecognizer:modeLP];
        _resetBtn = [self actionButton:@"Reset" action:@selector(resetTapped) label:@"Reset"];
        _resetBtn.accessibilityHint = @"Pitch, mix, space, decay and preamp to defaults, processing on, EQ preset 1";
        _cleanCacheBtn = [self actionButton:@"Clean" action:@selector(cleanCacheTapped) label:@"Clean cache"];
        _badgesBtn = [self actionButton:nil action:@selector(badgesTapped) label:@"Toggle badges"];
        _storiesBtn = [self actionButton:nil action:@selector(storiesTapped) label:@"Stories quality"];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onDashStateChanged:)
                                                     name:kInstagramDash1440pStateDidChangeNotification
                                                   object:nil];

        UIPanGestureRecognizer *hudPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        hudPan.delegate = self;
        [self addGestureRecognizer:hudPan];

        [self refreshValues];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    for (UIView *v = touch.view; v && v != self; v = v.superview)
        if ([v isKindOfClass:UIControl.class] || v == _eqStrip) return NO;
    return YES;
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;
    CGPoint t = [pan translationInView:superview];
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        self.center = ClampCenter(CGPointMake(self.center.x + t.x, self.center.y + t.y), self.bounds.size, superview.bounds,
                                  UIEdgeInsetsMake(35, 6, 25, 6));
        [pan setTranslation:CGPointZero inView:superview];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _blurView.frame = self.bounds;
    _contentContainer.frame = self.bounds;

    CGFloat pad = 8.0f;
    CGFloat w = self.bounds.size.width - pad * 2.0f;
    CGFloat hudWidth = self.bounds.size.width;
    CGFloat headerY = 7.0f, headerH = 20.0f, centerX = hudWidth / 2.0f;

    _closeBtn.frame = CGRectMake(centerX - 10.0f, headerY, 20.0f, headerH);
    _titleLabel.frame = CGRectMake(pad, headerY, (centerX - 12.0f) - pad, headerH);
    _enableSwitch.center = CGPointMake(hudWidth - pad - 18.0f, headerY + headerH / 2.0f);
    _separator.frame = CGRectMake(pad, headerY + headerH + 3.0f, w, 0.5f);

    const CGFloat kHeaderH = 7.0f + 20.0f + 3.0f + 4.5f;
    _controlsScroll.frame = CGRectMake(0.0f, kHeaderH, hudWidth, MAX(0.0f, self.bounds.size.height - kHeaderH));
    CGFloat contentH = [IGRevHUDView preferredHeight] - kHeaderH;
    _controlsScroll.contentSize = CGSizeMake(hudWidth, contentH);
    _controlsScroll.scrollEnabled = (self.bounds.size.height + 0.5f < [IGRevHUDView preferredHeight]);
    _controlsScroll.showsVerticalScrollIndicator = _controlsScroll.scrollEnabled;

    __block CGFloat y = 0.0f;
    CGFloat rowH = kRowH, sliderH = kSliderH, rowSpacing = kRowSpacing, blockGap = kBlockGap;
    CGFloat labelW = 38.0f, btnW = 14.0f, btnH = 13.0f, btnGap = 2.5f;
    CGFloat minusX = pad + labelW + 1.0f, plusX = minusX + btnW + btnGap, valX = plusX + btnW + 3.0f;
    CGFloat valW = (pad + w) - valX;

    void (^layRows)(NSArray<NSArray<UIView *> *> *) = ^(NSArray<NSArray<UIView *> *> *rows) {
        for (NSArray<UIView *> *r in rows) {
            r[0].frame = CGRectMake(pad, y, labelW, rowH);
            r[1].frame = CGRectMake(minusX, y + 0.5f, btnW, btnH);
            r[2].frame = CGRectMake(plusX, y + 0.5f, btnW, btnH);
            r[3].frame = CGRectMake(valX, y, valW, rowH);
            y += rowH + rowSpacing;
            r[4].frame = CGRectMake(pad, y, w, sliderH);
            y += sliderH + blockGap;
        }
    };
    layRows(@[
        @[_pitchTitleLabel, _pitchMinusBtn, _pitchPlusBtn, _pitchValLabel, _pitchSlider],
        @[_mixTitleLabel, _mixMinusBtn, _mixPlusBtn, _mixValLabel, _mixSlider],
        @[_roomTitleLabel, _roomMinusBtn, _roomPlusBtn, _roomValLabel, _roomSlider],
        @[_distTitleLabel, _distMinusBtn, _distPlusBtn, _distValLabel, _distSlider],
        @[_preampTitleLabel, _preampMinusBtn, _preampPlusBtn, _preampValLabel, _preampSlider],
    ]);

    _eqTitleLabel.frame = CGRectMake(pad, y, labelW, rowH);
    _flatBtn.frame = CGRectMake(pad + w - 30.0f, y + 0.5f, 30.0f, btnH);
    y += rowH + rowSpacing;
    _eqStrip.frame = CGRectMake(pad, y, w, kStripH);
    y += kStripH + blockGap;
    layRows(@[
        @[_freqTitleLabel, _freqMinusBtn, _freqPlusBtn, _freqValLabel, _freqSlider],
        @[_gainTitleLabel, _gainMinusBtn, _gainPlusBtn, _gainValLabel, _gainSlider],
    ]);

    y += 1.0f;
    _presetTitleLabel.frame = CGRectMake(pad, y, labelW, kPresetH);
    _presetControl.frame = CGRectMake(pad + labelW + 1.0f, y, w - labelW - 1.0f, kPresetH);
    y += kPresetH + 4.0f;

    CGFloat irToggleW = 40.0f, irClearW = 20.0f, irGap = 3.0f;
    _irToggleBtn.frame = CGRectMake(pad, y, irToggleW, kIRH);
    _irClearBtn.frame = CGRectMake(pad + w - irClearW, y, irClearW, kIRH);
    _irImportBtn.frame = CGRectMake(pad + irToggleW + irGap, y, w - irToggleW - irClearW - irGap * 2.0f, kIRH);
    y += kIRH + 2.0f;
    _irStatusLabel.frame = CGRectMake(pad, y, w, kIRStatusH);
    y += kIRStatusH + 3.0f;

    CGFloat actionBtnGap = 3.0f;
    CGFloat qBtnW = (w - actionBtnGap * 4.0f) / 5.0f;
    _modeBtn.frame = CGRectMake(pad, y, qBtnW, kResetH);
    _resetBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap), y, qBtnW, kResetH);
    _cleanCacheBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap) * 2.0f, y, qBtnW, kResetH);
    _badgesBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap) * 3.0f, y, qBtnW, kResetH);
    _storiesBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap) * 4.0f, y, qBtnW, kResetH);
}

// Same metrics as layoutSubviews: header, 7 slider rows, EQ label + strip, presets, IR row + status, 5-button row.
+ (CGFloat)preferredHeight {
    return 7.0f + 20.0f + 3.0f + 4.5f + 7.0f * (kRowH + kRowSpacing + kSliderH + kBlockGap) +
           (kRowH + kRowSpacing + kStripH + kBlockGap) + 1.0f + kPresetH + 4.0f + kIRH + 2.0f + kIRStatusH + 3.0f + kResetH + 7.0f;
}

- (void)showPitch:(float)p {
    self.pitchSlider.value = p;
    self.pitchValLabel.text = fabsf(p) < 0.01f ? @"0.0 st" : [NSString stringWithFormat:@"%+0.1f st", p];
    self.pitchSlider.accessibilityValue = [NSString stringWithFormat:@"%@ semitones", fabsf(p) < 0.01f ? @"0" :
                                           [NSString stringWithFormat:@"%+0.1f", p]];
}

- (void)showWet:(float)wet {
    self.mixSlider.value = wet;
    self.mixValLabel.text = [NSString stringWithFormat:@"%.0f%%", wet * 100.0f];
    self.mixSlider.accessibilityValue = [NSString stringWithFormat:@"%.0f percent", wet * 100.0f];
}

- (void)showRoom:(float)seconds {
    self.roomSlider.value = seconds;
    self.roomValLabel.text = [NSString stringWithFormat:@"%.1f s", seconds];
    self.roomSlider.accessibilityValue = [NSString stringWithFormat:@"%.1f seconds", seconds];
}

- (void)showDist:(float)percent {
    self.distSlider.value = percent;
    self.distValLabel.text = [NSString stringWithFormat:@"%.0f%%", percent];
    self.distSlider.accessibilityValue = [NSString stringWithFormat:@"%.0f percent", percent];
}

- (void)showPreamp:(float)dB {
    self.preampSlider.value = dB;
    self.preampValLabel.text = fabsf(dB) < 0.05f ? @"0.0 dB" : [NSString stringWithFormat:@"%+0.1f dB", dB];
    self.preampSlider.accessibilityValue = [NSString stringWithFormat:@"%@ decibels", fabsf(dB) < 0.05f ? @"0" :
                                            [NSString stringWithFormat:@"%+0.1f", dB]];
}

- (void)refreshIRStatus {
    NSString *status = InstagramReverb_GetIRStatus() ?: @"";
    _irStatusLabel.text = status;
    _irStatusLabel.textColor = [status hasPrefix:@"ERR"] ? [UIColor colorWithRed:1.0f green:0.45f blue:0.45f alpha:1.0f]
                             : [status hasPrefix:@"OK "] ? ACCENT_COLOR
                             : [UIColor colorWithWhite:0.75f alpha:1.0f];
}

- (void)showIR {
    NSString *name = InstagramReverb_GetIRName();
    BOOL hasIR = name.length > 0;
    BOOL on = InstagramReverb_IsIREnabled();
    [_irToggleBtn setTitle:(on ? @"IR On" : @"IR Off") forState:UIControlStateNormal];
    [_irToggleBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _irToggleBtn.backgroundColor = (hasIR && on) ? ACCENT_COLOR : [UIColor colorWithWhite:1.0f alpha:on ? 0.16f : 0.08f];
    _irToggleBtn.accessibilityValue = on ? @"On" : @"Off";
    [_irImportBtn setTitle:(hasIR ? name : @"Import .irs") forState:UIControlStateNormal];
    _irClearBtn.enabled = hasIR;
    _irClearBtn.alpha = hasIR ? 1.0f : 0.35f;
    [self refreshIRStatus];
}

// Selected band -> Freq and Gain rows
- (void)showBand {
    int b = (int)self.eqStrip.selectedBand;
    float f = InstagramReverb_GetEQFreq(b), g = InstagramReverb_GetEQGain(b), lo = 20.0f, hi = 18000.0f;
    InstagramReverb_GetEQFreqRange(b, &lo, &hi);
    self.freqSlider.minimumValue = log2f(lo);
    self.freqSlider.maximumValue = log2f(hi);
    self.freqSlider.value = log2f(f);
    self.freqValLabel.text = FreqText(f);
    self.freqSlider.accessibilityLabel = [NSString stringWithFormat:@"Band %d frequency", b + 1];
    self.freqSlider.accessibilityValue = FreqText(f);
    self.gainSlider.value = g;
    self.gainValLabel.text = DBText(g);
    self.gainSlider.accessibilityLabel = [NSString stringWithFormat:@"Band %d gain", b + 1];
    self.gainSlider.accessibilityValue = DBText(g);
    [self.eqStrip reload];
}

- (void)refreshValues {
    [self updateModeButtonTitle];
    [self updateBadgesButtonTitle];
    [self updateStoriesButtonTitle];
    self.enableSwitch.on = InstagramReverb_IsEnabled();
    self.presetControl.selectedSegmentIndex = InstagramReverb_GetPreset();
    [self showPitch:InstagramReverb_GetPitch()];
    [self showWet:InstagramReverb_GetWet()];
    [self showRoom:InstagramReverb_GetSpace()];
    [self showDist:InstagramReverb_GetDecayRate()];
    [self showPreamp:InstagramReverb_GetPreamp()];
    [self showIR];
    [self showBand];
}

- (void)enableToggled:(UISwitch *)sender {
    InstagramReverb_SetEnabled(sender.on);
    if (self.enabledChanged) self.enabledChanged();
}

- (void)pitchStep:(float)delta {
    float next = fmaxf(-4.0f, fminf(4.0f, roundf((InstagramReverb_GetPitch() + delta) / 0.4f) * 0.4f));
    InstagramReverb_SetPitch(next);
    [self showPitch:next];
}
- (void)pitchMinusTapped { [self pitchStep:-0.4f]; }
- (void)pitchPlusTapped { [self pitchStep:0.4f]; }
- (void)pitchChanged:(UISlider *)sender {
    float v = roundf(sender.value / 0.4f) * 0.4f;
    InstagramReverb_SetPitch(v);
    [self showPitch:v];
}

- (void)mixStep:(float)delta {
    float wet = roundf(fmaxf(0.0f, fminf(1.0f, InstagramReverb_GetWet() + delta)) * 100.0f) / 100.0f;
    InstagramReverb_SetWetDry(wet, 1.0f - wet);
    [self showWet:wet];
}
- (void)mixMinusTapped { [self mixStep:-0.08f]; }
- (void)mixPlusTapped { [self mixStep:0.08f]; }
- (void)mixChanged:(UISlider *)sender {
    InstagramReverb_SetWetDry(sender.value, 1.0f - sender.value);
    [self showWet:sender.value];
}

- (void)roomStep:(float)delta {
    float s = roundf(fmaxf(0.3f, fminf(8.0f, InstagramReverb_GetSpace() + delta)) * 10.0f) / 10.0f;
    InstagramReverb_SetSpace(s);
    [self showRoom:s];
}
- (void)roomMinusTapped { [self roomStep:-0.1f]; }
- (void)roomPlusTapped { [self roomStep:0.1f]; }
- (void)roomChanged:(UISlider *)sender {
    float s = roundf(sender.value * 10.0f) / 10.0f;
    InstagramReverb_SetSpace(s);
    [self showRoom:s];
}

- (void)distStep:(float)delta {
    float d = roundf(fmaxf(25.0f, fminf(400.0f, InstagramReverb_GetDecayRate() + delta)));
    InstagramReverb_SetDecayRate(d);
    [self showDist:d];
}
- (void)distMinusTapped { [self distStep:-10.0f]; }
- (void)distPlusTapped { [self distStep:10.0f]; }
- (void)distChanged:(UISlider *)sender {
    float d = roundf(sender.value);
    InstagramReverb_SetDecayRate(d);
    [self showDist:d];
}

- (void)preampStep:(float)delta {
    float db = roundf(fmaxf(-12.0f, fminf(12.0f, InstagramReverb_GetPreamp() + delta)) * 2.0f) * 0.5f;
    InstagramReverb_SetPreamp(db);
    [self showPreamp:db];
}
- (void)preampMinusTapped { [self preampStep:-0.5f]; }
- (void)preampPlusTapped { [self preampStep:0.5f]; }
- (void)preampChanged:(UISlider *)sender {
    float db = roundf(sender.value * 2.0f) * 0.5f;
    InstagramReverb_SetPreamp(db);
    [self showPreamp:db];
}

- (void)irToggleTapped {
    InstagramReverb_SetIREnabled(!InstagramReverb_IsIREnabled());
    [self showIR];
}

- (void)irImportTapped {
    if (self.importIRHandler) self.importIRHandler();
}

- (void)irClearTapped {
    InstagramReverb_ClearIR();
    [self showIR];
}

- (void)freqStep:(int)direction {
    int b = (int)self.eqStrip.selectedBand;
    InstagramReverb_SetEQFreq(b, RoundFreq(InstagramReverb_GetEQFreq(b) * powf(2.0f, direction / 12.0f)));  // 1/12 octave
    [self showBand];
}
- (void)freqMinusTapped { [self freqStep:-1]; }
- (void)freqPlusTapped { [self freqStep:1]; }
- (void)freqChanged:(UISlider *)sender {
    int b = (int)self.eqStrip.selectedBand;
    InstagramReverb_SetEQFreq(b, RoundFreq(exp2f(sender.value)));
    float f = InstagramReverb_GetEQFreq(b);
    self.freqValLabel.text = FreqText(f);  // the slider keeps the finger's position while dragging
    self.freqSlider.accessibilityValue = FreqText(f);
    [self.eqStrip reload];
}

- (void)gainSet:(float)dB {
    int b = (int)self.eqStrip.selectedBand;
    InstagramReverb_SetEQGain(b, roundf(fmaxf(-12.0f, fminf(12.0f, dB))));
    [self showBand];
}
- (void)gainMinusTapped { [self gainSet:InstagramReverb_GetEQGain((int)self.eqStrip.selectedBand) - 1.0f]; }
- (void)gainPlusTapped { [self gainSet:InstagramReverb_GetEQGain((int)self.eqStrip.selectedBand) + 1.0f]; }
- (void)gainChanged:(UISlider *)sender {
    int b = (int)self.eqStrip.selectedBand;
    InstagramReverb_SetEQGain(b, roundf(sender.value));
    float g = InstagramReverb_GetEQGain(b);
    self.gainValLabel.text = DBText(g);
    self.gainSlider.accessibilityValue = DBText(g);
    [self.eqStrip reload];
}

- (void)flatTapped {
    InstagramReverb_FlatEQ();
    [self showBand];
}

- (void)presetChanged:(UISegmentedControl *)sender {
    InstagramReverb_SelectPreset((int)sender.selectedSegmentIndex);
    [self refreshValues];
}

- (void)resetTapped {
    InstagramReverb_ResetDefaults();
    [self refreshValues];
    if (self.enabledChanged) self.enabledChanged();
}

- (void)cleanCacheTapped {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    [self.cleanCacheBtn setTitle:@"Cleaning..." forState:UIControlStateNormal];
    self.cleanCacheBtn.enabled = NO;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        uint64_t freed = InstagramCacheCleaner_PerformClean(600.0);
        InstagramCacheCleaner_CheckpointSQLiteWAL();
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            NSString *msg = (freed > (1024ULL * 1024ULL)) ? [NSString stringWithFormat:@"✓ %@", FormatByteCount(freed)] : @"✓ Cleaned!";
            [strongSelf.cleanCacheBtn setTitle:msg forState:UIControlStateNormal];
            [strongSelf.cleanCacheBtn setTitleColor:ACCENT_COLOR forState:UIControlStateNormal];
            [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s2 = weakSelf;
                if (!s2) return;
                [s2.cleanCacheBtn setTitle:@"Clean" forState:UIControlStateNormal];
                [s2.cleanCacheBtn setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
                s2.cleanCacheBtn.enabled = YES;
            });
        });
    });
}

- (void)badgesTapped {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [[InstagramReverbHUDManager sharedManager] toggleBadges];
    [self updateBadgesButtonTitle];
}

- (void)updateBadgesButtonTitle {
    BOOL hidden = [NSUserDefaults.standardUserDefaults boolForKey:kBadgesHiddenKey];
    [self.badgesBtn setTitle:(hidden ? @"Badges Off" : @"Badges On") forState:UIControlStateNormal];
    [self.badgesBtn setTitleColor:(hidden ? [UIColor colorWithWhite:0.75f alpha:1.0f] : ACCENT_COLOR)
                         forState:UIControlStateNormal];
}

- (void)storiesTapped {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    BOOL on = ![NSUserDefaults.standardUserDefaults boolForKey:kStoriesMaxKey];
    [NSUserDefaults.standardUserDefaults setBool:on forKey:kStoriesMaxKey];
    [self updateStoriesButtonTitle];
}

- (void)updateStoriesButtonTitle {
    BOOL on = [NSUserDefaults.standardUserDefaults boolForKey:kStoriesMaxKey];
    NSString *title = @"Stories Std";
    if (on) {
        long long prog = 0, forced = 0;
        InstagramDash1440p_GetStoryCounts(&prog, &forced);
        title = [NSString stringWithFormat:@"HD %lld/%lld", prog, forced];
    }
    [self.storiesBtn setTitle:title forState:UIControlStateNormal];
    [self.storiesBtn setTitleColor:(on ? ACCENT_COLOR : [UIColor colorWithWhite:0.75f alpha:1.0f])
                          forState:UIControlStateNormal];
}

- (void)modeTapped {
    if (CACurrentMediaTime() - self.lastModeLongPressTime < 0.6) return;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    InstagramDash1440p_CycleMode();
    [self updateModeButtonTitle];
}

- (void)modeLongPressed:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    self.lastModeLongPressTime = CACurrentMediaTime();
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    InstagramDash1440pMode cur = InstagramDash1440p_GetMode();
    InstagramDash1440p_SetMode(cur == InstagramDash1440pMode_MaxResolution
        ? InstagramDash1440pMode_Disabled
        : InstagramDash1440pMode_MaxResolution);
    [self updateModeButtonTitle];
}

- (void)updateModeButtonTitle {
    InstagramDash1440pMode mode = InstagramDash1440p_GetMode();
    NSString *title = @"Vid Off";
    switch (mode) {
        case InstagramDash1440pMode_MaxResolution:      title = @"Vid MAX";   break;
        case InstagramDash1440pMode_CellularSpoof1080p: title = @"Vid 1080";  break;
        case InstagramDash1440pMode_Cellular1440p:      title = @"Cell 1440"; break;
        case InstagramDash1440pMode_CellularLowStart:   title = @"Vid LOW";   break;
        case InstagramDash1440pMode_CellularABR1080:    title = @"Vid ABR";   break;
        case InstagramDash1440pMode_Disabled:
        default:                                        title = @"Vid Off";   break;
    }
    BOOL on = (mode != InstagramDash1440pMode_Disabled);
    [self.modeBtn setTitle:title forState:UIControlStateNormal];
    [self.modeBtn setTitleColor:(on ? ACCENT_COLOR : [UIColor colorWithWhite:0.75f alpha:1.0f])
                       forState:UIControlStateNormal];
}

- (void)onDashStateChanged:(NSNotification *)note {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf updateModeButtonTitle];
    });
}

- (void)closeTapped {
    if (self.closeHandler) self.closeHandler();
}

@end

// ============================================================================
// Manager
// ============================================================================
@interface InstagramReverbHUDManager () <UIDocumentPickerDelegate>
@property (nonatomic, strong) IGRevOverlayWindow *overlayWindow;
@property (nonatomic, strong) IGRevFloatingButton *floatingButton;
@property (nonatomic, strong) IGRevFloatingButton *refreshButton;
@property (nonatomic, strong) InstagramDash1440pPill *dashPill;
@property (nonatomic, strong) InstagramPerfHUDPill *perfPill;
@property (nonatomic, strong) IGRevHUDView *hudView;
@property (nonatomic, assign) BOOL isHUDVisible;
@property (nonatomic, assign) BOOL overlayButtonsHidden;
@property (nonatomic, assign) BOOL userToggledOverlay;
@property (nonatomic, assign) BOOL coldStartHideScheduled;
@property (nonatomic, assign) CFTimeInterval lastThreeFingerToggleTime;
@property (nonatomic, assign) CGFloat currentDashY;
@property (nonatomic, strong) NSTimer *irTimer;
@end

static const char kThreeFingerHoldKey = 0;

static void ResetInstagramUIStateInScene(UIWindowScene *scene) {
    if (!scene) return;
    UIApplication *app = UIApplication.sharedApplication;
    SEL isIgnSel = sel_registerName("isIgnoringInteractionEvents");
    SEL endIgnSel = sel_registerName("endIgnoringInteractionEvents");
    if ([app respondsToSelector:isIgnSel] && [app respondsToSelector:endIgnSel]) {
        if (((BOOL (*)(id, SEL))objc_msgSend)(app, isIgnSel)) {
            ((void (*)(id, SEL))objc_msgSend)(app, endIgnSel);
        }
    }

    for (UIWindow *w in scene.windows) {
        if ([w isKindOfClass:IGRevOverlayWindow.class] || w.hidden) continue;
        if (!w.userInteractionEnabled) w.userInteractionEnabled = YES;
        if (w.layer.speed < 0.01f) w.layer.speed = 1.0f;
        [w endEditing:YES];

        NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:w];
        while (stack.count > 0) {
            UIView *v = stack.lastObject;
            [stack removeLastObject];
            if (v.hidden || v.alpha <= 0.01f) continue;
            if (v.layer.speed < 0.01f) v.layer.speed = 1.0f;

            for (UIGestureRecognizer *gr in [v.gestureRecognizers copy]) {
                if (!gr.enabled) continue;
                const char *cname = object_getClassName(gr);
                if (cname && strncmp(cname, "_UISystemGesture", 16) == 0) continue;
                gr.enabled = NO;
                gr.enabled = YES;
            }
            if ([v isKindOfClass:[UIScrollView class]]) {
                UIScrollView *sv = (UIScrollView *)v;
                [sv.layer removeAllAnimations];
                [sv setContentOffset:sv.contentOffset animated:NO];
                UIPanGestureRecognizer *pan = sv.panGestureRecognizer;
                if (pan && pan.enabled) {
                    pan.enabled = NO;
                    pan.enabled = YES;
                }
                if (sv.isPagingEnabled && sv.bounds.size.width > 10.0f && sv.bounds.size.height > 10.0f) {
                    CGFloat pw = sv.bounds.size.width, ph = sv.bounds.size.height;
                    UIEdgeInsets ins = sv.adjustedContentInset;
                    CGFloat minX = -ins.left, minY = -ins.top;
                    CGFloat maxX = MAX(minX, sv.contentSize.width + ins.right - pw);
                    CGFloat maxY = MAX(minY, sv.contentSize.height + ins.bottom - ph);
                    CGPoint cur = sv.contentOffset;
                    CGFloat sx = roundf((float)(cur.x / pw)) * pw;
                    CGFloat sy = roundf((float)(cur.y / ph)) * ph;
                    sx = MAX(minX, MIN(maxX, sx));
                    sy = MAX(minY, MIN(maxY, sy));
                    if (fabs(cur.x - sx) > 2.0f || fabs(cur.y - sy) > 2.0f) {
                        [sv setContentOffset:CGPointMake(sx, sy) animated:YES];
                    }
                }
                if ([sv isKindOfClass:[UICollectionView class]] || [sv isKindOfClass:[UITableView class]]) {
                    [sv setNeedsLayout];
                    [sv layoutIfNeeded];
                }
            }
            for (UIView *sub in v.subviews) {
                [stack addObject:sub];
            }
        }

        UIViewController *vc = w.rootViewController;
        for (int depth = 0; depth < 16 && vc; depth++) {
            if (vc.isViewLoaded) {
                vc.view.userInteractionEnabled = YES;
                if (vc.view.layer.speed < 0.01f) vc.view.layer.speed = 1.0f;
                [vc.view setNeedsLayout];
                [vc.view layoutIfNeeded];
            }
            if (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) {
                vc = vc.presentedViewController;
            } else if ([vc isKindOfClass:[UITabBarController class]]) {
                vc = ((UITabBarController *)vc).selectedViewController;
            } else if ([vc isKindOfClass:[UINavigationController class]]) {
                vc = ((UINavigationController *)vc).topViewController;
            } else {
                break;
            }
        }
    }
    [CATransaction flush];
}

@implementation InstagramReverbHUDManager

+ (instancetype)sharedManager {
    static InstagramReverbHUDManager *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[InstagramReverbHUDManager alloc] init];
    });
    return shared;
}

- (void)dealloc {
    [_irTimer invalidate];
}

- (UIWindowScene *)findActiveWindowScene {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:UIWindowScene.class])
            return (UIWindowScene *)scene;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)scene;
    return nil;
}

- (void)resetInstagramUI {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [self.refreshButton playResetSpin];
    if (self.isHUDVisible) {
        [self hideHUD];
    }
    ResetInstagramUIStateInScene([self findActiveWindowScene]);
    [self startOverlay];
}

- (void)attachThreeFingerGestureToScene:(UIWindowScene *)scene {
    if (!scene) return;
    for (UIWindow *w in scene.windows) {
        if ([w isKindOfClass:IGRevOverlayWindow.class]) continue;
        if (w.windowLevel >= UIWindowLevelAlert) continue;
        if (objc_getAssociatedObject(w, &kThreeFingerHoldKey)) continue;

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleThreeFingerHold:)];
        lp.numberOfTouchesRequired = 3;
        lp.minimumPressDuration = 0.45;
        lp.allowableMovement = 25.0;
        lp.cancelsTouchesInView = NO;
        lp.delaysTouchesBegan = NO;
        lp.delaysTouchesEnded = NO;
        [w addGestureRecognizer:lp];
        objc_setAssociatedObject(w, &kThreeFingerHoldKey, lp, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

- (void)handleThreeFingerHold:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastThreeFingerToggleTime < 0.5) return;
    self.lastThreeFingerToggleTime = now;

    self.userToggledOverlay = YES;
    BOOL nextHidden = !self.overlayButtonsHidden;
    [self setOverlayButtonsHidden:nextHidden animated:YES];
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
}

- (void)setOverlayButtonsHidden:(BOOL)hidden animated:(BOOL)animated {
    static const CGFloat kOverlayButtonAlpha = 0.30f;
    static const CGFloat kRefreshButtonAlpha = 0.85f;
    self.overlayButtonsHidden = hidden;

    if (hidden) {
        [self.perfPill stopPolling];
        if (self.isHUDVisible) {
            [self hideHUD];
        }
        if (animated) {
            __weak typeof(self) weakSelf = self;
            [UIView animateWithDuration:0.2 animations:^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf.floatingButton.alpha = 0.0f;
                strongSelf.refreshButton.alpha = 0.0f;
                strongSelf.perfPill.alpha = 0.0f;
                strongSelf.dashPill.alpha = 0.0f;
            } completion:^(BOOL finished) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf.overlayButtonsHidden) return;
                strongSelf.floatingButton.hidden = YES;
                strongSelf.refreshButton.hidden = YES;
                strongSelf.perfPill.hidden = YES;
                strongSelf.dashPill.hidden = YES;
            }];
        } else {
            self.floatingButton.alpha = 0.0f;
            self.refreshButton.alpha = 0.0f;
            self.perfPill.alpha = 0.0f;
            self.dashPill.alpha = 0.0f;
            self.floatingButton.hidden = YES;
            self.refreshButton.hidden = YES;
            self.perfPill.hidden = YES;
            self.dashPill.hidden = YES;
        }
        return;
    }

    BOOL badgesHidden = [NSUserDefaults.standardUserDefaults boolForKey:kBadgesHiddenKey];
    CGFloat perfAlpha = self.perfPill.isDimmed ? 0.15f : kOverlayButtonAlpha;
    CGFloat dashY = (self.currentDashY > 0.0f) ? self.currentDashY : 72.0f;

    if (self.perfPill) {
        CGRect pf = self.perfPill.frame;
        pf.origin.y = dashY + 16.5f;
        self.perfPill.frame = pf;
    }

    if (animated && self.floatingButton.hidden) {
        self.floatingButton.alpha = 0.0f;
    }
    if (animated && self.refreshButton.hidden) {
        self.refreshButton.alpha = 0.0f;
    }
    if (animated && !badgesHidden && self.perfPill.hidden) {
        self.perfPill.alpha = 0.0f;
    }
    if (animated && !badgesHidden && self.dashPill.hidden) {
        self.dashPill.alpha = 0.0f;
    }

    self.floatingButton.hidden = NO;
    [self.floatingButton refreshAppearance];
    self.refreshButton.hidden = NO;
    [self.refreshButton refreshAppearance];

    self.dashPill.hidden = badgesHidden;
    self.perfPill.hidden = badgesHidden;
    if (badgesHidden) {
        [self.perfPill stopPolling];
        self.dashPill.alpha = 0.0f;
        self.perfPill.alpha = 0.0f;
    } else {
        [self.dashPill updateAppearance];
        [self.perfPill startPolling];
        [self.perfPill refreshMetrics];
    }

    if (animated) {
        __weak typeof(self) weakSelf = self;
        [UIView animateWithDuration:0.2 animations:^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.overlayButtonsHidden) return;
            strongSelf.floatingButton.alpha = kOverlayButtonAlpha;
            strongSelf.refreshButton.alpha = kRefreshButtonAlpha;
            if (!badgesHidden) {
                strongSelf.dashPill.alpha = kOverlayButtonAlpha;
                strongSelf.perfPill.alpha = perfAlpha;
            }
        }];
    } else {
        self.floatingButton.alpha = kOverlayButtonAlpha;
        self.refreshButton.alpha = kRefreshButtonAlpha;
        if (!badgesHidden) {
            self.dashPill.alpha = kOverlayButtonAlpha;
            self.perfPill.alpha = perfAlpha;
        }
    }
}

- (void)startOverlay {
    UIWindowScene *scene = [self findActiveWindowScene];
    if (!scene) return;
    if (!self.overlayWindow) {
        self.overlayWindow = [[IGRevOverlayWindow alloc] initWithWindowScene:scene];
        self.overlayWindow.windowLevel = UIWindowLevelNormal + 1000.0f;
        self.overlayWindow.backgroundColor = [UIColor clearColor];
        self.overlayWindow.rootViewController = [[IGRevOverlayViewController alloc] init];
    } else if (self.overlayWindow.windowScene != scene) {
        self.overlayWindow.windowScene = scene;
    }
    self.overlayWindow.hidden = NO;
    [self attachThreeFingerGestureToScene:scene];

    UIView *container = self.overlayWindow.rootViewController.view;
    if (!container) return;

    CGFloat containerW = (container.bounds.size.width > 100.0f) ? container.bounds.size.width : UIScreen.mainScreen.bounds.size.width;
    CGFloat safeTop = MAX(container.safeAreaInsets.top, self.overlayWindow.safeAreaInsets.top);
    if (safeTop < 20.0f) {
        for (UIWindow *w in scene.windows)
            if (w != self.overlayWindow && w.safeAreaInsets.top > safeTop) safeTop = w.safeAreaInsets.top;
    }
    CGFloat dashY = MAX(72.0f, safeTop + 10.0f);
    self.currentDashY = dashY;

    CGFloat size = 22.0f;
    if (!self.floatingButton) {
        self.floatingButton = [[IGRevFloatingButton alloc] initWithFrame:CGRectMake(0, 0, size, size)];
        NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:kButtonCenterKey];
        CGPoint center = saved ? CGPointFromString(saved)
                               : CGPointMake(containerW - size / 2.0f - 10.0f, container.bounds.size.height * 0.58f);
        self.floatingButton.center = ClampCenter(center, self.floatingButton.bounds.size, container.bounds, UIEdgeInsetsMake(40, 8, 40, 8));
        __weak typeof(self) weakSelf = self;
        self.floatingButton.tapHandler = ^{
            [weakSelf toggleHUD];
        };
    }
    if (self.floatingButton.superview != container) [container addSubview:self.floatingButton];
    [container bringSubviewToFront:self.floatingButton];

    CGFloat refreshSize = 28.0f;
    if (!self.refreshButton) {
        self.refreshButton = [[IGRevFloatingButton alloc] initWithFrame:CGRectMake(0, 0, refreshSize, refreshSize)
                                                             symbolName:@"arrow.clockwise"
                                                           fallbackText:@"↻"
                                                     accessibilityLabel:@"Reset Instagram UI"
                                                              centerKey:kRefreshButtonCenterKey
                                                    tracksReverbEnabled:NO];
        NSString *savedRefresh = [NSUserDefaults.standardUserDefaults stringForKey:kRefreshButtonCenterKey];
        CGPoint rCenter = savedRefresh
            ? CGPointFromString(savedRefresh)
            : CGPointMake(containerW - refreshSize / 2.0f - 10.0f, MAX(96.0f, safeTop + 44.0f));
        self.refreshButton.center = ClampCenter(rCenter, self.refreshButton.bounds.size, container.bounds, UIEdgeInsetsMake(40, 8, 40, 8));
        __weak typeof(self) weakSelf = self;
        self.refreshButton.tapHandler = ^{
            [weakSelf resetInstagramUI];
        };
    }
    if (self.refreshButton.superview != container) [container addSubview:self.refreshButton];
    [container bringSubviewToFront:self.refreshButton];

    if (!self.dashPill) {
        self.dashPill = [[InstagramDash1440pPill alloc] initWithFrame:CGRectMake(containerW - 92.0f, dashY, 80.0f, 14.0f)];
        [container addSubview:self.dashPill];
    } else if (self.dashPill.superview != container) {
        [container addSubview:self.dashPill];
    }

    if (!self.perfPill) {
        self.perfPill = [[InstagramPerfHUDPill alloc] initWithFrame:CGRectMake(containerW - 108.0f, dashY + 16.5f, 96.0f, 14.0f)];
        [container addSubview:self.perfPill];
    } else if (self.perfPill.superview != container) {
        [container addSubview:self.perfPill];
    }

    if (!self.coldStartHideScheduled) {
        self.coldStartHideScheduled = YES;
        [self setOverlayButtonsHidden:NO animated:NO];
    } else {
        [self setOverlayButtonsHidden:self.overlayButtonsHidden animated:NO];
    }
}

- (BOOL)toggleBadges {
    BOOL hidden = ![NSUserDefaults.standardUserDefaults boolForKey:kBadgesHiddenKey];
    [NSUserDefaults.standardUserDefaults setBool:hidden forKey:kBadgesHiddenKey];
    [self setOverlayButtonsHidden:self.overlayButtonsHidden animated:NO];
    return hidden;
}

- (void)toggleHUD {
    if (self.isHUDVisible) [self hideHUD];
    else [self showHUD];
}

- (void)showHUD {
    if (self.isHUDVisible) return;
    if (!self.overlayWindow) [self startOverlay];
    UIView *container = self.overlayWindow.rootViewController.view;
    if (!container) return;

    CGRect b = container.bounds;
    CGFloat hudW = 190.0f, hudH = MIN([IGRevHUDView preferredHeight], MAX(200.0f, b.size.height - 60.0f));
    CGRect frame = CGRectMake(b.size.width - hudW - 10.0f, b.size.height - hudH - 100.0f, hudW, hudH);
    if (!self.hudView) {
        self.hudView = [[IGRevHUDView alloc] initWithFrame:frame];
        __weak typeof(self) weakSelf = self;
        self.hudView.closeHandler = ^{
            [weakSelf hideHUD];
        };
        self.hudView.enabledChanged = ^{
            [weakSelf.floatingButton refreshAppearance];
        };
        self.hudView.importIRHandler = ^{
            [weakSelf presentIRPicker];
        };
    } else {
        // Reset scale transform before assigning frame; otherwise UIKit divides bounds by 0.85 on every reopen/IR import.
        self.hudView.transform = CGAffineTransformIdentity;
        self.hudView.frame = frame;
        [self.hudView refreshValues];
    }
    self.hudView.center = ClampCenter(self.hudView.center, frame.size, b, UIEdgeInsetsMake(35, 6, 25, 6));
    [container addSubview:self.hudView];
    [container bringSubviewToFront:self.hudView];

    self.hudView.alpha = 0.0f;
    self.hudView.transform = CGAffineTransformMakeScale(0.85f, 0.85f);
    self.isHUDVisible = YES;
    [self.hudView refreshIRStatus];
    [self.irTimer invalidate];
    __weak typeof(self) timerSelf = self;
    self.irTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        [timerSelf.hudView refreshIRStatus];
    }];
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.85f initialSpringVelocity:0.5f
                        options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.hudView.alpha = 1.0f;
        self.hudView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)hideHUD {
    if (!self.isHUDVisible) return;
    self.isHUDVisible = NO;
    [self.irTimer invalidate];
    self.irTimer = nil;
    [UIView animateWithDuration:0.2 animations:^{
        self.hudView.alpha = 0.0f;
        self.hudView.transform = CGAffineTransformMakeScale(0.85f, 0.85f);
    } completion:^(BOOL finished) {
        if (!self.isHUDVisible) [self.hudView removeFromSuperview];
    }];
}

- (void)presentIRPicker {
    UIViewController *top = AppTopViewController();
    if (!top) return;
    [self hideHUD];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeAudio, UTTypeData] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [top presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *err = nil;
    BOOL ok = InstagramReverb_ImportIR(url.path, &err);
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!ok) {
        UIViewController *top = AppTopViewController();
        if (top) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"IR import failed"
                                                                           message:(err ?: @"Could not load file.")
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:alert animated:YES completion:nil];
        }
    }
    [self showHUD];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    [self showHUD];
}

@end

__attribute__((constructor)) static void InstagramReverbUIInit(void) {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{kBadgesHiddenKey: @YES, kStoriesMaxKey: @YES}];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        [[InstagramReverbHUDManager sharedManager] startOverlay];
        InstagramCacheCleaner_StartAutonomousMaintenance();
    }];
}
