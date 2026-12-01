// PARKED, not built: the reverb's knob panel (SGDSPReverbPanel, SGDSPKnob, SGDSPReverbEQView), kept until the
// reverb's UI is decided. The Reverb card's sliders are the UI meanwhile. To bring it back: change the 0 below to 1
// in all three .m files and uncomment the Knobs row and its import in AudioEffectsPage.m.
#if 0
#import "SGDSPKnob.h"
#import "Shared/Haptics/Haptics.h"

static const CGFloat kSweep = 1.5 * M_PI, kStart = 0.75 * M_PI;   // 270°, from the bottom left, clockwise
static const CGFloat kDragRange = 200;                             // points for the whole range
static const NSInteger kDots = 11;

@implementation SGDSPKnob {
    CAShapeLayer *_dots, *_track, *_arc, *_face, *_pointer;
    double _dragStart;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _maximumValue = 1;
    _pointerStart = 0.25;
    _dots = [CAShapeLayer layer];
    _dots.fillColor = [UIColor colorWithRed:0.33 green:0.55 blue:0.86 alpha:0.55].CGColor;
    _track = [CAShapeLayer layer];
    _arc = [CAShapeLayer layer];
    for (CAShapeLayer *ring in @[_track, _arc]) {
        ring.fillColor = UIColor.clearColor.CGColor;
        ring.lineCap = kCALineCapRound;
        ring.lineWidth = 3;
    }
    _track.strokeColor = [UIColor colorWithRed:0.20 green:0.32 blue:0.52 alpha:1].CGColor;
    _arc.strokeColor = [UIColor colorWithRed:0.36 green:0.62 blue:0.95 alpha:1].CGColor;
    _face = [CAShapeLayer layer];
    _face.fillColor = [UIColor colorWithRed:0.11 green:0.15 blue:0.27 alpha:1].CGColor;
    _face.shadowColor = UIColor.blackColor.CGColor;
    _face.shadowOpacity = 0.55;
    _face.shadowRadius = 6;
    _face.shadowOffset = CGSizeMake(0, 3);
    _pointer = [CAShapeLayer layer];
    _pointer.fillColor = UIColor.whiteColor.CGColor;
    for (CALayer *layer in @[_dots, _track, _arc, _face, _pointer]) [self.layer addSublayer:layer];

    _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
    [self addGestureRecognizer:_pan];
    UITapGestureRecognizer *twice = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(reset)];
    twice.numberOfTapsRequired = 2;
    [self addGestureRecognizer:twice];

    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    return self;
}

// Where `value` sits on the knob's travel, 0 ... 1, and back.
- (double)shareOf:(double)value {
    if (_maximumValue <= _minimumValue) return 0;
    if (_logarithmic && _minimumValue > 0) return log(value / _minimumValue) / log(_maximumValue / _minimumValue);
    return (value - _minimumValue) / (_maximumValue - _minimumValue);
}

- (double)valueAt:(double)share {
    if (_logarithmic && _minimumValue > 0) return _minimumValue * pow(_maximumValue / _minimumValue, share);
    return _minimumValue + share * (_maximumValue - _minimumValue);
}

- (double)snap:(double)value {
    value = MAX(_minimumValue, MIN(_maximumValue, value));
    if (_step > 0) value = _minimumValue + round((value - _minimumValue) / _step) * _step;
    return MAX(_minimumValue, MIN(_maximumValue, value));
}

- (void)setValue:(double)value {
    _value = [self snap:value];
    [self setNeedsLayout];
}

// Moves to `value` as the user did: a tap at either end and on the default, and the change sent.
- (void)turnTo:(double)value {
    double old = _value;
    value = [self snap:value];
    if (value == old) return;
    _value = value;
    BOOL crossedDefault = (old - _defaultValue) * (value - _defaultValue) <= 0;
    if (value == _minimumValue || value == _maximumValue || crossedDefault) SGPlayFeedback(SGFeedbackDetent);
    [self setNeedsLayout];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)dragged:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) _dragStart = [self shareOf:_value];
    if (pan.state != UIGestureRecognizerStateBegan && pan.state != UIGestureRecognizerStateChanged) return;
    CGPoint moved = [pan translationInView:self];
    [self turnTo:[self valueAt:MAX(0, MIN(1, _dragStart + (moved.x - moved.y) / kDragRange))]];
}

- (void)reset {
    [self turnTo:_defaultValue];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGPoint centre = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    CGFloat outer = MIN(bounds.size.width, bounds.size.height) / 2, ring = outer - 3, face = outer - 10;
    CGFloat share = (CGFloat)[self shareOf:_value];
    CGFloat angle = kStart + kSweep * share;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *layer in @[_dots, _track, _arc, _face, _pointer]) layer.frame = bounds;
    UIBezierPath *dots = [UIBezierPath bezierPath];
    for (NSInteger i = 0; i < kDots; i++) {
        CGFloat a = kStart + kSweep * i / (kDots - 1);
        CGPoint at = CGPointMake(centre.x + cos(a) * (outer - 0.5), centre.y + sin(a) * (outer - 0.5));
        [dots appendPath:[UIBezierPath bezierPathWithArcCenter:at radius:1.2 startAngle:0 endAngle:2 * M_PI clockwise:YES]];
    }
    _dots.path = dots.CGPath;
    _track.path = [UIBezierPath bezierPathWithArcCenter:centre radius:ring - 3 startAngle:kStart endAngle:kStart + kSweep clockwise:YES].CGPath;
    _arc.path = [UIBezierPath bezierPathWithArcCenter:centre radius:ring - 3 startAngle:kStart endAngle:angle clockwise:YES].CGPath;
    _arc.hidden = share <= 0;
    _face.path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(bounds, outer - face, outer - face)].CGPath;
    // A wedge from `pointerStart` of the face out to its rim, wider at the rim.
    CGFloat inner = face * _pointerStart, tip = face - 3, halfIn = MAX(1.5, face * 0.04), halfOut = MAX(2.5, face * 0.11);
    CGPoint along = CGPointMake(cos(angle), sin(angle)), across = CGPointMake(-sin(angle), cos(angle));
    UIBezierPath *wedge = [UIBezierPath bezierPath];
    [wedge moveToPoint:CGPointMake(centre.x + along.x * inner + across.x * halfIn, centre.y + along.y * inner + across.y * halfIn)];
    [wedge addLineToPoint:CGPointMake(centre.x + along.x * tip + across.x * halfOut, centre.y + along.y * tip + across.y * halfOut)];
    [wedge addLineToPoint:CGPointMake(centre.x + along.x * tip - across.x * halfOut, centre.y + along.y * tip - across.y * halfOut)];
    [wedge addLineToPoint:CGPointMake(centre.x + along.x * inner - across.x * halfIn, centre.y + along.y * inner - across.y * halfIn)];
    [wedge closePath];
    _pointer.path = wedge.CGPath;
    [CATransaction commit];
}

#pragma mark - VoiceOver

- (NSString *)accessibilityValue {
    return _valueText ? _valueText(_value) : [NSString stringWithFormat:@"%g", _value];
}

// A twentieth of the travel; never less than one step, so every press moves it.
- (void)accessibilityMove:(double)direction {
    double target = [self valueAt:MAX(0, MIN(1, [self shareOf:_value] + direction / 20))];
    if (_step > 0 && fabs(target - _value) < _step) target = _value + direction * _step;
    [self turnTo:target];
}

- (void)accessibilityIncrement {
    [self accessibilityMove:1];
}

- (void)accessibilityDecrement {
    [self accessibilityMove:-1];
}

@end
#endif
