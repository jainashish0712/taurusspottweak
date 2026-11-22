#import "SGDSPEffects.h"
#import <AudioToolbox/AudioToolbox.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

struct SGDSPReverb {
    AudioUnit unit;
    Float64 sampleTime;
    float input[2][kSGDSPEffectMaxFrames];
    struct {
        AudioBufferList list;
        AudioBuffer second;
    } output;
    SGDSPReverbParams params;
};

static OSStatus pull(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp, UInt32 bus, UInt32 frames,
                     AudioBufferList *data) {
    SGDSPReverb *reverb = refCon;
    for (UInt32 c = 0; c < data->mNumberBuffers && c < 2; c++) {
        if (data->mBuffers[c].mData) memcpy(data->mBuffers[c].mData, reverb->input[c], frames * sizeof(float));
        else data->mBuffers[c].mData = reverb->input[c];
        data->mBuffers[c].mDataByteSize = frames * sizeof(float);
    }
    return noErr;
}

SGDSPReverb *SGDSPReverbCreate(double rate, SGDSPReverbParams params) {
    AudioComponentDescription description = {kAudioUnitType_Effect, 'Fp-R', 'FabF', 0, 0};
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (!component) {
        description = (AudioComponentDescription){kAudioUnitType_Effect, kAudioUnitSubType_Reverb2, kAudioUnitManufacturer_Apple, 0, 0};
        component = AudioComponentFindNext(NULL, &description);
    }
    SGDSPReverb *reverb = component ? calloc(1, sizeof *reverb) : NULL;
    if (!reverb) return NULL;
    if (AudioComponentInstanceNew(component, &reverb->unit) != noErr) {
        free(reverb);
        return NULL;
    }
    AudioStreamBasicDescription format = {
        .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4, .mChannelsPerFrame = 2, .mBitsPerChannel = 32,
    };
    UInt32 maxFrames = kSGDSPEffectMaxFrames;
    AURenderCallbackStruct callback = {pull, reverb};
    OSStatus status = AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof format);
    if (!status) status = AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, sizeof format);
    if (!status) status = AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, sizeof maxFrames);
    if (!status) status = AudioUnitSetProperty(reverb->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback);
    if (!status) status = AudioUnitInitialize(reverb->unit);
    if (status) {
        AudioComponentInstanceDispose(reverb->unit);
        free(reverb);
        return NULL;
    }
    reverb->output.list.mNumberBuffers = 2;
    SGDSPReverbSet(reverb, params);
    // The unit sets itself up on its first render, allocating: that render is a block of silence, here.
    float silence[2][kSGDSPEffectMaxFrames] = {{0}};
    SGDSPReverbRun(reverb, silence[0], silence[1], kSGDSPEffectMaxFrames);
    return reverb;
}

void SGDSPReverbSet(SGDSPReverb *reverb, SGDSPReverbParams params) {
    reverb->params = params;
    float space = (float)fmax(0.2, fmin(10.0, params.space));
    float decayRate = (float)fmax(50.0, fmin(200.0, params.decayRate)) / 100.0f;
    float decay = space * decayRate;
    decay = fmaxf(0.1f, fminf(decay, 20.0f));

    // Brightness: -100% (dark, high absorption) to +100% (bright, sustained highs).
    float brightFactor = (float)pow(2.0, fmax(-100.0, fmin(100.0, params.brightness)) / 50.0);
    float decayNyquist = fmaxf(0.001f, fminf(decay * brightFactor * 0.5f, decay));

    // Distance: 0% to 100%, scaling reflection arrival and predelay window.
    float dist = (float)fmax(0.0, fmin(100.0, params.distance)) / 100.0f;
    float minDelay = 0.001f + dist * 0.030f;
    float maxDelay = 0.010f + dist * 0.080f;

    // Character: 0% to 100%, reflection randomization & diffusion.
    float character = (float)fmax(0.0, fmin(100.0, params.character)) / 100.0f;
    float randomize = 100.0f + character * 900.0f;

    float mix = (float)fmax(0.0, fmin(100.0, params.amount));

    const struct { AudioUnitParameterID id; float value; } values[] = {
        {kReverb2Param_DryWetMix, mix},
        {kReverb2Param_Gain, 0.0f},
        {kReverb2Param_MinDelayTime, minDelay},
        {kReverb2Param_MaxDelayTime, maxDelay},
        {kReverb2Param_DecayTimeAt0Hz, decay},
        {kReverb2Param_DecayTimeAtNyquist, decayNyquist},
        {kReverb2Param_RandomizeReflections, randomize},
    };
    for (size_t i = 0; i < sizeof values / sizeof *values; i++) {
        AudioUnitSetParameter(reverb->unit, values[i].id, kAudioUnitScope_Global, 0, values[i].value, 0);
    }
}

void SGDSPReverbRun(void *state, float *left, float *right, uint32_t frames) {
    SGDSPReverb *reverb = state;
    memcpy(reverb->input[0], left, frames * sizeof(float));
    memcpy(reverb->input[1], right, frames * sizeof(float));
    reverb->output.list.mBuffers[0] = (AudioBuffer){1, frames * (UInt32)sizeof(float), left};
    reverb->output.list.mBuffers[1] = (AudioBuffer){1, frames * (UInt32)sizeof(float), right};
    AudioTimeStamp timestamp = {.mSampleTime = reverb->sampleTime, .mFlags = kAudioTimeStampSampleTimeValid};
    AudioUnitRenderActionFlags flags = 0;
    // A failed render leaves the sound dry rather than whatever the buffers hold.
    if (AudioUnitRender(reverb->unit, &flags, &timestamp, 0, frames, &reverb->output.list) != noErr) {
        memcpy(left, reverb->input[0], frames * sizeof(float));
        memcpy(right, reverb->input[1], frames * sizeof(float));
    } else {
        if (reverb->output.list.mBuffers[0].mData != left) memcpy(left, reverb->output.list.mBuffers[0].mData, frames * sizeof(float));
        if (reverb->output.list.mBuffers[1].mData != right) memcpy(right, reverb->output.list.mBuffers[1].mData, frames * sizeof(float));

        // Mid/Side stereo width processing (0% mono to 120% extended stereo)
        float widthScale = (float)fmax(0.0, fmin(120.0, reverb->params.width)) / 100.0f;
        if (fabsf(widthScale - 1.0f) > 0.001f) {
            for (uint32_t i = 0; i < frames; i++) {
                float mid = 0.5f * (left[i] + right[i]);
                float side = 0.5f * (left[i] - right[i]) * widthScale;
                left[i] = mid + side;
                right[i] = mid - side;
            }
        }
    }
    reverb->sampleTime += frames;
}

void SGDSPReverbFree(void *state) {
    SGDSPReverb *reverb = state;
    if (!reverb) return;
    AudioUnitUninitialize(reverb->unit);
    AudioComponentInstanceDispose(reverb->unit);
    free(reverb);
}
