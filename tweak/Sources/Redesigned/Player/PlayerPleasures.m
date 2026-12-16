// Player redesign: the Pleasures background, a port of the owner's Unknown Pleasures WebGL visualizer
// (unknown_pleasures_webgl.js). Twenty-five lines of the spectrum stacked in perspective and turned 30 degrees, the
// newest at the front, each a thick soft-edged ribbon in the cover's colour (older lines more saturated), with a bloom
// over them.
//
// Two styles since 2026-12-16 (Player -> Pleasures -> Style). Original, the default, is the script as it is: its sound
// (SGRSpectrumReadLinear), its geometry (originalLines), its steps and its glow, at the proportions it has on a
// 1920 x 1080 canvas. Its every line is all of the sound a moment later, the bass at the left end; on a phone held
// upright what lies under about 700 Hz is off the screen's left edge, as it would be in the script. Not in the script,
// so not known to match: the kick it was handed (here updateKick) and its canvas's size. Bands is everything below.
//
// In Bands the turn is Player -> Pleasures' Rotation (and until 2026-12-11 the count, 8 ... 60, was its Lines;
// "newest at the front" and "older lines" above are the script's, not this file's since then).
//
// Since 2026-12-11 each line is a band of the sound instead of a moment of all of it: 16 lines, one for each of
// SGRSpectrum's 16 pitch points (40 Hz to 16 kHz, about half an octave each), the bass at the front and the treble at
// the back, so a kick moves the front lines, a voice the middle ones and the cymbals the back ones, each in its own
// rhythm. A line's middle half is its band's last kHistory levels (about a second at Speed 100 %), the newest in the
// middle and older ones out to either side, so each band's sound ripples outward; its outer quarters lie flat. The
// lines stay where they are; Speed is how fast the ripples move out, Thickness how wide the lines are, Rotation the
// turn. What follows about pitch points along a line and lines passing back describes it before then.
//
// Since 2026-12-15 a line moves between its own band's recent loud and quiet levels (Player -> Tuning's Punch the
// least dB between them, Settle how fast the quiet level rises), so a kick takes the front line from bottom to top; on
// one scale shared by all (until then) a band's swing was a small slice of 50 dB and every line sat high and barely
// moved. How big a line may get is still its band against the song's loudest (Range, treble lift), so the bass stays
// bigger than the treble and spill from a neighbour's instrument stays small.
//
// // The sound is SGRSpectrum's linear points (SGRSpectrumReadLinear), read as Web Audio's getByteFrequencyData reads.
// The sound is SGRSpectrum's pitch points (SGRSpectrumReadPitch, 40 Hz to 16 kHz evenly in pitch), not the script's
// 0 ... 22 kHz spread straight across: that put the kick, the bass and most of a voice in the first few points, which
// its taper flattened and the turned screen's left edge cut off. Here each line's middle half carries them twice, the
// lowest in the middle and up to the highest toward either side, and its outer quarters lie flat as on the album cover
// (the middle of nearly every line is on the screen; the turn puts most of each line's right half off it). A line is
// as tall as a point is loud against the song: the loudest point of the last few seconds at the top, Player -> Tuning's
// range under it at the floor, the highs lifted by Tuning's treble lift for each octave above 1 kHz (music has less there).
// Drawing is Metal, as the Kawarp background's (PlayerVisualiser.m), in three passes a frame:
//   1. the lines, additively, into a full-size scene texture (the script's line shader);
//   2. the glow: 4 x (horizontal + vertical) blur passes at a quarter of the size, the first reading the scene's
//      quarter-size mipmap (the script blurred at half size; the glow is soft enough to look the same);
//   3. the scene and the glow onto the screen (the script's composite: additive glow on a 1 - e^-x curve).
// Unlike the script, lines are pushed by time, not by frame (42 a second at Speed 100 %, the script's 0.7 a frame at
// 60), so 60 and 120 frames a second move at the same speed. As in the script the lines stay where they are and only
// their shapes pass back; between pushes each eases toward the shape it takes at the next one, so 120 looks like 120.
// (They used to slide back a line's depth between pushes, which kept them drifting up the screen in a steady sound.)
//
// It moves while it is in a window, Spotify is in front, the player is not opening or closing, Low Power Mode is off
// and the song plays: 120 frames a second with Smooth on (the default; it needs highfpslib in the same build to get past
// iOS's 60 Hz cap for apps), 30 under the lyrics, 15 with Reduce Motion.
//
// Threading: main thread only. Frames in flight are bounded by a semaphore; a frame the GPU is still behind on is
// skipped, never waited for.
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Player/PlayerEvents.h"
#import "Shared/Player/PlayerState.h"
#import "Player.h"
#import "SGRSpectrum.h"

enum {
    // kMostLines = 25,                                // the script's count; Player -> Tuning picks 8 ... 25, 18 default
    // kMostLines = 60,                                // Player -> Pleasures -> Lines picks 8 ... 60, 18 default
    // kScriptLines = 25,                              // the script's count, which the push rate is set against
    kMostLines = SGRSpectrumPitchPoints,               // 16, one line a band
    kHistory = 40,                                     // a band's last levels kept, one a push (about a second)
    // kPoints = SGRSpectrumLinearPoints,              // points a line
    // kPoints = 4 * SGRSpectrumPitchPoints,           // points a line: each pitch point once either side of the middle
    kPoints = 4 * kHistory,                            // points a line: each level kept once either side of the middle
    kEase = 4,                                         // points over which the top pitch point eases into the flat ends
    kFloatsPerLine = (kPoints - 1) * 6 * 3,            // two triangles a segment, x y edge a vertex
    kOriginalLines = 25,                               // the Original style: the script's historySize and dataPoints
    kOriginalPoints = SGRSpectrumLinearPoints,
    kInFlight = 3,
    kBlurPasses = 8,                                   // 4 x (horizontal, vertical)
};
// Both styles share the vertex buffers, lineQuads' scratch and the palette, sized for the larger of the two.
_Static_assert(kOriginalLines >= kMostLines && kOriginalPoints <= kPoints
               && kOriginalLines * (kOriginalPoints - 1) <= kMostLines * (kPoints - 1), "the Original style must fit");
// The script's constants.
// static const float kRotation = (float)(M_PI / 6), kDepth = 2, kGlowIntensity = 5;
// The turn is Player -> Pleasures -> Rotation now (SGRKeyPleasuresRotation), the script's 30 degrees unset.
static const float kDepth = 2, kGlowIntensity = 5;
static const NSInteger kDefaultRotation = 30;
// Until 2026-12-11: PROPAGATION_SPEED 0.7 at 60 frames a second for the script's 25 lines, slowed in step with fewer: they sit further
// apart, so they would otherwise cross the screen faster than the script's did. With more it stays at the script's:
// the sound is analysed about 43 times a second (SGRSpectrum.m), so pushing faster would draw neighbours alike; more
// lines sit closer and pass back more slowly instead (Speed can still push them faster).
// Since 2026-12-11 the lines no longer pass back (each is a band), so this is how many levels a second each band's
// ripple moves out by, about one an analysis. (In the Original style it is the script's: lines pushed a second.)
static const double kLinesPerSecond = 0.7 * 60;
// static const int kDefaultLines = 18;
// The script drew in canvas pixels, amplitude 200 and width 8 at the front; those read as tuned for a 1080p canvas,
// so lengths scale with the scene's size against one that size (kReferenceSize: the script's `size` at 1920 x 1080).
// (That is 2533 really. Bands was tuned by eye with 2400, so it keeps it; Original works its own out: originalUnit.)
static const float kReferenceSize = 2400;
// The kick: bass over its recent level, rising at once, falling over this long.
static const double kKickFall = 0.15;
// The top a line is drawn against falls this many dB a second after a loud passage (as the Visualiser background's).
static const float kPeakFall = 4;
// No new analysis for this long reads as silence (a gap between songs, a stall), so the lines go flat, not frozen.
static const double kStale = 0.3;
// A band's quiet level stays within this many Punches under its top, so after a quiet part (an intro, a gap) a line
// moves fully again within a few seconds instead of creeping back at Settle's rate from far below.
static const float kQuietMostUnder = 2;

static NSString *const kShaderSource = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct LineOut { float4 position [[position]]; float edge; };\n"
"vertex LineOut pleasuresLineVertex(uint vid [[vertex_id]], const device float *v [[buffer(0)]]) {\n"
"    LineOut o;\n"
"    o.position = float4(v[vid * 3], v[vid * 3 + 1], 0.0, 1.0);\n"
"    o.edge = v[vid * 3 + 2];\n"
"    return o;\n"
"}\n"
"fragment float4 pleasuresLineFragment(LineOut in [[stage_in]], constant float3 &color [[buffer(0)]]) {\n"
"    float aa = 1.0 - smoothstep(0.6, 1.0, abs(in.edge));\n"
"    return float4(color * aa, aa);\n"
"}\n"
"struct QuadOut { float4 position [[position]]; float2 uv; };\n"
"vertex QuadOut pleasuresQuadVertex(uint vid [[vertex_id]]) {\n"
"    const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(-1, 1), float2(1, -1), float2(1, 1) };\n"
"    QuadOut o;\n"
"    o.position = float4(corners[vid], 0.0, 1.0);\n"
"    o.uv = float2(corners[vid].x * 0.5 + 0.5, 0.5 - corners[vid].y * 0.5);\n"
"    return o;\n"
"}\n"
"struct BlurUniforms { float2 texel; float2 direction; float spread; float lod; };\n"
"fragment float4 pleasuresBlurFragment(QuadOut in [[stage_in]], texture2d<float> t [[texture(0)]],\n"
"                                      sampler s [[sampler(0)]], constant BlurUniforms &u [[buffer(0)]]) {\n"
"    float2 off1 = 1.3846153846 * u.direction * u.spread * u.texel;\n"
"    float2 off2 = 3.2307692308 * u.direction * u.spread * u.texel;\n"
"    float4 c = t.sample(s, in.uv, level(u.lod)) * 0.2270270270;\n"
"    c += t.sample(s, in.uv + off1, level(u.lod)) * 0.3162162162;\n"
"    c += t.sample(s, in.uv - off1, level(u.lod)) * 0.3162162162;\n"
"    c += t.sample(s, in.uv + off2, level(u.lod)) * 0.0702702703;\n"
"    c += t.sample(s, in.uv - off2, level(u.lod)) * 0.0702702703;\n"
"    return c;\n"
"}\n"
"fragment float4 pleasuresCompositeFragment(QuadOut in [[stage_in]], texture2d<float> scene [[texture(0)]],\n"
"                                           texture2d<float> blur [[texture(1)]], sampler s [[sampler(0)]],\n"
"                                           constant float &glowStrength [[buffer(0)]]) {\n"
"    float4 original = scene.sample(s, in.uv, level(0.0));\n"
"    float3 rawGlow = blur.sample(s, in.uv).rgb * glowStrength;\n"
"    float glowIntensity = max(rawGlow.r, max(rawGlow.g, rawGlow.b));\n"
"    float density = glowIntensity * glowIntensity * 1.5;\n"
"    float glowAlpha = 1.0 - exp(-density);\n"
"    float3 glowRgb = glowIntensity > 0.0 ? (rawGlow / glowIntensity) * glowAlpha : float3(0.0);\n"
"    return float4(original.rgb + glowRgb, clamp(original.a + glowAlpha, 0.0, 1.0));\n"
"}\n";

struct BlurUniforms {
    simd_float2 texel;
    simd_float2 direction;
    float spread;
    float lod;
};

// As PlayerVisualiser.m and PlayerMotion.x: what fades is the effect view's effect, never its alpha.
static UIViewPropertyAnimator *setBlurIntensity(UIVisualEffectView *view, UIViewPropertyAnimator *animator, CGFloat intensity) {
    intensity = MIN(1, MAX(0, intensity));
    if (animator && animator.state != UIViewAnimatingStateInactive) [animator stopAnimation:YES];
    view.effect = nil;
    if (intensity <= 0) return nil;
    __weak UIVisualEffectView *weakView = view;
    UIViewPropertyAnimator *fractional = [[UIViewPropertyAnimator alloc] initWithDuration:1 curve:UIViewAnimationCurveLinear animations:^{
        weakView.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    }];
    [fractional startAnimation];
    [fractional pauseAnimation];
    fractional.fractionComplete = intensity;
    return fractional;
}

// The script's thick line: a quad a segment, mitred at the joins, an edge value -1 ... 1 across for the soft
// border. Points and thickness in pixels; out in clip space. Returns floats written.
static size_t lineQuads(const simd_float2 *points, int n, float thickness, float width, float height, float *out) {
    float *start = out;
    const float wInv = 2 / width, hInv = 2 / height;
    simd_float2 normals[kPoints];
    for (int i = 0; i < n - 1; i++) {
        simd_float2 d = points[i + 1] - points[i];
        float len = simd_length(d);
        normals[i] = len < 0.001f ? simd_make_float2(0, -1) : simd_make_float2(-d.y / len, d.x / len);
    }
    for (int i = 0; i < n - 1; i++) {
        simd_float2 normal = normals[i];
        simd_float2 m1 = normal + (i > 0 ? normals[i - 1] : normal);
        simd_float2 m2 = normal + (i < n - 2 ? normals[i + 1] : normal);
        if (simd_length(m1) > 0.001f) m1 = simd_normalize(m1);
        if (simd_length(m2) > 0.001f) m2 = simd_normalize(m2);
        simd_float2 p1 = points[i], p2 = points[i + 1];
        float x1a = (p1.x - m1.x * thickness) * wInv - 1, y1a = 1 - (p1.y - m1.y * thickness) * hInv;
        float x1b = (p1.x + m1.x * thickness) * wInv - 1, y1b = 1 - (p1.y + m1.y * thickness) * hInv;
        float x2a = (p2.x - m2.x * thickness) * wInv - 1, y2a = 1 - (p2.y - m2.y * thickness) * hInv;
        float x2b = (p2.x + m2.x * thickness) * wInv - 1, y2b = 1 - (p2.y + m2.y * thickness) * hInv;
        const float quad[18] = {x1a, y1a, -1, x1b, y1b, 1, x2a, y2a, -1, x1b, y1b, 1, x2b, y2b, 1, x2a, y2a, -1};
        memcpy(out, quad, sizeof quad);
        out += 18;
    }
    return (size_t)(out - start);
}

// The script's `size` for a canvas turned by `rotation`: what the turned scene must span to cover it.
static float originalSize(float width, float height, float rotation) {
    const float c = fabsf(cosf(rotation)), s = fabsf(sinf(rotation));
    return fmaxf(width * c + height * s, width * s + height * c) * 1.15f;
}

// Pixels here for one of the script's canvas pixels: its lengths (amplitude 200, width 8, the blur) are fixed ones, so
// the screen stands in for a canvas of its own shape as large as a 1920 x 1080 one. Not by the Rotation set: the canvas
// would not change with it.
static float originalUnit(float width, float height) {
    const float turn = (float)(M_PI / 6);
    return originalSize(width, height, turn) / originalSize(1920, 1080, turn);
}

// The script's draw(), its geometry as it is: each line all of the sound, the newest (moments[latest]) at the front.
// `visible` is the screen's part of `height`. Line i of `starts` and `counts` is the i-th oldest, as the palette's.
static void originalLines(float moments[kOriginalLines][kOriginalPoints], int latest, float kick, float rotation,
                          float width, float height, float visible, float *out, size_t *starts, size_t *counts) {
    const float cosR = cosf(rotation), sinR = sinf(rotation);
    const float size = originalSize(width, visible, rotation), unit = originalUnit(width, visible);
    const float horizonY = size * 0.05f, frontY = size * 0.9f;
    const float B = (frontY - horizonY) / (1 - 1 / (1 + kDepth)), A = frontY - B;
    simd_float2 points[kOriginalPoints];
    size_t at = 0;
    for (int i = kOriginalLines - 1; i >= 0; i--) {
        const float *line = moments[(latest + 1 + i) % kOriginalLines];
        const float scale = 1 / (1 + (1 - (float)i / (kOriginalLines - 1)) * kDepth), y = A + B * scale;
        const float lw = size * scale * 1.5f, margin = (size - lw) * 0.5f, amp = 200 * scale * unit;
        const float thickness = fmaxf(1, 8 * scale + kick * 3) * unit / 2;
        for (int j = 0; j < kOriginalPoints; j++) {
            float dx = margin + (float)j / (kOriginalPoints - 1) * lw - size / 2, dy = y - line[j] * amp - size / 2;
            points[j] = simd_make_float2(dx * cosR - dy * sinR + width / 2, dx * sinR + dy * cosR + visible / 2);
        }
        starts[i] = at;
        counts[i] = lineQuads(points, kOriginalPoints, thickness, width, height, out + at);
        at += counts[i];
    }
}

// Player -> Pleasures -> Rotation, in radians.
static float rotationSet(void) {
    return (float)(MIN(180, MAX(-180, SGInt(SGRKeyPleasuresRotation, kDefaultRotation))) * M_PI / 180);
}

@interface SGRPleasuresView : UIView <SGPlayerStateObserver>
@property (nonatomic, readonly) BOOL blurred;
// The screen's height in points: the view runs on past it (the field's bleed), and the lines are laid out over the
// screen's part, as the Visualiser background's shapes are. 0: the whole view (the settings preview).
@property (nonatomic) CGFloat screenHeight;
- (void)setBlurred:(BOOL)blurred animated:(BOOL)animated;
- (void)appear:(BOOL)animated;
- (void)disappear:(void (^)(void))done;
- (void)updateMotion;
@end

@implementation SGRPleasuresView {
    CAMetalLayer *_metalLayer;
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _linePipeline, _blurPipeline, _compositePipeline;
    id<MTLSamplerState> _sampler;
    id<MTLBuffer> _vertices[kInFlight];
    NSUInteger _frame;
    dispatch_semaphore_t _inFlight;
    id<MTLTexture> _scene, _glowA, _glowB;

    // // The history: _lines lines of kPoints, a ring; _newest is where the last push went.
    // float _history[kMostLines][kPoints];
    // The history: each band's last kHistory levels (0 ... 1), a ring; _newest is where the last push went.
    float _history[kMostLines][kHistory];
    float _pShape[kPoints];   // a point's weight: 1 over the middle half, easing to 0 into the flat ends
    // int _pointOf[kPoints];    // the pitch point a line point shows
    int _pointOf[kPoints];    // a line point's distance out from the middle, as an age (buildLines reads one older)
    float _octaves[SGRSpectrumPitchPoints];   // each pitch point's octaves above 1 kHz (below it, negative)
    float _peak;              // the top, in dB lifted
    float _bandTop[kMostLines], _bandQuiet[kMostLines];   // since 2026-12-15: each band's recent loud and quiet, dB lifted
    uint64_t _generation;     // the last analysis read, and when it was new
    CFTimeInterval _heard;
    int _lines, _newest;
    BOOL _original;           // the style drawn: Original, or Bands (all of the above)
    float _moments[kOriginalLines][kOriginalPoints];   // Original's lines, a ring; _latest is where the last push went
    int _latest;
    simd_float3 _colour;      // the cover's, before the palette's ramp
    double _sincePush;        // 0 ... 1: how far it is from the last push to the next
    float _kick, _bassRecent;
    // simd_float3 _palette[kMostLines];
    simd_float3 _palette[kOriginalLines];

    CADisplayLink *_link;
    CFTimeInterval _lastFrameTime;
    BOOL _readerOn;
    NSUInteger _paletteGeneration;

    UIVisualEffectView *_lyricsBlur;
    UIViewPropertyAnimator *_lyricsBlurAnimator;
    BOOL _lyricsRequested;
}

+ (Class)layerClass {
    return [CAMetalLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    _device = MTLCreateSystemDefaultDevice();
    if (!_device) {
        SGLog(@"pleasures: Metal is not available on this device");
        return nil;
    }
    _queue = [_device newCommandQueue];
    _metalLayer = (CAMetalLayer *)self.layer;
    _metalLayer.device = _device;
    _metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metalLayer.framebufferOnly = YES;
    _metalLayer.opaque = YES;
    if (![self makePipelines]) return nil;
    for (int i = 0; i < kInFlight; i++) {
        _vertices[i] = [_device newBufferWithLength:kMostLines * kFloatsPerLine * sizeof(float) options:MTLResourceStorageModeShared];
        if (!_vertices[i]) return nil;
    }
    _inFlight = dispatch_semaphore_create(kInFlight);

    // // The script's taper: a line is flat at either end and full in the middle.
    // for (int i = 0; i < kPoints; i++) {
    //     float p = fabsf((float)i / (kPoints - 1) - 0.5f) * 2;
    //     _pShape[i] = 1 - p * p * p;
    // }
    // The middle half: the pitch points out from the middle both ways, lowest innermost. Past the top one, the line
    // eases down over kEase points and lies flat to its end.
    // for (int i = 0; i < kPoints; i++) {
    //     int out = i < kPoints / 2 ? kPoints / 2 - 1 - i : i - kPoints / 2;   // 0 beside the middle, rising outward
    //     _pointOf[i] = MIN(out, SGRSpectrumPitchPoints - 1);
    //     _pShape[i] = out < SGRSpectrumPitchPoints ? 1 : fmaxf(0, 1 - (float)(out - (SGRSpectrumPitchPoints - 1)) / kEase);
    // }
    // Since 2026-12-11 the middle half is the band's last levels out from the middle both ways, the newest innermost.
    // Past the oldest, the line eases down over kEase points and lies flat to its end.
    for (int i = 0; i < kPoints; i++) {
        int out = i < kPoints / 2 ? kPoints / 2 - 1 - i : i - kPoints / 2;   // 0 beside the middle, rising outward
        // _pointOf[i] = MIN(out, kHistory - 1);
        _pointOf[i] = MIN(out, kHistory - 2);   // buildLines reads one push older (age + 1), so the ring still holds it
        _pShape[i] = out < kHistory ? 1 : fmaxf(0, 1 - (float)(out - (kHistory - 1)) / kEase);
    }
    for (int i = 0; i < SGRSpectrumPitchPoints; i++) _octaves[i] = (float)log2(SGRSpectrumPitchHz(i) / 1000);
    _peak = SGRSpectrumFloor;
    [self forgetBands];
    // _lines = kDefaultLines;
    // _lines = kMostLines;
    // [self setColour:simd_make_float3(0.9f, 0.9f, 0.95f)];
    _colour = simd_make_float3(0.9f, 0.9f, 0.95f);
    [self readStyle];

    _lyricsBlur = [[UIVisualEffectView alloc] initWithEffect:nil];
    _lyricsBlur.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self addSubview:_lyricsBlur];

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification, UIApplicationWillResignActiveNotification,
                                      NSProcessInfoPowerStateDidChangeNotification, UIAccessibilityReduceMotionStatusDidChangeNotification,
                                      UIAccessibilityVoiceOverStatusDidChangeNotification,     // VoiceOver: auto-hide
                                      UIAccessibilitySwitchControlStatusDidChangeNotification]) {   // so is Switch Control
        [center addObserver:self selector:@selector(updateMotionSoon) name:name object:nil];
    }
    [center addObserver:self selector:@selector(artworkChanged) name:SGRNowPlayingArtworkDidChangeNotification object:nil];
    SGRObservePlayerTransition(self, ^(id owner) { [owner updateMotion]; }, ^(id owner) { [owner updateMotion]; });
    SGAddPlayerStateObserver(self);
    [self artworkChanged];
    return self;
}

- (void)dealloc {
    [self setMoving:NO];
    // libdispatch aborts on a semaphore released below its starting count: let the frames still on the GPU finish
    // (a few milliseconds at most), then give the count back.
    if (_inFlight) {
        for (int i = 0; i < kInFlight; i++) dispatch_semaphore_wait(_inFlight, DISPATCH_TIME_FOREVER);
        for (int i = 0; i < kInFlight; i++) dispatch_semaphore_signal(_inFlight);
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_lyricsBlurAnimator && _lyricsBlurAnimator.state != UIViewAnimatingStateInactive) [_lyricsBlurAnimator stopAnimation:YES];
}

- (BOOL)makePipelines {
    NSError *error = nil;
    id<MTLLibrary> library = [_device newLibraryWithSource:kShaderSource options:nil error:&error];
    if (!library) {
        SGLog(@"pleasures: shader compilation failed: %@", error);
        return NO;
    }
    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];

    // The lines: additive, the script's dark-theme blend.
    desc.vertexFunction = [library newFunctionWithName:@"pleasuresLineVertex"];
    desc.fragmentFunction = [library newFunctionWithName:@"pleasuresLineFragment"];
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    desc.colorAttachments[0].blendingEnabled = YES;
    desc.colorAttachments[0].sourceRGBBlendFactor = desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
    desc.colorAttachments[0].destinationRGBBlendFactor = desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOne;
    _linePipeline = [_device newRenderPipelineStateWithDescriptor:desc error:&error];

    desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [library newFunctionWithName:@"pleasuresQuadVertex"];
    desc.fragmentFunction = [library newFunctionWithName:@"pleasuresBlurFragment"];
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    _blurPipeline = [_device newRenderPipelineStateWithDescriptor:desc error:&error];

    // Onto the screen's dark ground, premultiplied.
    desc.fragmentFunction = [library newFunctionWithName:@"pleasuresCompositeFragment"];
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    desc.colorAttachments[0].blendingEnabled = YES;
    desc.colorAttachments[0].sourceRGBBlendFactor = desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
    desc.colorAttachments[0].destinationRGBBlendFactor = desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    _compositePipeline = [_device newRenderPipelineStateWithDescriptor:desc error:&error];

    MTLSamplerDescriptor *sampler = [MTLSamplerDescriptor new];
    sampler.minFilter = sampler.magFilter = MTLSamplerMinMagFilterLinear;
    sampler.mipFilter = MTLSamplerMipFilterLinear;
    sampler.sAddressMode = sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
    _sampler = [_device newSamplerStateWithDescriptor:sampler];
    if (!_linePipeline || !_blurPipeline || !_compositePipeline) SGLog(@"pleasures: a pipeline failed: %@", error);
    return _linePipeline && _blurPipeline && _compositePipeline && _sampler;
}

// The screen's part of the drawable's `height`: all of it without a screenHeight (the settings preview).
- (float)visibleOf:(float)height {
    return _screenHeight > 0 && self.bounds.size.height > 0
        ? fminf(height, (float)(_screenHeight * height / self.bounds.size.height)) : height;
}

// The scene at the drawable's size with mipmaps (the glow reads level 2), the glow's two at a quarter of it. In the
// Original style the glow's are half the script's canvas, so its blur steps reach as far on the screen as they did there.
- (void)makeTexturesForSize:(CGSize)size {
    NSUInteger w = (NSUInteger)size.width, h = (NSUInteger)size.height;
    // if (!w || !h || (_scene.width == w && _scene.height == h)) return;
    if (!w || !h) return;
    NSUInteger gw = MAX(1, (w + 3) / 4), gh = MAX(1, (h + 3) / 4);
    if (_original) {
        float half = 2 * originalUnit(w, [self visibleOf:h]);
        gw = MAX(1, (NSUInteger)lroundf(w / half));
        gh = MAX(1, (NSUInteger)lroundf(h / half));
    }
    if (_scene.width == w && _scene.height == h && _glowA.width == gw && _glowA.height == gh) return;
    MTLTextureDescriptor *scene = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:YES];
    scene.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    scene.storageMode = MTLStorageModePrivate;
    MTLTextureDescriptor *glow = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                    // width:MAX(1, (w + 3) / 4) height:MAX(1, (h + 3) / 4) mipmapped:NO];
                                                                                    width:gw height:gh mipmapped:NO];
    glow.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    glow.storageMode = MTLStorageModePrivate;
    _scene = [_device newTextureWithDescriptor:scene];
    _glowA = [_device newTextureWithDescriptor:glow];
    _glowB = [_device newTextureWithDescriptor:glow];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _lyricsBlur.frame = self.bounds;
    // The screen's scale, not contentScaleFactor: a view with no drawRect: (a Metal layer's) is left at 1 by UIKit.
    CGFloat display = self.traitCollection.displayScale > 0 ? self.traitCollection.displayScale : UIScreen.mainScreen.scale;
    CGSize native = CGSizeMake(self.bounds.size.width * display, self.bounds.size.height * display);
    if (native.width > 0 && native.height > 0 && !CGSizeEqualToSize(_metalLayer.drawableSize, native)) _metalLayer.drawableSize = native;
    [self makeTexturesForSize:native];
}

#pragma mark - colour

// The script's palette: the colour at the front, more saturated toward the back (3 x at the oldest; since 2026-12-11
// the back line is the treble band's).
- (void)setColour:(simd_float3)rgb {
    _colour = rgb;
    float gray = 0.299f * rgb.x + 0.587f * rgb.y + 0.114f * rgb.z;
    for (int i = 0; i < _lines; i++) {
        float sat = 3.0f - 2.0f * (float)i / (_lines - 1);
        simd_float3 c = gray + (rgb - gray) * sat;
        _palette[i] = simd_make_float3(fminf(fmaxf(c.x, 0), 1), fminf(fmaxf(c.y, 0), 1), fminf(fmaxf(c.z, 0), 1));
    }
}

// The hue of the cover's most vivid pixels (32 x 32): the strongest saturation x brightness, and every pixel within 70 %
// of it, averaged round the colour wheel. A small bright patch wins over a pale whole, which the palette's five
// averaged colours (its quarters and the whole) lost: a beige cover with a yellow band gave peach. Nil for a cover
// with nothing vivid in it.
static UIColor *vividColour(UIImage *image) {
    enum { kSide = 32 };
    CGImageRef cg = image.CGImage;
    if (!cg) return nil;
    uint8_t pixels[kSide * kSide * 4];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, kSide, kSide, 8, kSide * 4, space,
                                                 kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) return nil;
    CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
    CGContextDrawImage(context, CGRectMake(0, 0, kSide, kSide), cg);
    CGContextRelease(context);
    float hue[kSide * kSide], sat[kSide * kSide], vivid[kSide * kSide], most = 0;
    for (int i = 0; i < kSide * kSide; i++) {
        float r = pixels[i * 4] / 255.0f, g = pixels[i * 4 + 1] / 255.0f, b = pixels[i * 4 + 2] / 255.0f;
        float hi = fmaxf(r, fmaxf(g, b)), lo = fminf(r, fminf(g, b)), d = hi - lo;
        sat[i] = hi > 0 ? d / hi : 0;
        float h = 0;
        if (d > 0) h = hi == r ? fmodf((g - b) / d + 6, 6) : hi == g ? (b - r) / d + 2 : (r - g) / d + 4;
        hue[i] = h / 6;
        vivid[i] = sat[i] * hi;
        most = fmaxf(most, vivid[i]);
    }
    if (most < 0.2f) return nil;
    float x = 0, y = 0, s = 0, weight = 0;
    for (int i = 0; i < kSide * kSide; i++) {
        if (vivid[i] < 0.7f * most) continue;
        x += vivid[i] * cosf(hue[i] * 2 * (float)M_PI);
        y += vivid[i] * sinf(hue[i] * 2 * (float)M_PI);
        s += vivid[i] * sat[i];
        weight += vivid[i];
    }
    float h = atan2f(y, x) / (2 * (float)M_PI);
    return [UIColor colorWithHue:h < 0 ? h + 1 : h saturation:s / weight brightness:0.95 alpha:1];
}

// The cover's most vivid colour at full brightness (vividColour), or for a cover with none the most colourful flow
// colour: the flow colours are kept dark for text over them, and these lines glow.
- (void)artworkChanged {
    UIImage *image = SGRNowPlayingArtwork(NULL, NULL);
    if (!image) return;
    NSUInteger generation = ++_paletteGeneration;
    UIColor *vivid = vividColour(image);
    CGFloat vr, vg, vb, va;
    if ([vivid getRed:&vr green:&vg blue:&vb alpha:&va]) {
        [self setColour:simd_make_float3((float)vr, (float)vg, (float)vb)];
        return;
    }
    SGRPaletteRequest request = {CGSizeZero, NO, YES, YES, NO};
    __weak SGRPleasuresView *weakSelf = self;
    [SGRPalette paletteForImage:image request:request completion:^(SGRPalette *palette) {
        SGRPleasuresView *view = weakSelf;
        if (!view || !palette.flowColors.count || generation != view->_paletteGeneration) return;
        CGFloat bestH = 0, bestS = -1, h, s, b, a;
        for (UIColor *colour in palette.flowColors) {
            if ([colour getHue:&h saturation:&s brightness:&b alpha:&a] && s > bestS) bestS = s, bestH = h;
        }
        UIColor *vivid = [UIColor colorWithHue:bestH saturation:MAX(0, bestS) brightness:0.95 alpha:1];
        CGFloat r, g, bl;
        if ([vivid getRed:&r green:&g blue:&bl alpha:&a]) [view setColour:simd_make_float3((float)r, (float)g, (float)bl)];
    }];
}

#pragma mark - showing and moving

- (void)appear:(BOOL)animated {
    self.alpha = 0;
    if (animated) SGRAnimate(SGRMotionFade, ^{ self.alpha = 1; }, nil);
    else self.alpha = 1;
}

- (void)disappear:(void (^)(void))done {
    [self setMoving:NO];
    SGRAnimate(SGRMotionFade, ^{
        self.alpha = 0;
        self->_lyricsRequested = NO;
        self->_lyricsBlurAnimator = setBlurIntensity(self->_lyricsBlur, self->_lyricsBlurAnimator, 0);
    }, ^(BOOL finished) { if (done) done(); });
}

- (BOOL)blurred {
    return _lyricsRequested;
}

- (void)setBlurred:(BOOL)blurred animated:(BOOL)animated {
    _lyricsRequested = blurred;
    CGFloat opacity = MIN(100, MAX(0, SGInt(SGRKeyPlayerVisualiserBlurOpacity, 100))) / 100.0;
    void (^apply)(void) = ^{
        self->_lyricsBlurAnimator = setBlurIntensity(self->_lyricsBlur, self->_lyricsBlurAnimator, blurred ? opacity : 0);
    };
    if (animated) SGRAnimate(SGRMotionFade, apply, nil);
    else apply();
    [self updateMotion];
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self updateMotion];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self setNeedsLayout];   // the screen's scale is known from here
    [self updateMotion];
}

- (void)updateMotionSoon {
    dispatch_async(dispatch_get_main_queue(), ^{ [self updateMotion]; });
}

- (void)updateMotion {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(updateMotion) object:nil];
    BOOL front = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    BOOL may = self.window && front && !NSProcessInfo.processInfo.lowPowerModeEnabled;
    NSTimeInterval wait = SGPlayerTransitionEnds() - CACurrentMediaTime();
    if (may && (wait > 0 || SGRPlayerIsTransitioning())) {
        may = NO;
        if (wait > 0) [self performSelector:@selector(updateMotion) withObject:nil afterDelay:wait + 0.05 inModes:@[NSRunLoopCommonModes]];
    }
    [self setMoving:may && !SGPlayerState().isPaused];
    SGRPlayerAutoHideUpdate();   // a pause, the app going back or the player closing brings the controls back
}

- (void)setMoving:(BOOL)moving {
    if (moving != _readerOn) {
        _readerOn = moving;
        SGRPlayerSpectrumNeeded(moving);
    }
    if (moving) {
        if (!_link) {
            _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
            [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            _lastFrameTime = 0;
            // What the reader left from its last run is old sound: lines stay flat until a new analysis comes.
            float old[SGRSpectrumPitchPoints];
            _generation = SGRSpectrumReadPitch(old);
            _heard = 0;
            // So are the rings' last levels (since 2026-12-11): without this they rippled on out for a second.
            // (Original's _moments stay: the script keeps its lines over a pause and goes on from them.)
            memset(_history, 0, sizeof _history);
            [self forgetBands];   // and the bands' loud and quiet levels (since 2026-12-15)
        }
        float most = SGRReduceMotion() ? 15 : _lyricsRequested ? 30 : SGEnabled(SGRKeyPleasuresSmooth) ? 120 : 60;
        _link.preferredFrameRateRange = CAFrameRateRangeMake(most / 2, most, most);
    } else if (_link) {
        [_link invalidate];
        _link = nil;
    }
}

#pragma mark - a frame

// Player -> Pleasures -> Style: 0 Original (unset), 1 Bands. A new one starts flat, its palette ramped over its lines.
- (void)readStyle {
    BOOL original = SGInt(SGRKeyPleasuresStyle, 0) == 0;
    if (_lines && original == _original) return;
    _original = original;
    _lines = original ? kOriginalLines : kMostLines;
    memset(_moments, 0, sizeof _moments);
    memset(_history, 0, sizeof _history);
    [self forgetBands];
    [self setColour:_colour];
}

// Original's push, the script's: the sound as it is now, each point tapered to nothing at the line's ends.
- (void)pushMomentAt:(CFTimeInterval)now {
    _latest = (_latest + 1) % kOriginalLines;
    float points[kOriginalPoints];
    uint64_t generation = SGRSpectrumReadLinear(points);
    if (generation != _generation) {
        _generation = generation;
        _heard = now;
    }
    BOOL silent = now - _heard > kStale;
    for (int i = 0; i < kOriginalPoints; i++) {
        float p = fabsf((float)i / (kOriginalPoints - 1) - 0.5f) * 2;
        _moments[_latest][i] = silent ? 0 : points[i] * (1 - p * p * p);
    }
}

// - (void)pushLine {
//     _newest = (_newest + 1) % _lines;
//     float points[kPoints];
//     SGRSpectrumReadLinear(points);
//     for (int i = 0; i < kPoints; i++) _history[_newest][i] = points[i] * _pShape[i];
// }

// The bands' loud and quiet levels start from nothing: the first sound sets them (pushLine's quiet-level rule keeps the
// first span to 2 Punches).
- (void)forgetBands {
    for (int band = 0; band < kMostLines; band++) _bandTop[band] = _bandQuiet[band] = SGRSpectrumFloor;
}

// A new line from the pitch points at `now`, `interval` seconds after the last: each point lifted, then as tall as it
// is loud between the top and the floor (Player -> Tuning's range under it). Since 2026-12-11 it is a new level for
// each band's ring instead (the bands are the pitch points; one top for all, so the bass stays bigger than the treble).
// Since 2026-12-15 that shared top only sets how big a band's line may get; it moves against the band's own levels.
- (void)pushLine:(double)interval at:(CFTimeInterval)now {
    // _newest = (_newest + 1) % _lines;
    _newest = (_newest + 1) % kHistory;
    float db[SGRSpectrumPitchPoints];
    uint64_t generation = SGRSpectrumReadPitch(db);
    if (generation != _generation) {
        _generation = generation;
        _heard = now;
    }
    BOOL silent = now - _heard > kStale;
    float range = (float)MIN(70, MAX(30, SGInt(SGRKeyTunePleasuresRange, 50)));
    float lift = (float)(MIN(60, MAX(0, SGInt(SGRKeyTunePleasuresLift, 30))) / 10.0);
    float lifted[SGRSpectrumPitchPoints], loudest = SGRSpectrumFloor;
    for (int i = 0; i < SGRSpectrumPitchPoints; i++) {
        lifted[i] = silent ? SGRSpectrumFloor : db[i] + lift * _octaves[i];
        loudest = fmaxf(loudest, lifted[i]);
    }
    // The top never sinks so low that the floor would lift silence, even at the top point's lift (under 4 octaves).
    float least = SGRSpectrumFloor + range + 4 * lift;
    _peak = fmaxf(least, fmaxf(loudest, _peak - kPeakFall * (float)interval));
    float bottom = _peak - range;
    // for (int i = 0; i < kPoints; i++) {
    //     _history[_newest][i] = fminf(1, fmaxf(0, (lifted[_pointOf[i]] - bottom) / range)) * _pShape[i];
    // }
    // for (int band = 0; band < kMostLines; band++) {
    //     _history[band][_newest] = fminf(1, fmaxf(0, (lifted[band] - bottom) / range));
    // }
    // Found 2026-12-15 with four real songs through a copy of this code: on that one 50 dB scale a band's swing was a
    // small slice of it, so every line sat at 60 ... 80 % and its shape changed by about a tenth (a 55 Hz kick moved
    // the front line through 36 % of its height). Now each line moves between its band's own recent loud level (falling
    // as the shared top does) and quiet level (rising at Settle's rate), at least Punch apart, times how loud its band
    // is against the song's loudest on the shared scale: a band Range under it stays flat, so a neighbour's spill stays
    // small and the bass stays bigger than the treble. A band under the shared floor draws nothing (as on the old
    // scale): without that, once the sound stopped each band's top sank toward its floor reading and the line rose
    // again for seconds (found by a review the same day: up to a fifth of its height at Punch 24, Range 30).
    float punch = (float)MIN(24, MAX(6, SGInt(SGRKeyTunePleasuresPunch, 12)));
    float settle = (float)(MIN(100, MAX(10, SGInt(SGRKeyTunePleasuresSettle, 30))) / 10.0);
    for (int band = 0; band < kMostLines; band++) {
        float level = lifted[band];
        _bandTop[band] = fmaxf(level, _bandTop[band] - kPeakFall * (float)interval);
        _bandQuiet[band] = fminf(level, _bandQuiet[band] + settle * (float)interval);
        _bandQuiet[band] = fmaxf(_bandQuiet[band], _bandTop[band] - kQuietMostUnder * punch);
        float span = fmaxf(punch, _bandTop[band] - _bandQuiet[band]);   // >= 6 dB: never divides by 0
        float own = fminf(1, fmaxf(0, (level - (_bandTop[band] - span)) / span));
        float most = fminf(1, fmaxf(0, (_bandTop[band] - bottom) / range));
        // _history[band][_newest] = own * most;
        _history[band][_newest] = level > bottom ? own * most : 0;
    }
}

// Bass over its own recent level, 0 ... 1: up at once, down over kKickFall.
- (void)updateKick:(double)dt {
    float levels[SGRSpectrumBands];
    SGRSpectrumRead(levels);
    float bass = (levels[0] + levels[1] + levels[2]) / 3;
    _bassRecent += (bass - _bassRecent) * (float)fmin(1, dt / 1.5);
    float hit = fminf(1, fmaxf(0, (bass - _bassRecent) / 9));
    _kick = fmaxf(hit, _kick * (float)exp(-dt / kKickFall));
}

- (void)tick:(CADisplayLink *)link {
    CGSize size = _metalLayer.drawableSize;
    [self readStyle];
    [self makeTexturesForSize:size];   // a new style's glow has another size
    // if (!_scene || size.width <= 0 || size.height <= 0) return;
    if (!_scene || !_glowA || !_glowB || size.width <= 0 || size.height <= 0) return;
    CFTimeInterval now = link.timestamp;
    double dt = _lastFrameTime ? MIN(now - _lastFrameTime, 0.1) : link.duration;
    _lastFrameTime = now;

    // // Player -> Pleasures -> Lines: a new count starts the history afresh, its palette ramped to it.
    // int lines = (int)MIN(kMostLines, MAX(8, SGInt(SGRKeyTunePleasuresLines, kDefaultLines)));
    // if (lines != _lines) {
    //     _lines = lines;
    //     _newest = 0;
    //     memset(_history, 0, sizeof _history);
    //     [self setColour:_colour];
    // }
    // (Since 2026-12-11 a line is a band, so there are always kMostLines.)
    double speed = MAX(0.1, SGInt(SGRKeyPleasuresSpeed, 100) / 100.0);
    // _sincePush += dt * kLinesPerSecond * _lines / kMostLines * speed;
    // double pushesPerSecond = kLinesPerSecond * _lines / kMostLines * speed;
    // double pushesPerSecond = kLinesPerSecond * MIN(_lines, kScriptLines) / kScriptLines * speed;
    double pushesPerSecond = kLinesPerSecond * speed;   // levels a second each ripple moves out by
    _sincePush += dt * pushesPerSecond;
    while (_sincePush >= 1) {
        _sincePush -= 1;
        // [self pushLine];
        // [self pushLine:1 / pushesPerSecond at:now];
        if (_original) [self pushMomentAt:now];
        else [self pushLine:1 / pushesPerSecond at:now];
    }
    [self updateKick:dt];

    // A frame the GPU is still behind on is dropped, never waited for on the main thread.
    if (dispatch_semaphore_wait(_inFlight, DISPATCH_TIME_NOW) != 0) return;
    id<CAMetalDrawable> drawable = [_metalLayer nextDrawable];
    if (!drawable) {
        dispatch_semaphore_signal(_inFlight);
        return;
    }
    id<MTLBuffer> buffer = _vertices[_frame++ % kInFlight];
    // size_t lineStart[kMostLines], lineFloats[kMostLines];
    // [self buildLines:(float *)buffer.contents width:(float)size.width height:(float)size.height starts:lineStart counts:lineFloats];
    size_t lineStart[kOriginalLines], lineFloats[kOriginalLines];
    const float width = (float)size.width, height = (float)size.height, visible = [self visibleOf:height];
    if (_original) originalLines(_moments, _latest, _kick, rotationSet(), width, height, visible, buffer.contents, lineStart, lineFloats);
    else [self buildLines:(float *)buffer.contents width:width height:height starts:lineStart counts:lineFloats];

    id<MTLCommandBuffer> cmd = [_queue commandBuffer];
    dispatch_semaphore_t inFlight = _inFlight;
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> done) { dispatch_semaphore_signal(inFlight); }];

    // 1. The lines.
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = _scene;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:pass];
    [enc setRenderPipelineState:_linePipeline];
    [enc setVertexBuffer:buffer offset:0 atIndex:0];
    for (int i = 0; i < _lines; i++) {
        if (!lineFloats[i]) continue;
        // The lines no longer slide, so the oldest no longer fades out behind the horizon.
        // simd_float3 colour = _palette[i] * (i == 0 ? (float)(1 - _sincePush) : 1.0f);
        simd_float3 colour = _palette[i];
        [enc setFragmentBytes:&colour length:sizeof colour atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:lineStart[i] / 3 vertexCount:lineFloats[i] / 3];
    }
    [enc endEncoding];
    id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
    [blit generateMipmapsForTexture:_scene];
    [blit endEncoding];

    // 2. The glow, ping-ponging at a quarter size; the first pass reads the scene's quarter-size level. Its spread is
    // halved against the script's half-size blur, so the glow reaches as far on screen.
    // In the Original style as the script has it: a plain copy down first (a blur of no spread, from the scene's level
    // nearest half a canvas pixel's size), then the 8 passes at their full spread.
    id<MTLTexture> read = _scene, write = _glowA;
    const int copies = _original ? 1 : 0;
    const float sceneLevel = _original ? fmaxf(0, log2f(originalUnit(width, visible))) : 2.0f;
    // for (int i = 0; i < kBlurPasses; i++) {
    for (int step = 0; step < copies + kBlurPasses; step++) {
        const int i = step - copies;   // -1: the copy
        BOOL horizontal = (i % 2) == 0;
        pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = write;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        enc = [cmd renderCommandEncoderWithDescriptor:pass];
        [enc setRenderPipelineState:_blurPipeline];
        [enc setFragmentTexture:read atIndex:0];
        [enc setFragmentSamplerState:_sampler atIndex:0];
        struct BlurUniforms u = {
            .texel = simd_make_float2(1.0f / write.width, 1.0f / write.height),
            .direction = horizontal ? simd_make_float2(1, 0) : simd_make_float2(0, 1),
            // .spread = (1.0f + i * 0.75f) * 0.5f,
            // .lod = i == 0 ? 2.0f : 0.0f,
            .spread = i < 0 ? 0.0f : (1.0f + i * 0.75f) * (_original ? 1.0f : 0.5f),
            .lod = step == 0 ? sceneLevel : 0.0f,
        };
        [enc setFragmentBytes:&u length:sizeof u atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [enc endEncoding];
        read = write;
        write = write == _glowA ? _glowB : _glowA;
    }

    // 3. Onto the screen.
    pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.02, 0.02, 0.02, 1);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    enc = [cmd renderCommandEncoderWithDescriptor:pass];
    [enc setRenderPipelineState:_compositePipeline];
    [enc setFragmentTexture:_scene atIndex:0];
    [enc setFragmentTexture:read atIndex:1];
    [enc setFragmentSamplerState:_sampler atIndex:0];
    float glow = kGlowIntensity * (float)(SGInt(SGRKeyPleasuresGlow, 100) / 100.0) * (1 + _kick);
    [enc setFragmentBytes:&glow length:sizeof glow atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [enc endEncoding];
    [cmd presentDrawable:drawable];
    [cmd commit];
}

// The script's perspective: lines from the horizon (back) to the front, smaller and closer together toward the back,
// the whole turned by Rotation about the middle (the bounds the turned scene must cover grow to fit any angle; since
// 2026-12-11 the middle is the screen's, and the stack fits through it). Line i
// of the palette is the i-th oldest. Positions are fixed, as the
// script's; a line's shape eases toward the newer line's by the share of the way to the next push. (Since 2026-12-11
// line i is band _lines - 1 - i, and the easing runs along the line: see below.)
- (void)buildLines:(float *)out width:(float)width height:(float)height starts:(size_t *)starts counts:(size_t *)counts {
    // const float cosR = cosf(kRotation), sinR = sinf(kRotation);
    // const float rotation = (float)(MIN(180, MAX(-180, SGInt(SGRKeyPleasuresRotation, kDefaultRotation))) * M_PI / 180);
    const float rotation = rotationSet();
    const float cosR = cosf(rotation), sinR = sinf(rotation);
    // The screen's part of the view, in pixels. The view runs the field's kBleed.bottom (600 pt) past the screen, as
    // Kawarp's does, and was laid out whole: its middle sat 300 pt under the screen's, and on a 393 x 852 pt screen at
    // 30 degrees only 4 or 5 of 16 lines (by two scripts) had their middles on it. Laid out over the screen's height instead (the lines
    // still draw on past it, for a scroll to show). Found 2026-12-11.
    // const float visible = _screenHeight > 0 && self.bounds.size.height > 0
    //     ? fminf(height, (float)(_screenHeight * height / self.bounds.size.height)) : height;
    const float visible = [self visibleOf:height];
    // const float size = fmaxf(fabsf(width * cosR) + fabsf(height * sinR), fabsf(width * sinR) + fabsf(height * cosR)) * 1.15f;
    const float size = fmaxf(fabsf(width * cosR) + fabsf(visible * sinR), fabsf(width * sinR) + fabsf(visible * cosR)) * 1.15f;
    const float unit = size / kReferenceSize;
    // A line's length follows the screen's own extent along it, as the stack does across it: lying level (0 or 180
    // degrees) the larger bound made the front lines four screens wide, and half of them lost their highs off the
    // sides. At the script's 30 degrees it is about a fifth shorter, so more lines show every pitch.
    // const float along = (fabsf(width * cosR) + fabsf(height * sinR)) * 1.15f;
    const float along = (fabsf(width * cosR) + fabsf(visible * sinR)) * 1.15f;
    // const float horizonY = size * 0.05f, frontY = size * 0.9f, totalH = frontY - horizonY;
    // The lines stack across the screen's own depth at this angle, not the larger of its two: the same in portrait up
    // to 45 degrees off level (or off upside down), but stood upright the stack spanned the screen's height across
    // its width, and only a third of the lines were on it.
    // const float stack = (fabsf(width * sinR) + fabsf(height * cosR)) * 1.15f;
    // Since 2026-12-11 each line is a band, so none may be lost: the stack is 0.9 of the screen's own width through
    // its middle at this angle (not its bounding box's, which put the back line's middle off the right edge at 30
    // degrees), so every line's middle, and a full bump on it, is on the screen at any turn (checked every 15 degrees).
    const float stack = fminf(width / fmaxf(fabsf(sinR), 1e-6f), visible / fmaxf(fabsf(cosR), 1e-6f)) * 0.9f;
    const float horizonY = stack * 0.05f, frontY = stack * 0.9f, totalH = frontY - horizonY;
    const float B = totalH / (1 - 1 / (1 + kDepth)), A = frontY - B;
    // const float cx = width / 2, cy = height / 2, offset = -size / 2;
    // const float cx = width / 2, cy = height / 2, offset = -size / 2, stackOffset = -stack / 2;
    const float cx = width / 2, cy = visible / 2, offset = -size / 2, stackOffset = -stack / 2;
    const float slide = (float)_sincePush;
    simd_float2 points[kPoints];
    size_t at = 0;
    // Player -> Pleasures -> Thickness: 1 ... 4 times the script's width (2 unset).
    const float thick = (float)(MIN(400, MAX(100, SGInt(SGRKeyPleasuresThickness, 200))) / 100.0);
    for (int i = _lines - 1; i >= 0; i--) {
        // // i = _lines - 1 is the newest (front), 0 the oldest (back).
        // const float *line = _history[(_newest + 1 + i) % _lines];
        // // The shape this line takes at the next push: the newer line's. The newest holds its own until then.
        // const float *next = i < _lines - 1 ? _history[(_newest + 2 + i) % _lines] : line;
        // i = _lines - 1 is the front, 0 the back; line i is band _lines - 1 - i, so the bass is at the front.
        const float *ring = _history[_lines - 1 - i];
        // float p = 1 - ((float)i - slide) / (_lines - 1);   // slid the lines themselves: drift up in a steady sound
        float p = 1 - (float)i / (_lines - 1);
        float z = 1 + p * kDepth, scale = 1 / z, y = A + B / z;
        // float lw = size * scale * 1.5f, margin = (size - lw) * 0.5f, amp = 200 * scale * unit;
        float lw = along * scale * 1.5f, margin = (size - lw) * 0.5f, amp = 200 * scale * unit;
        // float thickness = fmaxf(1, (8 * scale + _kick * 3) * unit) / 2;
        // No kick here now: it swelled every line at once, and the bass line shows the kick itself.
        float thickness = fmaxf(1, 8 * scale * thick * unit) / 2;
        for (int j = 0; j < kPoints; j++) {
            // float level = line[j] + (next[j] - line[j]) * slide;
            // The level `age` pushes old, easing toward the one a push newer until the next push moves it out here,
            // so the ripple flows outward; the middle (age 0) held the newest, which made it jump (the lines below).
            // int age = _pointOf[j];
            // float older = ring[(_newest - age + kHistory) % kHistory];
            // float newer = age ? ring[(_newest - age + 1 + kHistory) % kHistory] : older;
            // One push behind, so the middle eases too (toward the newest) instead of jumping 42 times a second: a
            // point `out` from the middle shows age out + 1 easing toward age out (24 ms late at Speed 100 %).
            int age = _pointOf[j] + 1;   // 1 ... kHistory - 1 (_pointOf stops at kHistory - 2)
            float older = ring[(_newest - age + kHistory) % kHistory];
            float newer = ring[(_newest - age + 1 + kHistory) % kHistory];
            float level = (older + (newer - older) * slide) * _pShape[j];
            // float rx = margin + (float)j / (kPoints - 1) * lw + offset, ry = y - level * amp + offset;
            float rx = margin + (float)j / (kPoints - 1) * lw + offset, ry = y - level * amp + stackOffset;
            points[j] = simd_make_float2(rx * cosR - ry * sinR + cx, rx * sinR + ry * cosR + cy);
        }
        starts[i] = at;
        counts[i] = lineQuads(points, kPoints, thickness, width, height, out + at);
        at += counts[i];
    }
}

@end

#pragma mark - the player

static SGRPleasuresView *sg_pleasuresView;

BOOL SGRPlayerPleasuresShowing(void) {
    return SGRPlayerBaseBackground() == SGRPlayerBackgroundPleasures;
}

UIView *SGRPlayerPleasuresPreview(void) {
    static SGRPleasuresView *preview;
    if (!preview) preview = [[SGRPleasuresView alloc] initWithFrame:CGRectZero];
    return preview;
}

// Over the whole field and down past it, as Kawarp lies.
static void layOutPleasures(SGRArtworkField *field) {
    if (sg_pleasuresView.superview != field) [field addSubview:sg_pleasuresView];
    else if (field.subviews.lastObject != sg_pleasuresView) [field bringSubviewToFront:sg_pleasuresView];
    CGSize size = field.bounds.size;
    CGFloat screen = field.window.bounds.size.height ?: size.height;
    CGRect frame = CGRectMake(0, 0, size.width, MAX(size.height, screen) + field.bleed.bottom);
    if (!CGRectEqualToRect(sg_pleasuresView.frame, frame)) sg_pleasuresView.frame = frame;
    if (sg_pleasuresView.screenHeight != screen) sg_pleasuresView.screenHeight = screen;   // the lines lie over this
}

void SGRPlayerPleasuresUpdate(void) {
    SGRPlayerAutoHideUpdate();   // a new background, a Canvas or the lyrics may start or stop it
    SGRArtworkField *field = SGRPlayerField();
    BOOL wanted = SGRPlayerPleasuresShowing() && field && !SGRPlayerMotionShowing();
    if (!wanted) {
        SGRPleasuresView *old = sg_pleasuresView;
        sg_pleasuresView = nil;
        if (old.window) [old disappear:^{ [old removeFromSuperview]; }];
        else [old removeFromSuperview];
        return;
    }
    BOOL made = !sg_pleasuresView;
    if (made) sg_pleasuresView = [[SGRPleasuresView alloc] initWithFrame:CGRectZero];
    if (!sg_pleasuresView) return;   // no Metal: the field shows as it is
    layOutPleasures(field);
    if (made) {
        [sg_pleasuresView setBlurred:SGRPlayerLyricsOpen() animated:NO];
        [sg_pleasuresView appear:field.window != nil];
        SGLog(@"redesign player: pleasures on the field");
    } else {
        BOOL open = SGRPlayerLyricsOpen();
        if (open != sg_pleasuresView.blurred) [sg_pleasuresView setBlurred:open animated:sg_pleasuresView.window != nil];
        [sg_pleasuresView updateMotion];   // Smooth may have changed
    }
}
