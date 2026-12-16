// The player's Visualizer background (PlayerVisualiser.x) reads the sound through this: what Spotify's
// output plays, cut into SGRSpectrumBands bands spaced evenly in pitch from kLowest to kHighest Hz (SGRSpectrum.m),
// each band's level in dB, 0 dB being a full scale sine in it.
//
// Every 1024 samples the last 4096, through a Hann window and Accelerate's real FFT, are summed into the bands
// and published, so at 48 kHz about 47 times a second. Plain C, so harness/visualiser/ runs it on the Mac.
//
// Threading: SGRSpectrumPrepare on the main thread, once, before anything is fed. SGRSpectrumFeed on the render
// thread only, one thread at a time: it allocates nothing and takes no lock. SGRSpectrumRead from any thread.
// What it reads can mix two analyses, a band from each, which nothing drawn can show.
#import <stdint.h>

enum { SGRSpectrumBands = 24 };
// The Pleasures background's Original style (PlayerPleasures.m; back since 2026-12-16, parked below from 2026-12-09):
// 96 points spread evenly in frequency from 0 Hz to 22 kHz (or the Nyquist frequency), each 0 ... 1, read as a browser's
// AnalyserNode with its default settings reads them 60 times a second: the last 2048 samples through a Blackman window,
// magnitudes smoothed by 0.8 a reading, then -100 ... -30 dB onto a byte (getByteFrequencyData).
enum { SGRSpectrumLinearPoints = 96 };
// Parked (2026-12-09): the Pleasures background's first view of the analysis, points spread evenly in frequency
// from 0 Hz to 22 kHz, each 0 ... 1 as Web Audio's getByteFrequencyData reads it. Spread that way the kick, the bass
// and most of a voice sat in the first few points, which the lines' taper flattened and the screen's left edge cut
// off, so the lines showed little but cymbals.
// // The Pleasures background's view of the same analysis (PlayerPleasures.m): points spread evenly in frequency
// // from 0 Hz to 22 kHz (or the Nyquist frequency), each 0 ... 1 as Web Audio's getByteFrequencyData reads it:
// // magnitudes smoothed over time by 0.8, then -100 ... -30 dB onto 0 ... 1.
// enum { SGRSpectrumLinearPoints = 96 };
// The Pleasures background's view of the same analysis (PlayerPleasures.m): points from 40 Hz to 16 kHz spaced evenly
// in pitch (about 4.6 an octave at 40; 1.85 at 16), each the loudest bin from it to the next (at least one bin, so the low points,
// narrower than a bin, still read something; neighbours there can read the same bin), in dB: about -1.8 dB for a full
// scale sine on a bin's middle, SGRSpectrumFloor the least. A rise shows at once; a fall lets go by 0.8 of the
// magnitude an analysis (Web Audio's smoothing, about a tenth of a second).
// enum { SGRSpectrumPitchPoints = 40 };
// Since 2026-12-11 there are 16, one for each Pleasures line, about half an octave each; each reads its own bins (the
// lowest two read one to three bins each, by the rate; by about 32 the bass ones would share bins with neighbours).
enum { SGRSpectrumPitchPoints = 16 };
// What a band reads with nothing in it, and the least SGRSpectrumRead hands out.
#define SGRSpectrumFloor (-100.0f)

// Makes the FFT's tables. Repeat calls do nothing. Lives as long as the process: the render thread may be in
// SGRSpectrumFeed at any time.
void SGRSpectrumPrepare(void);
// Samples, mono, at `sampleRate`. A new rate starts the window over. Does nothing before SGRSpectrumPrepare.
void SGRSpectrumFeed(const float *samples, uint32_t count, double sampleRate);
// The last levels into `levels`, low band first; answers how many analyses there have been, so a caller can
// tell when nothing new came (paused, or the tap never ran).
uint64_t SGRSpectrumRead(float levels[SGRSpectrumBands]);
// The same for the linear points, 0 Hz first. The count is of the bands' analyses, so it only tells sound from none.
uint64_t SGRSpectrumReadLinear(float points[SGRSpectrumLinearPoints]);
// The same for the pitch points, lowest first; the same count of analyses.
uint64_t SGRSpectrumReadPitch(float points[SGRSpectrumPitchPoints]);
// The middle of a pitch point's range in Hz (fixed, whatever the sample rate), for a lift by octave.
double SGRSpectrumPitchHz(int point);
