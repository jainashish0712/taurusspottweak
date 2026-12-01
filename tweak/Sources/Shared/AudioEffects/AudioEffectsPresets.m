// The presets: built-in ones over a reset, and the user's own as a copy of every dsp key. Everything goes back
// in through AudioEffects.h's setters, so it is clamped and applied the way the page's own changes are.
#import "AudioEffects.h"
#import "AudioEffectsApply.h"
#import "AudioEffectsPresets.h"

static NSString *const kPrefix = @"spotifyglass.dsp.";

static NSUserDefaults *store(void) {
    return NSUserDefaults.standardUserDefaults;
}

// A value back through its setter: a switch (the key naming its own effect), a number, the gains as a
// list, or text. Anything else is left out, a preset from a later build naming a key this one lacks too.
static void setValue(NSString *key, id value) {
    if (![key hasPrefix:kPrefix]) return;
    // From builds with the Custom reverb presets, which are gone: their number and stored copies mean nothing now.
    if ([key hasPrefix:SGKeyDSPReverbCustomPrefix] || [key isEqualToString:SGKeyDSPReverbPreset]) return;
    if ([value isKindOfClass:NSArray.class]) SGDSPSetGains(key, value);
    else if ([value isKindOfClass:NSString.class]) SGDSPSetString(key, value);
    else if (![value isKindOfClass:NSNumber.class]) return;
    else if ([SGDSPEffectOf(key) isEqualToString:key]) SGDSPSetSwitch(key, [value boolValue]);
    else SGDSPSetNumber(key, [value doubleValue]);
}

// Every value; a preset from before the Custom reverb presets has its room and amount carried over first.
static void setValues(NSDictionary<NSString *, id> *values) {
    // A preset saved with the nine rooms: its room and amount as today's values.
    if (values[SGKeyDSPReverbAmount] && !values[SGKeyDSPReverbSpace]) {
        NSMutableDictionary<NSString *, id> *converted = [values mutableCopy];
        [converted addEntriesFromDictionary:SGDSPReverbLegacyValues(values[SGKeyDSPReverbPreset], values[SGKeyDSPReverbAmount]) ?: @{}];
        values = converted;
    }
    for (NSString *key in values) setValue(key, values[key]);
}

// Lock Mix: whatever a preset brings, Mix stays where it was.
static void loadKeepingMix(void (^load)(void)) {
    BOOL locked = SGDSPReverbMixLocked();
    double mix = SGDSPNumber(SGKeyDSPReverbAmount);
    load();
    if (locked) SGDSPSetNumber(SGKeyDSPReverbAmount, mix);
}

// A pick is meant to be heard: the master switch, off until asked for, comes on with it.
static void turnOn(void) {
    if (!SGDSPSwitch(SGKeyDSP)) SGDSPSetSwitch(SGKeyDSP, YES);
}

static NSDictionary<NSString *, id> *currentValues(void) {
    NSDictionary<NSString *, id> *all = store().dictionaryRepresentation;
    NSMutableDictionary<NSString *, id> *values = [NSMutableDictionary dictionary];
    for (NSString *key in all) {
        // Freeze is a moment's hold, not part of a sound worth keeping.
        if ([key hasPrefix:kPrefix] && ![key isEqualToString:SGKeyDSPReverbFreeze]) values[key] = all[key];
    }
    return values;
}

#pragma mark - built in

typedef struct {
    NSString *__unsafe_unretained name, *__unsafe_unretained detail;
} SGDSPPresetName;

static const SGDSPPresetName kBuiltIn[] = {
    {@"Bass boost", @"Bass boost at 8 dB"},
    {@"Vocal clarity", @"Equalizer on voices, a light compander"},
    {@"Late night", @"Quiet and loud evened out, less bass"},
    {@"Concert hall", @"A large hall's reverb, a wider stage"},
    {@"Warm analog", @"Tube warmth, a warm equalizer"},
    {@"Headphone comfort", @"Crossfeed, a softer top"},
    {@"Wide stereo", @"Stereo widening"},
};

static NSArray<NSNumber *> *equalizer(NSString *preset) {
    return SGDSPEqualizerPreset((NSInteger)[SGDSPEqualizerPresetNames() indexOfObject:preset]);
}

static NSDictionary<NSString *, id> *builtInValues(NSInteger index) {
    switch (index) {
        case 0: return @{SGKeyDSPBass: @YES, SGKeyDSPBassGain: @8};
        case 1: return @{SGKeyDSPEqualizer: @YES, SGKeyDSPEqualizerGains: equalizer(@"Vocal"),
                         SGKeyDSPCompander: @YES, SGKeyDSPCompanderGains: @[@0, @0.2, @0.3, @0.3, @0.3, @0.2, @0]};
        // The compander over 0 lifts the quiet parts and holds the loud ones; the gain brings the level back.
        case 2: return @{SGKeyDSPCompander: @YES, SGKeyDSPCompanderGains: @[@0.6, @0.7, @0.8, @0.8, @0.8, @0.7, @0.6],
                         SGKeyDSPCompanderTime: @0.3, SGKeyDSPEqualizer: @YES,
                         SGKeyDSPEqualizerGains: @[@-6, @-5, @-4, @-2, @-1, @0, @0, @0, @0, @0, @0, @0, @-1, @-2, @-2],
                         SGKeyDSPPostGain: @3, SGKeyDSPLimiterThreshold: @-3};
        // The old large hall at 40 % of its mix, in today's values (SGDSPReverbLegacyValues(@7, @40)).
        case 3: return @{SGKeyDSPReverb: @YES, SGKeyDSPReverbSpace: @3.0, SGKeyDSPReverbDecayRate: @100,
                         SGKeyDSPReverbBrightness: @40, SGKeyDSPReverbCharacter: @33, SGKeyDSPReverbDistance: @63,
                         SGKeyDSPReverbWidth: @100, SGKeyDSPReverbAmount: @11,
                         SGKeyDSPStereoWide: @YES, SGKeyDSPStereoWideLevel: @65};
        case 4: return @{SGKeyDSPTube: @YES, SGKeyDSPTubeDrive: @6, SGKeyDSPEqualizer: @YES, SGKeyDSPEqualizerGains: equalizer(@"Warm")};
        case 5: return @{SGKeyDSPCrossfeed: @YES, SGKeyDSPCrossfeedMode: @2, SGKeyDSPEqualizer: @YES,
                         SGKeyDSPEqualizerGains: @[@0, @0, @0, @0, @0, @0, @0, @0, @0, @0, @-1, @-2, @-2, @-3, @-3]};
        case 6: return @{SGKeyDSPStereoWide: @YES, SGKeyDSPStereoWideLevel: @75};
    }
    return nil;
}

NSArray<NSString *> *SGDSPBuiltInPresetNames(void) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (size_t i = 0; i < sizeof kBuiltIn / sizeof *kBuiltIn; i++) [names addObject:kBuiltIn[i].name];
    return names;
}

NSString *SGDSPBuiltInPresetDetail(NSInteger index) {
    return index >= 0 && index < (NSInteger)(sizeof kBuiltIn / sizeof *kBuiltIn) ? kBuiltIn[index].detail : nil;
}

void SGDSPLoadBuiltInPreset(NSInteger index) {
    NSDictionary<NSString *, id> *values = builtInValues(index);
    if (!values) return;
    NSMutableDictionary<NSString *, id> *kept = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, id> *now = currentValues();
    for (NSString *key in now) {
        if ([SGDSPEffectOf(key) isEqualToString:SGKeyDSPGraphicEq]) kept[key] = now[key];
    }
    loadKeepingMix(^{
        SGDSPResetAll();
        setValues(kept);
        setValues(values);
    });
    turnOn();
}

#pragma mark - the user's

static NSDictionary<NSString *, NSDictionary *> *userPresets(void) {
    id presets = [store() objectForKey:SGKeyDSPUserPresets];
    return [presets isKindOfClass:NSDictionary.class] ? presets : @{};
}

NSArray<NSString *> *SGDSPUserPresetNames(void) {
    return [userPresets().allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

void SGDSPSaveUserPreset(NSString *name) {
    if (!name.length) return;
    NSMutableDictionary *presets = [userPresets() mutableCopy];
    presets[name] = currentValues();
    [store() setObject:presets forKey:SGKeyDSPUserPresets];
}

BOOL SGDSPLoadUserPreset(NSString *name) {
    NSDictionary *values = userPresets()[name];
    if (![values isKindOfClass:NSDictionary.class]) return NO;
    loadKeepingMix(^{
        SGDSPResetAll();
        setValues(values);
    });
    turnOn();
    return YES;
}

void SGDSPDeleteUserPreset(NSString *name) {
    NSMutableDictionary *presets = [userPresets() mutableCopy];
    [presets removeObjectForKey:name];
    [store() setObject:presets forKey:SGKeyDSPUserPresets];
}

#pragma mark - the user's reverb presets

static NSDictionary<NSString *, NSDictionary *> *reverbPresets(void) {
    id presets = [store() objectForKey:SGKeyDSPReverbUserPresets];
    return [presets isKindOfClass:NSDictionary.class] ? presets : @{};
}

NSArray<NSString *> *SGDSPReverbUserPresetNames(void) {
    return [reverbPresets().allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

void SGDSPSaveReverbPreset(NSString *name) {
    if (!name.length) return;
    NSMutableDictionary<NSString *, id> *values = [NSMutableDictionary dictionary];
    for (NSString *key in SGDSPReverbPresetKeys()) {
        BOOL text = [key isEqualToString:SGKeyDSPReverbDecayEQ] || [key isEqualToString:SGKeyDSPReverbPostEQ];
        values[key] = text ? SGDSPString(key) : @(SGDSPNumber(key));
    }
    NSMutableDictionary *presets = [reverbPresets() mutableCopy];
    presets[name] = values;
    [store() setObject:presets forKey:SGKeyDSPReverbUserPresets];
}

BOOL SGDSPLoadReverbPreset(NSString *name) {
    NSDictionary *values = reverbPresets()[name];
    if (![values isKindOfClass:NSDictionary.class]) return NO;
    BOOL locked = SGDSPReverbMixLocked();
    for (NSString *key in SGDSPReverbPresetKeys()) {
        id value = values[key];
        if ([key isEqualToString:SGKeyDSPReverbAmount] && locked) continue;
        if ([value isKindOfClass:NSString.class]) SGDSPSetString(key, value);
        else if ([value isKindOfClass:NSNumber.class]) SGDSPSetNumber(key, [value doubleValue]);
    }
    if (!SGDSPSwitch(SGKeyDSPReverb)) SGDSPSetSwitch(SGKeyDSPReverb, YES);
    turnOn();
    return YES;
}

void SGDSPDeleteReverbPreset(NSString *name) {
    NSMutableDictionary *presets = [reverbPresets() mutableCopy];
    [presets removeObjectForKey:name];
    [store() setObject:presets forKey:SGKeyDSPReverbUserPresets];
}

#pragma mark - GraphicEQ text

// One line: AutoEq's files end in a newline, and a copy out of a web page often has more.
NSString *SGDSPGraphicEqLine(NSString *text) {
    NSArray<NSString *> *words = [text ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    words = [words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSString *line = [words componentsJoinedByString:@" "];
    return [line.lowercaseString hasPrefix:@"graphiceq:"] ? line : nil;
}
