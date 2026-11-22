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
    {SGKeyDSPReverbPreset,      {0, 2, 0, 1}},     // Custom 1, Custom 2, Custom 3
    {SGKeyDSPReverbAmount,      {0, 100, 30, 1}},
    {SGKeyDSPReverbSpace,       {0.2, 10.0, 1.5, 0.1}},
    {SGKeyDSPReverbDecayRate,   {50, 200, 100, 1}},
    {SGKeyDSPReverbBrightness,  {-100, 100, 0, 1}},
    {SGKeyDSPReverbCharacter,   {0, 100, 25, 1}},
    {SGKeyDSPReverbDistance,    {0, 100, 20, 1}},
    {SGKeyDSPReverbWidth,       {0, 120, 100, 1}},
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

void SGDSPSetSwitch(NSString *key, BOOL on) {
    if (on && [key isEqualToString:SGKeyDSPReverb] && SGDSPNumber(SGKeyDSPReverbAmount) == 0) {
        [store() setDouble:SGDSPRangeFor(SGKeyDSPReverbAmount).fallback forKey:SGKeyDSPReverbAmount];
    }
    SGSetEnabled(key, on);
    SGDSPApply(SGDSPEffectOf(key));
}

double SGDSPNumber(NSString *key) {
    SGDSPRange range = SGDSPRangeFor(key);
    id value = [store() objectForKey:key];
    if (![value isKindOfClass:NSNumber.class]) return range.fallback;
    return MAX(range.min, MIN(range.max, [value doubleValue]));
}

static NSString *const kReverbCustomPrefix = @"spotifyglass.dsp.reverb.custom";

static NSArray<NSString *> *reverbParamKeys(void) {
    static NSArray<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[SGKeyDSPReverbSpace, SGKeyDSPReverbDecayRate, SGKeyDSPReverbBrightness,
                 SGKeyDSPReverbCharacter, SGKeyDSPReverbDistance, SGKeyDSPReverbWidth, SGKeyDSPReverbAmount];
    });
    return keys;
}

static NSDictionary<NSString *, NSNumber *> *reverbDefaultPresetValues(NSInteger presetIndex) {
    switch (presetIndex) {
        case 1: // Custom 2
            return @{
                SGKeyDSPReverbSpace: @2.5,
                SGKeyDSPReverbDecayRate: @120.0,
                SGKeyDSPReverbBrightness: @(-10.0),
                SGKeyDSPReverbCharacter: @40.0,
                SGKeyDSPReverbDistance: @35.0,
                SGKeyDSPReverbWidth: @110.0,
                SGKeyDSPReverbAmount: @30.0,
            };
        case 2: // Custom 3
            return @{
                SGKeyDSPReverbSpace: @5.0,
                SGKeyDSPReverbDecayRate: @150.0,
                SGKeyDSPReverbBrightness: @20.0,
                SGKeyDSPReverbCharacter: @60.0,
                SGKeyDSPReverbDistance: @50.0,
                SGKeyDSPReverbWidth: @120.0,
                SGKeyDSPReverbAmount: @35.0,
            };
        default: // Custom 1
            return @{
                SGKeyDSPReverbSpace: @1.2,
                SGKeyDSPReverbDecayRate: @100.0,
                SGKeyDSPReverbBrightness: @0.0,
                SGKeyDSPReverbCharacter: @20.0,
                SGKeyDSPReverbDistance: @20.0,
                SGKeyDSPReverbWidth: @100.0,
                SGKeyDSPReverbAmount: @25.0,
            };
    }
}

void SGDSPSetNumber(NSString *key, double value) {
    SGDSPRange range = SGDSPRangeFor(key);
    double clamped = MAX(range.min, MIN(range.max, value));
    [store() setDouble:clamped forKey:key];
    if ([key isEqualToString:SGKeyDSPReverbPreset]) {
        NSInteger presetIndex = (NSInteger)lround(clamped);
        NSDictionary<NSString *, NSNumber *> *defaults = reverbDefaultPresetValues(presetIndex);
        for (NSString *paramKey in reverbParamKeys()) {
            NSString *slotKey = [NSString stringWithFormat:@"%@.%ld.%@", kReverbCustomPrefix, (long)presetIndex, paramKey];
            id saved = [store() objectForKey:slotKey];
            double paramVal = [saved isKindOfClass:NSNumber.class] ? [saved doubleValue] : defaults[paramKey].doubleValue;
            [store() setDouble:paramVal forKey:paramKey];
        }
    } else if ([reverbParamKeys() containsObject:key]) {
        NSInteger presetIndex = (NSInteger)lround(SGDSPNumber(SGKeyDSPReverbPreset));
        NSString *slotKey = [NSString stringWithFormat:@"%@.%ld.%@", kReverbCustomPrefix, (long)presetIndex, key];
        [store() setDouble:clamped forKey:slotKey];
    }
    SGDSPApply(SGDSPEffectOf(key));
}

void SGDSPSetReverbAmount(double amount) {
    SGDSPRange range = SGDSPRangeFor(SGKeyDSPReverbAmount);
    amount = MAX(range.min, MIN(range.max, amount));
    [store() setDouble:amount forKey:SGKeyDSPReverbAmount];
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
    for (size_t i = 0; i < sizeof kNumbers / sizeof *kNumbers; i++) [store() removeObjectForKey:kNumbers[i].key];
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

NSArray<NSString *> *SGDSPReverbPresetNames(void) {
    return @[@"Custom 1", @"Custom 2", @"Custom 3"];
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
