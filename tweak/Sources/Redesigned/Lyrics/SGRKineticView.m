// The Kinetic lyrics: see SGRKineticView.h. Everything on screen is worked out from the clock on every frame, never
// left to fire-and-forget animations, so a seek, a pause or a scrub shows the right moment at once.
//
// A word is a holder layer (its place, scale and 3D tilt, and a blur while it waits) around a replicator that draws
// one text layer kDepthCopies times, each copy a little higher and brighter than the one before it: the last is the
// face, the rest its extrusion. The replicator shares the text's one bitmap between the copies. Each word is set in
// its own size (as large as it fits) and only ever scaled down from it, so the word being sung is crisp.
//
// The column: the word being sung at the anchor, the next one small and blurred under it, the last three sung above
// it, smaller and fading. When a word starts, the column eases up one place and the new word springs up from the
// next one's size, overshooting a little; a held word (AMLL's rule: a second or more) swells while it is sung.
// Over a long pause the column fades out. Backing vocals are left out: two voices do not fit one column.
#import "Core/SGCore.h"
#import "SGRKineticView.h"
#import "LyricsLook.h"
#import "Redesigned/Kit/SGRKit.h"

@interface CAFilter : NSObject
+ (instancetype)filterWithType:(NSString *)type;
@end

static NSString *const kBlurPath = @"filters.gaussianBlur.inputRadius";

enum { kDepthCopies = 7, kBefore = 3, kAfter = 1 };
static const CGFloat kAnchor = 0.42;            // where the sung word rests, as a share of the height
static const CGFloat kWidthShare = 0.86;        // the widest a word may be, as a share of the width
static const CGFloat kLargest = 124, kSmallest = 30;
static const CGFloat kDepthShare = 0.085;       // the extrusion's depth, as a share of the word's size
static const CGFloat kShade = 0.32;             // how dark the deepest copy is against the face
static const CGFloat kTilt = 10, kArrivalTilt = 14;   // degrees the words lean back; more as one arrives
static const CGFloat kPerspective = 520;
static const CGFloat kJitter = 0.07;            // how far words step left and right, as a share of the width
static const double kMoveMs = 280;              // the column easing up a place
static const double kSpringHz = 2.6, kSpringDamping = 0.55;
static const double kHeldMs = 1000;             // a word sung this long swells (AMLL's emphasis rule)
static const CGFloat kSwell = 0.07;
static const double kLingerMs = 1200, kFadeMs = 500, kLeadInMs = 1500;   // a pause: how long the last word stays

// Where a word sits for its place in the column (pos 0 is the word sung, 1 the next, -1 the last one sung), in
// the column's font size for y: its scale, opacity, blur and how much of its extrusion shows.
typedef struct { CGFloat y, scale, alpha, blur, depth; } SGRKineticSlot;
static const SGRKineticSlot kSlots[] = {
    {-1.62, 0.24, 0.00, 3, 0.00},   // -3, leaving
    {-1.28, 0.32, 0.50, 1.5, 0.15}, // -2
    {-0.80, 0.45, 0.85, 0, 0.35},   // -1
    { 0.00, 1.00, 1.00, 0, 1.00},   //  0, sung
    { 0.98, 0.42, 0.38, 7, 0.00},   //  1, next
    { 1.50, 0.30, 0.00, 10, 0.00},  //  2, arriving
};
static const NSInteger kFirstSlot = -3, kLastSlot = 2;

static SGRKineticSlot slotAt(CGFloat pos) {
    pos = MIN(kLastSlot, MAX(kFirstSlot, pos));
    NSInteger low = (NSInteger)floor(pos);
    if (low >= kLastSlot) return kSlots[kLastSlot - kFirstSlot];
    CGFloat f = pos - low;
    SGRKineticSlot a = kSlots[low - kFirstSlot], b = kSlots[low + 1 - kFirstSlot];
    return (SGRKineticSlot){a.y + (b.y - a.y) * f, a.scale + (b.scale - a.scale) * f, a.alpha + (b.alpha - a.alpha) * f,
                            a.blur + (b.blur - a.blur) * f, a.depth + (b.depth - a.depth) * f};
}

static double clamp01(double x) { return x < 0 ? 0 : x > 1 ? 1 : x; }
static double easeOutCubic(double p) { p = clamp01(p); return 1 - pow(1 - p, 3); }
static double smooth(double p) { p = clamp01(p); return p * p * (3 - 2 * p); }

// A damped spring's way from 0 to 1, `t` seconds after it was let go: over 1 once (about 13 %), then settling.
static double spring(double t) {
    if (t <= 0) return 0;
    double w = 2 * M_PI * kSpringHz, z = kSpringDamping, wd = w * sqrt(1 - z * z);
    return 1 - exp(-z * w * t) * (cos(wd * t) + (z * w / wd) * sin(wd * t));
}

#pragma mark - a word

@interface SGRKineticWord : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic) NSInteger start, end;
@end

@implementation SGRKineticWord
@end

@interface SGRKineticWordLayer : NSObject
@property (nonatomic, readonly) CALayer *holder;
@property (nonatomic, readonly) CGFloat size;   // its own font size, the size it is drawn at
- (instancetype)initWithWord:(SGRKineticWord *)word width:(CGFloat)width colour:(UIColor *)colour;
- (void)setColour:(UIColor *)colour;
- (void)showAt:(CGPoint)center scale:(CGFloat)scale tilt:(CGFloat)tilt alpha:(CGFloat)alpha blur:(CGFloat)blur depth:(CGFloat)depth;
@end

@implementation SGRKineticWordLayer {
    CAReplicatorLayer *_copies;
    CATextLayer *_text, *_face;   // the one the copies repeat, and the word itself in front of them
    CGSize _textSize;
    CGFloat _blur, _depth;
}

- (instancetype)initWithWord:(SGRKineticWord *)word width:(CGFloat)width colour:(UIColor *)colour {
    if (!(self = [super init])) return nil;
    CGFloat most = MIN(kLargest, MAX(kSmallest, width * 0.3));
    UIFont *font = SGRLyricsFont(most, UIFontWeightBlack);
    CGFloat wide = [word.text sizeWithAttributes:@{NSFontAttributeName: font}].width;
    CGFloat room = width * kWidthShare;
    // shortcut: a word wider than the room at kSmallest still overflows; only a single unbroken run is that long.
    _size = wide > room ? MAX(kSmallest, floor(most * room / wide)) : most;
    if (_size != most) font = SGRLyricsFont(_size, UIFontWeightBlack);
    CGSize textSize = [word.text sizeWithAttributes:@{NSFontAttributeName: font}];
    _textSize = CGSizeMake(ceil(textSize.width) + 4, ceil(textSize.height) + 2);
    _text = [self textLayer:word.text font:font colour:colour];
    _face = [self textLayer:word.text font:font colour:colour];

    // The extrusion: copy 0 the deepest and darkest, each one nearer a little lighter. The face is a layer of its
    // own above them, not the replicator's last copy, so it is in front whatever order the replicator draws in.
    _copies = [CAReplicatorLayer layer];
    _copies.instanceCount = kDepthCopies - 1;
    _copies.instanceColor = [UIColor colorWithWhite:kShade alpha:1].CGColor;
    float step = (float)((1 - kShade) / (kDepthCopies - 1));
    _copies.instanceRedOffset = _copies.instanceGreenOffset = _copies.instanceBlueOffset = step;
    _copies.bounds = _text.bounds;
    [_copies addSublayer:_text];

    _holder = [CALayer layer];
    _holder.bounds = _text.bounds;
    [_holder addSublayer:_copies];
    [_holder addSublayer:_face];
    _copies.position = _face.position = CGPointMake(_textSize.width / 2, _textSize.height / 2);
    _depth = -1;
    return self;
}

- (CATextLayer *)textLayer:(NSString *)string font:(UIFont *)font colour:(UIColor *)colour {
    CATextLayer *text = [CATextLayer layer];
    text.contentsScale = UIScreen.mainScreen.scale;
    text.alignmentMode = kCAAlignmentCenter;
    text.wrapped = NO;
    // The font as a CTFont (UIFont is one) and the colour as a CGColor: what a text layer draws with.
    text.font = (__bridge CFTypeRef)font;
    text.fontSize = font.pointSize;
    text.foregroundColor = colour.CGColor;
    text.string = string;
    text.bounds = CGRectMake(0, 0, _textSize.width, _textSize.height);
    return text;
}

- (void)setColour:(UIColor *)colour {
    _text.foregroundColor = _face.foregroundColor = colour.CGColor;
}

- (void)showAt:(CGPoint)center scale:(CGFloat)scale tilt:(CGFloat)tilt alpha:(CGFloat)alpha blur:(CGFloat)blur depth:(CGFloat)depth {
    _holder.position = center;
    _holder.opacity = (float)alpha;
    CATransform3D t = CATransform3DIdentity;
    t.m34 = -1.0 / kPerspective;
    t = CATransform3DRotate(t, tilt * M_PI / 180, 1, 0, 0);
    t = CATransform3DScale(t, scale, scale, 1);
    _holder.transform = t;

    // The copies come down from the deepest, above the word and so behind it once the word leans back, to one
    // step short of the face, which stays where the word is placed.
    CGFloat reach = round(depth * kDepthShare * _size * 2) / 2;
    if (reach != _depth) {
        _depth = reach;
        _copies.instanceTransform = CATransform3DMakeTranslation(0, reach / (kDepthCopies - 1), 0);
        _text.position = CGPointMake(_textSize.width / 2, _textSize.height / 2 - reach);
    }

    blur = blur < 0.3 ? 0 : round(blur * 2) / 2;
    if (blur == _blur) return;
    _blur = blur;
    if (blur <= 0) {
        _holder.filters = nil;
        return;
    }
    if (!_holder.filters.count) {
        CAFilter *filter = [NSClassFromString(@"CAFilter") filterWithType:@"gaussianBlur"];
        if (!filter) return;
        _holder.filters = @[filter];
    }
    [_holder setValue:@(blur) forKeyPath:kBlurPath];
}

@end

#pragma mark - the column

@implementation SGRKineticView {
    NSArray<SGKaraokeLine *> *_lines;
    NSArray<SGRKineticWord *> *_words;
    NSMutableDictionary<NSNumber *, SGRKineticWordLayer *> *_shown;
    CGFloat _builtWidth;
    UIColor *_colour;
    NSUInteger _paletteGeneration;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;   // the lyrics' own view reads the lines
    _shown = [NSMutableDictionary dictionary];
    _colour = UIColor.whiteColor;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(artworkChanged)
                                               name:SGRNowPlayingArtworkDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fontChanged)
                                               name:SGRLyricsLookDidChangeNotification object:nil];
    [self artworkChanged];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

// The cover's most colourful flow colour, made light enough to read over the dark backdrop; white without one.
- (void)artworkChanged {
    UIImage *image = SGRNowPlayingArtwork(NULL, NULL);
    if (!image) return;
    NSUInteger generation = ++_paletteGeneration;
    SGRPaletteRequest request = {CGSizeZero, NO, YES, YES, NO};
    __weak SGRKineticView *weakSelf = self;
    [SGRPalette paletteForImage:image request:request completion:^(SGRPalette *palette) {
        SGRKineticView *view = weakSelf;
        if (!view || !palette.flowColors.count || generation != view->_paletteGeneration) return;
        CGFloat bestH = 0, bestS = -1, h, s, b, a;
        for (UIColor *colour in palette.flowColors) {
            if ([colour getHue:&h saturation:&s brightness:&b alpha:&a] && s > bestS) bestS = s, bestH = h;
        }
        // Pale: a tint of the cover rather than its colour, so a word stays easy to read.
        view->_colour = [UIColor colorWithHue:bestH saturation:MIN(0.45, MAX(0, bestS) * 0.6) brightness:1 alpha:1];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (SGRKineticWordLayer *word in view->_shown.allValues) [word setColour:view->_colour];
        [CATransaction commit];
    }];
}

- (void)fontChanged {
    [self dropWords];
}

- (void)dropWords {
    for (SGRKineticWordLayer *word in _shown.allValues) [word.holder removeFromSuperlayer];
    [_shown removeAllObjects];
}

// The lead voice's words in order, a word sung on into the next without a space (a syllable) joined to it.
static NSArray<SGRKineticWord *> *wordsOf(NSArray<SGKaraokeLine *> *lines) {
    NSMutableArray<SGRKineticWord *> *words = [NSMutableArray array];
    NSCharacterSet *blank = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (SGKaraokeLine *line in lines) {
        SGRKineticWord *last = nil;
        for (SGKaraokeWord *word in line.words) {
            NSString *text = [word.text stringByTrimmingCharactersInSet:blank];
            if (!text.length || [text isEqualToString:@"♪"]) continue;
            if (word.joined && last) {
                last.text = [last.text stringByAppendingString:text];
                last.end = MAX(last.end, word.end);
                continue;
            }
            last = [SGRKineticWord new];
            last.text = text;
            last.start = word.start;
            last.end = MAX(word.end, word.start);
            [words addObject:last];
        }
    }
    [words sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(SGRKineticWord *a, SGRKineticWord *b) {
        return a.start < b.start ? NSOrderedAscending : a.start > b.start ? NSOrderedDescending : NSOrderedSame;
    }];
    return words;
}

// The last word begun at `ms`, -1 before the first.
static NSInteger wordAt(NSArray<SGRKineticWord *> *words, double ms) {
    NSInteger low = 0, high = (NSInteger)words.count - 1, found = -1;
    while (low <= high) {
        NSInteger mid = (low + high) / 2;
        if (words[(NSUInteger)mid].start <= ms) found = mid, low = mid + 1;
        else high = mid - 1;
    }
    return found;
}

- (void)showLines:(NSArray<SGKaraokeLine *> *)lines at:(double)ms {
    CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    if (lines != _lines || size.width != _builtWidth) {
        if (lines != _lines) _words = wordsOf(lines);
        _lines = lines;
        _builtWidth = size.width;
        [self dropWords];
    }
    NSInteger count = (NSInteger)_words.count;
    if (!count) return;

    BOOL calm = SGRReduceMotion();
    NSInteger sung = wordAt(_words, ms);
    NSInteger at = MAX(0, sung);
    SGRKineticWord *current = _words[(NSUInteger)at];
    double since = sung >= 0 ? ms - current.start : -1;
    double move = sung >= 0 ? (calm ? smooth(since / kMoveMs) : easeOutCubic(since / kMoveMs)) : 0;

    // The whole column: in before the first word, out over a long pause, back in before the next word after it.
    CGFloat column = 1;
    if (sung < 0) {
        column = smooth(1 - (current.start - ms) / kLeadInMs);
    } else {
        SGRKineticWord *next = at + 1 < count ? _words[(NSUInteger)at + 1] : nil;
        double quietFrom = current.end + kLingerMs;
        if (ms > quietFrom && (!next || next.start - ms > kLeadInMs)) column = 1 - smooth((ms - quietFrom) / kFadeMs);
        else if (next && ms > quietFrom) column = smooth(1 - (next.start - ms) / kLeadInMs);
    }

    CGFloat unit = MIN(kLargest, MAX(kSmallest, size.width * 0.3));
    CGFloat anchor = size.height * kAnchor;
    NSInteger from = MAX(0, at - kBefore), to = MIN(count - 1, at + kAfter + 1);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSNumber *key in _shown.allKeys) {
        NSInteger index = key.integerValue;
        if (index >= from && index <= to) continue;
        [_shown[key].holder removeFromSuperlayer];
        [_shown removeObjectForKey:key];
    }
    for (NSInteger i = from; i <= to; i++) {
        SGRKineticWord *word = _words[(NSUInteger)i];
        // Its place in the column: the column has moved up `move` of a place toward the word sung now.
        CGFloat pos = (CGFloat)(i - at) + (CGFloat)(1 - move);
        if (sung < 0) pos = (CGFloat)(i - at) + 1;   // before the first word it waits in the next one's place
        SGRKineticSlot slot = slotAt(pos);
        CGFloat alpha = slot.alpha * column;
        SGRKineticWordLayer *layer = _shown[@(i)];
        if (alpha <= 0.01) {
            [layer.holder removeFromSuperlayer];
            [_shown removeObjectForKey:@(i)];
            continue;
        }
        if (!layer) {
            layer = [[SGRKineticWordLayer alloc] initWithWord:word width:size.width colour:_colour];
            _shown[@(i)] = layer;
            [self.layer addSublayer:layer.holder];
        }
        CGFloat scale = slot.scale, tilt = calm ? 0 : kTilt, depth = slot.depth;
        if (i == at && sung >= 0 && !calm) {
            // The word sung: up from the next word's size on a spring, swelling while a long one is held.
            double s = spring(since / 1000);
            scale = kSlots[1 - kFirstSlot].scale + (1 - kSlots[1 - kFirstSlot].scale) * (CGFloat)s;
            depth = MIN(1, (CGFloat)s);
            tilt += kArrivalTilt * (CGFloat)(1 - move);
            double held = word.end - word.start;
            if (held >= kHeldMs) scale *= 1 + kSwell * (CGFloat)sin(M_PI * clamp01(since / held));
        }
        // Words step left and right, each always to the same side, so a seek does not reshuffle them.
        CGFloat side = (CGFloat)((i * 7) % 5 - 2) / 2;
        CGPoint center = CGPointMake(size.width / 2 + side * kJitter * size.width, anchor + slot.y * unit);
        [layer showAt:center scale:scale tilt:tilt alpha:alpha blur:slot.blur depth:depth];
    }
    [CATransaction commit];
}

@end
