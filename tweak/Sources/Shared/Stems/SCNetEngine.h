// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Copyright (C) 2026 Raka-Saka
//
// SCNet Real-Time Engine C/C++ Interface

#pragma once

#include <stdbool.h>
#include <AudioToolbox/AudioToolbox.h>

#ifdef __cplusplus
extern "C" {
#endif

// Engine lifecycle
int scnet_engine_init(int sample_rate);
void scnet_engine_release(void);

// Enable / Disable
void scnet_engine_set_enabled(bool enabled);
bool scnet_engine_is_enabled(void);
bool scnet_engine_is_ready(void);
void scnet_engine_reload(void);

// Real-time Stem Faders (0.0 to 2.0, 1.0 = 100%)
void scnet_engine_set_stem_levels(float vocals, float drums, float bass, float other);
void scnet_engine_get_stem_levels(float* vocals, float* drums, float* bass, float* other);
void scnet_engine_get_stem_meters(float* vocals, float* drums, float* bass, float* other);
void scnet_engine_clear(void);

// Real-time CoreAudio Render Callback (the delay mode, at the output; passes through while the read-ahead runs)
void scnet_engine_process(float* left, float* right, int num_frames);

// The audio pipeline's read-ahead (SGAudioPipelineSetReadAheadProcessor): the stems over Spotify's own 44.1 kHz sound,
// the song playing on while the lead builds. Render thread.
bool scnet_engine_read_ahead(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time, OSStatus *status);
// Spotify's paused state (any thread): while Spotify's sound stops, a paused player keeps the lead, a playing one
// (buffering, the queue's end) plays it out.
void scnet_engine_set_paused(bool paused);

#ifdef __cplusplus
}
#endif
