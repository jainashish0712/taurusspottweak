#pragma once
#import <stdbool.h>
#import <stddef.h>
#import <stdint.h>
#import "SGDSPFilters.h"

#ifdef __cplusplus
extern "C" {
#endif

// A band of the reverb's Decay Rate EQ or Post EQ.
typedef enum {
    SGDSPBandBell, SGDSPBandLowShelf, SGDSPBandHighShelf,
    SGDSPBandNotch,                    // Decay Rate EQ only
    SGDSPBandLowCut, SGDSPBandHighCut, // Post EQ only, 12 dB/octave
    SGDSPBandShapeCount
} SGDSPBandShape;

enum { SGDSPReverbMaxBands = 6 };

typedef struct {
    int shape;          // SGDSPBandShape
    double frequency;   // Hz, 20 ... 20000
    double value;       // Decay Rate EQ: % of the decay, 25 ... 400; Post EQ: dB, -30 ... +30. Unused by notch and cuts.
    double q;           // 0.1 ... 10
    bool enabled;
} SGDSPReverbBand;

// The reverb's controls, in the units the settings store them in (AudioEffects.h), after FabFilter Pro-R's. The
// sound is Geode's engine (vendor/audio/geode, SGDSPReverb.mm), a clean-room reverb after Pro-R, not Pro-R itself.
typedef struct {
    double space;       // s, 0.3 ... 8: the room (Geode's 14, steplessly) and its natural decay
    double decayRate;   // %, 25 ... 400 of Space's decay
    double brightness;  // %, -100 dark ... +100 bright: high frequency absorption
    double character;   // %, 0 ... 100: modulation, early reflections and late echoes, chorus-like past 50
    double distance;    // %, 0 close ... 100 far: brighter, plainer early reflections up close, a slower build-up far
    double width;       // %, 0 mono ... 100 ... 120 the side raised
    double amount;      // %, 0 ... 100 wet mix
    int style;          // 0 Modern, 1 Vintage, 2 Plate
    double thickness;   // %, 0 ... 100: density and saturation
    double predelay;    // ms, 0 ... 500
    double ducking;     // %, 0 ... 100: the reverb steps back while the dry sound plays (parked 2026-12-15: fixed 0)
    double boost;       // dB, 0 ... 12: the reverb alone made louder (since 2026-12-15, in Ducking's place)
    bool autoGate;      // the reverb is cut when the dry sound stops
    double gateHold;    // ms, 0 ... 2000, how long the gate waits
    bool freeze;        // the reverb holds what it has, for good, and takes no more
    int decayBandCount, postBandCount;
    SGDSPReverbBand decayBands[SGDSPReverbMaxBands], postBands[SGDSPReverbMaxBands];
} SGDSPReverbParams;

typedef void (*SGDSPRun)(void *state, float *left, float *right, uint32_t frames);
typedef void (*SGDSPFree)(void *state);

// Every Run takes up to this many frames.
enum { kSGDSPEffectMaxFrames = 1024 };

typedef struct SGDSPBass SGDSPBass;
SGDSPBass *SGDSPBassCreate(double rate, double maxGainDB);
void SGDSPBassSet(SGDSPBass *bass, double maxGainDB);
void SGDSPBassRun(void *bass, float *left, float *right, uint32_t frames);

typedef struct SGDSPEqualizer SGDSPEqualizer;
// `bands` from SGDSPDesignEqualizer.
SGDSPEqualizer *SGDSPEqualizerCreate(const SGBiquad bands[15]);
void SGDSPEqualizerSet(SGDSPEqualizer *equalizer, const SGBiquad bands[15]);
void SGDSPEqualizerRun(void *equalizer, float *left, float *right, uint32_t frames);

// A cascade of biquads on both channels (ViPER DDC's filters); takes `sections`, which Free frees.
typedef struct SGDSPCascade SGDSPCascade;
SGDSPCascade *SGDSPCascadeCreate(SGBiquad *sections, int count);
void SGDSPCascadeRun(void *cascade, float *left, float *right, uint32_t frames);
void SGDSPCascadeFree(void *cascade);

// Mid and side, the side scaled by level / 50 (50 leaves it as it is); widening leaves the side's lows alone.
typedef struct SGDSPWide SGDSPWide;
SGDSPWide *SGDSPWideCreate(double rate, double levelPercent);
void SGDSPWideSet(SGDSPWide *wide, double levelPercent);
void SGDSPWideRun(void *wide, float *left, float *right, uint32_t frames);

typedef struct SGDSPCompander SGDSPCompander;
SGDSPCompander *SGDSPCompanderCreate(double rate, double timeConstant, const double frequencies[7], const double gains[7]);
void SGDSPCompanderSet(SGDSPCompander *compander, double timeConstant, const double gains[7]);
void SGDSPCompanderRun(void *compander, float *left, float *right, uint32_t frames);

// An asymmetric soft clip at twice the rate: even harmonics first, the level kept for quiet sounds.
typedef struct SGDSPTube SGDSPTube;
SGDSPTube *SGDSPTubeCreate(double rate, double driveDB);
void SGDSPTubeSet(SGDSPTube *tube, double driveDB);
void SGDSPTubeRun(void *tube, float *left, float *right, uint32_t frames);

// preset: SGDSPCrossfeedPresetCount of them, lightest first.
enum { SGDSPCrossfeedPresetCount = 3 };
typedef struct SGDSPCrossfeed SGDSPCrossfeed;
SGDSPCrossfeed *SGDSPCrossfeedCreate(double rate, int preset);
void SGDSPCrossfeedSet(SGDSPCrossfeed *crossfeed, int preset);
void SGDSPCrossfeedRun(void *crossfeed, float *left, float *right, uint32_t frames);

typedef struct SGDSPReverb SGDSPReverb;
SGDSPReverb *SGDSPReverbCreate(double rate, SGDSPReverbParams params);
void SGDSPReverbSet(SGDSPReverb *reverb, SGDSPReverbParams params);
void SGDSPReverbRun(void *reverb, float *left, float *right, uint32_t frames);
void SGDSPReverbFree(void *reverb);
// A band's filter at `gainDB` (bells and shelves; notch and cuts take none), as the reverb runs it.
SGBiquad SGDSPReverbBandFilter(const SGDSPReverbBand *band, double rate, double gainDB);

typedef struct SGDSPLiveprog SGDSPLiveprog;
SGDSPLiveprog *SGDSPLiveprogCreate(const char *script, const char *scriptName, double rate, char *error, size_t errorSize);
void SGDSPLiveprogRun(void *liveprog, float *left, float *right, uint32_t frames);
void SGDSPLiveprogFree(void *liveprog);
void SGDSPLiveprogSetSlider(SGDSPLiveprog *liveprog, int index, double value);

#ifdef __cplusplus
}
#endif
