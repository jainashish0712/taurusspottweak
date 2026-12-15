// The reverb: Geode's engine (vendor/audio/geode, MIT), a clean-room algorithmic reverb built after FabFilter
// Pro-R's controls: Space steplessly over 14 room models, Decay Rate, Brightness, Character, Distance, Width, a
// Decay Rate EQ inside its delay network and a Post EQ. This file only maps the settings (AudioEffects.h) onto
// Geode's parameters and does the dry/wet mix, so the Post EQ can keep the reverb's loudness even, as Pro-R's does
// and Geode's does not. Since 2026-12-15 it also adds Reverb boost (the reverb alone up to 12 dB louder), which Pro-R
// has not. Geode allocates only when made (setSampleRate); its process() does not.
// The earlier reverb on sndfilter is parked in SGDSPReverbSndfilter.m.
// By path, so no build needs an include flag for it; third-party code, so its warnings are not ours (-Werror).
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#include "../../../../vendor/audio/geode/GeodeEngine.hpp"
#pragma clang diagnostic pop
#include <cmath>
#include <cstring>
#include <new>

#import "SGDSPEffects.h"

using namespace geode;

namespace {

const int kCurvePoints = 48;   // where the Post EQ's loudness is measured, log spaced over 20 Hz ... 20 kHz

double clampd(double v, double lo, double hi) {
    return v < lo ? lo : v > hi ? hi : v;
}

// Our Space is the decay time in seconds, as Pro-R shows it; Geode's is a position over its rooms, 0 ... 1, each with
// its natural decay (0.3 s for the smallest to 8 s for the largest). The position whose decay is `seconds`.
float spacePosition(double seconds) {
    float lo = 0, hi = 1;
    for (int i = 0; i < 32; i++) {
        float mid = 0.5f * (lo + hi);
        if (spaceAt(mid).decayS < seconds) lo = mid;
        else hi = mid;
    }
    return 0.5f * (lo + hi);
}

}

struct SGDSPReverb {
    Engine engine;
    float dry[2][kSGDSPEffectMaxFrames];
    // Set under the engine's lock, read on the render thread under it; each block ramps from the last block's.
    float mix = 0, mixNow = 0, compensation = 1, compensationNow = 1;
};

static void apply(SGDSPReverb *r, const SGDSPReverbParams &s) {
    float *p = r->engine.p;
    p[kSpace] = spacePosition(clampd(s.space, 0.3, 8));
    p[kDecayRate] = (float)clampd(s.decayRate, kDecayMin, kDecayMax);
    p[kBrightness] = (float)((clampd(s.brightness, -100, 100) + 100) / 2);   // ours -100 ... +100, Geode's 0 ... 100
    p[kCharacter] = (float)clampd(s.character, 0, 100);
    p[kDistance] = (float)clampd(s.distance, 0, 100);
    p[kWidth] = (float)clampd(s.width, 0, 120);
    p[kMix] = 100;   // Geode gives the reverb alone; the mix is done here
    p[kOutput] = 0;
    p[kAlgorithm] = (float)(s.style < 0 ? 0 : s.style >= kNumAlgorithms ? kNumAlgorithms - 1 : s.style);
    p[kThickness] = (float)clampd(s.thickness, 0, 100);
    p[kPredelay] = (float)clampd(s.predelay, 0, 500);
    p[kPredelaySync] = 0;
    p[kDucking] = (float)clampd(s.ducking, 0, 100);
    p[kAutoGate] = s.autoGate ? 1 : 0;
    p[kGateHold] = (float)clampd(s.gateHold, 0, 2000);   // the threshold stays Geode's -40 dB: Pro-R sets its own
    p[kFreeze] = s.freeze ? 1 : 0;

    // A Decay Rate EQ band's rate (25 ... 400 %) is Geode's change in octaves of decay time (-2 ... +2).
    for (int b = 0; b < kDecayBands; b++) {
        bool used = b < s.decayBandCount;
        const SGDSPReverbBand *band = used ? &s.decayBands[b] : nullptr;
        p[dp(b, kDUsed)] = used ? 1 : 0;
        if (!used) continue;
        p[dp(b, kDOn)] = band->enabled ? 1 : 0;
        p[dp(b, kDShape)] = band->shape <= SGDSPBandNotch ? band->shape : kDBell;   // the same order as Geode's
        p[dp(b, kDFreq)] = (float)clampd(band->frequency, 20, 20000);
        p[dp(b, kDAmount)] = (float)std::log2(clampd(band->value, 25, 400) / 100);
        p[dp(b, kDQ)] = (float)clampd(band->q, 0.1, 10);
    }
    for (int b = 0; b < kPostBands; b++) {
        bool used = b < s.postBandCount;
        const SGDSPReverbBand *band = used ? &s.postBands[b] : nullptr;
        p[pp(b, kPUsed)] = used ? 1 : 0;
        if (!used) continue;
        int shape = band->shape == SGDSPBandLowShelf ? kPLowShelf : band->shape == SGDSPBandHighShelf ? kPHighShelf
                  : band->shape == SGDSPBandLowCut ? kPLowCut : band->shape == SGDSPBandHighCut ? kPHighCut : kPBell;
        p[pp(b, kPOn)] = band->enabled ? 1 : 0;
        p[pp(b, kPShape)] = shape;
        p[pp(b, kPFreq)] = (float)clampd(band->frequency, 20, 20000);
        p[pp(b, kPGain)] = (float)clampd(band->value, -30, 30);
        p[pp(b, kPQ)] = (float)clampd(band->q, 0.1, 10);
        p[pp(b, kPSlope)] = 1;   // 12 dB/octave for the cuts
        p[placeParam(b)] = kStereo;
    }

    // Pro-R keeps the reverb's loudness as the Post EQ changes: the inverse of the curve's mean power.
    double power = 0;
    for (int k = 0; k < kCurvePoints; k++) {
        double hz = 20 * std::pow(1000.0, (double)k / (kCurvePoints - 1));
        power += std::norm(r->engine.postResponseAt((float)hz));
    }
    // r->compensation = (float)clampd(1 / std::sqrt(std::fmax(power / kCurvePoints, 1e-6)), 0.0625, 16);
    // Reverb boost (since 2026-12-15): the reverb alone louder, on the same per-block glide as the Post EQ's level.
    r->compensation = (float)(clampd(1 / std::sqrt(std::fmax(power / kCurvePoints, 1e-6)), 0.0625, 16)
                              * std::pow(10.0, clampd(s.boost, 0, 12) / 20));
    r->mix = (float)(clampd(s.amount, 0, 100) / 100);
}

SGDSPReverb *SGDSPReverbCreate(double rate, SGDSPReverbParams params) {
    try {
        SGDSPReverb *r = new SGDSPReverb();
        r->engine.setSampleRate((float)rate);
        apply(r, params);
        r->engine.reset();   // starts at the settings rather than gliding to them
        r->mixNow = r->mix;
        r->compensationNow = r->compensation;
        return r;
    } catch (...) {   // out of memory: Geode's buffers are std::vector
        return nullptr;
    }
}

void SGDSPReverbSet(SGDSPReverb *reverb, SGDSPReverbParams params) {
    apply(reverb, params);
}

void SGDSPReverbRun(void *state, float *left, float *right, uint32_t frames) {
    SGDSPReverb *r = (SGDSPReverb *)state;
    if (frames > kSGDSPEffectMaxFrames) frames = kSGDSPEffectMaxFrames;
    std::memcpy(r->dry[0], left, frames * sizeof(float));
    std::memcpy(r->dry[1], right, frames * sizeof(float));
    r->engine.process(left, right, left, right, frames);

    // Geode's own mix law, equal power, with the Post EQ's loudness kept even and Reverb boost on the reverb (comp).
    const float n = frames ? (float)frames : 1;
    float mix = r->mixNow, mixStep = (r->mix - mix) / n;
    float comp = r->compensationNow, compStep = (r->compensation - comp) / n;
    for (uint32_t i = 0; i < frames; i++, mix += mixStep, comp += compStep) {
        const float dryGain = std::cos(mix * kPi * 0.5f), wetGain = std::sin(mix * kPi * 0.5f) * comp;
        left[i] = r->dry[0][i] * dryGain + left[i] * wetGain;
        right[i] = r->dry[1][i] * dryGain + right[i] * wetGain;
    }
    r->mixNow = r->mix;
    r->compensationNow = r->compensation;
}

void SGDSPReverbFree(void *state) {
    delete (SGDSPReverb *)state;
}
