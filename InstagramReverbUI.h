// InstagramReverbUI.h
// Floating Draggable HUD & Control Overlay for InstagramReverb (cloned from YTReverbUI.m)

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface InstagramReverbHUDManager : NSObject

+ (instancetype)sharedManager;

- (void)startOverlay;
- (void)showHUD;
- (void)hideHUD;
- (void)toggleHUD;
- (BOOL)toggleBadges;

@end

void InstagramCacheCleaner_StartAutonomousMaintenance(void);
uint64_t InstagramCacheCleaner_PerformClean(NSTimeInterval minAgeSeconds);
void InstagramCacheCleaner_CheckpointSQLiteWAL(void);

NS_ASSUME_NONNULL_END
