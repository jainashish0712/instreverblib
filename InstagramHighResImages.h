// InstagramHighResImages.h
// "Images: Max" mode — makes the app fetch the largest image variant (posts, grid thumbnails,
// video covers) and download the whole progressive JPEG, like instagram.com does.
// Default: OFF (stock Instagram image behaviour). Persisted in NSUserDefaults.

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

BOOL InstagramHighResImages_IsEnabled(void);
void InstagramHighResImages_SetEnabled(BOOL enabled);

// Short counter line for the HUD stats readout, e.g. "img MAX sf=12 w=40 sz=3 scan=88".
NSString *InstagramHighResImages_GetStatsString(void);

#ifdef __cplusplus
}
#endif
