// What SGDSPLiveprog.m reads from the settings side (AudioEffectsSettings.m in the tweak): nothing is stored in
// the harness, so a slider reads the default its script declared.
#import "Core/SGCore.h"
#import "Shared/AudioEffects/AudioEffects.h"

static NSMutableDictionary<NSString *, NSValue *> *sg_ranges;

void SGLogMessage(NSString *message) {
    printf("        [log] %s\n", message.UTF8String);
}

void SGDSPRegisterRange(NSString *key, SGDSPRange range) {
    @synchronized(NSProcessInfo.processInfo) {
        if (!sg_ranges) sg_ranges = [NSMutableDictionary dictionary];
        sg_ranges[key] = [NSValue valueWithBytes:&range objCType:@encode(SGDSPRange)];
    }
}

double SGDSPNumber(NSString *key) {
    SGDSPRange range = {0, 1, 0, 0};
    @synchronized(NSProcessInfo.processInfo) {
        [sg_ranges[key] getValue:&range];
    }
    return range.fallback;
}
