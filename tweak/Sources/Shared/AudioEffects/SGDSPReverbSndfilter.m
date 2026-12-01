// PARKED, not built: the reverb on sndfilter's tank (vendor/audio/sndfilter), written before Geode was found and
// kept for reference. The reverb now runs on Geode (SGDSPReverb.mm). To bring this one back: change the 0 below to 1,
// rename SGDSPReverb.mm out of the way (both define the SGDSPReverb* functions), add sndfilter/reverb.c back to
// vendor/audio/Makefile's SOURCES and point tweak/Makefile's per-file include at $(SG_AUDIO)/sndfilter.
#if 0
// The reverb: sndfilter's tank (vendor/audio/sndfilter, the reverb JamesDSP ships, after Freeverb3's
// Progenitor2), driven by controls after FabFilter Pro-R's as its manual describes them. Around the tank, all
// here: the input's stereo linking, distance filter and predelay, Character's late echoes; after it the Post EQ
// with its gain kept even, Character's chorus, the wet sound's width and the dry/wet mix. The Decay Rate EQ runs
// inside the tank, on every pass (sf_reverb_setloopeq). Nothing here allocates once made.
#import "SGDSPEffects.h"
#import "reverb.h"
#import <math.h>
#import <stdlib.h>
#import <string.h>

enum { kPredelayFrames = 1 << 15 };   // 0.68 s at 48 kHz: the longest predelay plus the echo behind it
enum { kChorusFrames = 4096 };        // 85 ms at 48 kHz
enum { kCurvePoints = 48 };           // where the EQ curves are measured, log spaced over 20 Hz ... 20 kHz

// What one pass round sndfilter's tank loses at rt60 = 1 s: its loop decay, 0.237 a pass at that time. The Decay
// Rate EQ turns a band's rate r into (1 - 1/r) of this, so a boost can never undo the whole loss. The tank's
// allpasses lose some more, so rates far from 100 % land a little short of the knob (harness/audio-effects).
const double SGDSPReverbTankLossDB = 12.5050;
#define kTankLossDB SGDSPReverbTankLossDB

struct SGDSPReverb {
    sf_reverb_state_st *tank;
    int rate;
    sf_sample_st io[kSGDSPEffectMaxFrames];
    float dry[2][kSGDSPEffectMaxFrames];

    // The input: cross-fed, darkened with distance, delayed, an echo behind it.
    float pre[2][kPredelayFrames];
    int prePos;
    float lowpass[2], lowpassCoef;
    float echoDelay;                 // frames after the predelay

    SGBiquad post[SGDSPReverbMaxBands];
    SGBiquadState postState[2][SGDSPReverbMaxBands];
    int postCount;

    float chorus[2][kChorusFrames];
    int chorusPos;
    double chorusPhase, chorusStep;

    // Set under the engine's lock, read on the render thread under it. Each block ramps from the last block's.
    float cross, predelay, echo, postGain, chorusDepth, side, mix;
    float crossNow, predelayNow, echoNow, postGainNow, chorusDepthNow, sideNow, mixNow;
};

static double clampd(double v, double lo, double hi) {
    return v < lo ? lo : v > hi ? hi : v;
}

// Pro-R's Space joins the room's size to its decay; the size here, 0 ... 1 over 0.2 ... 10 s on a log scale.
static double roomSize(double space) {
    return log(clampd(space, 0.2, 10) / 0.2) / log(50);
}

static double curveFrequency(int i) {
    return 20 * pow(1000, (double)i / (kCurvePoints - 1));
}

// The Decay Rate EQ as filters in the tank: a band at rate r takes (1 - 1/r) of the pass's loss back (above 100 %)
// or adds to it, so its frequencies decay r times as long. Where bands pile up past `budget` dB, all are scaled
// down: the loop must always lose.
static int decayFilters(const SGDSPReverbParams *p, double rate, double rt60, double budget, SGBiquad *out) {
    double loss = kTankLossDB / rt60;
    double gains[SGDSPReverbMaxBands];
    const SGDSPReverbBand *bands[SGDSPReverbMaxBands];
    int count = 0;
    for (int i = 0; i < p->decayBandCount && i < SGDSPReverbMaxBands; i++) {
        const SGDSPReverbBand *band = &p->decayBands[i];
        if (!band->enabled || band->shape == SGDSPBandLowCut || band->shape == SGDSPBandHighCut) continue;
        bands[count] = band;
        // Past -60 dB a pass, a band is gone either way; deeper cuts only cost the filter precision.
        gains[count] = fmax(-60, loss * (1 - 100 / clampd(band->value, 25, 400)));
        count++;
    }
    for (int pass = 0; pass < 4; pass++) {
        for (int i = 0; i < count; i++) out[i] = SGDSPReverbBandFilter(bands[i], rate, gains[i]);
        // On the grid and at each band's own frequency, where a narrow bell peaks between grid points.
        double peak = -INFINITY;
        for (int k = 0; k < kCurvePoints; k++) peak = fmax(peak, SGBiquadGainDB(out, count, rate, curveFrequency(k)));
        for (int i = 0; i < count; i++) peak = fmax(peak, SGBiquadGainDB(out, count, rate, bands[i]->frequency));
        if (peak <= budget) return count;
        for (int i = 0; i < count; i++) gains[i] *= fmax(budget, 0) / peak;
    }
    return 0;   // still past the loss: no Decay Rate EQ rather than a tank that rings on
}

// The Post EQ, and the gain that keeps the reverb as loud as without it: the inverse of the curve's mean power.
static int postFilters(const SGDSPReverbParams *p, double rate, SGBiquad *out, float *gain) {
    int count = 0;
    for (int i = 0; i < p->postBandCount && i < SGDSPReverbMaxBands; i++) {
        const SGDSPReverbBand *band = &p->postBands[i];
        if (!band->enabled || band->shape == SGDSPBandNotch) continue;
        out[count++] = SGDSPReverbBandFilter(band, rate, clampd(band->value, -30, 30));
    }
    double power = 0;
    for (int k = 0; k < kCurvePoints; k++) power += pow(10, SGBiquadGainDB(out, count, rate, curveFrequency(k)) / 10);
    *gain = (float)clampd(1 / sqrt(fmax(power / kCurvePoints, 1e-6)), 0.0625, 16);
    return count;
}

// sndfilter's own controls for ours. `make` is the first time: sf_advancereverb, which also sizes the buffers.
static void tune(SGDSPReverb *r, const SGDSPReverbParams *p, bool make) {
    double space = clampd(p->space, 0.2, 10), rt60 = clampd(space * clampd(p->decayRate, 25, 400) / 100, 0.1, 30);
    double size = roomSize(space);
    double bright = (clampd(p->brightness, -100, 100) + 100) / 200;
    double character = clampd(p->character, 0, 100) / 100;
    double early = fmin(character, 0.5) * 2, chorus = fmax(character - 0.5, 0) * 2;   // the knob's two halves
    double distance = clampd(p->distance, 0, 100) / 100;

    // Character, up to half: modulation, early reflections and late echoes come in; past half the modulation
    // deepens to a chorus. Distance: up close the early reflections are loud and bright; further away they sink
    // into the tail, which builds up later. A bigger room spaces its reflections wider (quantised, since new
    // spacing clears the early reflections' short buffers).
    float ertolate = (float)clampd(0.2 + 0.5 * distance + 0.2 * early, 0, 1);
    float erefwet = (float)(-6 - 12 * distance + 3 * early);
    float ereffactor = (float)(round((0.6 + 1.8 * size) * 20) / 20), erefwidth = 0.7f;
    float wander = (float)(0.1 + 0.2 * early + 0.3 * chorus), spin = (float)(0.4 + 1.2 * early + 2.4 * chorus);
    // Brightness: how fast the highs are absorbed in the tank and how much top leaves it; dark rooms hold more bass.
    float damplpf = (float)(1500 * pow(12, bright)), outputlpf = (float)(3000 * pow(6, bright));
    // The tank adds bassb of its low end back on every pass; at long decays a pass loses little, so the boost may
    // take at most 40 % of that loss, or the lows would ring on for good.
    double loss = kTankLossDB / rt60;
    double bassb = fmin(0.05 + 0.25 * (1 - bright), pow(10, 0.4 * loss / 20) - 1);
    float basslpf = 400, inputlpf = 18000;
    // The tank's own output mix stays fully stereo; width is done after it. The dry path is ours.
    float wet = -8, dry = -70, width = 1;
    if (make) {
        sf_advancereverb(r->tank, r->rate, 1, ertolate, erefwet, dry, ereffactor, erefwidth, width, wet, wander, (float)bassb, spin,
                         inputlpf, basslpf, damplpf, outputlpf, (float)rt60, 0);
    } else {
        sf_reverb_retune(r->tank, r->rate, ertolate, erefwet, dry, ereffactor, erefwidth, width, wet, wander, (float)bassb, spin,
                         inputlpf, basslpf, damplpf, outputlpf, (float)rt60);
    }

    SGBiquad loop[SGDSPReverbMaxBands];
    // What the Decay Rate EQ may boost: 80 % of the loss, less what the bass boost already takes.
    int loops = decayFilters(p, r->rate, rt60, 0.8 * loss - 20 * log10(1 + bassb), loop);
    float coefs[SGDSPReverbMaxBands][5];
    for (int i = 0; i < loops; i++) {
        coefs[i][0] = (float)loop[i].b0, coefs[i][1] = (float)loop[i].b1, coefs[i][2] = (float)loop[i].b2;
        coefs[i][3] = (float)loop[i].a1, coefs[i][4] = (float)loop[i].a2;
    }
    sf_reverb_setloopeq(r->tank, loops, coefs);

    int posts = postFilters(p, r->rate, r->post, &r->postGain);
    for (int i = r->postCount; i < posts; i++) r->postState[0][i] = r->postState[1][i] = (SGBiquadState){0, 0};
    r->postCount = posts;

    // Further away the sound arrives darker and later; the echo trails the room by a room's length.
    r->lowpassCoef = (float)(1 - exp(-2 * M_PI * 20000 * pow(0.3, distance) / r->rate));
    r->predelay = (float)((0.002 + 0.04 * distance * (0.4 + 0.6 * size)) * r->rate);
    r->echoDelay = (float)((0.09 + 0.12 * size) * r->rate);
    r->echo = (float)(0.3 * early);
    r->chorusDepth = (float)chorus;

    // Width, as Pro-R's: up to 50 % the reverb opens from mono with its inputs fully cross-fed; from 50 to 100 %
    // the inputs separate until each channel reverberates on its own; past 100 % the side is raised.
    double w = clampd(p->width, 0, 120) / 100;
    r->cross = (float)(w <= 0.5 ? 1 : w <= 1 ? 2 * (1 - w) : 0);
    r->side = (float)(w <= 0.5 ? w / 0.5 : w <= 1 ? 1 : w);
    r->mix = (float)(clampd(p->amount, 0, 100) / 100);
}

static void snapRamps(SGDSPReverb *r) {
    r->crossNow = r->cross, r->predelayNow = r->predelay, r->echoNow = r->echo, r->postGainNow = r->postGain;
    r->chorusDepthNow = r->chorusDepth, r->sideNow = r->side, r->mixNow = r->mix;
}

SGDSPReverb *SGDSPReverbCreate(double rate, SGDSPReverbParams params) {
    SGDSPReverb *r = calloc(1, sizeof *r);
    if (!r) return NULL;
    r->tank = calloc(1, sizeof *r->tank);   // about 2 MB
    if (!r->tank) {
        free(r);
        return NULL;
    }
    r->rate = (int)lround(rate);
    r->chorusStep = 2 * M_PI * 0.6 / rate;   // the chorus voices' sweep, 0.6 Hz
    tune(r, &params, true);
    snapRamps(r);
    // The tank fills its noise table on its first sample: that is a block of silence, here.
    float silence[2][kSGDSPEffectMaxFrames] = {{0}};
    SGDSPReverbRun(r, silence[0], silence[1], kSGDSPEffectMaxFrames);
    return r;
}

void SGDSPReverbSet(SGDSPReverb *reverb, SGDSPReverbParams params) {
    tune(reverb, &params, false);
}

static inline float readDelay(const float *line, int size, int at, float back) {
    float position = (float)at - back;
    while (position < 0) position += size;
    int i0 = (int)position;
    float frac = position - (float)i0;
    int i1 = i0 + 1 == size ? 0 : i0 + 1;
    return line[i0] + (line[i1] - line[i0]) * frac;
}

void SGDSPReverbRun(void *state, float *left, float *right, uint32_t frames) {
    SGDSPReverb *r = state;
    if (frames > kSGDSPEffectMaxFrames) frames = kSGDSPEffectMaxFrames;
    memcpy(r->dry[0], left, frames * sizeof(float));
    memcpy(r->dry[1], right, frames * sizeof(float));
    float n = frames ? (float)frames : 1;
    float cross = r->crossNow, crossStep = (r->cross - cross) / n;
    float predelay = r->predelayNow, predelayStep = (r->predelay - predelay) / n;
    float echo = r->echoNow, echoStep = (r->echo - echo) / n;
    const float maxBack = kPredelayFrames - 2;

    for (uint32_t i = 0; i < frames; i++, cross += crossStep, predelay += predelayStep, echo += echoStep) {
        float l = r->dry[0][i], rr = r->dry[1][i];
        float inL = l * (1 - 0.5f * cross) + rr * 0.5f * cross, inR = rr * (1 - 0.5f * cross) + l * 0.5f * cross;
        r->lowpass[0] += r->lowpassCoef * (inL - r->lowpass[0]);
        r->lowpass[1] += r->lowpassCoef * (inR - r->lowpass[1]);
        r->pre[0][r->prePos] = r->lowpass[0];
        r->pre[1][r->prePos] = r->lowpass[1];
        float back = fminf(predelay, maxBack), echoBack = fminf(predelay + r->echoDelay, maxBack);
        float outL = readDelay(r->pre[0], kPredelayFrames, r->prePos, back);
        float outR = readDelay(r->pre[1], kPredelayFrames, r->prePos, back);
        if (echo > 0) {
            outL += echo * readDelay(r->pre[0], kPredelayFrames, r->prePos, echoBack);
            outR += echo * readDelay(r->pre[1], kPredelayFrames, r->prePos, echoBack);
        }
        r->io[i] = (sf_sample_st){outL, outR};
        r->prePos = r->prePos + 1 == kPredelayFrames ? 0 : r->prePos + 1;
    }

    sf_reverb_process(r->tank, (int)frames, r->io, r->io);

    float postGain = r->postGainNow, postGainStep = (r->postGain - postGain) / n;
    float depth = r->chorusDepthNow, depthStep = (r->chorusDepth - depth) / n;
    float side = r->sideNow, sideStep = (r->side - side) / n;
    float mix = r->mixNow, mixStep = (r->mix - mix) / n;
    const float chorusBase = 0.012f * r->rate, chorusSwing = 0.004f * r->rate;
    for (uint32_t i = 0; i < frames; i++, postGain += postGainStep, depth += depthStep, side += sideStep, mix += mixStep) {
        double wl = r->io[i].L, wr = r->io[i].R;
        for (int k = 0; k < r->postCount; k++) {
            wl = SGBiquadTick(&r->post[k], &r->postState[0][k], wl);
            wr = SGBiquadTick(&r->post[k], &r->postState[1][k], wr);
        }
        float wetL = (float)wl * postGain, wetR = (float)wr * postGain;

        // Character past half: the tail blended with copies of itself on slowly swept delays, a chorus.
        r->chorus[0][r->chorusPos] = wetL;
        r->chorus[1][r->chorusPos] = wetR;
        if (depth > 0) {
            float swingL = (float)sin(r->chorusPhase), swingR = (float)cos(r->chorusPhase);
            float tapL = readDelay(r->chorus[0], kChorusFrames, r->chorusPos, chorusBase + chorusSwing * swingL);
            float tapR = readDelay(r->chorus[1], kChorusFrames, r->chorusPos, chorusBase + chorusSwing * swingR);
            wetL += (tapL - wetL) * 0.5f * depth;
            wetR += (tapR - wetR) * 0.5f * depth;
        }
        r->chorusPhase += r->chorusStep;
        if (r->chorusPhase > 2 * M_PI) r->chorusPhase -= 2 * M_PI;
        r->chorusPos = r->chorusPos + 1 == kChorusFrames ? 0 : r->chorusPos + 1;

        float mid = 0.5f * (wetL + wetR), s = 0.5f * (wetL - wetR) * side;
        float dryL = r->dry[0][i], dryR = r->dry[1][i];
        left[i] = dryL + ((mid + s) - dryL) * mix;
        right[i] = dryR + ((mid - s) - dryR) * mix;
    }
    snapRamps(r);
}

void SGDSPReverbFree(void *state) {
    SGDSPReverb *r = state;
    if (!r) return;
    free(r->tank);
    free(r);
}
#endif
