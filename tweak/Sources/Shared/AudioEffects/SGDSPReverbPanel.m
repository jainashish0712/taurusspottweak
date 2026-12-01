// PARKED, not built: the reverb's knob panel (SGDSPReverbPanel, SGDSPKnob, SGDSPReverbEQView), kept until the
// reverb's UI is decided. The Reverb card's sliders are the UI meanwhile. To bring it back: change the 0 below to 1
// in all three .m files and uncomment the Knobs row and its import in AudioEffectsPage.m.
#if 0
#import "SGDSPReverbPanel.h"
#import "AudioEffects.h"
#import "SGDSPKnob.h"
#import "SGDSPReverbEQView.h"

static UIColor *panelColor(void) { return [UIColor colorWithRed:0.05 green:0.08 blue:0.15 alpha:1]; }
static UIColor *captionColor(void) { return [UIColor colorWithRed:0.55 green:0.64 blue:0.78 alpha:1]; }
static UIColor *readoutColor(void) { return [UIColor colorWithRed:0.93 green:0.71 blue:0.25 alpha:1]; }

typedef struct {
    NSString *__unsafe_unretained key, *__unsafe_unretained name, *__unsafe_unretained top,
             *__unsafe_unretained left, *__unsafe_unretained right, *__unsafe_unretained format;
} SGKnobSpec;

// Space first, then the rows beside and below it, in the order they are laid out.
static const SGKnobSpec kSpecs[] = {
    {SGKeyDSPReverbSpace, @"SPACE", nil, nil, nil, @"%.2f s"},
    {SGKeyDSPReverbDecayRate, @"DECAY RATE", @"100%", @"25%", @"400%", @"%.0f%%"},
    {SGKeyDSPReverbWidth, @"STEREO WIDTH", nil, @"MONO", @"SPACIOUS", @"%.0f%%"},
    {SGKeyDSPReverbAmount, @"MIX", nil, @"0%", @"100%", @"%.0f%%"},
    {SGKeyDSPReverbBrightness, @"BRIGHTNESS", nil, @"DARK", @"BRIGHT", @"%+.0f%%"},
    {SGKeyDSPReverbCharacter, @"CHARACTER", nil, @"CLEAN", @"LIVELY", @"%.0f%%"},
    {SGKeyDSPReverbDistance, @"DISTANCE", nil, @"CLOSE", @"FAR", @"%.0f%%"},
};
enum { kKnobCount = sizeof kSpecs / sizeof *kSpecs };

static UILabel *label(NSString *text, CGFloat size, UIFontWeight weight, UIColor *color) {
    UILabel *l = [UILabel new];
    l.text = text;
    l.font = [UIFont systemFontOfSize:size weight:weight];
    l.textColor = color;
    l.textAlignment = NSTextAlignmentCenter;
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.7;
    return l;
}

@interface SGDSPReverbPanelController : UIViewController
@end

@implementation SGDSPReverbPanelController {
    UIScrollView *_scroll;
    UISwitch *_on;
    UISegmentedControl *_presets;
    SGDSPKnob *_knobs[kKnobCount];
    UILabel *_values[kKnobCount];
    UILabel *_captions[kKnobCount][3];   // top, left, right
    UILabel *_names[kKnobCount];
    UILabel *_readout, *_hint;
    UIButton *_lock;
    UISegmentedControl *_eqPick;
    UIButton *_addBand;
    SGDSPReverbEQView *_eq;
    UILabel *_eqInfo;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Reverb";
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = panelColor();

    _on = [UISwitch new];
    _on.accessibilityLabel = @"Reverb";
    [_on addTarget:self action:@selector(switched) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:_on];

    _scroll = [UIScrollView new];
    _scroll.alwaysBounceVertical = YES;
    [self.view addSubview:_scroll];

    _presets = [[UISegmentedControl alloc] initWithItems:SGDSPReverbPresetNames()];
    [_presets addTarget:self action:@selector(presetPicked) forControlEvents:UIControlEventValueChanged];
    [_scroll addSubview:_presets];

    for (NSInteger i = 0; i < kKnobCount; i++) {
        SGKnobSpec spec = kSpecs[i];
        SGDSPRange range = SGDSPRangeFor(spec.key);
        SGDSPKnob *knob = [SGDSPKnob new];
        knob.minimumValue = range.min;
        knob.maximumValue = range.max;
        knob.step = range.step;
        knob.defaultValue = range.fallback;
        knob.tag = i;
        NSString *format = spec.format;
        knob.valueText = ^NSString *(double value) { return [NSString stringWithFormat:format, value]; };
        knob.accessibilityLabel = spec.name.capitalizedString;
        if (i == 0) knob.pointerStart = 0.72;   // the big dial's time sits in the middle
        // Space and Decay rate turn by ratio, as Pro-R's do: Decay rate's 100 % straight up between 25 and 400.
        knob.logarithmic = [spec.key isEqualToString:SGKeyDSPReverbSpace] || [spec.key isEqualToString:SGKeyDSPReverbDecayRate];
        [knob addTarget:self action:@selector(turned:) forControlEvents:UIControlEventValueChanged];
        // A drag that starts on a knob turns it; anywhere else it scrolls.
        [_scroll.panGestureRecognizer requireGestureRecognizerToFail:knob.pan];
        [_scroll addSubview:knob];
        _knobs[i] = knob;

        NSString *captions[3] = {spec.top, spec.left, spec.right};
        for (int c = 0; c < 3; c++) {
            if (!captions[c]) continue;
            _captions[i][c] = label(captions[c], 9, UIFontWeightMedium, captionColor());
            _captions[i][c].isAccessibilityElement = NO;
            [_scroll addSubview:_captions[i][c]];
        }
        _names[i] = label(spec.name, i == 0 ? 13 : 11, UIFontWeightSemibold, UIColor.whiteColor);
        _names[i].isAccessibilityElement = NO;
        [_scroll addSubview:_names[i]];
        if (i > 0) {
            _values[i] = label(@"", 11, UIFontWeightRegular, readoutColor());
            _values[i].font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
            _values[i].isAccessibilityElement = NO;
            [_scroll addSubview:_values[i]];
        }
    }
    _readout = label(@"", 30, UIFontWeightRegular, readoutColor());
    _readout.font = [UIFont monospacedDigitSystemFontOfSize:30 weight:UIFontWeightRegular];
    _readout.userInteractionEnabled = NO;
    _readout.isAccessibilityElement = NO;
    [_scroll addSubview:_readout];

    // Lock Mix, under Mix: presets leave Mix where it is.
    _lock = [UIButton buttonWithType:UIButtonTypeSystem];
    _lock.tintColor = readoutColor();
    [_lock addTarget:self action:@selector(lockTapped) forControlEvents:UIControlEventTouchUpInside];
    [_scroll addSubview:_lock];

    _eqPick = [[UISegmentedControl alloc] initWithItems:@[@"Decay rate", @"Post EQ"]];
    _eqPick.selectedSegmentIndex = 0;
    [_eqPick addTarget:self action:@selector(eqPicked) forControlEvents:UIControlEventValueChanged];
    [_scroll addSubview:_eqPick];
    _addBand = [UIButton buttonWithType:UIButtonTypeSystem];
    [_addBand setImage:[UIImage systemImageNamed:@"plus.circle.fill"] forState:UIControlStateNormal];
    _addBand.tintColor = UIColor.whiteColor;
    _addBand.accessibilityLabel = @"Add band";
    [_addBand addTarget:self action:@selector(addBandTapped) forControlEvents:UIControlEventTouchUpInside];
    [_scroll addSubview:_addBand];
    _eq = [SGDSPReverbEQView new];
    __weak typeof(self) weakSelf = self;
    _eq.changed = ^(NSString *summary) { [weakSelf showEQInfo:summary]; };
    [_scroll.panGestureRecognizer requireGestureRecognizerToFail:_eq.pan];
    [_scroll addSubview:_eq];
    _eqInfo = label(@"", 11, UIFontWeightRegular, captionColor());
    _eqInfo.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
    [_scroll addSubview:_eqInfo];

    _hint = label(@"Drag a knob up or right to turn it up; double-tap it for its default. In the display, double-tap for a "
                  @"band, drag its dot, pinch for its width, hold it for its shape.", 12, UIFontWeightRegular, captionColor());
    _hint.numberOfLines = 0;
    [_scroll addSubview:_hint];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self show];
}

// Everything from the store: on appearing, and after a preset brings its own values back.
- (void)show {
    _on.on = SGDSPSwitch(SGKeyDSPReverb);
    _presets.selectedSegmentIndex = lround(SGDSPNumber(SGKeyDSPReverbPreset));
    for (NSInteger i = 0; i < kKnobCount; i++) {
        _knobs[i].value = SGDSPNumber(kSpecs[i].key);
        [self showValue:i];
    }
    BOOL locked = SGDSPReverbMixLocked();
    [_lock setImage:[UIImage systemImageNamed:locked ? @"lock.fill" : @"lock.open"] forState:UIControlStateNormal];
    _lock.accessibilityLabel = @"Lock Mix";
    _lock.accessibilityValue = locked ? @"On" : @"Off";
    [_eq reload];
}

- (void)lockTapped {
    SGDSPSetReverbMixLocked(!SGDSPReverbMixLocked());
    [self show];
}

- (void)eqPicked {
    _eq.editingPost = _eqPick.selectedSegmentIndex == 1;
}

- (void)addBandTapped {
    [_eq addBand];
}

- (void)showEQInfo:(NSString *)summary {
    _eqInfo.text = summary ?: (_eq.editingPost ? @"Post EQ: the reverb's sound, its loudness kept even."
                                               : @"Decay rate: how long each frequency rings, against the decay above.");
}

- (void)showValue:(NSInteger)i {
    NSString *text = _knobs[i].valueText(_knobs[i].value);
    if (i == 0) _readout.text = text;
    else _values[i].text = text;
}

- (void)turned:(SGDSPKnob *)knob {
    SGDSPSetNumber(kSpecs[knob.tag].key, knob.value);
    [self showValue:knob.tag];
}

- (void)presetPicked {
    SGDSPSetNumber(SGKeyDSPReverbPreset, _presets.selectedSegmentIndex);
    [self show];
}

// Turning the reverb on is meant to be heard: the master switch comes on with it, as the speed menu's slider does.
- (void)switched {
    if (_on.on && !SGDSPSwitch(SGKeyDSP)) SGDSPSetSwitch(SGKeyDSP, YES);
    SGDSPSetSwitch(SGKeyDSPReverb, _on.on);
    [self show];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _scroll.frame = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat width = self.view.bounds.size.width - safe.left - safe.right, x0 = safe.left;
    CGFloat side = 16, y = 16;
    _presets.frame = CGRectMake(x0 + side, y, width - 2 * side, 32);
    y = CGRectGetMaxY(_presets.frame) + 24;

    CGFloat big = MIN(190, width - 2 * side);
    [self place:0 centreX:x0 + width / 2 top:y size:big];
    _readout.frame = CGRectMake(0, 0, big * 0.6, 36);
    _readout.center = _knobs[0].center;
    y = CGRectGetMaxY(_names[0].frame) + 24;

    // Two rows of three, each knob in a third of the width.
    CGFloat column = (width - 2 * side) / 3, small = MIN(78, column - 28);
    for (NSInteger row = 0; row < 2; row++) {
        CGFloat bottom = y;
        for (NSInteger c = 0; c < 3; c++) {
            NSInteger i = 1 + row * 3 + c;
            [self place:i centreX:x0 + side + column * (c + 0.5) top:y size:small];
            bottom = MAX(bottom, CGRectGetMaxY(_values[i].frame) + (i == 3 ? 26 : 0));   // Mix has Lock Mix under it
        }
        y = bottom + 22;
    }
    // Lock Mix under Mix's value.
    _lock.frame = CGRectMake(CGRectGetMidX(_knobs[3].frame) - 16, CGRectGetMaxY(_values[3].frame), 32, 26);
    y = MAX(y, CGRectGetMaxY(_lock.frame) + 16);

    _eqPick.frame = CGRectMake(x0 + side, y, width - 2 * side - 44, 30);
    _addBand.frame = CGRectMake(CGRectGetMaxX(_eqPick.frame) + 8, y - 4, 36, 38);
    y = CGRectGetMaxY(_eqPick.frame) + 10;
    _eq.frame = CGRectMake(x0 + side, y, width - 2 * side, 180);
    _eqInfo.frame = CGRectMake(x0 + side, CGRectGetMaxY(_eq.frame) + 6, width - 2 * side, 16);
    y = CGRectGetMaxY(_eqInfo.frame) + 18;

    CGSize hint = [_hint sizeThatFits:CGSizeMake(width - 2 * side, CGFLOAT_MAX)];
    _hint.frame = CGRectMake(x0 + side, y, width - 2 * side, hint.height);
    _scroll.contentSize = CGSizeMake(self.view.bounds.size.width, CGRectGetMaxY(_hint.frame) + 24 + safe.bottom);
}

// A knob with its top caption above, its end captions under either side, then its name and its value.
- (void)place:(NSInteger)i centreX:(CGFloat)x top:(CGFloat)y size:(CGFloat)size {
    UILabel *top = _captions[i][0], *left = _captions[i][1], *right = _captions[i][2];
    CGFloat captionWidth = MAX(size * 0.6, 44);
    if (top) {
        top.frame = CGRectMake(x - captionWidth / 2, y, captionWidth, 12);
        y += 13;
    }
    _knobs[i].frame = CGRectMake(x - size / 2, y, size, size);
    y += size - 4;
    left.frame = CGRectMake(x - size / 2 - captionWidth / 2 + 8, y, captionWidth, 12);
    right.frame = CGRectMake(x + size / 2 - captionWidth / 2 - 8, y, captionWidth, 12);
    if (left || right) y += 14;
    _names[i].frame = CGRectMake(x - size, y + 2, size * 2, 16);
    _values[i].frame = CGRectMake(x - size, CGRectGetMaxY(_names[i].frame), size * 2, 14);
}

@end

UIViewController *SGDSPReverbPanel(void) {
    return [SGDSPReverbPanelController new];
}
#endif
