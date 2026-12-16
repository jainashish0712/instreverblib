// InstagramHighResImagesB.h
// Source-resolution images: returns the LARGEST image URL the app already holds per photo
// (IGPhoto._originalImageVersions / _processedImageVersions). Built as a SEPARATE dylib
// (InstagramHighResImagesB.dylib) so it can be injected/removed independently of the main tweak.
// Runtime mode persisted in NSUserDefaults key "InstagramHighResImagesB_mode":
//   0 = Off, 1 = Auto (upgrade every full-screen photo), 2 = Manual (no auto-upgrade; a floating "HD" Fetch
//   button upgrades the on-screen photo on demand). Thumbnails/avatars are never upgraded (cache safety).

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

BOOL InstagramHighResImagesB_IsEnabled(void);            // mode != 0
void InstagramHighResImagesB_SetEnabled(BOOL enabled);   // legacy: Off/Max
int  InstagramHighResImagesB_GetMode(void);
void InstagramHighResImagesB_SetMode(int mode);
int  InstagramHighResImagesB_CycleMode(void);            // Off → Max → Orig → Proc → Off
NSString *InstagramHighResImagesB_GetModeName(int mode);

// Short counter line for the stats/log readout.
NSString *InstagramHighResImagesB_GetStatsString(void);

#ifdef __cplusplus
}
#endif
