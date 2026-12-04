// InstagramHighResImages.h
// Source-resolution images: returns the LARGEST image URL the app already holds per photo
// (IGPhoto._originalImageVersions / _processedImageVersions). Built as a SEPARATE dylib
// (InstagramHighResImages.dylib) so it can be injected/removed independently of the main tweak.
// Runtime strategy knob persisted in NSUserDefaults key "InstagramHighResImages_mode":
//   0 = Off, 1 = Max (largest of both), 2 = Orig (originalImageVersions), 3 = Proc (processedImageVersions).

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

BOOL InstagramHighResImages_IsEnabled(void);            // mode != 0
void InstagramHighResImages_SetEnabled(BOOL enabled);   // legacy: Off/Max
int  InstagramHighResImages_GetMode(void);
void InstagramHighResImages_SetMode(int mode);
int  InstagramHighResImages_CycleMode(void);            // Off → Max → Orig → Proc → Off
NSString *InstagramHighResImages_GetModeName(int mode);

// Short counter line for the stats/log readout.
NSString *InstagramHighResImages_GetStatsString(void);

#ifdef __cplusplus
}
#endif
