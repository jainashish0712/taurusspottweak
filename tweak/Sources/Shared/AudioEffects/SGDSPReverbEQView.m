// PARKED, not built: the reverb's knob panel (SGDSPReverbPanel, SGDSPKnob, SGDSPReverbEQView), kept until the
// reverb's UI is decided. The Reverb card's sliders are the UI meanwhile. To bring it back: change the 0 below to 1
// in all three .m files and uncomment the Knobs row and its import in AudioEffectsPage.m.
#if 0
#import "SGDSPReverbEQView.h"
#import "AudioEffects.h"
#import "Shared/Haptics/Haptics.h"

static const double kMinFrequency = 20, kMaxFrequency = 20000;
static const double kMinRate = 25, kMaxRate = 400;   // Decay Rate EQ, log
static const double kPostRange = 24;                 // Post EQ, ± dB shown
static const double kDrawRate = 48000;                // the curves' sample rate
static const double kDecayReference = 12;            // dB a pass loses, for drawing the Decay Rate EQ's curve
static const CGFloat kDotRadius = 7, kHitRadius = 24;

static UIColor *decayColor(void) { return [UIColor colorWithRed:0.36 green:0.62 blue:0.95 alpha:1]; }
static UIColor *postColor(void) { return [UIColor colorWithRed:0.93 green:0.71 blue:0.25 alpha:1]; }

static NSString *frequencyText(double f) {
    return f >= 1000 ? [NSString stringWithFormat:@"%.2f kHz", f / 1000] : [NSString stringWithFormat:@"%.0f Hz", f];
}

static NSString *shapeName(int shape) {
    switch (shape) {
    case SGDSPBandLowShelf: return @"Low shelf";
    case SGDSPBandHighShelf: return @"High shelf";
    case SGDSPBandNotch: return @"Notch";
    case SGDSPBandLowCut: return @"Low cut";
    case SGDSPBandHighCut: return @"High cut";
    default: return @"Bell";
    }
}

static BOOL takesValue(int shape) {
    return shape == SGDSPBandBell || shape == SGDSPBandLowShelf || shape == SGDSPBandHighShelf;
}

@class SGDSPReverbEQView;

// One band for VoiceOver: adjusting it changes its value (or, for a notch or a cut, its frequency).
@interface SGDSPBandElement : UIAccessibilityElement
@property (nonatomic) int index;
@end

@interface SGDSPReverbEQView () <UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate>
- (void)nudge:(int)index by:(int)direction;
- (NSString *)describe:(int)index;
- (NSString *)valueText:(int)index;
- (CGPoint)dotOf:(int)index;
- (void)remove:(int)index;
- (void)moveFrequency:(int)index by:(int)direction;
@end

@implementation SGDSPBandElement
- (void)accessibilityIncrement { [(SGDSPReverbEQView *)self.accessibilityContainer nudge:self.index by:1]; }
- (void)accessibilityDecrement { [(SGDSPReverbEQView *)self.accessibilityContainer nudge:self.index by:-1]; }
@end

@implementation SGDSPReverbEQView {
    SGDSPReverbBand _decay[SGDSPReverbMaxBands], _post[SGDSPReverbMaxBands];
    int _decayCount, _postCount;
    int _chosen;          // in the edited list, -1 for none
    double _pinchStartQ;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = [UIColor colorWithRed:0.03 green:0.05 blue:0.10 alpha:1];
    self.layer.cornerRadius = 14;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.clipsToBounds = YES;
    self.contentMode = UIViewContentModeRedraw;
    _chosen = -1;

    _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
    _pan.delegate = self;
    [self addGestureRecognizer:_pan];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
    [self addGestureRecognizer:tap];
    UITapGestureRecognizer *twice = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTapped:)];
    twice.numberOfTapsRequired = 2;
    [self addGestureRecognizer:twice];
    [tap requireGestureRecognizerToFail:twice];
    [self addGestureRecognizer:[[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(pinched:)]];
    [self addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];
    [self reload];
    return self;
}

#pragma mark - the bands

- (SGDSPReverbBand *)bands { return _editingPost ? _post : _decay; }
- (int *)countRef { return _editingPost ? &_postCount : &_decayCount; }
- (NSString *)key { return _editingPost ? SGKeyDSPReverbPostEQ : SGKeyDSPReverbDecayEQ; }

- (void)reload {
    _decayCount = SGDSPReverbBands(SGKeyDSPReverbDecayEQ, _decay);
    _postCount = SGDSPReverbBands(SGKeyDSPReverbPostEQ, _post);
    if (_chosen >= *[self countRef]) _chosen = -1;
    [self refresh];
}

- (void)setEditingPost:(BOOL)editingPost {
    _editingPost = editingPost;
    _chosen = -1;
    [self refresh];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
}

- (void)store {
    SGDSPSetReverbBands([self key], [self bands], *[self countRef]);
    [self refresh];
}

- (void)refresh {
    [self setNeedsDisplay];
    if (_changed) _changed(_chosen >= 0 ? [self describe:_chosen] : nil);
}

- (NSString *)valueText:(int)i {
    SGDSPReverbBand b = [self bands][i];
    if (!takesValue(b.shape)) return frequencyText(b.frequency);
    return _editingPost ? [NSString stringWithFormat:@"%+.1f dB", b.value] : [NSString stringWithFormat:@"%.0f %%", b.value];
}

- (NSString *)describe:(int)i {
    SGDSPReverbBand b = [self bands][i];
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@ · %@", shapeName(b.shape), frequencyText(b.frequency)];
    if (takesValue(b.shape)) [text appendFormat:@" · %@", [self valueText:i]];
    [text appendFormat:@" · Q %.2f%@", b.q, b.enabled ? @"" : @" · off"];
    return text;
}

#pragma mark - where things are

- (CGRect)plot { return CGRectInset(self.bounds, 10, 12); }

- (CGFloat)xOf:(double)f {
    CGRect p = [self plot];
    return CGRectGetMinX(p) + p.size.width * log(f / kMinFrequency) / log(kMaxFrequency / kMinFrequency);
}

- (double)frequencyAt:(CGFloat)x {
    CGRect p = [self plot];
    double share = MAX(0, MIN(1, (x - CGRectGetMinX(p)) / p.size.width));
    return kMinFrequency * pow(kMaxFrequency / kMinFrequency, share);
}

- (CGFloat)yOfRate:(double)rate {
    CGRect p = [self plot];
    double share = log(MAX(kMinRate, MIN(kMaxRate, rate)) / kMinRate) / log(kMaxRate / kMinRate);
    return CGRectGetMaxY(p) - p.size.height * share;
}

- (CGFloat)yOfGain:(double)db {
    CGRect p = [self plot];
    return CGRectGetMaxY(p) - p.size.height * (MAX(-kPostRange, MIN(kPostRange, db)) + kPostRange) / (2 * kPostRange);
}

- (double)valueAt:(CGFloat)y {
    CGRect p = [self plot];
    double share = MAX(0, MIN(1, (CGRectGetMaxY(p) - y) / p.size.height));
    return _editingPost ? share * 2 * kPostRange - kPostRange : kMinRate * pow(kMaxRate / kMinRate, share);
}

// The curves: the Decay Rate EQ's filters at a reference loss, read back as a rate; the Post EQ's gain.
static int filtersOf(const SGDSPReverbBand *bands, int count, BOOL post, SGBiquad *out) {
    int n = 0;
    for (int i = 0; i < count; i++) {
        if (!bands[i].enabled) continue;
        double gain = post ? bands[i].value : kDecayReference * (1 - 100 / MAX(kMinRate, MIN(kMaxRate, bands[i].value)));
        out[n++] = SGDSPReverbBandFilter(&bands[i], kDrawRate, gain);
    }
    return n;
}

- (double)curveAt:(double)f post:(BOOL)post {
    SGBiquad filters[SGDSPReverbMaxBands];
    int n = filtersOf(post ? _post : _decay, post ? _postCount : _decayCount, post, filters);
    double db = SGBiquadGainDB(filters, n, kDrawRate, f);
    if (post) return db;
    double left = 1 - db / kDecayReference;   // what share of the pass's loss is still lost
    return left <= 100 / kMaxRate ? kMaxRate : 100 / left;
}

- (CGPoint)dotOf:(int)i {
    SGDSPReverbBand b = [self bands][i];
    CGFloat x = [self xOf:b.frequency];
    if (takesValue(b.shape)) return CGPointMake(x, _editingPost ? [self yOfGain:b.value] : [self yOfRate:b.value]);
    return CGPointMake(x, _editingPost ? [self yOfGain:0] : [self yOfRate:100]);
}

- (int)bandAt:(CGPoint)point {
    int best = -1;
    CGFloat bestDistance = kHitRadius;
    for (int i = 0; i < *[self countRef]; i++) {
        CGPoint dot = [self dotOf:i];
        CGFloat d = hypot(dot.x - point.x, dot.y - point.y);
        if (d < bestDistance) best = i, bestDistance = d;
    }
    return best;
}

#pragma mark - drawing

- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGRect p = [self plot];
    UIColor *grid = [UIColor colorWithWhite:1 alpha:0.08];
    [grid setStroke];
    CGContextSetLineWidth(c, 1);
    for (NSNumber *f in @[@50, @100, @200, @500, @1000, @2000, @5000, @10000]) {
        CGFloat x = [self xOf:f.doubleValue];
        CGContextMoveToPoint(c, x, CGRectGetMinY(p));
        CGContextAddLineToPoint(c, x, CGRectGetMaxY(p));
    }
    CGContextMoveToPoint(c, CGRectGetMinX(p), CGRectGetMidY(p));
    CGContextAddLineToPoint(c, CGRectGetMaxX(p), CGRectGetMidY(p));
    CGContextStrokePath(c);

    NSDictionary *small = @{NSFontAttributeName: [UIFont systemFontOfSize:9 weight:UIFontWeightMedium],
                            NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.35]};
    for (NSArray *mark in @[@[@100, @"100"], @[@1000, @"1k"], @[@10000, @"10k"]]) {
        [mark[1] drawAtPoint:CGPointMake([self xOf:[mark[0] doubleValue]] + 3, CGRectGetMaxY(p) - 11) withAttributes:small];
    }
    NSMutableDictionary *scale = [small mutableCopy];
    scale[NSForegroundColorAttributeName] = [(_editingPost ? postColor() : decayColor()) colorWithAlphaComponent:0.7];
    NSString *top = _editingPost ? [NSString stringWithFormat:@"+%.0f dB", kPostRange] : @"400%";
    NSString *bottom = _editingPost ? [NSString stringWithFormat:@"-%.0f dB", kPostRange] : @"25%";
    [top drawAtPoint:CGPointMake(CGRectGetMinX(p) + 2, CGRectGetMinY(p)) withAttributes:scale];
    [bottom drawAtPoint:CGPointMake(CGRectGetMinX(p) + 2, CGRectGetMaxY(p) - 24) withAttributes:scale];

    // The list not being edited, dimmed, then the edited one with its dots.
    for (int layer = 0; layer < 2; layer++) {
        BOOL post = layer == 0 ? !_editingPost : _editingPost, active = layer == 1;
        UIColor *color = post ? postColor() : decayColor();
        UIBezierPath *curve = [UIBezierPath bezierPath];
        for (int k = 0; k <= 160; k++) {
            CGFloat x = CGRectGetMinX(p) + p.size.width * k / 160;
            double value = [self curveAt:[self frequencyAt:x] post:post];
            CGPoint at = CGPointMake(x, post ? [self yOfGain:value] : [self yOfRate:value]);
            if (k == 0) [curve moveToPoint:at];
            else [curve addLineToPoint:at];
        }
        [[color colorWithAlphaComponent:active ? 1 : 0.3] setStroke];
        curve.lineWidth = active ? 2 : 1.5;
        [curve stroke];
    }
    UIColor *color = _editingPost ? postColor() : decayColor();
    for (int i = 0; i < *[self countRef]; i++) {
        CGPoint dot = [self dotOf:i];
        UIBezierPath *circle = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(dot.x - kDotRadius, dot.y - kDotRadius, 2 * kDotRadius, 2 * kDotRadius)];
        BOOL on = [self bands][i].enabled;
        [(i == _chosen ? UIColor.whiteColor : [color colorWithAlphaComponent:on ? 0.9 : 0.35]) setFill];
        [circle fill];
        [[UIColor colorWithWhite:0 alpha:0.5] setStroke];
        circle.lineWidth = 1;
        [circle stroke];
        NSString *number = [NSString stringWithFormat:@"%d", i + 1];
        NSDictionary *label = @{NSFontAttributeName: [UIFont systemFontOfSize:9 weight:UIFontWeightBold],
                                NSForegroundColorAttributeName: UIColor.blackColor};
        CGSize size = [number sizeWithAttributes:label];
        [number drawAtPoint:CGPointMake(dot.x - size.width / 2, dot.y - size.height / 2) withAttributes:label];
    }
}

#pragma mark - touches

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (gesture != _pan) return YES;
    return [self bandAt:[gesture locationInView:self]] >= 0;
}

- (void)tapped:(UITapGestureRecognizer *)tap {
    _chosen = [self bandAt:[tap locationInView:self]];
    [self refresh];
}

- (void)doubleTapped:(UITapGestureRecognizer *)tap {
    CGPoint at = [tap locationInView:self];
    int existing = [self bandAt:at];
    if (existing >= 0) {   // on a dot: back to neutral, as a knob's double tap goes back to its default
        SGDSPReverbBand *b = &[self bands][existing];
        if (takesValue(b->shape)) b->value = _editingPost ? 0 : 100;
        _chosen = existing;
        SGPlayFeedback(SGFeedbackDetent);
        [self store];
        return;
    }
    CGRect p = [self plot];
    double share = (at.x - CGRectGetMinX(p)) / p.size.width;
    int shape = share < 0.08 ? (_editingPost ? SGDSPBandLowCut : SGDSPBandLowShelf)
              : share > 0.92 ? (_editingPost ? SGDSPBandHighCut : SGDSPBandHighShelf) : SGDSPBandBell;
    [self add:shape frequency:[self frequencyAt:at.x] value:[self valueAt:at.y]];
}

- (void)addBand {
    [self add:SGDSPBandBell frequency:1000 value:_editingPost ? 0 : 100];
}

- (void)add:(int)shape frequency:(double)f value:(double)value {
    int *count = [self countRef];
    if (*count >= SGDSPReverbMaxBands) {
        if (_changed) _changed(@"Six bands is the most: hold one to delete it.");
        return;
    }
    [self bands][*count] = (SGDSPReverbBand){
        .shape = shape, .frequency = f, .value = takesValue(shape) ? value : (_editingPost ? 0 : 100),
        .q = shape == SGDSPBandBell ? 1 : 0.71, .enabled = true,
    };
    _chosen = (*count)++;
    SGPlayFeedback(SGFeedbackDetent);
    [self store];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
}

- (void)dragged:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) {
        _chosen = [self bandAt:[pan locationInView:self]];
        SGPlayFeedback(SGFeedbackGrab);
    }
    if (_chosen < 0 || (pan.state != UIGestureRecognizerStateBegan && pan.state != UIGestureRecognizerStateChanged)) return;
    CGPoint at = [pan locationInView:self];
    SGDSPReverbBand *b = &[self bands][_chosen];
    b->frequency = [self frequencyAt:at.x];
    if (takesValue(b->shape)) b->value = [self valueAt:at.y];
    [self store];
}

- (void)pinched:(UIPinchGestureRecognizer *)pinch {
    if (_chosen < 0) return;
    SGDSPReverbBand *b = &[self bands][_chosen];
    if (pinch.state == UIGestureRecognizerStateBegan) _pinchStartQ = b->q;
    if (pinch.state != UIGestureRecognizerStateBegan && pinch.state != UIGestureRecognizerStateChanged) return;
    // Spread the fingers for a wider band: Q goes down.
    b->q = MAX(0.1, MIN(10, _pinchStartQ / MAX(pinch.scale, 0.05)));
    [self store];
}

- (void)remove:(int)i {
    int *count = [self countRef];
    if (i < 0 || i >= *count) return;
    for (int k = i; k < *count - 1; k++) [self bands][k] = [self bands][k + 1];
    (*count)--;
    _chosen = -1;
    [self store];
    UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
}

#pragma mark - the hold menu

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    int i = [self bandAt:location];
    if (i < 0) return nil;
    _chosen = i;
    [self refresh];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [weakSelf menuFor:i];
    }];
}

- (UIMenu *)menuFor:(int)i {
    __weak typeof(self) weakSelf = self;
    NSArray<NSNumber *> *shapes = _editingPost
        ? @[@(SGDSPBandBell), @(SGDSPBandLowShelf), @(SGDSPBandHighShelf), @(SGDSPBandLowCut), @(SGDSPBandHighCut)]
        : @[@(SGDSPBandBell), @(SGDSPBandLowShelf), @(SGDSPBandHighShelf), @(SGDSPBandNotch)];
    NSMutableArray<UIAction *> *shapeActions = [NSMutableArray array];
    int current = [self bands][i].shape;
    for (NSNumber *shape in shapes) {
        UIAction *a = [UIAction actionWithTitle:shapeName(shape.intValue) image:nil identifier:nil handler:^(UIAction *action) {
            typeof(self) me = weakSelf;
            if (!me || i >= *[me countRef]) return;
            [me bands][i].shape = shape.intValue;
            [me store];
        }];
        a.state = shape.intValue == current ? UIMenuElementStateOn : UIMenuElementStateOff;
        [shapeActions addObject:a];
    }
    UIMenu *shapeMenu = [UIMenu menuWithTitle:@"Shape" image:[UIImage systemImageNamed:@"waveform.path"] identifier:nil
                                      options:UIMenuOptionsDisplayInline children:shapeActions];
    BOOL on = [self bands][i].enabled;
    UIAction *toggle = [UIAction actionWithTitle:on ? @"Turn off" : @"Turn on" image:[UIImage systemImageNamed:on ? @"power" : @"power.circle"]
                                      identifier:nil handler:^(UIAction *action) {
        typeof(self) me = weakSelf;
        if (!me || i >= *[me countRef]) return;
        [me bands][i].enabled = !on;
        [me store];
    }];
    UIAction *delete = [UIAction actionWithTitle:@"Delete" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction *action) {
        [weakSelf remove:i];
    }];
    delete.attributes = UIMenuElementAttributesDestructive;
    return [UIMenu menuWithTitle:[NSString stringWithFormat:@"Band %d", i + 1] children:@[shapeMenu, toggle, delete]];
}

#pragma mark - VoiceOver

- (BOOL)isAccessibilityElement { return NO; }

- (NSArray *)accessibilityElements {
    NSMutableArray *elements = [NSMutableArray array];
    for (int i = 0; i < *[self countRef]; i++) {
        SGDSPBandElement *e = [[SGDSPBandElement alloc] initWithAccessibilityContainer:self];
        e.index = i;
        SGDSPReverbBand b = [self bands][i];
        e.accessibilityLabel = [NSString stringWithFormat:@"%@ band %d, %@, %@%@", _editingPost ? @"Post EQ" : @"Decay rate", i + 1,
                                shapeName(b.shape), frequencyText(b.frequency), b.enabled ? @"" : @", off"];
        e.accessibilityValue = [self valueText:i];
        e.accessibilityTraits = UIAccessibilityTraitAdjustable;
        CGPoint dot = [self dotOf:i];
        e.accessibilityFrameInContainerSpace = CGRectMake(dot.x - kHitRadius, dot.y - kHitRadius, 2 * kHitRadius, 2 * kHitRadius);
        __weak typeof(self) weakSelf = self;
        e.accessibilityCustomActions = @[
            [[UIAccessibilityCustomAction alloc] initWithName:@"Lower frequency" actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                [weakSelf moveFrequency:i by:-1]; return YES; }],
            [[UIAccessibilityCustomAction alloc] initWithName:@"Higher frequency" actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                [weakSelf moveFrequency:i by:1]; return YES; }],
            [[UIAccessibilityCustomAction alloc] initWithName:@"Delete band" actionHandler:^BOOL(UIAccessibilityCustomAction *a) {
                [weakSelf remove:i]; return YES; }],
        ];
        [elements addObject:e];
    }
    return elements;
}

// Up or down a step: a value band by 1 dB or a tenth more or less decay; a notch or a cut by a sixth of an octave.
- (void)nudge:(int)i by:(int)direction {
    if (i >= *[self countRef]) return;
    SGDSPReverbBand *b = &[self bands][i];
    if (!takesValue(b->shape)) {
        [self moveFrequency:i by:direction];
        return;
    }
    if (_editingPost) b->value = MAX(-kPostRange, MIN(kPostRange, b->value + direction));
    else b->value = MAX(kMinRate, MIN(kMaxRate, b->value * pow(1.1, direction)));
    _chosen = i;
    [self store];
}

- (void)moveFrequency:(int)i by:(int)direction {
    if (i >= *[self countRef]) return;
    SGDSPReverbBand *b = &[self bands][i];
    b->frequency = MAX(kMinFrequency, MIN(kMaxFrequency, b->frequency * pow(2, direction / 6.0)));
    _chosen = i;
    [self store];
}

@end
#endif
