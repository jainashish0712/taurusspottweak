#import <Foundation/Foundation.h>
#import "SGDSPEffects.h"

#pragma mark - keys

// The master switch, off until asked for. Off, Spotify's sound is left exactly as it was.
#define SGKeyDSP                        @"spotifyglass.dsp"

// Output control, applied while the master switch is on.
#define SGKeyDSPPostGain                @"spotifyglass.dsp.postGain"            // dB
#define SGKeyDSPLimiterThreshold        @"spotifyglass.dsp.limiterThreshold"    // dB
#define SGKeyDSPLimiterRelease          @"spotifyglass.dsp.limiterRelease"      // ms

#define SGKeyDSPCompander               @"spotifyglass.dsp.compander"
#define SGKeyDSPCompanderTime           @"spotifyglass.dsp.compander.time"      // s, the release
#define SGKeyDSPCompanderGains          @"spotifyglass.dsp.compander.gains"

#define SGKeyDSPBass                    @"spotifyglass.dsp.bass"
#define SGKeyDSPBassGain                @"spotifyglass.dsp.bass.gain"           // dB, the most it lifts

#define SGKeyDSPEqualizer               @"spotifyglass.dsp.eq"
// Fifteen gains in dB, "g;g;...;g", at SGDSPEqualizerFrequencies, each within SGDSPEqualizerGainLimit.
#define SGKeyDSPEqualizerGains          @"spotifyglass.dsp.eq.gains"

// The Graphic EQ, in AutoEq's GraphicEQ format: "GraphicEQ: 20 -1.2; 21 -1.1; ...".
#define SGKeyDSPGraphicEq               @"spotifyglass.dsp.geq"
#define SGKeyDSPGraphicEqNodes          @"spotifyglass.dsp.geq.nodes"

#define SGKeyDSPConvolver               @"spotifyglass.dsp.convolver"
#define SGKeyDSPConvolverFile           @"spotifyglass.dsp.convolver.file"
#define SGKeyDSPConvolverMode           @"spotifyglass.dsp.convolver.mode"      // SGDSPConvolverModeNames index

#define SGKeyDSPDDC                     @"spotifyglass.dsp.ddc"
#define SGKeyDSPDDCFile                 @"spotifyglass.dsp.ddc.file"

#define SGKeyDSPLiveprog                @"spotifyglass.dsp.liveprog"
#define SGKeyDSPLiveprogFile            @"spotifyglass.dsp.liveprog.file"
#define SGKeyDSPLiveprogSliderPrefix    @"spotifyglass.dsp.liveprog.slider"

#define SGKeyDSPReverb                  @"spotifyglass.dsp.reverb"
// Older builds only, read once to carry their settings over (AudioEffectsSettings.m): the room or Custom preset
// picked, and the Custom presets' stored copies (<prefix>.<index>.<key>).
#define SGKeyDSPReverbPreset            @"spotifyglass.dsp.reverb.preset"
#define SGKeyDSPReverbAmount            @"spotifyglass.dsp.reverb.amount"       // percent wet mix
#define SGKeyDSPReverbSpace             @"spotifyglass.dsp.reverb.space"        // s, 0.3 ... 8, room & base decay
#define SGKeyDSPReverbDecayRate         @"spotifyglass.dsp.reverb.decay"        // percent of Space decay, 25 ... 400
#define SGKeyDSPReverbBrightness        @"spotifyglass.dsp.reverb.brightness"   // percent, high frequency absorption
#define SGKeyDSPReverbCharacter         @"spotifyglass.dsp.reverb.character"    // percent, modulation & echoes
#define SGKeyDSPReverbDistance          @"spotifyglass.dsp.reverb.distance"     // percent, source distance & predelay
#define SGKeyDSPReverbWidth             @"spotifyglass.dsp.reverb.width"        // percent, stereo width of the wet sound
// Pro-R 2's other controls, as Geode has them:
#define SGKeyDSPReverbStyle             @"spotifyglass.dsp.reverb.style"        // SGDSPReverbStyleNames index
#define SGKeyDSPReverbThickness         @"spotifyglass.dsp.reverb.thickness"    // percent, density and saturation
#define SGKeyDSPReverbPredelay          @"spotifyglass.dsp.reverb.predelay"     // ms, 0 ... 500
#define SGKeyDSPReverbDucking           @"spotifyglass.dsp.reverb.ducking"      // percent, the reverb steps back (parked 2026-12-15)
#define SGKeyDSPReverbBoost             @"spotifyglass.dsp.reverb.boost"        // dB, 0 ... 12: reverb alone louder; ours, not Pro-R's
#define SGKeyDSPReverbAutoGate          @"spotifyglass.dsp.reverb.gate"         // 0 off, 1 on: cut when the music stops
#define SGKeyDSPReverbGateHold          @"spotifyglass.dsp.reverb.gatehold"     // ms, 0 ... 2000
#define SGKeyDSPReverbFreeze            @"spotifyglass.dsp.reverb.freeze"       // 0 off, 1 on; not kept with presets
// The Decay Rate EQ and the Post EQ: up to six bands each, as "shape,frequency,value,q,on" joined by ";"
// (SGDSPReverbBand; SGDSPReverbBands reads them).
#define SGKeyDSPReverbDecayEQ           @"spotifyglass.dsp.reverb.decayeq"
#define SGKeyDSPReverbPostEQ            @"spotifyglass.dsp.reverb.posteq"
// Lock Mix: Mix stays as it is when a preset loads. Not under "spotifyglass.dsp.", so no preset carries it.
#define SGKeyDSPReverbMixLock           @"spotifyglass.dspui.reverbMixLock"
#define SGKeyDSPReverbCustomPrefix      @"spotifyglass.dsp.reverb.custom"

#define SGKeyDSPStereoWide              @"spotifyglass.dsp.wide"
#define SGKeyDSPStereoWideLevel         @"spotifyglass.dsp.wide.level"          // percent, 50 leaving the width as it is

#define SGKeyDSPCrossfeed               @"spotifyglass.dsp.crossfeed"
#define SGKeyDSPCrossfeedMode           @"spotifyglass.dsp.crossfeed.mode"      // SGDSPCrossfeedModeNames index

#define SGKeyDSPTube                    @"spotifyglass.dsp.tube"
#define SGKeyDSPTubeDrive               @"spotifyglass.dsp.tube.drive"          // dB

#pragma mark - values

// A number setting's bounds, the value it has until set, and the step a slider moves it by.
typedef struct {
    double min, max, fallback, step;
} SGDSPRange;

SGDSPRange SGDSPRangeFor(NSString *key);
void SGDSPRegisterRange(NSString *key, SGDSPRange range);

@interface SGDSPLiveprogSlider : NSObject
@property (nonatomic) NSInteger index;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *alias;
@property (nonatomic, copy) NSString *label;
@property (nonatomic) double defaultValue;
@property (nonatomic) double minValue;
@property (nonatomic) double maxValue;
@property (nonatomic) double step;
@property (nonatomic, copy) NSArray<NSString *> *options;
@property (nonatomic, copy) NSString *key;
@end

NSArray<SGDSPLiveprogSlider *> *SGDSPLiveprogParseSliders(NSString *scriptName, const char *script);
NSArray<SGDSPLiveprogSlider *> *SGDSPLiveprogCurrentSliders(void);
void SGDSPSetLiveprogSlider(int index, double value);

// Switches, numbers (clamped to their range) and strings. Setting one applies it.
BOOL SGDSPSwitch(NSString *key);
void SGDSPSetSwitch(NSString *key, BOOL on);
double SGDSPNumber(NSString *key);
void SGDSPSetNumber(NSString *key, double value);
void SGDSPSetReverbAmount(double amount);
// A Decay Rate EQ or Post EQ key's bands, at most SGDSPReverbMaxBands; and storing them (applies them).
int SGDSPReverbBands(NSString *key, SGDSPReverbBand bands[SGDSPReverbMaxBands]);
void SGDSPSetReverbBands(NSString *key, const SGDSPReverbBand *bands, int count);
BOOL SGDSPReverbMixLocked(void);
// What a reverb preset of the user's holds: every reverb setting but Freeze.
NSArray<NSString *> *SGDSPReverbPresetKeys(void);
void SGDSPSetReverbMixLocked(BOOL locked);
// An old room index (of nine) and amount (percent of the room's mix) as today's reverb values, or nil without an
// amount. For settings and saved presets from builds with the nine rooms.
NSDictionary<NSString *, NSNumber *> *SGDSPReverbLegacyValues(id preset, id amount);
NSString *SGDSPString(NSString *key);
void SGDSPSetString(NSString *key, NSString *value);

// The equalizer's and the compander's gains as numbers (15 and 7 of them), from and to their keys.
NSArray<NSNumber *> *SGDSPGains(NSString *key);
void SGDSPSetGains(NSString *key, NSArray<NSNumber *> *gains);

// Every key above back to its value until set; the master switch stays as it is.
void SGDSPResetAll(void);

#pragma mark - the lists the choices pick from

extern const double SGDSPEqualizerFrequencies[15];     // Hz, 25 ... 16000
extern const double SGDSPEqualizerGainLimit;           // ±12 dB
extern const double SGDSPCompanderFrequencies[7];      // Hz, 95 ... 7500
extern const double SGDSPCompanderGainLimit;           // ±1.2

NSArray<NSString *> *SGDSPConvolverModeNames(void);
NSArray<NSString *> *SGDSPCrossfeedModeNames(void);
NSArray<NSString *> *SGDSPReverbStyleNames(void);   // Modern, Vintage, Plate
NSArray<NSString *> *SGDSPOffOnNames(void);         // Off, On: the switches a card row picks
// The equalizer's presets, names and their 15 gains.
NSArray<NSString *> *SGDSPEqualizerPresetNames(void);
NSArray<NSNumber *> *SGDSPEqualizerPreset(NSInteger index);

#pragma mark - file libraries

typedef NS_ENUM(NSInteger, SGDSPFileKind) {
    SGDSPFileImpulseResponse,   // the convolver's: .wav .flac .irs (a WAV by another name)
    SGDSPFileDDC,               // ViPER DDC's .vdc
    SGDSPFileLiveprog,          // Liveprog's .eel
};

// Documents/spoti.pw/Audio effects/<Convolver|DDC|Liveprog>, made on first use, empty until files are imported.
NSString *SGDSPLibraryDirectory(SGDSPFileKind kind);
NSArray<NSString *> *SGDSPLibraryFiles(SGDSPFileKind kind);   // names, sorted
NSArray<NSString *> *SGDSPFileExtensions(SGDSPFileKind kind); // lowercase, without the dot
NSString *SGDSPImportFile(SGDSPFileKind kind, NSURL *url, NSError **error);
BOOL SGDSPDeleteFile(SGDSPFileKind kind, NSString *name);

#pragma mark - what the engine is doing

// One line for the page: off, waiting for Spotify to play, or running (sample rate, load).
NSString *SGDSPStatus(void);
NSString *SGDSPError(NSString *switchKey);

void SGDSPEqualizerResponse(NSArray<NSNumber *> *gains, NSInteger count, double *frequencies, double *decibels);
// The compander's amounts drawn as a smooth curve, the same way.
void SGDSPCompanderResponse(NSArray<NSNumber *> *gains, NSInteger count, double *frequencies, double *values);
