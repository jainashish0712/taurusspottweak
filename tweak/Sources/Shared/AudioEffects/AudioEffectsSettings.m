#import <os/lock.h>
#import "Core/SGCore.h"
#import "AudioEffects.h"
#import "AudioEffectsApply.h"

const double SGDSPEqualizerFrequencies[15] = {25, 40, 63, 100, 160, 250, 400, 630, 1000, 1600, 2500, 4000, 6300, 10000, 16000};
const double SGDSPEqualizerGainLimit = 12;
const double SGDSPCompanderFrequencies[7] = {95, 200, 400, 800, 1600, 3400, 7500};
const double SGDSPCompanderGainLimit = 1;

#pragma mark - the keys

typedef struct {
    NSString *__unsafe_unretained key;
    SGDSPRange range;
} SGDSPNumberKey;

static const SGDSPNumberKey kNumbers[] = {
    {SGKeyDSPPostGain,          {-12, 12, 0, 0.5}},
    {SGKeyDSPLimiterThreshold,  {-24, 0, -0.3, 0.1}},
    {SGKeyDSPLimiterRelease,    {10, 500, 100, 5}},
    {SGKeyDSPCompanderTime,     {0.05, 0.5, 0.2, 0.01}},
    {SGKeyDSPBassGain,          {1, 15, 6, 0.5}},
    {SGKeyDSPConvolverMode,     {0, 2, 0, 1}},
    {SGKeyDSPReverbAmount,      {0, 100, 0, 1}},        // no reverb until asked for (the player menu's slider starts at 0)
    {SGKeyDSPReverbSpace,       {0.3, 8.0, 1.2, 0.1}},     // Geode's rooms' decays
    {SGKeyDSPReverbDecayRate,   {25, 400, 100, 1}},
    {SGKeyDSPReverbBrightness,  {-100, 100, 0, 1}},
    {SGKeyDSPReverbCharacter,   {0, 100, 20, 1}},
    {SGKeyDSPReverbDistance,    {0, 100, 20, 1}},
    {SGKeyDSPReverbWidth,       {0, 120, 100, 1}},
    {SGKeyDSPReverbStyle,       {0, 2, 0, 1}},       // Modern
    {SGKeyDSPReverbThickness,   {0, 100, 0, 1}},
    {SGKeyDSPReverbPredelay,    {0, 500, 0, 1}},
    {SGKeyDSPReverbDucking,     {0, 100, 0, 1}},     // parked 2026-12-15 (fixed 0 in AudioEffects.x); old settings still read
    {SGKeyDSPReverbBoost,       {0, 12, 0, 0.5}},    // dB on the reverb alone (2026-12-15); 0 adds nothing
    {SGKeyDSPReverbAutoGate,    {0, 1, 0, 1}},
    {SGKeyDSPReverbGateHold,    {0, 2000, 150, 10}},
    {SGKeyDSPReverbFreeze,      {0, 1, 0, 1}},
    {SGKeyDSPReverbMixLock,     {0, 1, 0, 1}},       // stored as a bool too (SGDSPReverbMixLocked)
    {SGKeyDSPStereoWideLevel,   {0, 100, 60, 1}},
    {SGKeyDSPCrossfeedMode,     {0, 2, 2, 1}},     // libbs2b's own default
    {SGKeyDSPTubeDrive,         {0, 18, 4, 0.5}},
};

static NSDictionary<NSString *, NSString *> *stringDefaults(void) {
    static NSDictionary<NSString *, NSString *> *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = @{
            SGKeyDSPCompanderGains: @"0;0;0;0;0;0;0",
            SGKeyDSPEqualizerGains: @"0;0;0;0;0;0;0;0;0;0;0;0;0;0;0",
            SGKeyDSPGraphicEqNodes: @"GraphicEQ: 0.0 0.0;",
            SGKeyDSPConvolverFile: @"",
            SGKeyDSPDDCFile: @"",
            SGKeyDSPLiveprogFile: @"",
            SGKeyDSPReverbDecayEQ: @"",
            SGKeyDSPReverbPostEQ: @"",
        };
    });
    return defaults;
}

// The switches of the effects, each the prefix of its own keys' names.
static NSArray<NSString *> *effectSwitches(void) {
    return @[SGKeyDSPCompander, SGKeyDSPBass, SGKeyDSPEqualizer, SGKeyDSPGraphicEq, SGKeyDSPConvolver, SGKeyDSPDDC,
             SGKeyDSPLiveprog, SGKeyDSPReverb, SGKeyDSPStereoWide, SGKeyDSPCrossfeed, SGKeyDSPTube];
}

NSString *SGDSPEffectOf(NSString *key) {
    for (NSString *effect in effectSwitches()) {
        if ([key isEqualToString:effect] || [key hasPrefix:[effect stringByAppendingString:@"."]]) return effect;
    }
    return SGKeyDSP;
}

static NSMutableDictionary<NSString *, NSValue *> *sg_dynamicRanges;
static os_unfair_lock sg_rangeLock = OS_UNFAIR_LOCK_INIT;

void SGDSPRegisterRange(NSString *key, SGDSPRange range) {
    if (!key) return;
    os_unfair_lock_lock(&sg_rangeLock);
    if (!sg_dynamicRanges) sg_dynamicRanges = [NSMutableDictionary new];
    sg_dynamicRanges[key] = [NSValue valueWithBytes:&range objCType:@encode(SGDSPRange)];
    os_unfair_lock_unlock(&sg_rangeLock);
}

SGDSPRange SGDSPRangeFor(NSString *key) {
    for (size_t i = 0; i < sizeof kNumbers / sizeof *kNumbers; i++) {
        if ([kNumbers[i].key isEqualToString:key]) return kNumbers[i].range;
    }
    if (key) {
        os_unfair_lock_lock(&sg_rangeLock);
        NSValue *val = sg_dynamicRanges[key];
        os_unfair_lock_unlock(&sg_rangeLock);
        if (val) {
            SGDSPRange r;
            [val getValue:&r];
            return r;
        }
    }
    return (SGDSPRange){0, 1, 0, 0};
}

#pragma mark - reading and writing

static NSUserDefaults *store(void) {
    return NSUserDefaults.standardUserDefaults;
}

BOOL SGDSPSwitch(NSString *key) {
    return SGHidden(key);
}

#pragma mark - the reverb's presets

// Not under "spotifyglass.dsp.", so saved presets (AudioEffectsPresets.m) never carry them.
static NSString *const kReverbMigratedKey = @"spotifyglass.migrated.dspReverb2";
static NSString *const kReverbCustomGoneKey = @"spotifyglass.migrated.dspReverbCustomGone";

static NSArray<NSString *> *reverbParamKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[SGKeyDSPReverbSpace, SGKeyDSPReverbDecayRate, SGKeyDSPReverbBrightness,
                 SGKeyDSPReverbCharacter, SGKeyDSPReverbDistance, SGKeyDSPReverbWidth, SGKeyDSPReverbAmount,
                 SGKeyDSPReverbStyle, SGKeyDSPReverbThickness, SGKeyDSPReverbPredelay, SGKeyDSPReverbDucking,
                 SGKeyDSPReverbAutoGate, SGKeyDSPReverbGateHold,
                 SGKeyDSPReverbBoost];   // since 2026-12-15; a preset saved before has none and leaves it as it is
    });
    return keys;
}

// The band lists, kept with a reverb preset like the numbers above.
static NSArray<NSString *> *reverbBandKeys(void) {
    return @[SGKeyDSPReverbDecayEQ, SGKeyDSPReverbPostEQ];
}

// The reverb used to be nine fixed rooms, its amount a percent of the room's own wet mix (Plate at 100 was 22 %
// wet). Amount is now the wet mix itself, so an old 100 would be all reverb and no music: an old room and amount
// become today's values, the amount scaled down to what was heard. Pure: no store calls.
NSDictionary<NSString *, NSNumber *> *SGDSPReverbLegacyValues(id preset, id amount) {
    if (![amount isKindOfClass:NSNumber.class]) return nil;
    // Ambience, small room, medium room, large room, chamber, plate, small hall, large hall, cathedral.
    static const struct { double mix, minDelay, decay, decayHigh, density; } old[9] = {
        {12, 0.002, 0.35, 0.20, 400}, {18, 0.004, 0.55, 0.30, 400}, {22, 0.006, 0.90, 0.50, 400},
        {24, 0.008, 1.40, 0.75, 400}, {25, 0.005, 1.20, 0.90, 600}, {22, 0.001, 1.80, 1.60, 800},
        {25, 0.012, 1.90, 1.00, 400}, {28, 0.020, 3.00, 1.60, 400}, {30, 0.030, 6.50, 3.00, 400},
    };
    NSInteger p = [preset isKindOfClass:NSNumber.class] ? [preset integerValue] : 5;   // Plate, the old default
    p = MAX(0, MIN(8, p));
    // The inverses of SGDSPReverbSet's mappings.
    double brightness = 200 * log2(old[p].decayHigh / old[p].decay / 0.125) / 3 - 100;
    return @{
        SGKeyDSPReverbSpace: @(round(MAX(0.3, MIN(8, old[p].decay)) * 10) / 10),
        SGKeyDSPReverbDecayRate: @100,
        SGKeyDSPReverbBrightness: @(round(MAX(-100, MIN(100, brightness)))),
        SGKeyDSPReverbCharacter: @(round(MAX(0, MIN(100, (old[p].density - 100) / 9)))),
        SGKeyDSPReverbDistance: @(round(MAX(0, MIN(100, (old[p].minDelay - 0.001) / 0.030 * 100)))),
        SGKeyDSPReverbWidth: @100,
        SGKeyDSPReverbAmount: @(round(MAX(0, MIN(100, [amount doubleValue])) * old[p].mix / 100)),
    };
}

// Once each, for the stored settings. Store calls only: SGDSPNumber runs this, inside a dispatch_once.
static void migrateOldReverb(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSUserDefaults *s = store();
        // The nine rooms' settings, unless already on today's values.
        if (![s boolForKey:kReverbMigratedKey]) {
            [s setBool:YES forKey:kReverbMigratedKey];
            if (![s objectForKey:SGKeyDSPReverbSpace]) {
                NSDictionary<NSString *, NSNumber *> *values = SGDSPReverbLegacyValues([s objectForKey:SGKeyDSPReverbPreset],
                                                                                       [s objectForKey:SGKeyDSPReverbAmount]);
                for (NSString *key in values) [s setObject:values[key] forKey:key];
            }
        }
        // The Custom 1-3 presets are gone (the user's named presets took their place): the values in use stay,
        // their picked number and stored copies go.
        if (![s boolForKey:kReverbCustomGoneKey]) {
            [s setBool:YES forKey:kReverbCustomGoneKey];
            [s removeObjectForKey:SGKeyDSPReverbPreset];
            for (NSString *key in s.dictionaryRepresentation) {
                if ([key hasPrefix:SGKeyDSPReverbCustomPrefix]) [s removeObjectForKey:key];
            }
        }
    });
}

#pragma mark - reading and writing, cont.

double SGDSPNumber(NSString *key) {
    migrateOldReverb();
    SGDSPRange range = SGDSPRangeFor(key);
    id value = [store() objectForKey:key];
    if (![value isKindOfClass:NSNumber.class]) return range.fallback;
    return MAX(range.min, MIN(range.max, [value doubleValue]));
}

// Stores a number, clamped, without applying it.
static double storeNumber(NSString *key, double value) {
    migrateOldReverb();
    SGDSPRange range = SGDSPRangeFor(key);
    double clamped = MAX(range.min, MIN(range.max, value));
    [store() setDouble:clamped forKey:key];
    return clamped;
}

void SGDSPSetSwitch(NSString *key, BOOL on) {
    if (on && [key isEqualToString:SGKeyDSPReverb] && SGDSPNumber(SGKeyDSPReverbAmount) == 0) {
        storeNumber(SGKeyDSPReverbAmount, 25);   // switched on at no mix: something to hear
    }
    SGSetEnabled(key, on);
    SGDSPApply(SGDSPEffectOf(key));
}

void SGDSPSetNumber(NSString *key, double value) {
    storeNumber(key, value);
    SGDSPApply(SGDSPEffectOf(key));
}

void SGDSPSetReverbAmount(double amount) {
    amount = storeNumber(SGKeyDSPReverbAmount, amount);
    SGSetEnabled(SGKeyDSPReverb, amount > 0);
    if (amount > 0) SGSetEnabled(SGKeyDSP, YES);
    if (amount > 0) SGDSPApply(SGKeyDSP);
    SGDSPApply(SGKeyDSPReverb);
}

NSString *SGDSPString(NSString *key) {
    id value = [store() objectForKey:key];
    return [value isKindOfClass:NSString.class] ? value : (stringDefaults()[key] ?: @"");
}

void SGDSPSetString(NSString *key, NSString *value) {
    [store() setObject:value ?: @"" forKey:key];
    SGDSPApply(SGDSPEffectOf(key));
}

#pragma mark - the reverb's bands and Lock Mix

static double clampBand(double v, double lo, double hi) {
    return isfinite(v) ? MAX(lo, MIN(hi, v)) : lo;
}

int SGDSPReverbBands(NSString *key, SGDSPReverbBand bands[SGDSPReverbMaxBands]) {
    BOOL decay = [key isEqualToString:SGKeyDSPReverbDecayEQ];
    int count = 0;
    for (NSString *part in [SGDSPString(key) componentsSeparatedByString:@";"]) {
        NSArray<NSString *> *fields = [part componentsSeparatedByString:@","];
        if (fields.count != 5 || count == SGDSPReverbMaxBands) continue;
        int shape = fields[0].intValue;
        // Each list takes its own shapes: the notch belongs to the Decay Rate EQ, the cuts to the Post EQ.
        BOOL allowed = decay ? shape <= SGDSPBandNotch : (shape != SGDSPBandNotch && shape < SGDSPBandShapeCount);
        if (shape < 0 || !allowed) continue;
        bands[count++] = (SGDSPReverbBand){
            .shape = shape,
            .frequency = clampBand(fields[1].doubleValue, 20, 20000),
            .value = decay ? clampBand(fields[2].doubleValue, 25, 400) : clampBand(fields[2].doubleValue, -30, 30),
            .q = clampBand(fields[3].doubleValue, 0.1, 10),
            .enabled = fields[4].intValue != 0,
        };
    }
    return count;
}

void SGDSPSetReverbBands(NSString *key, const SGDSPReverbBand *bands, int count) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (int i = 0; i < count && i < SGDSPReverbMaxBands; i++) {
        [parts addObject:[NSString stringWithFormat:@"%d,%.1f,%.2f,%.3f,%d", bands[i].shape, bands[i].frequency, bands[i].value,
                                                    bands[i].q, bands[i].enabled ? 1 : 0]];
    }
    SGDSPSetString(key, [parts componentsJoinedByString:@";"]);
}

NSArray<NSString *> *SGDSPReverbPresetKeys(void) {
    return [reverbParamKeys() arrayByAddingObjectsFromArray:reverbBandKeys()];
}

BOOL SGDSPReverbMixLocked(void) {
    return [store() boolForKey:SGKeyDSPReverbMixLock];
}

void SGDSPSetReverbMixLocked(BOOL locked) {
    [store() setBool:locked forKey:SGKeyDSPReverbMixLock];
}

static NSUInteger gainCount(NSString *key) {
    return [key isEqualToString:SGKeyDSPCompanderGains] ? 7 : 15;
}

static double gainLimit(NSString *key) {
    return [key isEqualToString:SGKeyDSPCompanderGains] ? SGDSPCompanderGainLimit : SGDSPEqualizerGainLimit;
}

NSArray<NSNumber *> *SGDSPGains(NSString *key) {
    NSArray<NSString *> *parts = [SGDSPString(key) componentsSeparatedByString:@";"];
    NSUInteger count = gainCount(key);
    double limit = gainLimit(key);
    NSMutableArray<NSNumber *> *gains = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        double gain = i < parts.count ? parts[i].doubleValue : 0;
        [gains addObject:@(MAX(-limit, MIN(limit, gain)))];
    }
    return gains;
}

void SGDSPSetGains(NSString *key, NSArray<NSNumber *> *gains) {
    NSUInteger count = gainCount(key);
    double limit = gainLimit(key);
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger i = 0; i < count; i++) {
        double gain = i < gains.count ? gains[i].doubleValue : 0;
        [parts addObject:[NSString stringWithFormat:@"%.2f", MAX(-limit, MIN(limit, gain))]];
    }
    SGDSPSetString(key, [parts componentsJoinedByString:@";"]);
}

void SGDSPResetAll(void) {
    for (size_t i = 0; i < sizeof kNumbers / sizeof *kNumbers; i++) {
        // Lock Mix is how presets load, not a setting they bring: it outlasts a reset, as Pro-R's does.
        if (![kNumbers[i].key isEqualToString:SGKeyDSPReverbMixLock]) [store() removeObjectForKey:kNumbers[i].key];
    }
    for (NSString *key in stringDefaults()) [store() removeObjectForKey:key];
    for (NSString *effect in effectSwitches()) [store() removeObjectForKey:effect];
    SGDSPApply(SGKeyDSP);
    for (NSString *effect in effectSwitches()) SGDSPApply(effect);
}

#pragma mark - lists

NSArray<NSString *> *SGDSPConvolverModeNames(void) {
    return @[@"Original", @"Trimmed", @"Minimum phase"];
}

NSArray<NSString *> *SGDSPCrossfeedModeNames(void) {
    return @[@"Jan Meier (650 Hz, 9.5 dB)", @"Chu Moy (700 Hz, 6 dB)", @"Default (700 Hz, 4.5 dB)"];
}

NSArray<NSString *> *SGDSPReverbStyleNames(void) {
    return @[@"Modern", @"Vintage", @"Plate"];
}

NSArray<NSString *> *SGDSPOffOnNames(void) {
    return @[@"Off", @"On"];
}

NSArray<NSString *> *SGDSPEqualizerPresetNames(void) {
    return @[@"Flat", @"Bass", @"Loudness", @"Treble", @"Vocal", @"Warm", @"Bright", @"Rock", @"Electronic", @"Acoustic",
             @"Classical", @"Podcast"];
}

NSArray<NSNumber *> *SGDSPEqualizerPreset(NSInteger index) {
    static const double presets[][15] = {
        {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
        {6, 6, 5, 4, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0},
        {5, 5, 4, 2, 1, 0, 0, 0, 0, 0, 1, 2, 3, 4, 4},
        {0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, 5},
        {-2, -2, -2, -1, -1, 0, 1, 2, 3, 3, 2, 1, 0, -1, -1},
        {2, 2, 2, 2, 1, 1, 0, 0, 0, -1, -1, -2, -2, -2, -2},
        {-1, -1, -1, 0, 0, 0, 0, 0, 1, 2, 3, 3, 3, 3, 3},
        {4, 4, 3, 1, -1, -2, -2, -1, 0, 1, 2, 3, 3, 3, 2},
        {5, 5, 4, 2, 0, -1, -2, -1, 0, 1, 1, 2, 3, 4, 4},
        {2, 2, 2, 1, 1, 0, 0, 1, 1, 2, 2, 2, 2, 1, 1},
        {3, 3, 2, 1, 0, 0, 0, 0, 0, 0, 0, 1, 2, 2, 3},
        {-6, -6, -4, -2, -1, 0, 1, 2, 2, 2, 1, 0, -1, -2, -3},
    };
    if (index < 0 || index >= (NSInteger)(sizeof presets / sizeof *presets)) return nil;
    NSMutableArray<NSNumber *> *gains = [NSMutableArray arrayWithCapacity:15];
    for (int i = 0; i < 15; i++) [gains addObject:@(presets[index][i])];
    return gains;
}
