// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Copyright (C) 2026 Raka-Saka
//
// SCNet Real-Time Engine Implementation
//
// The output plays a fixed kDelayFrames behind Spotify: frame n of the output is input frame n - L, as the stem mix
// once the worker has written that frame, otherwise as the delayed original. The first L frames after a reset
// (turning stems on, seek, track change) are silence. Stems off leaves the live sound untouched.

#import "SCNetEngine.h"
#import "SCNetModelManager.h"
#import "Core/SGLog.h"
#include <atomic>
#include <cmath>
#include <cstring>
#include <vector>
#include <algorithm>

extern "C" {
typedef void (*SCNetStemsCallback)(const float*, const float*, const float*, const float*, int32_t, int64_t, int64_t);
int32_t SCNetWorkerStart(const char *modelPath, SCNetStemsCallback callback);
void SCNetWorkerStop(void);
void SCNetWorkerReset(int64_t generation);
int32_t SCNetWorkerIsReady(void);
void SCNetWorkerPushAudio(const float *left, const float *right, int32_t frames);
}

static constexpr int kModelRate = 44100;   // SCNet only takes 44.1 kHz
// The worker's window (SCNetWorker.swift): emit 4 s per run, 1 s of future context, so a run must finish within
// L - 5 s. Keep L at or under 10 s (owner's limit).
static constexpr int64_t kDelayFrames = 9 * kModelRate;

// ~11.9 s of stereo audio per ring (2^19 frames): more than L plus the worker's lead.
static constexpr uint32_t kRingCapacity = 524288;
static constexpr uint32_t kRingMask = kRingCapacity - 1;
static_assert(kDelayFrames + 8192 < kRingCapacity, "the delay must fit the rings");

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
static int64_t s_inputFrames = 0;               // render thread only: input frames since the last reset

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

int scnet_engine_init(int sample_rate) {
    g_sampleRate = (sample_rate > 0) ? sample_rate : kModelRate;
    if (g_sampleRate != kModelRate) {
        SGLog(@"stems: output runs at %d Hz; SCNet only takes %d Hz, so stems pass the sound through", g_sampleRate, kModelRate);
    }
    g_ring.init();
    g_resetRequested.store(true, std::memory_order_release);
    s_cur_vocal = 1.0f;
    s_cur_drums = 1.0f;
    s_cur_bass = 1.0f;
    s_cur_other = 1.0f;
    s_stemsMixRatio = 0.0f;

    // Listen for model download completion
    [NSNotificationCenter.defaultCenter addObserverForName:SCNetModelStatusDidChangeNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification * _Nonnull note) {
        if (g_enabled.load(std::memory_order_relaxed) && SCNetModelManager.sharedManager.isModelReady) {
            if (!g_workerActive.load(std::memory_order_relaxed)) {
                NSURL *url = SCNetModelManager.sharedManager.modelURL;
                if (url) {
                    SCNetWorkerStart(url.path.UTF8String, onStemsReceived);
                    g_workerActive.store(true, std::memory_order_relaxed);
                }
            }
        }
    }];

    return 0;
}

void scnet_engine_release(void) {
    scnet_engine_set_enabled(false);
}

void scnet_engine_set_enabled(bool enabled) {
    // Turning on starts a new delayed timeline (silence for the delay); turning off returns to live sound.
    if (enabled != g_enabled.load(std::memory_order_relaxed)) g_resetRequested.store(true, std::memory_order_release);
    g_enabled.store(enabled, std::memory_order_relaxed);
    if (enabled) {
        if (SCNetModelManager.sharedManager.isModelReady) {
            if (!g_workerActive.load(std::memory_order_relaxed)) {
                NSURL *url = SCNetModelManager.sharedManager.modelURL;
                if (url) {
                    SCNetWorkerStart(url.path.UTF8String, onStemsReceived);
                    g_workerActive.store(true, std::memory_order_relaxed);
                }
            }
        } else {
            [SCNetModelManager.sharedManager startDownloadIfNeeded];
        }
    } else {
        if (g_workerActive.load(std::memory_order_relaxed)) {
            SCNetWorkerStop();
            g_workerActive.store(false, std::memory_order_relaxed);
        }
    }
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

void scnet_engine_process(float* left, float* right, int num_frames) {
    if (!left || !right || num_frames <= 0) return;

    if (!g_enabled.load(std::memory_order_relaxed) || g_sampleRate != kModelRate) {
        s_stemsMixRatio = 0.0f;
        return;
    }

    if (g_resetRequested.exchange(false, std::memory_order_acq_rel)) {
        int64_t generation = g_generation.load(std::memory_order_relaxed) + 1;
        g_generation.store(generation, std::memory_order_release);
        g_ring.end.store(0, std::memory_order_release);
        g_ring.from.store(0, std::memory_order_release);
        s_inputFrames = 0;
        s_stemsMixRatio = 0.0f;
        SCNetWorkerReset(generation);   // before this buffer is pushed, so the worker's frame 0 is ours
    }

    // Push input audio to the SCNet worker (before it is overwritten below)
    SCNetWorkerPushAudio(left, right, num_frames);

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
        int64_t now = s_inputFrames++;
        uint32_t in = (uint32_t)(now & kRingMask) * 2;
        g_ring.original[in] = left[i];
        g_ring.original[in + 1] = right[i];

        // Smooth fader adjustments
        s_cur_vocal += alpha * (v_tgt - s_cur_vocal);
        s_cur_drums += alpha * (d_tgt - s_cur_drums);
        s_cur_bass  += alpha * (b_tgt - s_cur_bass);
        s_cur_other += alpha * (o_tgt - s_cur_other);

        int64_t frame = now - kDelayFrames;
        if (frame < 0) {   // the delay is filling: silence
            left[i] = 0.0f;
            right[i] = 0.0f;
            continue;
        }
        uint32_t idx = (uint32_t)(frame & kRingMask) * 2;
        float orig_l = g_ring.original[idx];
        float orig_r = g_ring.original[idx + 1];
        bool hasStems = frame >= stemsFrom && frame < stemsEnd;
        s_stemsMixRatio += alpha * ((hasStems ? 1.0f : 0.0f) - s_stemsMixRatio);

        if (!hasStems) {
            left[i] = orig_l;
            right[i] = orig_r;
            continue;
        }
        float dl = g_ring.drums[idx],     dr = g_ring.drums[idx + 1];
        float bl = g_ring.bass[idx],      br = g_ring.bass[idx + 1];
        float ol = g_ring.other[idx],     orr= g_ring.other[idx + 1];
        float vl = g_ring.vocals[idx],    vr = g_ring.vocals[idx + 1];

        sum_v += vl * vl + vr * vr;
        sum_d += dl * dl + dr * dr;
        sum_b += bl * bl + br * br;
        sum_o += ol * ol + orr * orr;
        counted++;

        // Mixed stem audio
        float mixed_l = s_cur_vocal * vl + s_cur_drums * dl + s_cur_bass * bl + s_cur_other * ol;
        float mixed_r = s_cur_vocal * vr + s_cur_drums * dr + s_cur_bass * br + s_cur_other * orr;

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
