// The Visualizer's spectrum (SGRSpectrum.h): a ring of the last kSize samples, analyzed every kHop.
#import <Accelerate/Accelerate.h>
#import <math.h>
#import <stdatomic.h>
#import <string.h>
#import "SGRSpectrum.h"

enum { kLog2Size = 12, kSize = 1 << kLog2Size, kHalf = kSize / 2, kHop = 1024 };
// The linear points' own window and how often they are read, both a browser's (SGRSpectrum.h).
enum { kLog2Linear = 11, kLinearSize = 1 << kLog2Linear, kLinearPerSecond = 60 };
// The bands' edges: a kick's fundamental at the bottom, the air of cymbals at the top.
static const double kLowest = 50, kHighest = 14000;

// Main thread, once, before the render thread reads them.
static FFTSetup sg_setup;
static float sg_window[kSize], sg_linearWindow[kLinearSize];
static atomic_bool sg_prepared;

// The render thread's own.
static float sg_ring[kSize], sg_windowed[kSize], sg_real[kHalf], sg_imag[kHalf], sg_power[kHalf];
static uint32_t sg_at, sg_sinceLast, sg_filled;
static uint32_t sg_linearHop, sg_sinceLinear;
static double sg_rate;
static uint32_t sg_from[SGRSpectrumBands], sg_to[SGRSpectrumBands];   // bins, the end not included
static uint32_t sg_linearBin[SGRSpectrumLinearPoints];
static float sg_linearSmooth[SGRSpectrumLinearPoints];                // magnitudes, smoothed
static uint32_t sg_pitchFrom[SGRSpectrumPitchPoints], sg_pitchTo[SGRSpectrumPitchPoints];   // bins, the end not included
static float sg_pitchHeld[SGRSpectrumPitchPoints];                    // magnitudes, held on a rise

// Published.
static _Atomic(float) sg_levels[SGRSpectrumBands];
static _Atomic(float) sg_linear[SGRSpectrumLinearPoints];
static _Atomic(float) sg_pitch[SGRSpectrumPitchPoints];
static _Atomic(uint64_t) sg_generation;

// The pitch points' span (SGRSpectrumPitchPoints): a kick's fundamental and below at the bottom, cymbals at the top.
static const double kPitchLowest = 40, kPitchHighest = 16000;

// Where pitch point `edge` starts (0 ... SGRSpectrumPitchPoints, the last being the top's end), in Hz.
static double pitchEdge(double edge) {
    return kPitchLowest * pow(kPitchHighest / kPitchLowest, edge / SGRSpectrumPitchPoints);
}

double SGRSpectrumPitchHz(int point) {
    return pitchEdge(point + 0.5);
}

void SGRSpectrumPrepare(void) {
    if (atomic_load(&sg_prepared)) return;
    sg_setup = vDSP_create_fftsetup(kLog2Size, kFFTRadix2);
    vDSP_hann_window(sg_window, kSize, vDSP_HANN_DENORM);
    for (int i = 0; i < kLinearSize; i++) {   // Web Audio's Blackman window
        double turn = 2 * M_PI * i / kLinearSize;
        sg_linearWindow[i] = (float)(0.42 - 0.5 * cos(turn) + 0.08 * cos(2 * turn));
    }
    for (int band = 0; band < SGRSpectrumBands; band++) atomic_store(&sg_levels[band], SGRSpectrumFloor);
    for (int i = 0; i < SGRSpectrumPitchPoints; i++) atomic_store(&sg_pitch[i], SGRSpectrumFloor);
    atomic_store_explicit(&sg_prepared, true, memory_order_release);
}

// A band takes the bins whose middles are in it, and at least one, so the low bands, narrower than a bin, still
// read something; two of them can read the same bin.
static void setRate(double rate) {
    sg_rate = rate;
    sg_at = sg_sinceLast = sg_filled = sg_sinceLinear = 0;
    sg_linearHop = (uint32_t)fmax(1, round(rate / kLinearPerSecond));
    memset(sg_ring, 0, sizeof sg_ring);
    double binHz = rate / kSize, ratio = pow(kHighest / kLowest, 1.0 / SGRSpectrumBands);
    for (int band = 0; band < SGRSpectrumBands; band++) {
        double low = kLowest * pow(ratio, band), high = low * ratio;
        uint32_t from = (uint32_t)fmax(1, ceil(low / binHz)), to = (uint32_t)fmin(kHalf, ceil(high / binHz));
        if (from >= kHalf) from = kHalf - 1;
        sg_from[band] = from;
        sg_to[band] = to > from ? to : from + 1;
    }
    // The linear points read single bins as the Pleasures script does: bin (i / 95) * len, len reaching 22 kHz at most.
    // (i / 95 in single precision, as the script keeps it: in double some points land a bin lower.)
    uint32_t len = (uint32_t)floor(kLinearSize / 2 * fmin(1.0, 22000.0 / (rate / 2)));
    for (int i = 0; i < SGRSpectrumLinearPoints; i++) {
        float share = (float)(i * (1.0 / (SGRSpectrumLinearPoints - 1)));
        uint32_t bin = (uint32_t)((double)share * len);
        sg_linearBin[i] = bin < kLinearSize / 2 ? bin : kLinearSize / 2 - 1;
    }
    memset(sg_linearSmooth, 0, sizeof sg_linearSmooth);
    // The pitch points take bins as the bands do: those whose middles are in it, and at least one.
    for (int i = 0; i < SGRSpectrumPitchPoints; i++) {
        uint32_t from = (uint32_t)fmax(1, ceil(pitchEdge(i) / binHz)), to = (uint32_t)fmin(kHalf, ceil(pitchEdge(i + 1) / binHz));
        if (from >= kHalf) from = kHalf - 1;
        sg_pitchFrom[i] = from;
        sg_pitchTo[i] = to > from ? to : from + 1;
    }
    memset(sg_pitchHeld, 0, sizeof sg_pitchHeld);
}

// The power over a band, summed, as a full scale sine's: a Hann window keeps 3/8 of a sine's power over its
// bins, and vDSP's real FFT gives twice the DFT, so a sine of amplitude A sums to 3/8 * kSize^2 * A^2 here.
static void analyse(void) {
    // The ring from its oldest sample, windowed.
    uint32_t tail = kSize - sg_at;
    vDSP_vmul(sg_ring + sg_at, 1, sg_window, 1, sg_windowed, 1, tail);
    vDSP_vmul(sg_ring, 1, sg_window + tail, 1, sg_windowed + tail, 1, sg_at);
    DSPSplitComplex split = {sg_real, sg_imag};
    vDSP_ctoz((const DSPComplex *)sg_windowed, 2, &split, 1, kHalf);
    vDSP_fft_zrip(sg_setup, &split, 1, kLog2Size, kFFTDirection_Forward);
    // The first bin's imaginary part is the Nyquist bin's real one, which no band reaches.
    sg_imag[0] = 0;
    vDSP_zvmags(&split, 1, sg_power, 1, kHalf);
    const float scale = 1.0f / (0.375f * (float)kSize * (float)kSize);
    for (int band = 0; band < SGRSpectrumBands; band++) {
        float sum = 0;
        vDSP_sve(sg_power + sg_from[band], 1, &sum, sg_to[band] - sg_from[band]);
        float level = sum > 0 ? 10 * log10f(sum * scale) : SGRSpectrumFloor;
        atomic_store_explicit(&sg_levels[band], fmaxf(SGRSpectrumFloor, level), memory_order_relaxed);
    }
    // (Since 2026-12-16 analyseLinear below does this with Web Audio's own window and rate, not the bands'.)
    // // Web Audio's way: the magnitude smoothed (0.8 of the last), in dB, -100 ... -30 onto 0 ... 1. Its Blackman window
    // // and |X| / N put a full scale sine's bin at -13.6 dB where this Hann FFT puts it at -1.8 dB: 0.257 matches them.
    // for (int i = 0; i < SGRSpectrumLinearPoints; i++) {
    //     float magnitude = 0.257f * sqrtf(sg_power[sg_linearBin[i]] * scale);
    //     sg_linearSmooth[i] = 0.8f * sg_linearSmooth[i] + 0.2f * magnitude;
    //     float db = sg_linearSmooth[i] > 0 ? 20 * log10f(sg_linearSmooth[i]) : -1000;
    //     atomic_store_explicit(&sg_linear[i], fminf(1, fmaxf(0, (db + 100) / 70)), memory_order_relaxed);
    // }
    // The pitch points: the loudest bin of each, its magnitude held on a rise and let go by 0.8 an analysis, in dB.
    for (int i = 0; i < SGRSpectrumPitchPoints; i++) {
        float most = 0;
        vDSP_maxv(sg_power + sg_pitchFrom[i], 1, &most, sg_pitchTo[i] - sg_pitchFrom[i]);
        sg_pitchHeld[i] = fmaxf(sqrtf(most * scale), 0.8f * sg_pitchHeld[i]);
        float db = sg_pitchHeld[i] > 0 ? 20 * log10f(sg_pitchHeld[i]) : SGRSpectrumFloor;
        atomic_store_explicit(&sg_pitch[i], fmaxf(SGRSpectrumFloor, db), memory_order_relaxed);
    }
    atomic_fetch_add_explicit(&sg_generation, 1, memory_order_release);
}

// What getByteFrequencyData would read now: |X| / N, smoothed, in dB, -100 ... -30 onto 0 ... 255 and cut to a whole
// number. vDSP's real FFT gives twice the DFT. The scratch buffers are analyse's, which never runs at the same time.
static void analyseLinear(void) {
    uint32_t from = (sg_at - kLinearSize) & (kSize - 1), first = kSize - from;
    if (first > kLinearSize) first = kLinearSize;
    vDSP_vmul(sg_ring + from, 1, sg_linearWindow, 1, sg_windowed, 1, first);
    vDSP_vmul(sg_ring, 1, sg_linearWindow + first, 1, sg_windowed + first, 1, kLinearSize - first);
    DSPSplitComplex split = {sg_real, sg_imag};
    vDSP_ctoz((const DSPComplex *)sg_windowed, 2, &split, 1, kLinearSize / 2);
    vDSP_fft_zrip(sg_setup, &split, 1, kLog2Linear, kFFTDirection_Forward);
    sg_imag[0] = 0;   // the Nyquist bin's, as in analyse
    for (int i = 0; i < SGRSpectrumLinearPoints; i++) {
        uint32_t bin = sg_linearBin[i];
        float magnitude = hypotf(sg_real[bin], sg_imag[bin]) / (2 * kLinearSize);
        sg_linearSmooth[i] = 0.8f * sg_linearSmooth[i] + 0.2f * magnitude;
        float db = sg_linearSmooth[i] > 0 ? 20 * log10f(sg_linearSmooth[i]) : -1000;
        float byte = floorf(fminf(255, fmaxf(0, (db + 100) / 70 * 255)));
        atomic_store_explicit(&sg_linear[i], byte / 255, memory_order_relaxed);
    }
}

void SGRSpectrumFeed(const float *samples, uint32_t count, double sampleRate) {
    if (!samples || sampleRate <= 0 || !atomic_load_explicit(&sg_prepared, memory_order_acquire)) return;
    if (sampleRate != sg_rate) setRate(sampleRate);
    while (count) {
        uint32_t run = count;
        if (run > kSize - sg_at) run = kSize - sg_at;
        if (run > kHop - sg_sinceLast) run = kHop - sg_sinceLast;
        if (run > sg_linearHop - sg_sinceLinear) run = sg_linearHop - sg_sinceLinear;
        memcpy(sg_ring + sg_at, samples, run * sizeof(float));
        samples += run;
        count -= run;
        sg_at = (sg_at + run) & (kSize - 1);
        sg_sinceLast += run;
        sg_sinceLinear += run;
        if (sg_filled < kSize) sg_filled += run;
        if (sg_sinceLast == kHop) {
            sg_sinceLast = 0;
            // Not before the ring is full once: a window half of zeros would read a step in the sound.
            if (sg_filled >= kSize) analyse();
        }
        if (sg_sinceLinear == sg_linearHop) {
            sg_sinceLinear = 0;
            if (sg_filled >= kLinearSize) analyseLinear();
        }
    }
}

uint64_t SGRSpectrumReadLinear(float points[SGRSpectrumLinearPoints]) {
    uint64_t generation = atomic_load_explicit(&sg_generation, memory_order_acquire);
    for (int i = 0; i < SGRSpectrumLinearPoints; i++) points[i] = atomic_load_explicit(&sg_linear[i], memory_order_relaxed);
    return generation;
}

uint64_t SGRSpectrumReadPitch(float points[SGRSpectrumPitchPoints]) {
    uint64_t generation = atomic_load_explicit(&sg_generation, memory_order_acquire);
    for (int i = 0; i < SGRSpectrumPitchPoints; i++) points[i] = atomic_load_explicit(&sg_pitch[i], memory_order_relaxed);
    return generation;
}

uint64_t SGRSpectrumRead(float levels[SGRSpectrumBands]) {
    uint64_t generation = atomic_load_explicit(&sg_generation, memory_order_acquire);
    for (int band = 0; band < SGRSpectrumBands; band++) {
        levels[band] = atomic_load_explicit(&sg_levels[band], memory_order_relaxed);
    }
    return generation;
}
