// InstagramReverb.h - C API between the InstagramReverb audio engine (InstagramReverb.m) and its HUD (InstagramReverbUI.m).
// Cloned from YTReverb.h: every setter saves its value (EQ changes into the selected EQ preset); all of it is restored on the next launch.
#ifndef InstagramReverb_h
#define InstagramReverb_h

#import <Foundation/Foundation.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define INSTAGRAMREVERB_EQ_BANDS 16
#define INSTAGRAMREVERB_PRESETS 3

void InstagramReverb_SetEnabled(bool enabled);           // master switch (off = audio untouched)
bool InstagramReverb_IsEnabled(void);
void InstagramReverb_SetPitch(float semitones);          // -4 ... +4, tempo unchanged
float InstagramReverb_GetPitch(void);
void InstagramReverb_SetWetDry(float wet, float dry);    // 0 ... 1 each (the HUD always passes dry = 1 - wet)
float InstagramReverb_GetWet(void);
void InstagramReverb_SetRoomSize(float roomSize);        // 0.10 ... 0.98
float InstagramReverb_GetRoomSize(void);

// EQ: 16 peaking bands on the final mix. Default bands 25 Hz ... 16 kHz, all 0 dB (= audio untouched).
void InstagramReverb_SetEQGain(int band, float dB);      // -12 ... +12
float InstagramReverb_GetEQGain(int band);
void InstagramReverb_SetEQFreq(int band, float hz);      // clamped to InstagramReverb_GetEQFreqRange
float InstagramReverb_GetEQFreq(int band);
void InstagramReverb_GetEQFreqRange(int band, float *minHz, float *maxHz);  // between its neighbours (1/12 octave gap), 20 Hz ... 18 kHz
void InstagramReverb_FlatEQ(void);                       // every band of the selected EQ preset to 0 dB (frequencies kept)

// EQ presets: each keeps the 16 band frequencies and gains, and starts flat (= EQ off, the default).
// Selecting one loads it; later EQ changes save into it. Pitch, reverb and room are not part of a preset.
void InstagramReverb_SelectPreset(int index);            // 0 ... INSTAGRAMREVERB_PRESETS - 1
int InstagramReverb_GetPreset(void);
void InstagramReverb_ResetDefaults(void);                // pitch -0.4, wet 35%, room 0.65, processing on, and selects EQ
                                                         // preset 1 as saved (its bands are not changed)

// Kept for InstagramDash1440p.mm compatibility.
void InstagramReverb_GetDSPLoad(double *percentOfOneCore, double *totalMs, int *liveStreams);

#ifdef __cplusplus
}
#endif

#endif /* InstagramReverb_h */
