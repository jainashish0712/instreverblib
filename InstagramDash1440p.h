// InstagramDash1440p.h
// Ultra High-Definition (1440p / 2K) VP9 DASH Video Streaming Engine for Instagram
// Supports active on-screen Reel playback and off-screen background feed prefetching

#ifndef InstagramDash1440p_h
#define InstagramDash1440p_h

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef NS_ENUM(NSInteger, InstagramDash1440pMode) {
    InstagramDash1440pMode_MaxResolution = 0,      // Mode 1: 1440p/1080p (no 720p) on Wi-Fi and cellular alike (no limits)
    InstagramDash1440pMode_CellularSpoof1080p = 1, // Mode 2: Cellular spoofed to Wi-Fi for 1080p
    InstagramDash1440pMode_CellularLowStart = 2,   // Mode 3: LOCK lowest rep on all networks (data saver; opposite of Max). Legacy enum name.
    InstagramDash1440pMode_Disabled = 3,           // Mode 4: Disabled (strictly native Instagram default everywhere)
    InstagramDash1440pMode_CellularABR1080 = 4,    // Mode 5: Instagram's own ABR capped at 1080 (cellular LTE). Set by the auto-fallback dylib, not the manual HUD cycle.
    InstagramDash1440pMode_Cellular1440p = 5       // Mode 6: Cellular 1440p (1440p active & preload, brief 10s 1080p stall backup)
};

// Master initialization
void InstagramDash1440p_Init(void);

// Mode control & cycling
InstagramDash1440pMode InstagramDash1440p_GetMode(void);
void InstagramDash1440p_SetMode(InstagramDash1440pMode mode);
InstagramDash1440pMode InstagramDash1440p_CycleMode(void);
NSString *InstagramDash1440p_GetModeName(InstagramDash1440pMode mode);

// Toggles & state (Legacy compatibility)
BOOL InstagramDash1440p_IsEnabled(void);
void InstagramDash1440p_SetEnabled(BOOL enabled);
BOOL InstagramDash1440p_ToggleEnabled(void);

// Real-time telemetry
BOOL InstagramDash1440p_IsActual1440p(void);
NSString *InstagramDash1440p_GetCurrentQuality(void);
NSString *InstagramDash1440p_GetCurrentResolution(void);
NSString *InstagramDash1440p_GetCurrentRepresentationId(void);
NSString *InstagramDash1440p_GetLogFilePath(void);

// [PROF] TEMPORARY — live CPU-profiling summary for the HUD; remove with the instrumentation.
NSString *InstagramDash1440p_GetProfSummary(void);

// [STORY] live progressive-HD counts for the HUD Stories button (no file pull): prog = HD-gate queries,
// forced = times HD was forced. Lets the user confirm Stories HD is actually firing.
void InstagramDash1440p_GetStoryCounts(long long *prog, long long *forced);

// Notification posted when active stream quality or representation ID changes
extern NSString * const kInstagramDash1440pStateDidChangeNotification;

#ifdef __cplusplus
}
#endif

#endif /* InstagramDash1440p_h */
