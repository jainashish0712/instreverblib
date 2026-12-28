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

@end

NS_ASSUME_NONNULL_END
