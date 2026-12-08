#pragma once
#import <AudioToolbox/AudioToolbox.h>
#import "SGAudioSourceQueue.h"
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    SGAudioStageSing,
    SGAudioStageStems,
    SGAudioStageSpeedPitch,
    SGAudioStageEffects,
    SGAudioStageNagare,
    SGAudioStageHaptics,
    SGAudioStageCount
} SGAudioStage;

typedef struct {
    // Non-render thread: start or format change, before output is started.
    void (*prepare)(AudioUnit output);
    // Render thread: output-domain processors run once, in the order above.
    AURenderCallback output;
} SGAudioProcessor;

// Register immutable, process-lifetime storage, during startup only. No dynamic callbacks/blocks.
bool SGAudioPipelineRegister(SGAudioStage stage, const SGAudioProcessor *processor);
bool SGAudioPipelineAvailable(void);
bool SGAudioPipelineTapped(void);
UInt32 SGAudioPipelineMaximumFrames(void);
// Input to speed/pitch: the mixer in unique sample-time chunks, then source-domain processing.
OSStatus SGAudioPipelinePull(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time);
typedef OSStatus (*SGAudioSourceProcessor)(void *context, UInt32 frames, AudioBufferList *data,
                                          const AudioTimeStamp *time);
OSStatus SGAudioPipelinePullOriginal(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time);
// When `sounding` is non-NULL, stops at the first source chunk marked silent and reports its prefix.
OSStatus SGAudioPipelinePullOriginalAvailable(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time,
                                             UInt32 *sounding);
UInt32 SGAudioPipelineSourceAheadFrames(UInt32 maximumFrames);
SGAudioSourcePrefix SGAudioPipelineSourcePrefix(UInt32 maximumFrames, bool continuous);
bool SGAudioPipelineSourceCanReadAhead(void); // off-render; exact supported source callback
bool SGAudioPipelineSetSourceProcessor(SGAudioSourceProcessor processor, void *context);
bool SGAudioPipelineClearSourceProcessor(void *context); // only if this context is still installed
bool SGAudioPipelineSourceFormat(AudioStreamBasicDescription *format); // off-render snapshot
bool SGAudioPipelineSourceProcessorAttached(void *context); // lock-free control/diagnostic read
// A pull processor either handles the buffer (including an error) or leaves source unconsumed.
typedef bool (*SGAudioPullProcessor)(UInt32 frames, AudioBufferList *data, OSStatus *status);
void SGAudioPipelineSetPullProcessor(SGAudioPullProcessor processor);
// Stems' read-ahead (Shared/Stems/SCNetEngine.mm): between Spotify's own sound and whatever pulls it (speed/pitch, the
// output), so it can take the source ahead of what plays. Called from SGAudioPipelinePull only while no source
// processor is installed (Sing, a lossless file) and the source is 44.1 kHz stereo; it pulls with
// SGAudioPipelinePullOriginalAvailable. Same contract as a pull processor: handles the buffer or leaves source unconsumed.
typedef bool (*SGAudioReadAheadProcessor)(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time, OSStatus *status);
void SGAudioPipelineSetReadAheadProcessor(SGAudioReadAheadProcessor processor);
// Output reader (e.g. for visualiser background): mono float samples on render thread
typedef void (*SGAudioOutputReader)(const float *samples, UInt32 count, double sampleRate);
void SGAudioPipelineSetOutputReader(SGAudioOutputReader reader);

#ifdef __cplusplus
}
#endif
