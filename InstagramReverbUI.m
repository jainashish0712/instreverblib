// InstagramReverbUI.m
// Floating Draggable HUD & Control Overlay for InstagramReverb
// Right-hand ergonomic mini-widget, half-screen width, compact slider thumbs, +/- stepper buttons

#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <MediaPlayer/MediaPlayer.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <mach/mach.h>
#import <mach/task.h>
#import <sys/types.h>
#import <sys/socket.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <dlfcn.h>
#import "InstagramReverbUI.h"
#import "InstagramReverb.h"
#import "InstagramDash1440p.h"
#import "InstagramWifiSpoofer.h"
// High-res images live in the SEPARATE InstagramHighResImages.dylib; it auto-arms its own manual HD overlay
// post-launch, so the HUD no longer has an images button or control key here.

// Accent Color: Vibrant Neon Green #1DB954 for maximum visibility and contrast
#define ACCENT_COLOR [UIColor colorWithRed:(29.0f/255.0f) green:(185.0f/255.0f) blue:(84.0f/255.0f) alpha:1.0f]

// Generates a sleek, compact circular slider thumb (11pt diameter with subtle shadow)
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

// Generates a tiny, sleek +/- stepper button with expanded touch target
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

// ============================================================================
// Passthrough Overlay Container View (Embedded in Host Window, No 2nd UIWindow)
// ============================================================================
@interface InstagramReverbOverlayContainerView : UIView
@end

@implementation InstagramReverbOverlayContainerView

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hitView = [super hitTest:point withEvent:event];
    if (!hitView || hitView == self) {
        return nil; // Pass touches through to Instagram
    }
    return hitView;
}

@end

// ============================================================================
// Floating Draggable Pill Button
// ============================================================================
@interface InstagramReverbFloatingButton : UIView

@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, copy) void (^tapHandler)(void);

@end

@implementation InstagramReverbFloatingButton

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = frame.size.width / 2.0f;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 1.5f;
        self.layer.borderColor = ACCENT_COLOR.CGColor;

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
        _blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
        _blurView.frame = self.bounds;
        _blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _blurView.userInteractionEnabled = NO;
        [self addSubview:_blurView];

        _label = [[UILabel alloc] initWithFrame:self.bounds];
        _label.text = @"🎛️";
        _label.font = [UIFont systemFontOfSize:22.0f];
        _label.textAlignment = NSTextAlignmentCenter;
        _label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _label.userInteractionEnabled = NO;
        [self addSubview:_label];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];
    }
    return self;
}

- (void)handleTap:(UITapGestureRecognizer *)tap {
    if (self.tapHandler) {
        self.tapHandler();
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;

    CGPoint translation = [pan translationInView:superview];
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        CGPoint center = CGPointMake(self.center.x + translation.x, self.center.y + translation.y);

        CGRect bounds = superview.bounds;
        CGFloat radius = self.bounds.size.width / 2.0f;
        CGFloat minX = radius + 8.0f;
        CGFloat maxX = bounds.size.width - radius - 8.0f;
        CGFloat minY = radius + 40.0f;
        CGFloat maxY = bounds.size.height - radius - 40.0f;

        center.x = MAX(minX, MIN(maxX, center.x));
        center.y = MAX(minY, MIN(maxY, center.y));

        self.center = center;
        [pan setTranslation:CGPointMake(0, 0) inView:superview];
    }
}

@end

// ============================================================================
// Separate Thin Vertical 70x20px Draggable System Volume Bar
// ============================================================================
@interface InstagramReverbVolumeBar : UIView

@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *trackView;
@property (nonatomic, strong) UIView *fillView;
@property (nonatomic, strong) MPVolumeView *internalVolumeView;
@property (nonatomic, strong) NSTimer *inactivityTimer;

// Touch, Swipe & 1.5s (1500ms) Hold-to-Drag State
@property (nonatomic, strong) NSTimer *holdTimer;
@property (nonatomic, assign) CGPoint touchDownPoint;
@property (nonatomic, assign) float touchDownVolume;
@property (nonatomic, assign) BOOL isSwipingVolume;
@property (nonatomic, assign) BOOL isDraggingBar;

- (float)currentSystemVolume;
- (void)updateFillForVolume:(float)volume;
- (void)updateFillForVolume:(float)volume animated:(BOOL)animated;
- (void)setSystemVolume:(float)volume;
- (void)revealAndResetTimer;

@end

@implementation InstagramReverbVolumeBar

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 10.0f;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 0.5f;
        self.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.25f].CGColor;
        self.backgroundColor = [UIColor colorWithWhite:0.10f alpha:0.65f];

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
        _blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
        _blurView.frame = self.bounds;
        _blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _blurView.userInteractionEnabled = NO;
        [self addSubview:_blurView];

        _trackView = [[UIView alloc] initWithFrame:self.bounds];
        _trackView.backgroundColor = [UIColor colorWithWhite:0.0f alpha:0.20f];
        _trackView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _trackView.userInteractionEnabled = NO;
        [self addSubview:_trackView];

        _fillView = [[UIView alloc] initWithFrame:CGRectMake(0, self.bounds.size.height, self.bounds.size.width, 0)];
        _fillView.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.95f];  // native HUD fill is white
        _fillView.userInteractionEnabled = NO;
        [self addSubview:_fillView];

        // Offscreen MPVolumeView to programmatically set system volume
        _internalVolumeView = [[MPVolumeView alloc] initWithFrame:CGRectMake(-1000, -1000, 1, 1)];
        _internalVolumeView.alpha = 0.01f;
        _internalVolumeView.userInteractionEnabled = NO;
        [self addSubview:_internalVolumeView];

        // Observers for system volume changes (hardware buttons, headphones, etc.)
        @try {
            [[AVAudioSession sharedInstance] addObserver:self
                                              forKeyPath:@"outputVolume"
                                                 options:NSKeyValueObservingOptionNew
                                                 context:nil];
        } @catch (NSException *e) {}

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(systemVolumeNotification:)
                                                     name:@"AVSystemController_SystemVolumeDidChangeNotification"
                                                   object:nil];

        [self updateFillForVolume:[self currentSystemVolume]];
    }
    return self;
}

- (void)dealloc {
    @try {
        [[AVAudioSession sharedInstance] removeObserver:self forKeyPath:@"outputVolume"];
    } @catch (NSException *e) {}
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_holdTimer invalidate];
    [_inactivityTimer invalidate];
}

- (float)currentSystemVolume {
    return [[AVAudioSession sharedInstance] outputVolume];
}

- (void)updateFillForVolume:(float)volume {
    [self updateFillForVolume:volume animated:NO];
}

- (void)updateFillForVolume:(float)volume animated:(BOOL)animated {
    volume = fmaxf(0.0f, fminf(1.0f, volume));
    CGFloat h = self.bounds.size.height;
    CGFloat w = self.bounds.size.width;
    CGFloat fillH = roundf(h * volume);
    CGFloat fillY = h - fillH;
    CGRect target = CGRectMake(0, fillY, w, fillH);
    if (animated) {
        // Gentle spring so hardware-button / headphone changes settle like the native HUD fill.
        // Finger-dragging stays unanimated (tracks the touch 1:1) — see setSystemVolume.
        [UIView animateWithDuration:0.42 delay:0.0
             usingSpringWithDamping:0.72 initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                         animations:^{ self.fillView.frame = target; } completion:nil];
    } else {
        self.fillView.frame = target;
    }
}

- (void)setSystemVolume:(float)volume {
    volume = fmaxf(0.0f, fminf(1.0f, volume));
    [self updateFillForVolume:volume];

    for (UIView *sub in self.internalVolumeView.subviews) {
        if ([sub isKindOfClass:[UISlider class]]) {
            UISlider *slider = (UISlider *)sub;
            slider.value = volume;
            [slider sendActionsForControlEvents:UIControlEventValueChanged];
            break;
        }
    }
}

- (void)revealAndResetTimer {
    [self.inactivityTimer invalidate];
    self.inactivityTimer = nil;

    if (self.alpha < 1.0f) {
        [UIView animateWithDuration:0.20 animations:^{
            self.alpha = 1.0f;
        }];
    }

    __weak typeof(self) weakSelf = self;
    self.inactivityTimer = [NSTimer timerWithTimeInterval:2.5
                                                   target:weakSelf
                                                 selector:@selector(fadeToTransparent)
                                                 userInfo:nil
                                                  repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:self.inactivityTimer forMode:NSRunLoopCommonModes];
}

- (void)fadeToTransparent {
    [UIView animateWithDuration:0.35 animations:^{
        self.alpha = 0.05f; // Keep min 5% opacity so it remains visible and directly touchable
    }];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];

    UITouch *touch = [touches anyObject];
    if (!touch) return;

    // Wake up bar to 100% opacity on touch; pause inactivity timer while touching
    [self.inactivityTimer invalidate];
    self.inactivityTimer = nil;
    if (self.alpha < 1.0f) {
        [UIView animateWithDuration:0.15 animations:^{
            self.alpha = 1.0f;
        }];
    }

    // Native-style grab: the capsule inflates (mostly wider) under the finger, springs back on release.
    [UIView animateWithDuration:0.28 delay:0.0
         usingSpringWithDamping:0.6 initialSpringVelocity:0.0
                        options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{ self.transform = CGAffineTransformMakeScale(1.14f, 1.05f); } completion:nil];

    // Record initial touch state (NO volume change on touch!)
    self.touchDownPoint = [touch locationInView:self];
    self.touchDownVolume = [self currentSystemVolume];
    self.isSwipingVolume = NO;
    self.isDraggingBar = NO;

    // Start 1.5s (1500ms) hold timer to unlock dragging the bar anywhere
    [self.holdTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.holdTimer = [NSTimer timerWithTimeInterval:1.5
                                             target:weakSelf
                                           selector:@selector(handleHoldUnlocked)
                                           userInfo:nil
                                            repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:self.holdTimer forMode:NSRunLoopCommonModes];
}

- (void)handleHoldUnlocked {
    self.isDraggingBar = YES;
    self.isSwipingVolume = NO;

    if (@available(iOS 10.0, *)) {
        UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
        [feedback impactOccurred];
    }

    [UIView animateWithDuration:0.2 animations:^{
        self.transform = CGAffineTransformMakeScale(1.18f, 1.18f);
        self.layer.borderColor = [UIColor whiteColor].CGColor;
    }];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesMoved:touches withEvent:event];

    UITouch *touch = [touches anyObject];
    if (!touch) return;

    UIView *superview = self.superview;
    if (!superview) return;

    // 1. If the 1.5s hold unlocked, drag the bar anywhere across the screen
    if (self.isDraggingBar) {
        CGPoint pt = [touch locationInView:superview];
        CGRect bounds = superview.bounds;
        CGFloat halfW = self.bounds.size.width / 2.0f;
        CGFloat halfH = self.bounds.size.height / 2.0f;
        CGFloat minX = halfW + 4.0f;
        CGFloat maxX = bounds.size.width - halfW - 4.0f;
        CGFloat minY = halfH + 40.0f;
        CGFloat maxY = bounds.size.height - halfH - 20.0f;

        pt.x = fmaxf(minX, fminf(maxX, pt.x));
        pt.y = fmaxf(minY, fminf(maxY, pt.y));
        self.center = pt;
        return;
    }

    // 2. Otherwise check for intentional vertical swipe to change volume
    CGPoint currentPoint = [touch locationInView:self];
    CGFloat deltaY = self.touchDownPoint.y - currentPoint.y; // Upwards swipe increases volume

    if (!self.isSwipingVolume) {
        if (fabs(deltaY) >= 5.0f) {
            self.isSwipingVolume = YES;
            // Cancel hold timer since user is actively swiping volume
            [self.holdTimer invalidate];
            self.holdTimer = nil;
        }
    }

    if (self.isSwipingVolume) {
        // Swiping changes volume only while actively swiping; bar position stays fixed
        float newVol = self.touchDownVolume + (float)(deltaY / self.bounds.size.height);
        newVol = fmaxf(0.0f, fminf(1.0f, newVol));
        [self setSystemVolume:newVol];
    }
}

- (void)resetToRestingStateWasDragging:(BOOL)wasDragging {
    // Spring the capsule back to resting size (undoes both grab-inflate and drag-scale).
    [UIView animateWithDuration:0.3 delay:0.0
         usingSpringWithDamping:0.7 initialSpringVelocity:0.0
                        options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        self.transform = CGAffineTransformIdentity;
        if (wasDragging) self.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.25f].CGColor;
    } completion:nil];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];

    [self.holdTimer invalidate];
    self.holdTimer = nil;

    BOOL wasDragging = self.isDraggingBar;
    self.isDraggingBar = NO;
    [self resetToRestingStateWasDragging:wasDragging];

    self.isSwipingVolume = NO;
    [self revealAndResetTimer];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];

    [self.holdTimer invalidate];
    self.holdTimer = nil;

    BOOL wasDragging = self.isDraggingBar;
    self.isDraggingBar = NO;
    [self resetToRestingStateWasDragging:wasDragging];

    self.isSwipingVolume = NO;
    [self revealAndResetTimer];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if ([keyPath isEqualToString:@"outputVolume"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            float vol = [[AVAudioSession sharedInstance] outputVolume];
            [self updateFillForVolume:vol animated:YES];
            [self revealAndResetTimer];
        });
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

- (void)systemVolumeNotification:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        float vol = [[AVAudioSession sharedInstance] outputVolume];
        NSDictionary *userInfo = note.userInfo;
        if (userInfo && userInfo[@"AVSystemController_AudioVolumeNotificationParameter"]) {
            vol = [userInfo[@"AVSystemController_AudioVolumeNotificationParameter"] floatValue];
        }
        [self updateFillForVolume:vol animated:YES];
        [self revealAndResetTimer];
    });
}

@end

// ============================================================================
// Autonomous & Manual App Container Cache Cleaner Engine (Option C)
// Automatically purges FNF video segments, image caches, and tmp files > 2 days
// Executes non-blocking SQLite WAL checkpoints (PRAGMA wal_checkpoint(TRUNCATE))
// ============================================================================

void InstagramCacheCleaner_CheckpointDatabaseAtPath(NSString *dbPath) {
    if (!dbPath || dbPath.length == 0) return;

    typedef int (*sqlite3_open_v2_f)(const char *filename, void **ppDb, int flags, const char *zVfs);
    typedef int (*sqlite3_exec_f)(void *db, const char *sql, int (*callback)(void*,int,char**,char**), void *arg, char **errmsg);
    typedef int (*sqlite3_close_f)(void *db);

    static sqlite3_open_v2_f s_sqlite3_open_v2 = NULL;
    static sqlite3_exec_f s_sqlite3_exec = NULL;
    static sqlite3_close_f s_sqlite3_close = NULL;
    static dispatch_once_t s_sqliteOnce;

    dispatch_once(&s_sqliteOnce, ^{
        void *handle = dlopen("/usr/lib/libsqlite3.dylib", RTLD_LAZY | RTLD_GLOBAL);
        if (!handle) handle = RTLD_DEFAULT;
        s_sqlite3_open_v2 = (sqlite3_open_v2_f)dlsym(handle, "sqlite3_open_v2");
        s_sqlite3_exec = (sqlite3_exec_f)dlsym(handle, "sqlite3_exec");
        s_sqlite3_close = (sqlite3_close_f)dlsym(handle, "sqlite3_close");
    });

    if (!s_sqlite3_open_v2 || !s_sqlite3_exec || !s_sqlite3_close) return;

    void *db = NULL;
    // SQLITE_OPEN_READWRITE = 0x00000002
    if (s_sqlite3_open_v2([dbPath UTF8String], &db, 0x00000002, NULL) == 0 && db) {
        char *errmsg = NULL;
        s_sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", NULL, NULL, &errmsg);
        s_sqlite3_close(db);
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
                    NSString *walPath = [fullPath stringByAppendingString:@"-wal"];
                    if ([fm fileExistsAtPath:walPath]) {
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
    NSError *error = nil;
    NSArray *files = [fm contentsOfDirectoryAtPath:dirPath error:&error];
    if (error || !files) return 0;

    for (NSString *sub in files) {
        NSString *fullPath = [dirPath stringByAppendingPathComponent:sub];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:fullPath isDirectory:&isDir]) {
            if (isDir) {
                freed += SweepDirectoryForStaleFiles(fullPath, minAgeSeconds, fm, now);
                NSArray *remaining = [fm contentsOfDirectoryAtPath:fullPath error:nil];
                if (remaining && remaining.count == 0) {
                    [fm removeItemAtPath:fullPath error:nil];
                }
            } else {
                NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
                if (attrs) {
                    NSDate *modDate = attrs[NSFileModificationDate];
                    if (modDate && [now timeIntervalSinceDate:modDate] >= minAgeSeconds) {
                        uint64_t size = [attrs fileSize];
                        if ([fm removeItemAtPath:fullPath error:nil]) {
                            freed += size;
                        }
                    }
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

        // 1. Library/Caches paths
        NSString *cachesDir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        if (cachesDir) {
            NSArray *cacheTargets = @[
                [cachesDir stringByAppendingPathComponent:@"com.burbn.instagram/VideoCache"],
                [cachesDir stringByAppendingPathComponent:@"com.burbn.instagram/fsCachedData"],
                [cachesDir stringByAppendingPathComponent:@"FNFVideoCache"],
                [cachesDir stringByAppendingPathComponent:@"VideoCache"],
                [cachesDir stringByAppendingPathComponent:@"FNF"],
                [cachesDir stringByAppendingPathComponent:@"IGDiskCache"],
                [cachesDir stringByAppendingPathComponent:@"WebKit"],
                [cachesDir stringByAppendingPathComponent:@"com.burbn.instagram"]
            ];

            for (NSString *target in cacheTargets) {
                totalFreed += SweepDirectoryForStaleFiles(target, minAgeSeconds, fm, now);
            }
        }

        // 2. NSTemporaryDirectory()
        NSString *tmpDir = NSTemporaryDirectory();
        if (tmpDir) {
            totalFreed += SweepDirectoryForStaleFiles(tmpDir, minAgeSeconds, fm, now);
        }

        return totalFreed;
    }
}

static NSString *FormatByteCount(uint64_t bytes) {
    if (bytes >= (1024ULL * 1024ULL * 1024ULL)) {
        return [NSString stringWithFormat:@"%.1f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
    } else if (bytes >= (1024ULL * 1024ULL)) {
        return [NSString stringWithFormat:@"%.0f MB", bytes / (1024.0 * 1024.0)];
    } else if (bytes >= 1024ULL) {
        return [NSString stringWithFormat:@"%.0f KB", bytes / 1024.0];
    } else {
        return [NSString stringWithFormat:@"%llu B", bytes];
    }
}

void InstagramCacheCleaner_StartAutonomousMaintenance(void) {
    static NSTimeInterval s_lastAutoCleanTimestamp = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];

    // Debounce: only execute autonomous background maintenance at most once every 12 hours
    if (s_lastAutoCleanTimestamp > 0 && (now - s_lastAutoCleanTimestamp) < (12.0 * 3600.0)) {
        return;
    }
    s_lastAutoCleanTimestamp = now;

    // Dispatch background maintenance after 4.0-second delay so app startup stays instantaneous
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        // 2 Days = 48 Hours = 172,800 Seconds
        InstagramCacheCleaner_PerformClean(2.0 * 86400.0);
        InstagramCacheCleaner_CheckpointSQLiteWAL();
    });
}

// ============================================================================
// Modal Reverb & Pitch HUD View (Compact Half-Screen Right-Hand Mini-Widget)
// ============================================================================
@interface InstagramReverbHUDView : UIView <UIGestureRecognizerDelegate>

@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *contentContainer;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *closeBtn;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, strong) UIView *separator;

// 1. Pitch Shift Controls
@property (nonatomic, strong) UILabel *pitchTitleLabel;
@property (nonatomic, strong) UIButton *pitchMinusBtn;
@property (nonatomic, strong) UIButton *pitchPlusBtn;
@property (nonatomic, strong) UILabel *pitchValLabel;
@property (nonatomic, strong) UISlider *pitchSlider;

// 2. Reverb Wet/Dry Mix Controls
@property (nonatomic, strong) UILabel *mixTitleLabel;
@property (nonatomic, strong) UIButton *mixMinusBtn;
@property (nonatomic, strong) UIButton *mixPlusBtn;
@property (nonatomic, strong) UILabel *mixValLabel;
@property (nonatomic, strong) UISlider *mixSlider;

// 3. Room Size (Decay) Controls
@property (nonatomic, strong) UILabel *roomTitleLabel;
@property (nonatomic, strong) UIButton *roomMinusBtn;
@property (nonatomic, strong) UIButton *roomPlusBtn;
@property (nonatomic, strong) UILabel *roomValLabel;
@property (nonatomic, strong) UISlider *roomSlider;

// 4. Action Buttons (Reset Defaults & Clean Cache)
@property (nonatomic, strong) UIButton *resetBtn;
@property (nonatomic, strong) UIButton *cleanCacheBtn;
@property (nonatomic, strong) UIButton *badgesBtn;
@property (nonatomic, strong) UIButton *storiesBtn;
@property (nonatomic, strong) UIButton *modeBtn;   // manual 1440p video-mode cycle (pill is now a transient flash)
@property (nonatomic, copy) void (^closeHandler)(void);

- (void)refreshValues;
- (void)updateStoriesButtonTitle;
- (void)updateModeButtonTitle;

@end

@implementation InstagramReverbHUDView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.layer.cornerRadius = 12.0f;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 0.5f;
        self.layer.borderColor = [UIColor colorWithWhite:1.0f alpha:0.18f].CGColor;
        self.backgroundColor = [UIColor colorWithWhite:0.08f alpha:0.62f];

        // 50% blur intensity background effect
        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
        _blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
        _blurView.frame = self.bounds;
        _blurView.alpha = 0.50f;
        _blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _blurView.userInteractionEnabled = NO;
        [self addSubview:_blurView];

        _contentContainer = [[UIView alloc] initWithFrame:self.bounds];
        _contentContainer.backgroundColor = [UIColor clearColor];
        _contentContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_contentContainer];

        // Header: Scaled compact title + centered close + toggle
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.text = @"Reverb";
        _titleLabel.font = [UIFont boldSystemFontOfSize:10.5f];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.8f;
        [_contentContainer addSubview:_titleLabel];

        _closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        [_closeBtn setTitle:@"✕" forState:UIControlStateNormal];
        _closeBtn.titleLabel.font = [UIFont systemFontOfSize:13.0f weight:UIFontWeightMedium];
        _closeBtn.titleLabel.textAlignment = NSTextAlignmentCenter;
        [_closeBtn setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
        [_closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_closeBtn];

        _enableSwitch = [[UISwitch alloc] init];
        _enableSwitch.onTintColor = ACCENT_COLOR;
        _enableSwitch.transform = CGAffineTransformMakeScale(0.55f, 0.55f);
        [_enableSwitch addTarget:self action:@selector(enableToggled:) forControlEvents:UIControlEventValueChanged];
        [_contentContainer addSubview:_enableSwitch];

        _separator = [[UIView alloc] init];
        _separator.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.12f];
        [_contentContainer addSubview:_separator];

        // Sleek compact 10pt slider thumbs
        UIImage *thumb = CreateCompactThumb(10.0f);

        // 1. Pitch Shift Row (-4.0 to +4.0 in 0.2 intervals, default -0.4 st)
        _pitchTitleLabel = [[UILabel alloc] init];
        _pitchTitleLabel.text = @"Pitch";
        _pitchTitleLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightMedium];
        _pitchTitleLabel.textColor = [UIColor whiteColor];
        [_contentContainer addSubview:_pitchTitleLabel];

        _pitchMinusBtn = CreateTinyStepButton(@"-");
        [_pitchMinusBtn addTarget:self action:@selector(pitchMinusTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_pitchMinusBtn];

        _pitchPlusBtn = CreateTinyStepButton(@"+");
        [_pitchPlusBtn addTarget:self action:@selector(pitchPlusTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_pitchPlusBtn];

        _pitchValLabel = [[UILabel alloc] init];
        _pitchValLabel.textAlignment = NSTextAlignmentRight;
        _pitchValLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightRegular];
        _pitchValLabel.textColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
        [_contentContainer addSubview:_pitchValLabel];

        _pitchSlider = [[UISlider alloc] init];
        _pitchSlider.minimumValue = -4.0f;
        _pitchSlider.maximumValue = 4.0f;
        _pitchSlider.value = -0.4f;
        _pitchSlider.minimumTrackTintColor = ACCENT_COLOR;
        [_pitchSlider setThumbImage:thumb forState:UIControlStateNormal];
        [_pitchSlider setThumbImage:thumb forState:UIControlStateHighlighted];
        [_pitchSlider addTarget:self action:@selector(pitchChanged:) forControlEvents:UIControlEventValueChanged];
        [_contentContainer addSubview:_pitchSlider];

        // 2. Reverb Mix Row (0% to 100% in 8% intervals, default 42% wet / 58% dry)
        _mixTitleLabel = [[UILabel alloc] init];
        _mixTitleLabel.text = @"Reverb";
        _mixTitleLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightMedium];
        _mixTitleLabel.textColor = [UIColor whiteColor];
        [_contentContainer addSubview:_mixTitleLabel];

        _mixMinusBtn = CreateTinyStepButton(@"-");
        [_mixMinusBtn addTarget:self action:@selector(mixMinusTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_mixMinusBtn];

        _mixPlusBtn = CreateTinyStepButton(@"+");
        [_mixPlusBtn addTarget:self action:@selector(mixPlusTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_mixPlusBtn];

        _mixValLabel = [[UILabel alloc] init];
        _mixValLabel.textAlignment = NSTextAlignmentRight;
        _mixValLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightRegular];
        _mixValLabel.textColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
        _mixValLabel.adjustsFontSizeToFitWidth = YES;
        _mixValLabel.minimumScaleFactor = 0.75f;
        [_contentContainer addSubview:_mixValLabel];

        _mixSlider = [[UISlider alloc] init];
        _mixSlider.minimumValue = 0.0f;
        _mixSlider.maximumValue = 1.0f;
        _mixSlider.value = 0.35f;
        _mixSlider.minimumTrackTintColor = ACCENT_COLOR;
        [_mixSlider setThumbImage:thumb forState:UIControlStateNormal];
        [_mixSlider setThumbImage:thumb forState:UIControlStateHighlighted];
        [_mixSlider addTarget:self action:@selector(mixChanged:) forControlEvents:UIControlEventValueChanged];
        [_contentContainer addSubview:_mixSlider];

        // 3. Room Size Row (0.10 to 0.98 in 0.08 intervals, default 0.65)
        _roomTitleLabel = [[UILabel alloc] init];
        _roomTitleLabel.text = @"Room";
        _roomTitleLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightMedium];
        _roomTitleLabel.textColor = [UIColor whiteColor];
        [_contentContainer addSubview:_roomTitleLabel];

        _roomMinusBtn = CreateTinyStepButton(@"-");
        [_roomMinusBtn addTarget:self action:@selector(roomMinusTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_roomMinusBtn];

        _roomPlusBtn = CreateTinyStepButton(@"+");
        [_roomPlusBtn addTarget:self action:@selector(roomPlusTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_roomPlusBtn];

        _roomValLabel = [[UILabel alloc] init];
        _roomValLabel.textAlignment = NSTextAlignmentRight;
        _roomValLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightRegular];
        _roomValLabel.textColor = [UIColor colorWithWhite:0.85f alpha:1.0f];
        [_contentContainer addSubview:_roomValLabel];

        _roomSlider = [[UISlider alloc] init];
        _roomSlider.minimumValue = 0.1f;
        _roomSlider.maximumValue = 0.98f;
        _roomSlider.value = 0.65f;
        _roomSlider.minimumTrackTintColor = ACCENT_COLOR;
        [_roomSlider setThumbImage:thumb forState:UIControlStateNormal];
        [_roomSlider setThumbImage:thumb forState:UIControlStateHighlighted];
        [_roomSlider addTarget:self action:@selector(roomChanged:) forControlEvents:UIControlEventValueChanged];
        [_contentContainer addSubview:_roomSlider];

        // 4. Action Buttons: Reset Defaults & Clean Cache (Side-by-side)
        _resetBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [_resetBtn setTitle:@"Reset" forState:UIControlStateNormal];
        [_resetBtn setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
        _resetBtn.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightMedium];
        _resetBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _resetBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.07f];
        _resetBtn.layer.cornerRadius = 4.5f;
        [_resetBtn addTarget:self action:@selector(resetTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_resetBtn];

        _cleanCacheBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [_cleanCacheBtn setTitle:@"Clean" forState:UIControlStateNormal];
        [_cleanCacheBtn setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
        _cleanCacheBtn.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightMedium];
        _cleanCacheBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _cleanCacheBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.07f];
        _cleanCacheBtn.layer.cornerRadius = 4.5f;
        [_cleanCacheBtn addTarget:self action:@selector(cleanCacheTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_cleanCacheBtn];

        _badgesBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        BOOL badgesHidden0 = [[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_badgesHidden"];
        [_badgesBtn setTitle:(badgesHidden0 ? @"Badges Off" : @"Badges On") forState:UIControlStateNormal];
        [_badgesBtn setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
        _badgesBtn.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightMedium];
        _badgesBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _badgesBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.07f];
        _badgesBtn.layer.cornerRadius = 4.5f;
        [_badgesBtn addTarget:self action:@selector(badgesTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_badgesBtn];

        _storiesBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        BOOL storiesOn0 = [[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_storiesMax"];
        [_storiesBtn setTitle:(storiesOn0 ? @"Stories HD" : @"Stories Std") forState:UIControlStateNormal];
        [_storiesBtn setTitleColor:(storiesOn0 ? ACCENT_COLOR : [UIColor colorWithWhite:0.75f alpha:1.0f]) forState:UIControlStateNormal];
        _storiesBtn.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightMedium];
        _storiesBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _storiesBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.07f];
        _storiesBtn.layer.cornerRadius = 4.5f;
        [_storiesBtn addTarget:self action:@selector(storiesTapped) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainer addSubview:_storiesBtn];

        // Manual 1440p video-mode cycle. The floating quality pill is now a 2s flash on 1440p only, so this
        // button is the manual control to cycle Max → Cell1080 → CellLow → Off (the auto-fallback dylib may
        // still re-set the mode from the network on the next foreground/stall).
        _modeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _modeBtn.titleLabel.font = [UIFont systemFontOfSize:8.5f weight:UIFontWeightMedium];
        _modeBtn.titleLabel.adjustsFontSizeToFitWidth = YES;
        _modeBtn.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.07f];
        _modeBtn.layer.cornerRadius = 4.5f;
        [_modeBtn addTarget:self action:@selector(modeTapped) forControlEvents:UIControlEventTouchUpInside];
        [self updateModeButtonTitle];
        [_contentContainer addSubview:_modeBtn];

        // Draggable Pan Gesture for HUD (without interfering with sliders or buttons)
        UIPanGestureRecognizer *hudPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        hudPan.delegate = self;
        [self addGestureRecognizer:hudPan];

        [self refreshValues];
    }
    return self;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    // Let sliders, buttons, and switches handle their own touches directly
    if ([touch.view isKindOfClass:[UIControl class]] ||
        [touch.view.superview isKindOfClass:[UIControl class]]) {
        return NO;
    }
    return YES;
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;

    CGPoint translation = [pan translationInView:superview];
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        CGPoint center = CGPointMake(self.center.x + translation.x, self.center.y + translation.y);

        CGRect bounds = superview.bounds;
        CGFloat halfW = self.bounds.size.width / 2.0f;
        CGFloat halfH = self.bounds.size.height / 2.0f;

        CGFloat minX = halfW + 6.0f;
        CGFloat maxX = bounds.size.width - halfW - 6.0f;
        CGFloat minY = halfH + 35.0f;
        CGFloat maxY = bounds.size.height - halfH - 25.0f;

        center.x = MAX(minX, MIN(maxX, center.x));
        center.y = MAX(minY, MIN(maxY, center.y));

        self.center = center;
        [pan setTranslation:CGPointMake(0, 0) inView:superview];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];

    _blurView.frame = self.bounds;
    _contentContainer.frame = self.bounds;

    CGFloat pad = 8.0f;
    CGFloat w = self.bounds.size.width - (pad * 2.0f);
    CGFloat hudWidth = self.bounds.size.width;

    // Header (y = 7.0f, h = 20.0f)
    CGFloat y = 7.0f;
    CGFloat headerH = 20.0f;
    CGFloat centerX = hudWidth / 2.0f;

    // Close button '✕' placed in the exact center
    _closeBtn.frame = CGRectMake(centerX - 10.0f, y, 20.0f, headerH);

    // Title label on the left (pad to just before close button)
    _titleLabel.frame = CGRectMake(pad, y, (centerX - 12.0f) - pad, headerH);

    // Switch on the right
    _enableSwitch.center = CGPointMake(hudWidth - pad - 18.0f, y + (headerH / 2.0f));

    y += headerH + 3.0f;
    _separator.frame = CGRectMake(pad, y, w, 0.5f);
    y += 4.5f;

    CGFloat rowH = 14.0f;
    CGFloat sliderH = 14.0f;
    CGFloat rowSpacing = 2.0f;
    CGFloat blockGap = 4.0f;

    CGFloat labelW = 32.0f;
    CGFloat btnW = 14.0f;
    CGFloat btnH = 13.0f;
    CGFloat btnGap = 2.5f;
    CGFloat minusX = pad + labelW + 1.0f;
    CGFloat plusX = minusX + btnW + btnGap;
    CGFloat valX = plusX + btnW + 3.0f;
    CGFloat valW = (pad + w) - valX;

    // 1. Pitch Shift Row
    _pitchTitleLabel.frame = CGRectMake(pad, y, labelW, rowH);
    _pitchMinusBtn.frame = CGRectMake(minusX, y + 0.5f, btnW, btnH);
    _pitchPlusBtn.frame = CGRectMake(plusX, y + 0.5f, btnW, btnH);
    _pitchValLabel.frame = CGRectMake(valX, y, valW, rowH);
    y += rowH + rowSpacing;
    _pitchSlider.frame = CGRectMake(pad, y, w, sliderH);
    y += sliderH + blockGap;

    // 2. Reverb Mix Row
    _mixTitleLabel.frame = CGRectMake(pad, y, labelW, rowH);
    _mixMinusBtn.frame = CGRectMake(minusX, y + 0.5f, btnW, btnH);
    _mixPlusBtn.frame = CGRectMake(plusX, y + 0.5f, btnW, btnH);
    _mixValLabel.frame = CGRectMake(valX, y, valW, rowH);
    y += rowH + rowSpacing;
    _mixSlider.frame = CGRectMake(pad, y, w, sliderH);
    y += sliderH + blockGap;

    // 3. Room Size Row
    _roomTitleLabel.frame = CGRectMake(pad, y, labelW, rowH);
    _roomMinusBtn.frame = CGRectMake(minusX, y + 0.5f, btnW, btnH);
    _roomPlusBtn.frame = CGRectMake(plusX, y + 0.5f, btnW, btnH);
    _roomValLabel.frame = CGRectMake(valX, y, valW, rowH);
    y += rowH + rowSpacing;
    _roomSlider.frame = CGRectMake(pad, y, w, sliderH);
    y += sliderH + 5.0f;

    // 4. Action Buttons: Mode / Reset / Clean / Badges / Stories (5-up, single line; titles autoshrink)
    CGFloat actionBtnGap = 3.0f;
    CGFloat qBtnW = (w - actionBtnGap * 4.0f) / 5.0f;
    _modeBtn.frame = CGRectMake(pad, y, qBtnW, 20.0f);
    _resetBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap), y, qBtnW, 20.0f);
    _cleanCacheBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap) * 2.0f, y, qBtnW, 20.0f);
    _badgesBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap) * 3.0f, y, qBtnW, 20.0f);
    _storiesBtn.frame = CGRectMake(pad + (qBtnW + actionBtnGap) * 4.0f, y, qBtnW, 20.0f);
}

- (void)refreshValues {
    [self updateStoriesButtonTitle];   // refresh the Stories HD prog/forced counts whenever the HUD opens
    [self updateModeButtonTitle];      // the auto-fallback may have changed the video mode since last open
    self.enableSwitch.on = InstagramReverb_IsEnabled();

    // Pitch (-4.0 to +4.0 in 0.2 intervals, default -0.4 st)
    float pitch = InstagramReverb_GetPitch();
    self.pitchSlider.value = pitch;
    self.pitchValLabel.text = (fabsf(pitch) < 0.01f) ? @"0.0 st" : [NSString stringWithFormat:@"%+0.1f st", pitch];

    // Wet / Dry (strictly 100% complementary: dry% + wet% = 100%, default 42% wet / 58% dry)
    float wet = InstagramReverb_GetWet();
    float dry = 1.0f - wet;
    self.mixSlider.value = wet;
    self.mixValLabel.text = [NSString stringWithFormat:@"Dry %.0f%% / Wet %.0f%%", dry * 100.0f, wet * 100.0f];

    // Room Size (0.10 to 0.98 in 0.08 intervals, default 0.65)
    float room = InstagramReverb_GetRoomSize();
    self.roomSlider.value = room;
    self.roomValLabel.text = [NSString stringWithFormat:@"%.2f", room];
}

// ----------------------------------------------------------------------------
// Master On / Off Toggle
// ----------------------------------------------------------------------------
- (void)enableToggled:(UISwitch *)sender {
    InstagramReverb_SetEnabled(sender.on);
}

// ----------------------------------------------------------------------------
// Pitch Shift: Slider & +/- Step (Interval: 0.2 st)
// ----------------------------------------------------------------------------
- (void)pitchStep:(float)delta {
    float cur = InstagramReverb_GetPitch();
    float step = 0.2f;
    float nextVal = roundf((cur + delta) / step) * step;
    nextVal = fmaxf(-4.0f, fminf(4.0f, nextVal));
    self.pitchSlider.value = nextVal;
    InstagramReverb_SetPitch(nextVal);
    self.pitchValLabel.text = (fabsf(nextVal) < 0.01f) ? @"0.0 st" : [NSString stringWithFormat:@"%+0.1f st", nextVal];
}

- (void)pitchMinusTapped {
    [self pitchStep:-0.2f];
}

- (void)pitchPlusTapped {
    [self pitchStep:0.2f];
}

- (void)pitchChanged:(UISlider *)sender {
    float step = 0.2f;
    float val = roundf(sender.value / step) * step;
    sender.value = val;
    InstagramReverb_SetPitch(val);
    self.pitchValLabel.text = (fabsf(val) < 0.01f) ? @"0.0 st" : [NSString stringWithFormat:@"%+0.1f st", val];
}

// ----------------------------------------------------------------------------
// Reverb Mix: Slider & +/- Step (Interval: 8% / 0.08)
// ----------------------------------------------------------------------------
- (void)mixStep:(float)delta {
    float curWet = InstagramReverb_GetWet();
    float newWet = fmaxf(0.0f, fminf(1.0f, curWet + delta));
    newWet = roundf(newWet * 100.0f) / 100.0f;
    float newDry = 1.0f - newWet;
    self.mixSlider.value = newWet;
    InstagramReverb_SetWetDry(newWet, newDry);
    self.mixValLabel.text = [NSString stringWithFormat:@"Dry %.0f%% / Wet %.0f%%", newDry * 100.0f, newWet * 100.0f];
}

- (void)mixMinusTapped {
    [self mixStep:-0.08f];
}

- (void)mixPlusTapped {
    [self mixStep:0.08f];
}

- (void)mixChanged:(UISlider *)sender {
    float wet = sender.value;
    float dry = 1.0f - wet;
    InstagramReverb_SetWetDry(wet, dry);
    self.mixValLabel.text = [NSString stringWithFormat:@"Dry %.0f%% / Wet %.0f%%", dry * 100.0f, wet * 100.0f];
}

// ----------------------------------------------------------------------------
// Room Size: Slider & +/- Step (Interval: 0.08)
// ----------------------------------------------------------------------------
- (void)roomStep:(float)delta {
    float curRoom = InstagramReverb_GetRoomSize();
    float newRoom = fmaxf(0.10f, fminf(0.98f, curRoom + delta));
    newRoom = roundf(newRoom * 100.0f) / 100.0f;
    self.roomSlider.value = newRoom;
    InstagramReverb_SetRoomSize(newRoom);
    self.roomValLabel.text = [NSString stringWithFormat:@"%.2f", newRoom];
}

- (void)roomMinusTapped {
    [self roomStep:-0.08f];
}

- (void)roomPlusTapped {
    [self roomStep:0.08f];
}

- (void)roomChanged:(UISlider *)sender {
    InstagramReverb_SetRoomSize(sender.value);
    self.roomValLabel.text = [NSString stringWithFormat:@"%.2f", sender.value];
}

// ----------------------------------------------------------------------------
// Reset Defaults & Close Handlers
// ----------------------------------------------------------------------------
- (void)resetTapped {
    InstagramReverb_ResetDefaults();
    [self refreshValues];
}

- (void)cleanCacheTapped {
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback impactOccurred];

    [self.cleanCacheBtn setTitle:@"Cleaning..." forState:UIControlStateNormal];
    self.cleanCacheBtn.enabled = NO;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        // Manual Clean: Purge files older than 10 minutes (600s) to keep actively playing reels safe
        uint64_t freed = InstagramCacheCleaner_PerformClean(600.0);
        InstagramCacheCleaner_CheckpointSQLiteWAL();

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;

            NSString *freedStr = FormatByteCount(freed);
            NSString *msg = (freed > (1024ULL * 1024ULL)) ? [NSString stringWithFormat:@"✓ %@", freedStr] : @"✓ Cleaned!";
            [strongSelf.cleanCacheBtn setTitle:msg forState:UIControlStateNormal];
            [strongSelf.cleanCacheBtn setTitleColor:ACCENT_COLOR forState:UIControlStateNormal];

            UIImpactFeedbackGenerator *successFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [successFeedback impactOccurred];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [strongSelf.cleanCacheBtn setTitle:@"Clean" forState:UIControlStateNormal];
                [strongSelf.cleanCacheBtn setTitleColor:[UIColor colorWithWhite:0.75f alpha:1.0f] forState:UIControlStateNormal];
                strongSelf.cleanCacheBtn.enabled = YES;
            });
        });
    });
}

- (void)badgesTapped {
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    BOOL hidden = [[InstagramReverbHUDManager sharedManager] toggleBadges];
    [self.badgesBtn setTitle:(hidden ? @"Badges Off" : @"Badges On") forState:UIControlStateNormal];
}

- (void)storiesTapped {
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    BOOL on = ![[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_storiesMax"];
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"InstagramReverb_storiesMax"];
    [self updateStoriesButtonTitle];
}

- (void)updateStoriesButtonTitle {
    BOOL on = [[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_storiesMax"];
    NSString *title = @"Stories Std";
    if (on) {
        long long prog = 0, forced = 0;
        InstagramDash1440p_GetStoryCounts(&prog, &forced);   // same dylib — directly linked
        title = [NSString stringWithFormat:@"HD %lld/%lld", prog, forced];   // gate-queries / HD-forced since launch
    }
    [self.storiesBtn setTitle:title forState:UIControlStateNormal];
    [self.storiesBtn setTitleColor:(on ? ACCENT_COLOR : [UIColor colorWithWhite:0.75f alpha:1.0f]) forState:UIControlStateNormal];
}

- (void)modeTapped {
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    InstagramDash1440p_CycleMode();   // Max → Cell1080 → CellLow → Off (posts state-change; pill flashes only if 1440p goes live)
    [self updateModeButtonTitle];
}

- (void)updateModeButtonTitle {
    InstagramDash1440pMode mode = InstagramDash1440p_GetMode();
    NSString *title = @"Vid Off";
    switch (mode) {
        case InstagramDash1440pMode_MaxResolution:      title = @"Vid MAX";  break;
        case InstagramDash1440pMode_CellularSpoof1080p: title = @"Vid 1080"; break;
        case InstagramDash1440pMode_CellularLowStart:   title = @"Vid LOW";  break;
        case InstagramDash1440pMode_CellularABR1080:    title = @"Vid ABR";  break;   // fallback-set; shown if active
        case InstagramDash1440pMode_Disabled:
        default:                                        title = @"Vid Off";  break;
    }
    BOOL on = (mode != InstagramDash1440pMode_Disabled);
    [self.modeBtn setTitle:title forState:UIControlStateNormal];
    [self.modeBtn setTitleColor:(on ? ACCENT_COLOR : [UIColor colorWithWhite:0.75f alpha:1.0f]) forState:UIControlStateNormal];
}

- (void)closeTapped {
    if (self.closeHandler) {
        self.closeHandler();
    }
}

@end

// ============================================================================
// HUD Manager Singleton
// ============================================================================
// ============================================================================
// Floating Draggable 1440p DASH Quality Pill
// ============================================================================
@interface InstagramDash1440pPill : UIView
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
- (void)updateAppearance;
@end

@implementation InstagramDash1440pPill

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithRed:(18.0f/255.0f) green:(18.0f/255.0f) blue:(18.0f/255.0f) alpha:0.88f];
        self.layer.cornerRadius = 10.0f;
        self.layer.borderWidth = 1.0f;
        self.layer.borderColor = [UIColor colorWithRed:(0.0f/255.0f) green:(229.0f/255.0f) blue:(255.0f/255.0f) alpha:0.90f].CGColor;
        self.clipsToBounds = YES;

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
        _blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
        _blurView.frame = self.bounds;
        _blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _blurView.userInteractionEnabled = NO;
        [self addSubview:_blurView];

        _statusDot = [[UIView alloc] initWithFrame:CGRectMake(8.0f, 7.5f, 5.0f, 5.0f)];
        _statusDot.layer.cornerRadius = 2.5f;
        _statusDot.layer.masksToBounds = YES;
        _statusDot.userInteractionEnabled = NO;
        [self addSubview:_statusDot];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(17.0f, 0.0f, frame.size.width - 23.0f, 20.0f)];
        _titleLabel.font = [UIFont systemFontOfSize:9.5f weight:UIFontWeightBold];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.textAlignment = NSTextAlignmentLeft;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onDashStateChanged:)
                                                     name:kInstagramDash1440pStateDidChangeNotification
                                                   object:nil];
        [self updateAppearance];
    }
    return self;
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    InstagramDash1440p_CycleMode();
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback impactOccurred];
    [self updateAppearance];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;

    CGPoint translation = [pan translationInView:superview];
    CGPoint newCenter = CGPointMake(self.center.x + translation.x, self.center.y + translation.y);

    CGFloat halfW = self.bounds.size.width / 2.0f;
    CGFloat halfH = self.bounds.size.height / 2.0f;
    newCenter.x = MAX(halfW + 6.0f, MIN(superview.bounds.size.width - halfW - 6.0f, newCenter.x));
    newCenter.y = MAX(halfH + 30.0f, MIN(superview.bounds.size.height - halfH - 30.0f, newCenter.y));

    self.center = newCenter;
    [pan setTranslation:CGPointZero inView:superview];
}

- (void)onDashStateChanged:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateAppearance];
    });
}

- (void)updateAppearance {
    InstagramDash1440pMode mode = InstagramDash1440p_GetMode();
    NSString *quality = InstagramDash1440p_GetCurrentQuality() ?: @"1440p";
    NSString *repId = InstagramDash1440p_GetCurrentRepresentationId() ?: @"ready";
    BOOL is1440 = InstagramDash1440p_IsActual1440p();

    NSString *text = nil;
    if (mode == InstagramDash1440pMode_Disabled) {
        text = [NSString stringWithFormat:@"[OFF] Stock (%@)", quality];
        self.layer.borderColor = [UIColor colorWithWhite:0.6f alpha:0.45f].CGColor;
        self.statusDot.backgroundColor = [UIColor colorWithWhite:0.6f alpha:0.8f];
        self.titleLabel.textColor = [UIColor colorWithWhite:0.75f alpha:1.0f];
    } else if (mode == InstagramDash1440pMode_CellularSpoof1080p) {
        text = [NSString stringWithFormat:@"[CELL 1080p] %@: %@", quality, repId];
        // Amber / Orange for Cellular Spoof 1080p mode
        self.layer.borderColor = [UIColor colorWithRed:(255.0f/255.0f) green:(170.0f/255.0f) blue:(0.0f/255.0f) alpha:0.90f].CGColor;
        self.statusDot.backgroundColor = [UIColor colorWithRed:(255.0f/255.0f) green:(170.0f/255.0f) blue:(0.0f/255.0f) alpha:1.0f];
        self.titleLabel.textColor = [UIColor whiteColor];
    } else if (mode == InstagramDash1440pMode_CellularLowStart) {
        text = [NSString stringWithFormat:@"[CELL LOW] %@: %@", quality, repId];
        // Violet for Cellular Low-Start (lowest first segment, then free ABR)
        self.layer.borderColor = [UIColor colorWithRed:(167.0f/255.0f) green:(139.0f/255.0f) blue:(250.0f/255.0f) alpha:0.90f].CGColor;
        self.statusDot.backgroundColor = [UIColor colorWithRed:(167.0f/255.0f) green:(139.0f/255.0f) blue:(250.0f/255.0f) alpha:1.0f];
        self.titleLabel.textColor = [UIColor whiteColor];
    } else {
        // Mode 1: Max Resolution (1440p / 1080p, No 720p)
        text = [NSString stringWithFormat:@"[MAX] %@: %@", quality, repId];
        if (is1440) {
            // Vibrant Cyan for active 1440p playback
            self.layer.borderColor = [UIColor colorWithRed:(0.0f/255.0f) green:(229.0f/255.0f) blue:(255.0f/255.0f) alpha:0.90f].CGColor;
            self.statusDot.backgroundColor = [UIColor colorWithRed:(0.0f/255.0f) green:(229.0f/255.0f) blue:(255.0f/255.0f) alpha:1.0f];
        } else {
            // Emerald Green for 1080p fallback / ready state
            self.layer.borderColor = [UIColor colorWithRed:(29.0f/255.0f) green:(185.0f/255.0f) blue:(84.0f/255.0f) alpha:0.85f].CGColor;
            self.statusDot.backgroundColor = [UIColor colorWithRed:(29.0f/255.0f) green:(185.0f/255.0f) blue:(84.0f/255.0f) alpha:1.0f];
        }
        self.titleLabel.textColor = [UIColor whiteColor];
    }
    self.titleLabel.text = text;

    CGSize fit = [self.titleLabel sizeThatFits:CGSizeMake(360.0f, 20.0f)];
    CGFloat targetWidth = MAX(130.0f, MIN(360.0f, fit.width + 26.0f));
    CGFloat superW = (self.superview && self.superview.bounds.size.width > 100.0f)
        ? self.superview.bounds.size.width
        : [UIScreen mainScreen].bounds.size.width;
    targetWidth = MIN(targetWidth, MAX(130.0f, superW - 18.0f));

    CGRect f = self.frame;
    f.size.width = targetWidth;
    f.size.height = 20.0f;
    CGFloat maxX = MAX(6.0f, superW - f.size.width - 12.0f);
    if (f.origin.x > maxX || f.origin.x < 6.0f) f.origin.x = maxX;
    self.frame = f;
    self.titleLabel.frame = CGRectMake(17.0f, 0.0f, targetWidth - 23.0f, 20.0f);
}

@end


// ============================================================================
// Real-Time System & Hardware Performance Telemetry Badge (2-Second Polling)
// ============================================================================

typedef struct {
    uint64_t wifiInBytes;
    uint64_t wifiOutBytes;
    uint64_t cellInBytes;
    uint64_t cellOutBytes;
} PerfNetStats;

@interface InstagramPerfHUDPill : UIView
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) NSTimer *pollTimer;
@property (nonatomic, assign) NSInteger displayMode;
@property (nonatomic, assign) PerfNetStats lastNetStats;
@property (nonatomic, assign) NSTimeInterval lastPollTimestamp;
@property (nonatomic, assign) BOOL isDimmed;
- (void)startPolling;
- (void)stopPolling;
- (void)refreshMetrics;
@end

@implementation InstagramPerfHUDPill

static float QueryCurrentProcessCPU(void) {
    kern_return_t kr;
    thread_array_t threadList;
    mach_msg_type_number_t threadCount = 0;

    kr = task_threads(mach_task_self(), &threadList, &threadCount);
    if (kr != KERN_SUCCESS) {
        return 0.0f;
    }

    float totalCpu = 0.0f;
    for (mach_msg_type_number_t i = 0; i < threadCount; i++) {
        thread_info_data_t thInfo;
        mach_msg_type_number_t infoCount = THREAD_INFO_MAX;
        kr = thread_info(threadList[i], THREAD_BASIC_INFO, (thread_info_t)thInfo, &infoCount);
        if (kr == KERN_SUCCESS) {
            thread_basic_info_t basicInfo = (thread_basic_info_t)thInfo;
            if (!(basicInfo->flags & TH_FLAGS_IDLE)) {
                totalCpu += (basicInfo->cpu_usage / (float)TH_USAGE_SCALE) * 100.0f;
            }
        }
    }

    vm_deallocate(mach_task_self(), (vm_address_t)threadList, threadCount * sizeof(thread_t));
    return totalCpu;
}

static float ExtractGPUValueFromDict(CFDictionaryRef dict) {
    if (!dict || CFGetTypeID(dict) != CFDictionaryGetTypeID()) return -1.0f;
    const CFStringRef keys[] = {
        CFSTR("Device Utilization %"),
        CFSTR("GPU Core Utilization"),
        CFSTR("Renderer Utilization %"),
        CFSTR("Tiler Utilization %"),
        CFSTR("Device Utilization"),
        CFSTR("gpu-core-utilization"),
        CFSTR("device-utilization")
    };
    for (size_t k = 0; k < sizeof(keys)/sizeof(keys[0]); k++) {
        CFTypeRef num = CFDictionaryGetValue(dict, keys[k]);
        if (num && CFGetTypeID(num) == CFNumberGetTypeID()) {
            float val = 0.0f;
            if (CFNumberGetValue((CFNumberRef)num, kCFNumberFloatType, &val)) {
                if (val >= 0.0f) {
                    return val;
                }
            }
        }
    }
    return -1.0f;
}

static float QueryCurrentGPU(void) {
    static void *s_iokit = NULL;
    static dispatch_once_t s_once;
    typedef void* io_service_t;
    typedef void* io_iterator_t;
    typedef void* io_registry_entry_t;
    typedef CFMutableDictionaryRef (*IOServiceMatchingFunc)(const char *name);
    typedef kern_return_t (*IOServiceGetMatchingServicesFunc)(mach_port_t mainPort, CFDictionaryRef matching, io_iterator_t *existing);
    typedef io_registry_entry_t (*IOIteratorNextFunc)(io_iterator_t iterator);
    typedef kern_return_t (*IORegistryEntryCreateCFPropertiesFunc)(io_registry_entry_t entry, CFMutableDictionaryRef *properties, CFAllocatorRef allocator, uint32_t options);
    typedef kern_return_t (*IOObjectReleaseFunc)(void *object);

    static IOServiceMatchingFunc s_IOServiceMatching = NULL;
    static IOServiceGetMatchingServicesFunc s_IOServiceGetMatchingServices = NULL;
    static IOIteratorNextFunc s_IOIteratorNext = NULL;
    static IORegistryEntryCreateCFPropertiesFunc s_IORegistryEntryCreateCFProperties = NULL;
    static IOObjectReleaseFunc s_IOObjectRelease = NULL;

    dispatch_once(&s_once, ^{
        s_iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_GLOBAL);
        void *handle = s_iokit ? s_iokit : RTLD_DEFAULT;
        s_IOServiceMatching = (IOServiceMatchingFunc)dlsym(handle, "IOServiceMatching");
        s_IOServiceGetMatchingServices = (IOServiceGetMatchingServicesFunc)dlsym(handle, "IOServiceGetMatchingServices");
        s_IOIteratorNext = (IOIteratorNextFunc)dlsym(handle, "IOIteratorNext");
        s_IORegistryEntryCreateCFProperties = (IORegistryEntryCreateCFPropertiesFunc)dlsym(handle, "IORegistryEntryCreateCFProperties");
        s_IOObjectRelease = (IOObjectReleaseFunc)dlsym(handle, "IOObjectRelease");
    });

    if (!s_IOServiceMatching || !s_IOServiceGetMatchingServices || !s_IOIteratorNext || !s_IORegistryEntryCreateCFProperties || !s_IOObjectRelease) {
        return -1.0f;
    }

    const char *serviceNames[] = {
        "AGXAccelerator",
        "IOGPU",
        "IOAccelerator",
        "AppleARMGPU",
        "IOAcceleratorES"
    };

    float gpuUsage = -1.0f;
    for (size_t s = 0; s < sizeof(serviceNames)/sizeof(serviceNames[0]); s++) {
        CFMutableDictionaryRef matchDict = s_IOServiceMatching(serviceNames[s]);
        if (!matchDict) continue;

        io_iterator_t iterator = 0;
        kern_return_t kr = s_IOServiceGetMatchingServices(0, matchDict, &iterator);
        if (kr != KERN_SUCCESS || !iterator) continue;

        io_registry_entry_t entry = 0;
        while ((entry = s_IOIteratorNext(iterator)) != 0) {
            CFMutableDictionaryRef props = NULL;
            if (s_IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                CFDictionaryRef perfStats = (CFDictionaryRef)CFDictionaryGetValue(props, CFSTR("PerformanceStatistics"));
                float val = ExtractGPUValueFromDict(perfStats);
                if (val < 0.0f) {
                    val = ExtractGPUValueFromDict(props);
                }
                CFRelease(props);

                if (val >= 0.0f) {
                    gpuUsage = val;
                    s_IOObjectRelease(entry);
                    break;
                }
            }
            s_IOObjectRelease(entry);
        }
        s_IOObjectRelease(iterator);
        if (gpuUsage >= 0.0f) break;
    }

    return gpuUsage;
}

static PerfNetStats QueryCurrentNetStats(void) {
    PerfNetStats stats = {0, 0, 0, 0};
    struct ifaddrs *interfaces = NULL;
    if (InstagramWifiSpoofer_GetRawIfAddrs(&interfaces) == 0 && interfaces) {
        struct ifaddrs *ifa = interfaces;
        while (ifa) {
            if (ifa->ifa_addr && ifa->ifa_addr->sa_family == AF_LINK) {
                struct if_data *ifData = (struct if_data *)ifa->ifa_data;
                if (ifData) {
                    const char *name = ifa->ifa_name;
                    if (strncmp(name, "en", 2) == 0) {
                        stats.wifiInBytes += ifData->ifi_ibytes;
                        stats.wifiOutBytes += ifData->ifi_obytes;
                    } else if (strncmp(name, "pdp_ip", 6) == 0) {
                        stats.cellInBytes += ifData->ifi_ibytes;
                        stats.cellOutBytes += ifData->ifi_obytes;
                    }
                }
            }
            ifa = ifa->ifa_next;
        }
        freeifaddrs(interfaces);
    }
    return stats;
}

static NSString *FormatDataRate(double bytesPerSec) {
    if (bytesPerSec >= 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.1fM/s", bytesPerSec / (1024.0 * 1024.0)];
    } else if (bytesPerSec >= 1024.0) {
        return [NSString stringWithFormat:@"%.0fK/s", bytesPerSec / 1024.0];
    } else {
        return [NSString stringWithFormat:@"%.0fB/s", bytesPerSec];
    }
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _displayMode = 0;
        _isDimmed = NO;
        _lastPollTimestamp = [NSDate timeIntervalSinceReferenceDate];
        _lastNetStats = QueryCurrentNetStats();

        self.backgroundColor = [UIColor colorWithRed:(18.0f/255.0f) green:(18.0f/255.0f) blue:(18.0f/255.0f) alpha:0.88f];
        self.layer.cornerRadius = 10.0f;
        self.layer.borderWidth = 1.0f;
        self.layer.borderColor = [UIColor colorWithRed:(155.0f/255.0f) green:(130.0f/255.0f) blue:(255.0f/255.0f) alpha:0.85f].CGColor;
        self.clipsToBounds = YES;

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
        _blurView = [[UIVisualEffectView alloc] initWithEffect:blur];
        _blurView.frame = self.bounds;
        _blurView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _blurView.userInteractionEnabled = NO;
        [self addSubview:_blurView];

        _statusDot = [[UIView alloc] initWithFrame:CGRectMake(8.0f, 7.5f, 5.0f, 5.0f)];
        _statusDot.layer.cornerRadius = 2.5f;
        _statusDot.layer.masksToBounds = YES;
        _statusDot.backgroundColor = [UIColor colorWithRed:(170.0f/255.0f) green:(140.0f/255.0f) blue:(255.0f/255.0f) alpha:1.0f];
        _statusDot.userInteractionEnabled = NO;
        [self addSubview:_statusDot];

        _titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(17.0f, 0.0f, frame.size.width - 23.0f, 20.0f)];
        _titleLabel.font = [UIFont systemFontOfSize:9.0f weight:UIFontWeightBold];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.textAlignment = NSTextAlignmentLeft;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _titleLabel.text = @"CPU: -- | GPU: -- | Net: --/s";
        _titleLabel.userInteractionEnabled = NO;
        [self addSubview:_titleLabel];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];

        UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
        longPress.minimumPressDuration = 1.0;
        [self addGestureRecognizer:longPress];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        [self addGestureRecognizer:pan];

        [self startPolling];
    }
    return self;
}

- (void)startPolling {
    if (_pollTimer) return;
    _pollTimer = [NSTimer timerWithTimeInterval:2.0
                                         target:self
                                       selector:@selector(refreshMetrics)
                                       userInfo:nil
                                        repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_pollTimer forMode:NSRunLoopCommonModes];
}

- (void)stopPolling {
    if (_pollTimer) {
        [_pollTimer invalidate];
        _pollTimer = nil;
    }
}

- (void)dealloc {
    [self stopPolling];
}

- (void)refreshMetrics {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSTimeInterval elapsed = now - self.lastPollTimestamp;
    if (elapsed <= 0.0) elapsed = 2.0;

    PerfNetStats prevStats = self.lastNetStats;

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        float cpu = QueryCurrentProcessCPU();
        float gpu = QueryCurrentGPU();
        PerfNetStats currentNet = QueryCurrentNetStats();

        uint64_t deltaWifi = (currentNet.wifiInBytes + currentNet.wifiOutBytes) - (prevStats.wifiInBytes + prevStats.wifiOutBytes);
        uint64_t deltaCell = (currentNet.cellInBytes + currentNet.cellOutBytes) - (prevStats.cellInBytes + prevStats.cellOutBytes);

        double wifiRate = (double)deltaWifi / elapsed;
        double cellRate = (double)deltaCell / elapsed;

        // Single fixed format: CPU: % | GPU: % | Net: KB/s or MB/s (whichever interface is moving data).
        NSString *netText = [NSString stringWithFormat:@"Net: %@", FormatDataRate(MAX(wifiRate, cellRate))];

        NSString *displayText = nil;
        if (gpu >= 0.0f) {
            displayText = [NSString stringWithFormat:@"CPU: %.0f%% | GPU: %.0f%% | %@", cpu, gpu, netText];
        } else {
            displayText = [NSString stringWithFormat:@"CPU: %.0f%% | GPU: -- | %@", cpu, netText];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self.lastNetStats = currentNet;
            self.lastPollTimestamp = now;
            self.titleLabel.text = displayText;
            self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

            CGSize fit = [self.titleLabel sizeThatFits:CGSizeMake(360.0f, 20.0f)];
            CGFloat targetWidth = MAX(110.0f, MIN(360.0f, fit.width + 26.0f));

            CGRect f = self.frame;
            f.size.width = targetWidth;
            f.size.height = 20.0f;
            self.frame = f;
            self.titleLabel.frame = CGRectMake(17.0f, 0.0f, targetWidth - 23.0f, 20.0f);
        });
    });
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (self.isDimmed) {
        [UIView animateWithDuration:0.25 animations:^{
            self.alpha = 1.0f;
        }];
        self.isDimmed = NO;
        return;
    }
    // Badge format is fixed (CPU% | GPU% | Net); tap just gives a light confirmation + refresh.
    UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [feedback impactOccurred];
    [self refreshMetrics];
}

- (void)handleLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.isDimmed = !self.isDimmed;
        UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [feedback impactOccurred];
        [UIView animateWithDuration:0.25 animations:^{
            self.alpha = self.isDimmed ? 0.25f : 1.0f;
        }];
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *superview = self.superview;
    if (!superview) return;

    CGPoint translation = [pan translationInView:superview];
    CGPoint newCenter = CGPointMake(self.center.x + translation.x, self.center.y + translation.y);

    CGFloat halfW = self.bounds.size.width / 2.0f;
    CGFloat halfH = self.bounds.size.height / 2.0f;
    newCenter.x = MAX(halfW + 6.0f, MIN(superview.bounds.size.width - halfW - 6.0f, newCenter.x));
    newCenter.y = MAX(halfH + 30.0f, MIN(superview.bounds.size.height - halfH - 30.0f, newCenter.y));

    self.center = newCenter;
    [pan setTranslation:CGPointZero inView:superview];
}

@end

@interface InstagramReverbHUDManager ()
@property (nonatomic, strong) InstagramPerfHUDPill *perfPill;
@property (nonatomic, strong) InstagramDash1440pPill *dashPill;
@property (nonatomic, strong) InstagramReverbOverlayContainerView *overlayContainer;
@property (nonatomic, strong) InstagramReverbFloatingButton *floatingButton;
@property (nonatomic, strong) InstagramReverbVolumeBar *volumeBar;
@property (nonatomic, strong) InstagramReverbHUDView *hudView;
@property (nonatomic, assign) BOOL isHUDVisible;
@end

@implementation InstagramReverbHUDManager

+ (instancetype)sharedManager {
    static InstagramReverbHUDManager *sShared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sShared = [[InstagramReverbHUDManager alloc] init];
    });
    return sShared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _isHUDVisible = NO;
    }
    return self;
}

- (UIWindowScene *)findActiveWindowScene {
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive &&
                [scene isKindOfClass:[UIWindowScene class]]) {
                return (UIWindowScene *)scene;
            }
        }
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                return (UIWindowScene *)scene;
            }
        }
    }
    return nil;
}

- (UIWindow *)findHostKeyWindowInScene:(UIWindowScene *)scene {
    NSArray<UIWindow *> *windows = nil;
    if (@available(iOS 13.0, *)) {
        if (scene) windows = scene.windows;
    }
    if (!windows) {
        windows = [UIApplication sharedApplication].windows;
    }
    UIWindow *fallback = nil;
    for (UIWindow *w in windows) {
        if (w.hidden || w.alpha <= 0.01f) continue;
        if (w.windowLevel != UIWindowLevelNormal) continue;
        if (w.bounds.size.width < 200.0f || w.bounds.size.height < 200.0f) continue;
        NSString *cls = NSStringFromClass([w class]);
        if ([cls containsString:@"Keyboard"] || [cls containsString:@"TextEffects"] || [cls containsString:@"StatusBar"]) {
            continue;
        }
        if (w.isKeyWindow) return w;
        if (!fallback) fallback = w;
    }
    return fallback;
}

- (void)startOverlay {
    if ([NSThread isMainThread]) {
        [self ensureOverlayOnMain];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self ensureOverlayOnMain];
        });
    }
}

- (void)ensureOverlayOnMain {
    UIWindowScene *scene = [self findActiveWindowScene];
    CGRect screenBounds = [UIScreen mainScreen].bounds;

    if (@available(iOS 13.0, *)) {
        if (!scene) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self ensureOverlayOnMain];
            });
            return;
        }
    }

    UIWindow *hostWindow = [self findHostKeyWindowInScene:scene];
    if (!hostWindow) {
        static int sHostRetries = 0;
        if (sHostRetries++ < 20) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self ensureOverlayOnMain];
            });
        }
        return;
    }

    CGRect hostBounds = (hostWindow.bounds.size.width > 100.0f) ? hostWindow.bounds : screenBounds;
    if (!self.overlayContainer) {
        self.overlayContainer = [[InstagramReverbOverlayContainerView alloc] initWithFrame:hostBounds];
        self.overlayContainer.backgroundColor = [UIColor clearColor];
        self.overlayContainer.opaque = NO;
        self.overlayContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    } else if (!CGRectEqualToRect(self.overlayContainer.frame, hostBounds)) {
        self.overlayContainer.frame = hostBounds;
    }

    if (self.overlayContainer.superview != hostWindow) {
        [hostWindow addSubview:self.overlayContainer];
    }
    [hostWindow bringSubviewToFront:self.overlayContainer];

    UIView *container = self.overlayContainer;
    if (!container) return;

        if (!self.floatingButton) {
            CGFloat btnSize = 44.0f;
            CGFloat x = container.bounds.size.width - btnSize - 12.0f;
            CGFloat y = container.bounds.size.height - btnSize - 110.0f; // Above bottom tab bar
            self.floatingButton = [[InstagramReverbFloatingButton alloc] initWithFrame:CGRectMake(x, y, btnSize, btnSize)];

            __weak typeof(self) weakSelf = self;
            self.floatingButton.tapHandler = ^{
                [weakSelf toggleHUD];
            };
        }

        if (!self.floatingButton.superview) {
            [container addSubview:self.floatingButton];
            [container bringSubviewToFront:self.floatingButton];
        }

        // Separate Thin Vertical 70x20px Draggable System Volume Bar (Default Right-Hand Edge Position)
        // Disabled per request — volume slider commented out so it never appears. self.volumeBar stays nil;
        // the remaining [self.volumeBar revealAndResetTimer] calls are no-ops on nil (safe).
        // if (!self.volumeBar) {
        //     CGFloat barW = 20.0f;
        //     CGFloat barH = 70.0f;
        //     CGFloat initialX = container.bounds.size.width - barW - 14.0f;
        //     CGFloat initialY = 280.0f;
        //     self.volumeBar = [[InstagramReverbVolumeBar alloc] initWithFrame:CGRectMake(initialX, initialY, barW, barH)];
        //     [container addSubview:self.volumeBar];
        //     [self.volumeBar updateFillForVolume:[self.volumeBar currentSystemVolume]];
        //     [self.volumeBar revealAndResetTimer];
        // } else if (!self.volumeBar.superview) {
        //     [container addSubview:self.volumeBar];
        //     [self.volumeBar revealAndResetTimer];
        // }

        // Floating 1440p DASH Quality Pill in top-right
        CGFloat containerW = (container.bounds.size.width > 100.0f) ? container.bounds.size.width : screenBounds.size.width;
        CGFloat safeTop = hostWindow.safeAreaInsets.top;
        if (safeTop < 20.0f) safeTop = container.safeAreaInsets.top;
        CGFloat dashY = MAX(72.0f, safeTop + 10.0f);
        if (!self.dashPill) {
            CGFloat pillW = 130.0f;
            CGFloat pillH = 20.0f;
            CGFloat initialX = containerW - pillW - 12.0f;
            self.dashPill = [[InstagramDash1440pPill alloc] initWithFrame:CGRectMake(initialX, dashY, pillW, pillH)];
            self.dashPill.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
            [container addSubview:self.dashPill];
        } else if (!self.dashPill.superview) {
            [container addSubview:self.dashPill];
        }
        self.dashPill.hidden = NO;
        [self.dashPill updateAppearance];
        CGRect df = self.dashPill.frame;
        if (df.origin.y < dashY) df.origin.y = dashY;
        CGFloat maxDashX = MAX(6.0f, containerW - df.size.width - 12.0f);
        if (df.origin.x < 6.0f || df.origin.x > maxDashX) df.origin.x = maxDashX;
        self.dashPill.frame = df;
        [container bringSubviewToFront:self.dashPill];

        // Floating Performance Telemetry Pill right underneath dashPill
        if (!self.perfPill) {
            CGFloat perfW = 160.0f;
            CGFloat perfH = 20.0f;
            CGFloat initialX = containerW - perfW - 12.0f;
            CGFloat initialY = dashY + 24.0f;
            self.perfPill = [[InstagramPerfHUDPill alloc] initWithFrame:CGRectMake(initialX, initialY, perfW, perfH)];
            [container addSubview:self.perfPill];
        } else if (!self.perfPill.superview) {
            [container addSubview:self.perfPill];
        }

        // Apply the saved "badges hidden" preference to the perf badge (stops 2s polling when hidden → battery).
        // Keep the DASH format/repId pill visible so 1440p/1080p enforcement can be verified at a glance.
        BOOL badgesHidden = [[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_badgesHidden"];
        static BOOL sColdStart = YES;
        if (sColdStart && badgesHidden) {
            // Cold start with perf badge off: flash the perf badge for 10s so the user can confirm the tweak is
            // live, then hide. Only on cold start — warm foregrounds keep it hidden. Doesn't change the pref.
            self.perfPill.hidden = NO;
            [self.perfPill startPolling];
            [self.perfPill refreshMetrics];
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if ([[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_badgesHidden"]) {
                    weakSelf.perfPill.hidden = YES;
                    [weakSelf.perfPill stopPolling];
                }
            });
        } else {
            self.perfPill.hidden = badgesHidden;
            if (badgesHidden) [self.perfPill stopPolling];
        }
        sColdStart = NO;
}

- (void)toggleHUD {
    [self.volumeBar revealAndResetTimer];
    if (self.isHUDVisible) {
        [self hideHUD];
    } else {
        [self showHUD];
    }
}

- (BOOL)toggleBadges {
    BOOL hidden = ![[NSUserDefaults standardUserDefaults] boolForKey:@"InstagramReverb_badgesHidden"];
    [[NSUserDefaults standardUserDefaults] setBool:hidden forKey:@"InstagramReverb_badgesHidden"];
    self.dashPill.hidden = hidden;
    self.perfPill.hidden = hidden;
    if (hidden) {
        [self.perfPill stopPolling];        // also stops the 2s CPU/GPU/net sampling → saves battery
    } else {
        [self.dashPill updateAppearance];
        [self.perfPill startPolling];
        [self.perfPill refreshMetrics];
    }
    return hidden;
}

- (void)showHUD {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.isHUDVisible) return;
        [self ensureOverlayOnMain];

        [self.volumeBar revealAndResetTimer];

        UIView *container = self.overlayContainer;
        if (!container) return;
        if (container.superview) {
            [container.superview bringSubviewToFront:container];
        }

        CGRect winBounds = container.bounds;

        // Compact Mini-Widget Layout:
        // Narrower width (165pt) & snug height (160pt) — action buttons flush to bottom, no dead gap.
        CGFloat screenW = winBounds.size.width;
        CGFloat screenH = winBounds.size.height;
        CGFloat rightMargin = 10.0f;
        CGFloat hudW = 165.0f;
        CGFloat hudH = 160.0f;
        CGFloat hudX = screenW - hudW - rightMargin; // Right-hand corner docked
        CGFloat hudY = screenH - hudH - 100.0f;      // Bottom thumb sweep zone above tab bar

        if (!self.hudView) {
            self.hudView = [[InstagramReverbHUDView alloc] initWithFrame:CGRectMake(hudX, hudY, hudW, hudH)];
            __weak typeof(self) weakSelf = self;
            self.hudView.closeHandler = ^{
                [weakSelf hideHUD];
            };
        } else {
            self.hudView.frame = CGRectMake(hudX, hudY, hudW, hudH);
            [self.hudView refreshValues];
        }

        // Add ONLY the HUD view to container. NO full-screen dim background view is added,
        // ensuring touches outside the HUD pass through completely to Instagram beneath.
        [container addSubview:self.hudView];
        [container bringSubviewToFront:self.hudView];

        // Smooth spring animation
        self.hudView.alpha = 0.0f;
        self.hudView.transform = CGAffineTransformMakeScale(0.85f, 0.85f);
        self.isHUDVisible = YES;

        [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.85f initialSpringVelocity:0.5f options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.hudView.alpha = 1.0f;
            self.hudView.transform = CGAffineTransformIdentity;
        } completion:nil];
    });
}

- (void)hideHUD {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.isHUDVisible) return;
        self.isHUDVisible = NO;

        [UIView animateWithDuration:0.2 animations:^{
            self.hudView.alpha = 0.0f;
            self.hudView.transform = CGAffineTransformMakeScale(0.85f, 0.85f);
        } completion:^(BOOL finished) {
            [self.hudView removeFromSuperview];
        }];
    });
}

@end

// ============================================================================
// Auto-Register UI Overlay on App Launch
// ============================================================================
__attribute__((constructor))
static void InstagramReverbUIInit(void) {
    // Badges hidden by default (clean UI); Stories-Max on by default. Explicit toggles persist and override.
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{@"InstagramReverb_badgesHidden": @YES,
                                                              @"InstagramReverb_storiesMax": @YES}];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                   usingBlock:^(NSNotification * _Nonnull note) {
        [[InstagramReverbHUDManager sharedManager] startOverlay];
        InstagramCacheCleaner_StartAutonomousMaintenance();
    }];
    if (@available(iOS 13.0, *)) {
        [[NSNotificationCenter defaultCenter] addObserverForName:UISceneDidActivateNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                       usingBlock:^(NSNotification * _Nonnull note) {
            [[InstagramReverbHUDManager sharedManager] startOverlay];
        }];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[InstagramReverbHUDManager sharedManager] startOverlay];
    });
}
