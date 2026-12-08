// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Copyright (C) 2026 Raka-Saka
//
// SCNet Real-Time Engine Implementation
//
// The model needs about 5 s past a moment (its window's future and a run) before that moment's stems exist, so the
// stems play a lead of kDelaySeconds behind the newest sound taken from Spotify. Two ways to get that lead:
//
// Read-ahead (scnet_engine_read_ahead, the usual way): the audio pipeline hands this engine Spotify's own 44.1 kHz
// sound before speed/pitch and the output. What plays carries on where it is; Spotify's sound is taken up to twice as
// fast as it plays until it is kDelaySeconds ahead (so about that long after turning stems on, a seek or a skip), and
// the stems fade in at the moment playing once the worker has written them kStemsMargin past it. Nothing goes silent
// and nothing jumps. Spotify's own clock (seek bar, lyrics) runs ahead of what plays by the lead, as before. A song that
// ends into the next carries on (SGStemsBridge.mm tells a skip from an ending).
//
// Delay (scnet_engine_process, the fallback while Sing or a lossless file drives the source, or the source is not
// 44.1 kHz stereo): the output plays a fixed kDelaySeconds behind Spotify: frame n of the output is input frame n - L,
// as the stem mix once the worker has written that frame, otherwise as the delayed original. The first L frames after
// a reset (turning stems on, seek, skip) are silence.
//
// Stems off leaves the live sound untouched (turning them off drops the lead: the sound jumps forward to Spotify's).
//
// SCNet only takes 44.1 kHz, and iPhones mostly play out at 48 kHz: there the stems were never heard (the sound was
// passed through untouched while the card said SCNet was active). In the delay mode the model hears the output
// resampled to 44.1 kHz and its stems are read back at the output's rate, both with 4-point Hermite interpolation from
// the rings. The read-ahead takes Spotify's source, which is 44.1 kHz already.

#import "SCNetEngine.h"
#import "SCNetModelManager.h"
#import "Core/SGLog.h"
#import "Shared/Audio/SGAudioPipeline.h"
#include <atomic>
#include <cmath>
#include <cstring>
#include <vector>
#include <algorithm>

extern "C" {
typedef void (*SCNetStemsCallback)(const float*, const float*, const float*, const float*, int32_t, int64_t, int64_t);
int32_t SCNetWorkerStart(const char *modelPath, SCNetStemsCallback callback, void (*log)(const char *));
void SCNetWorkerStop(void);
void SCNetWorkerReset(int64_t generation);
int32_t SCNetWorkerIsReady(void);
void SCNetWorkerPushAudio(const float *left, const float *right, int32_t frames);
}

static constexpr int kModelRate = 44100;   // SCNet only takes 44.1 kHz
// The worker's window (SCNetWorker.swift): emit 4 s per run, 1 s of future context, so a run must finish within
// L - 5 s. Keep L at or under 10 s (owner's limit).
static constexpr int64_t kDelaySeconds = 9;

// 2^19 frames per ring: the stems' (at 44.1 kHz) hold ~11.9 s, the original's (at the output's rate) must hold L plus
// a buffer, so output rates up to ~57 kHz work; above that stems pass the sound through.
static constexpr uint32_t kRingCapacity = 524288;
static constexpr uint32_t kRingMask = kRingCapacity - 1;
static constexpr int64_t kLargestBuffer = 8192;
static constexpr int kPushChunk = 1024;   // model frames resampled per push

struct SCNetRingBuffer {
    std::vector<float> drums;   // interleaved stereo [L, R, ...], indexed by absolute input frame
    std::vector<float> bass;
    std::vector<float> other;
    std::vector<float> vocals;
    std::vector<float> original;
    // Stems are valid for absolute frames [from, end) of the current generation.
    std::atomic<int64_t> from{0};
    std::atomic<int64_t> end{0};

    void init() {
        drums.assign(kRingCapacity * 2, 0.0f);
        bass.assign(kRingCapacity * 2, 0.0f);
        other.assign(kRingCapacity * 2, 0.0f);
        vocals.assign(kRingCapacity * 2, 0.0f);
        original.assign(kRingCapacity * 2, 0.0f);
        from.store(0, std::memory_order_relaxed);
        end.store(0, std::memory_order_relaxed);
    }
};

static SCNetRingBuffer g_ring;
static std::atomic<bool> g_enabled{false};
static std::atomic<bool> g_workerActive{false};
static std::atomic<bool> g_resetRequested{true};
static std::atomic<int64_t> g_generation{0};   // bumped on every reset; stems of an older generation are dropped
static int g_sampleRate = kModelRate;
static bool g_rateWorks = true;                 // the output's rate fits the rings (set with g_sampleRate)
static double g_step = 1;                       // output frames per model frame: rate / 44100
static int64_t g_delayFrames = kDelaySeconds * kModelRate;   // L, in output frames
static int64_t s_inputFrames = 0;               // render thread only: input frames since the last reset
static int64_t s_modelFrames = 0;               // render thread only: 44.1 kHz frames pushed to the worker since then
static float s_pushLeft[kPushChunk], s_pushRight[kPushChunk];

// Catmull-Rom through y1 ... y2 at t (0 ... 1), y0 and y3 the neighbours: exact at t = 0, so 44.1 kHz is untouched.
static inline float hermite(float y0, float y1, float y2, float y3, float t) {
    const float c1 = 0.5f * (y2 - y0);
    const float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
    const float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
    return ((c3 * t + c2) * t + c1) * t + y1;
}

// Fader levels (0.0 to 2.0, default 1.0)
static std::atomic<float> g_vocal_target{1.0f};
static std::atomic<float> g_drums_target{1.0f};
static std::atomic<float> g_bass_target{1.0f};
static std::atomic<float> g_other_target{1.0f};

// Real-time meter RMS levels (0.0 to 1.0)
static std::atomic<float> g_meter_vocals{0.0f};
static std::atomic<float> g_meter_drums{0.0f};
static std::atomic<float> g_meter_bass{0.0f};
static std::atomic<float> g_meter_other{0.0f};

// Smoothed faders for render thread
static float s_cur_vocal = 1.0f;
static float s_cur_drums = 1.0f;
static float s_cur_bass = 1.0f;
static float s_cur_other = 1.0f;

// Crossfade between the delayed original and the stems (both for the same frame) to avoid clicks
static float s_stemsMixRatio = 0.0f; // 0.0 = delayed original, 1.0 = full separated stems

// Read-ahead (scnet_engine_read_ahead). Render thread only, but for the atomics, which the output stage and main read.
static constexpr int64_t kAheadLead = kDelaySeconds * kModelRate;   // Spotify's source is 44.1 kHz
static constexpr UInt32 kAheadChunk = 4096;                         // frames taken and played per step
static constexpr int64_t kStemsMargin = 2 * kModelRate;             // stems come in once written this far past what plays
// Parked (future scope): the lead built no faster than the worker's stems, so a slow worker never skips a window. In a
// simulation (readahead_sim.py, runs of 1 to 3.9 s) it brought the stems in later, never sooner, and switched them
// as often or more: the worker then queues behind and catches up only (4 s - run) per run, where skipping catches up
// at once.
// static constexpr int64_t kWorkerBacklog = 44100 + 2 * 176400;
// Output buffers without a read-ahead before the delay takes over (and the read-ahead starts afresh when it is back).
static constexpr int64_t kAheadGrace = 64;
static std::atomic<int64_t> g_outputBuffers{0};                     // counted by the output stage
static std::atomic<int64_t> g_aheadBuffer{-(kAheadGrace + 1)};      // g_outputBuffers at the read-ahead's last pull
static std::atomic<bool> g_paused{false};                           // Spotify's state (main thread)
static bool s_outputSawAhead = false;                               // output stage: the read-ahead had the last buffers
static int64_t s_heard = 0;                                         // frames played since the last reset
static bool s_stemsOn = false;                                      // the stems are playing (in once kStemsMargin ahead)
static float s_aheadLeft[kAheadChunk], s_aheadRight[kAheadChunk];

// Worker thread: stems for absolute input frames [startFrame, startFrame + numFrames).
static void onStemsReceived(const float* drums, const float* bass, const float* other, const float* vocals, int32_t numFrames,
                            int64_t startFrame, int64_t generation) {
    if (!drums || !bass || !other || !vocals || numFrames <= 0 || startFrame < 0) return;
    if (generation != g_generation.load(std::memory_order_acquire)) return;

    // A gap (a failed run) or a restart: everything before startFrame is no longer covered.
    if (startFrame != g_ring.end.load(std::memory_order_relaxed)) {
        g_ring.end.store(startFrame, std::memory_order_release);
        g_ring.from.store(startFrame, std::memory_order_release);
    }
    for (int32_t i = 0; i < numFrames; i++) {
        uint32_t idx = (uint32_t)((startFrame + i) & kRingMask) * 2;
        g_ring.drums[idx]     = drums[i * 2];
        g_ring.drums[idx + 1] = drums[i * 2 + 1];

        g_ring.bass[idx]      = bass[i * 2];
        g_ring.bass[idx + 1]  = bass[i * 2 + 1];

        g_ring.other[idx]     = other[i * 2];
        g_ring.other[idx + 1] = other[i * 2 + 1];

        g_ring.vocals[idx]    = vocals[i * 2];
        g_ring.vocals[idx + 1]= vocals[i * 2 + 1];
    }
    g_ring.end.store(startFrame + numFrames, std::memory_order_release);
}

// Worker threads (never the render thread): the worker's lines into Settings -> Device logs.
static void onWorkerLog(const char *text) {
    if (text) SGLogMessage([NSString stringWithUTF8String:text] ?: @"SCNet: (unreadable log line)");
}

// Stems on and the model downloaded: start the worker. The exchange lets only one caller start it, so the download's
// notification and a toggle at the same moment cannot load the model twice.
static void startWorkerIfReady(void) {
    if (!g_enabled.load(std::memory_order_relaxed) || !SCNetModelManager.sharedManager.isModelReady) return;
    NSURL *url = SCNetModelManager.sharedManager.modelURL;
    if (!url || g_workerActive.exchange(true, std::memory_order_acq_rel)) return;
    if (!SCNetWorkerStart(url.path.UTF8String, onStemsReceived, onWorkerLog))
        SGLog(@"stems: SCNet needs iOS 18 or later; the sound stays the delayed original");
}

int scnet_engine_init(int sample_rate) {
    g_sampleRate = (sample_rate > 0) ? sample_rate : kModelRate;
    g_step = (double)g_sampleRate / kModelRate;
    g_delayFrames = kDelaySeconds * g_sampleRate;
    g_rateWorks = g_sampleRate >= 8000 && g_delayFrames + kLargestBuffer < kRingCapacity;
    if (!g_rateWorks) {
        SGLog(@"stems: output runs at %d Hz, too fast for the %llds delay's ring, so stems pass the sound through",
              g_sampleRate, (long long)kDelaySeconds);
    } else if (g_sampleRate != kModelRate) {
        SGLog(@"stems: output runs at %d Hz; resampled to SCNet's %d Hz and back", g_sampleRate, kModelRate);
    }
    g_ring.init();
    g_resetRequested.store(true, std::memory_order_release);
    s_cur_vocal = 1.0f;
    s_cur_drums = 1.0f;
    s_cur_bass = 1.0f;
    s_cur_other = 1.0f;
    s_stemsMixRatio = 0.0f;

    // Listen for model download completion. Once: init runs again on every output rate change.
    static dispatch_once_t observing;
    dispatch_once(&observing, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:SCNetModelStatusDidChangeNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(NSNotification * _Nonnull note) {
            startWorkerIfReady();
        }];
    });

    return 0;
}

void scnet_engine_release(void) {
    scnet_engine_set_enabled(false);
}

void scnet_engine_set_enabled(bool enabled) {
    // Turning on starts a new timeline (the read-ahead builds its lead while the song plays on; the delay mode is
    // silent for the delay); turning off returns to live sound.
    if (enabled != g_enabled.load(std::memory_order_relaxed)) g_resetRequested.store(true, std::memory_order_release);
    g_enabled.store(enabled, std::memory_order_relaxed);
    if (enabled) {
        if (SCNetModelManager.sharedManager.isModelReady) startWorkerIfReady();
        else [SCNetModelManager.sharedManager startDownloadIfNeeded];
    } else if (g_workerActive.exchange(false, std::memory_order_acq_rel)) {
        SCNetWorkerStop();
    }
}

// The Stems page's Reload Runtime: the worker reloads the installed model and the delayed timeline starts over.
void scnet_engine_reload(void) {
    if (g_workerActive.exchange(false, std::memory_order_acq_rel)) SCNetWorkerStop();
    g_resetRequested.store(true, std::memory_order_release);
    if (g_enabled.load(std::memory_order_relaxed)) scnet_engine_set_enabled(true);
}

bool scnet_engine_is_enabled(void) {
    return g_enabled.load(std::memory_order_relaxed);
}

bool scnet_engine_is_ready(void) {
    return SCNetModelManager.sharedManager.isModelReady && SCNetWorkerIsReady();
}

void scnet_engine_set_stem_levels(float vocals, float drums, float bass, float other) {
    g_vocal_target.store(std::max(0.0f, std::min(2.0f, vocals)), std::memory_order_relaxed);
    g_drums_target.store(std::max(0.0f, std::min(2.0f, drums)), std::memory_order_relaxed);
    g_bass_target.store(std::max(0.0f, std::min(2.0f, bass)), std::memory_order_relaxed);
    g_other_target.store(std::max(0.0f, std::min(2.0f, other)), std::memory_order_relaxed);
}

void scnet_engine_get_stem_levels(float* vocals, float* drums, float* bass, float* other) {
    if (vocals) *vocals = g_vocal_target.load(std::memory_order_relaxed);
    if (drums) *drums = g_drums_target.load(std::memory_order_relaxed);
    if (bass) *bass = g_bass_target.load(std::memory_order_relaxed);
    if (other) *other = g_other_target.load(std::memory_order_relaxed);
}

// Any thread (seek, track change): the render thread starts the new timeline on its next buffer.
void scnet_engine_clear(void) {
    g_resetRequested.store(true, std::memory_order_release);
    g_meter_vocals.store(0.0f, std::memory_order_relaxed);
    g_meter_drums.store(0.0f, std::memory_order_relaxed);
    g_meter_bass.store(0.0f, std::memory_order_relaxed);
    g_meter_other.store(0.0f, std::memory_order_relaxed);
}

void scnet_engine_get_stem_meters(float* vocals, float* drums, float* bass, float* other) {
    if (vocals) *vocals = g_meter_vocals.load(std::memory_order_relaxed);
    if (drums) *drums = g_meter_drums.load(std::memory_order_relaxed);
    if (bass) *bass = g_meter_bass.load(std::memory_order_relaxed);
    if (other) *other = g_meter_other.load(std::memory_order_relaxed);
}

void scnet_engine_set_paused(bool paused) {
    g_paused.store(paused, std::memory_order_relaxed);
}

// Render thread. A new timeline (stems on, seek, skip, a switch between read-ahead and delay): what was taken and
// separated before goes.
static void startTimeline(void) {
    int64_t generation = g_generation.load(std::memory_order_relaxed) + 1;
    g_generation.store(generation, std::memory_order_release);
    g_ring.end.store(0, std::memory_order_release);
    g_ring.from.store(0, std::memory_order_release);
    s_inputFrames = 0;
    s_modelFrames = 0;
    s_heard = 0;
    s_stemsOn = false;
    s_stemsMixRatio = 0.0f;
    SCNetWorkerReset(generation);   // before the next frames are pushed, so the worker's frame 0 is ours
}

// Render thread: the meters, from the stems' squared sums over `counted` frames (vocals, drums, bass, other).
static void updateMeters(const float sums[4], int counted) {
    if (counted <= 0) return;
    std::atomic<float> *meters[4] = {&g_meter_vocals, &g_meter_drums, &g_meter_bass, &g_meter_other};
    for (int s = 0; s < 4; s++) {
        float rms = sqrtf(sums[s] / (2.0f * counted));
        meters[s]->store(meters[s]->load(std::memory_order_relaxed) * 0.8f + rms * 0.2f, std::memory_order_relaxed);
    }
}

// Read-ahead, render thread. Up to `frames` (<= kAheadChunk) of Spotify's sound into the original's ring and to the
// worker, stopping where Spotify marks its sound silent: paused, buffering, or nothing decoded that far ahead yet (as
// Sing reads ahead without the verified queue). *came is how many came.
static OSStatus pullSource(UInt32 frames, const AudioTimeStamp *time, UInt32 *came) {
    struct { AudioBufferList list; AudioBuffer more; } buffers;
    float *planes[2] = {s_aheadLeft, s_aheadRight};
    buffers.list.mNumberBuffers = 2;
    for (UInt32 c = 0; c < 2; c++) {
        buffers.list.mBuffers[c].mNumberChannels = 1;
        buffers.list.mBuffers[c].mDataByteSize = frames * (UInt32)sizeof(float);
        buffers.list.mBuffers[c].mData = planes[c];
    }
    *came = 0;
    OSStatus status = SGAudioPipelinePullOriginalAvailable(frames, &buffers.list, time, came);
    if (status != noErr) {
        *came = 0;
        return status;
    }
    for (UInt32 i = 0; i < *came; i++) {
        uint32_t at = (uint32_t)((s_inputFrames + i) & kRingMask) * 2;
        g_ring.original[at] = s_aheadLeft[i];
        g_ring.original[at + 1] = s_aheadRight[i];
    }
    if (*came) SCNetWorkerPushAudio(s_aheadLeft, s_aheadRight, (int32_t)*came);
    s_inputFrames += *came;
    return noErr;
}

// Read-ahead, render thread: `count` frames from s_heard on into left and right. The stem mix where the worker has
// written it, the original elsewhere; the stems come in once written kStemsMargin past the frame playing (so a worker
// still catching up does not flicker them in and out) and stay while they last, crossfaded in over ~30 ms.
static void playAhead(float *left, float *right, UInt32 count, float sums[4], int *counted) {
    const float alpha = 1.0f - expf(-1.0f / (kModelRate * 0.030f));
    const float v_tgt = g_vocal_target.load(std::memory_order_relaxed);
    const float d_tgt = g_drums_target.load(std::memory_order_relaxed);
    const float b_tgt = g_bass_target.load(std::memory_order_relaxed);
    const float o_tgt = g_other_target.load(std::memory_order_relaxed);
    const int64_t stemsEnd = g_ring.end.load(std::memory_order_acquire);
    const int64_t stemsFrom = g_ring.from.load(std::memory_order_acquire);
    for (UInt32 i = 0; i < count; i++) {
        const int64_t frame = s_heard + i;
        s_cur_vocal += alpha * (v_tgt - s_cur_vocal);
        s_cur_drums += alpha * (d_tgt - s_cur_drums);
        s_cur_bass  += alpha * (b_tgt - s_cur_bass);
        s_cur_other += alpha * (o_tgt - s_cur_other);

        const bool covered = frame >= stemsFrom && frame < stemsEnd;
        s_stemsOn = s_stemsOn ? covered : covered && stemsEnd - frame >= kStemsMargin;
        s_stemsMixRatio += alpha * ((s_stemsOn ? 1.0f : 0.0f) - s_stemsMixRatio);

        const uint32_t at = (uint32_t)(frame & kRingMask) * 2;
        const float origL = g_ring.original[at], origR = g_ring.original[at + 1];
        if (!s_stemsOn) {
            left[i] = origL;
            right[i] = origR;
            continue;
        }
        const float vl = g_ring.vocals[at], vr = g_ring.vocals[at + 1];
        const float dl = g_ring.drums[at],  dr = g_ring.drums[at + 1];
        const float bl = g_ring.bass[at],   br = g_ring.bass[at + 1];
        const float ol = g_ring.other[at],  orr = g_ring.other[at + 1];
        sums[0] += vl * vl + vr * vr;
        sums[1] += dl * dl + dr * dr;
        sums[2] += bl * bl + br * br;
        sums[3] += ol * ol + orr * orr;
        (*counted)++;
        const float mixedL = s_cur_vocal * vl + s_cur_drums * dl + s_cur_bass * bl + s_cur_other * ol;
        const float mixedR = s_cur_vocal * vr + s_cur_drums * dr + s_cur_bass * br + s_cur_other * orr;
        left[i]  = (1.0f - s_stemsMixRatio) * origL + s_stemsMixRatio * mixedL;
        right[i] = (1.0f - s_stemsMixRatio) * origR + s_stemsMixRatio * mixedR;
    }
    s_heard += count;
}

// Read-ahead, render thread: one step of `n` frames (<= kAheadChunk).
static OSStatus aheadStep(UInt32 n, float *left, float *right, const AudioTimeStamp *time, float sums[4], int *counted) {
    // 1. Spotify's sound for now. An error plays nothing and keeps the lead, as Spotify's own path would be silent.
    UInt32 now = 0;
    OSStatus status = pullSource(n, time, &now);
    if (status != noErr) {
        memset(left, 0, n * sizeof(float));
        memset(right, 0, n * sizeof(float));
        return status;
    }
    // 2. While the worker is up and the lead is short, up to as much again: the lead grows by the time played, so it
    // is full kDelaySeconds after a reset. Not when Spotify fell short: it has nothing further yet. A short or failed
    // pull here only means the lead grows later.
    const int64_t lead = g_workerActive.load(std::memory_order_relaxed) ? kAheadLead : 0;
    if (now == n) {
        const int64_t want = lead - (s_inputFrames - s_heard - n);   // the lead after this step plays
        // const int64_t want = std::min(lead - (s_inputFrames - s_heard - n),
        //                               kWorkerBacklog - (s_inputFrames - g_ring.end.load(std::memory_order_acquire)));
        UInt32 more = 0;
        if (want > 0) pullSource((UInt32)std::min<int64_t>(want, n), time, &more);
    }
    // 3. What plays. While Spotify's sound flows, n frames, the lead as it is. When it falls short: paused, only what
    // came (the lead waits for play to resume); playing (buffering, the queue's end), the lead plays out.
    const int64_t buffered = s_inputFrames - s_heard;
    int64_t play = now == n ? n : g_paused.load(std::memory_order_relaxed) ? now : n;
    play = std::max<int64_t>(0, std::min(play, buffered));
    playAhead(left, right, (UInt32)play, sums, counted);
    for (UInt32 i = (UInt32)play; i < n; i++) left[i] = right[i] = 0.0f;
    return noErr;
}

bool scnet_engine_read_ahead(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time, OSStatus *status) {
    if (!g_enabled.load(std::memory_order_relaxed) || !data || !status || data->mNumberBuffers != 2) return false;
    for (UInt32 b = 0; b < 2; b++) {
        const AudioBuffer &buffer = data->mBuffers[b];
        if (!buffer.mData || buffer.mNumberChannels != 1 || buffer.mDataByteSize < frames * sizeof(float)) return false;
    }
    // Back after the delay mode had the output (or after nothing at all for a while): a fresh timeline.
    const int64_t buffers = g_outputBuffers.load(std::memory_order_relaxed);
    if (buffers - g_aheadBuffer.load(std::memory_order_relaxed) > kAheadGrace) g_resetRequested.store(true, std::memory_order_release);
    g_aheadBuffer.store(buffers, std::memory_order_relaxed);
    if (g_resetRequested.exchange(false, std::memory_order_acq_rel)) startTimeline();

    float *left = (float *)data->mBuffers[0].mData, *right = (float *)data->mBuffers[1].mData;
    float sums[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    int counted = 0;
    *status = noErr;
    for (UInt32 done = 0; done < frames;) {
        const UInt32 n = std::min(frames - done, kAheadChunk);
        if (*status == noErr) {
            *status = aheadStep(n, left + done, right + done, time, sums, &counted);
        } else {   // after an error, the rest of the buffer is silence too
            memset(left + done, 0, n * sizeof(float));
            memset(right + done, 0, n * sizeof(float));
        }
        done += n;
    }
    updateMeters(sums, counted);
    // NaN/Inf from the model would otherwise reach speed/pitch before renderedCallback's guard.
    for (UInt32 i = 0; i < frames; i++) {
        if (!std::isfinite(left[i])) left[i] = 0.0f;
        if (!std::isfinite(right[i])) right[i] = 0.0f;
    }
    return true;
}

void scnet_engine_process(float* left, float* right, int num_frames) {
    if (!left || !right || num_frames <= 0) return;

    if (!g_enabled.load(std::memory_order_relaxed)) {
        s_stemsMixRatio = 0.0f;
        return;
    }
    // The read-ahead put the stems in at the source for this buffer: nothing to do here. When it stops (a source
    // processor came, the source changed), this stage takes over after kAheadGrace buffers, from a fresh timeline.
    const int64_t buffers = g_outputBuffers.fetch_add(1, std::memory_order_relaxed) + 1;
    const bool ahead = buffers - g_aheadBuffer.load(std::memory_order_relaxed) <= kAheadGrace;
    if (ahead != s_outputSawAhead) {
        s_outputSawAhead = ahead;
        if (!ahead) g_resetRequested.store(true, std::memory_order_release);
    }
    if (ahead) return;

    // if (!g_enabled.load(std::memory_order_relaxed) || !g_rateWorks || num_frames > kLargestBuffer) {
    if (!g_rateWorks || num_frames > kLargestBuffer) {
        s_stemsMixRatio = 0.0f;
        return;
    }

    // if (g_resetRequested.exchange(false, std::memory_order_acq_rel)) {
    //     int64_t generation = g_generation.load(std::memory_order_relaxed) + 1;
    //     g_generation.store(generation, std::memory_order_release);
    //     g_ring.end.store(0, std::memory_order_release);
    //     g_ring.from.store(0, std::memory_order_release);
    //     s_inputFrames = 0;
    //     s_modelFrames = 0;
    //     s_stemsMixRatio = 0.0f;
    //     SCNetWorkerReset(generation);   // before this buffer is pushed, so the worker's frame 0 is ours
    // }
    if (g_resetRequested.exchange(false, std::memory_order_acq_rel)) startTimeline();

    // The input into the original's ring first (the output below overwrites left and right).
    const int64_t first = s_inputFrames;
    for (int i = 0; i < num_frames; i++) {
        uint32_t in = (uint32_t)((first + i) & kRingMask) * 2;
        g_ring.original[in] = left[i];
        g_ring.original[in + 1] = right[i];
    }
    s_inputFrames += num_frames;

    // Then to the worker at 44.1 kHz: model frame k is input frame k * g_step, made from the 4 input frames around it
    // once the later two have come. At 44.1 kHz that is the input itself.
    if (g_step == 1.0) {
        SCNetWorkerPushAudio(left, right, num_frames);
        s_modelFrames += num_frames;
    } else {
        auto input = [](int64_t f, int c) { return g_ring.original[(uint32_t)(std::max<int64_t>(f, 0) & kRingMask) * 2 + c]; };
        int n = 0;
        for (;;) {
            const double x = (double)s_modelFrames * g_step;
            const int64_t i0 = (int64_t)x;
            if (i0 + 2 >= s_inputFrames) break;
            const float t = (float)(x - (double)i0);
            s_pushLeft[n] = hermite(input(i0 - 1, 0), input(i0, 0), input(i0 + 1, 0), input(i0 + 2, 0), t);
            s_pushRight[n] = hermite(input(i0 - 1, 1), input(i0, 1), input(i0 + 1, 1), input(i0 + 2, 1), t);
            s_modelFrames++;
            if (++n == kPushChunk) {
                SCNetWorkerPushAudio(s_pushLeft, s_pushRight, n);
                n = 0;
            }
        }
        if (n) SCNetWorkerPushAudio(s_pushLeft, s_pushRight, n);
    }

    // Smoothing coefficient: ~30ms filter
    const float alpha = 1.0f - expf(-1.0f / (g_sampleRate * 0.030f));

    float v_tgt = g_vocal_target.load(std::memory_order_relaxed);
    float d_tgt = g_drums_target.load(std::memory_order_relaxed);
    float b_tgt = g_bass_target.load(std::memory_order_relaxed);
    float o_tgt = g_other_target.load(std::memory_order_relaxed);

    int64_t stemsEnd = g_ring.end.load(std::memory_order_acquire);
    int64_t stemsFrom = g_ring.from.load(std::memory_order_acquire);
    float sum_v = 0.0f, sum_d = 0.0f, sum_b = 0.0f, sum_o = 0.0f;
    int counted = 0;

    for (int i = 0; i < num_frames; i++) {
        int64_t now = first + i;

        // Smooth fader adjustments
        s_cur_vocal += alpha * (v_tgt - s_cur_vocal);
        s_cur_drums += alpha * (d_tgt - s_cur_drums);
        s_cur_bass  += alpha * (b_tgt - s_cur_bass);
        s_cur_other += alpha * (o_tgt - s_cur_other);

        int64_t frame = now - g_delayFrames;
        if (frame < 0) {   // the delay is filling: silence
            left[i] = 0.0f;
            right[i] = 0.0f;
            continue;
        }
        uint32_t idx = (uint32_t)(frame & kRingMask) * 2;
        float orig_l = g_ring.original[idx];
        float orig_r = g_ring.original[idx + 1];
        // The same moment in the stems' 44.1 kHz frames, between m0 and m0 + 1; all 4 neighbours must be there.
        const double m = (double)frame / g_step;
        const int64_t m0 = (int64_t)m;
        const float t = (float)(m - (double)m0);
        bool hasStems = m0 - 1 >= stemsFrom && m0 + 2 < stemsEnd;
        s_stemsMixRatio += alpha * ((hasStems ? 1.0f : 0.0f) - s_stemsMixRatio);

        if (!hasStems) {
            left[i] = orig_l;
            right[i] = orig_r;
            continue;
        }
        uint32_t at = (uint32_t)(m0 & kRingMask) * 2;
        float dl = g_ring.drums[at],     dr = g_ring.drums[at + 1];
        float bl = g_ring.bass[at],      br = g_ring.bass[at + 1];
        float ol = g_ring.other[at],     orr= g_ring.other[at + 1];
        float vl = g_ring.vocals[at],    vr = g_ring.vocals[at + 1];

        sum_v += vl * vl + vr * vr;
        sum_d += dl * dl + dr * dr;
        sum_b += bl * bl + br * br;
        sum_o += ol * ol + orr * orr;
        counted++;

        // Mixed stem audio, at the 4 model frames around this moment, then between them
        float tapL[4], tapR[4];
        for (int k = 0; k < 4; k++) {
            uint32_t j = (uint32_t)((m0 - 1 + k) & kRingMask) * 2;
            tapL[k] = s_cur_vocal * g_ring.vocals[j] + s_cur_drums * g_ring.drums[j] + s_cur_bass * g_ring.bass[j] + s_cur_other * g_ring.other[j];
            tapR[k] = s_cur_vocal * g_ring.vocals[j + 1] + s_cur_drums * g_ring.drums[j + 1] + s_cur_bass * g_ring.bass[j + 1] + s_cur_other * g_ring.other[j + 1];
        }
        float mixed_l = hermite(tapL[0], tapL[1], tapL[2], tapL[3], t);
        float mixed_r = hermite(tapR[0], tapR[1], tapR[2], tapR[3], t);

        // Crossfade with the delayed original
        left[i]  = (1.0f - s_stemsMixRatio) * orig_l + s_stemsMixRatio * mixed_l;
        right[i] = (1.0f - s_stemsMixRatio) * orig_r + s_stemsMixRatio * mixed_r;
    }

    if (counted > 0) {
        float rms_v = sqrtf(sum_v / (2.0f * counted));
        float rms_d = sqrtf(sum_d / (2.0f * counted));
        float rms_b = sqrtf(sum_b / (2.0f * counted));
        float rms_o = sqrtf(sum_o / (2.0f * counted));
        g_meter_vocals.store(g_meter_vocals.load(std::memory_order_relaxed) * 0.8f + rms_v * 0.2f, std::memory_order_relaxed);
        g_meter_drums.store(g_meter_drums.load(std::memory_order_relaxed) * 0.8f + rms_d * 0.2f, std::memory_order_relaxed);
        g_meter_bass.store(g_meter_bass.load(std::memory_order_relaxed) * 0.8f + rms_b * 0.2f, std::memory_order_relaxed);
        g_meter_other.store(g_meter_other.load(std::memory_order_relaxed) * 0.8f + rms_o * 0.2f, std::memory_order_relaxed);
    }
}
