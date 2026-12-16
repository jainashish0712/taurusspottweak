// The redesign's Player page in Mod Settings (App/Pages.m opens it in place of the native look's).
//
// It leads with a card of the player as the now playing track shows on it: the background chosen on the
// page edge to edge, and over its foot the cover, the title and the artist (gliding when too long) and how
// far the track has played. The progress is where the track was when the page appeared. With no track, the
// card shows the last one played (Shared/Player/SGLastTrack.h), its cover fetched and its Canvas looked up
// as the playing one's would be, and with none ever played, Not Playing over a gradient of the accent.
//
// The background is the player's own: a field of the same kind (Still, Colors, Fluid, Fill), for Animated
// the poster of a clip the player is playing (SGRPlayerMotionPreview) in place of the field, or, while the player has
// none, the playing track's clip looked up for the card while it is on screen, Fluid until it comes in and
// for a track with none, the chosen Animated fallback; the clip crosses over the field as it arrives, its poster first
// while its video decodes. And for Visualizer the hills over Fluid held still (SGRPlayerVisualiserPreview),
// moving with the song. It moves under the field's own conditions (in a window, Spotify in front, Reduce
// Motion and Low Power Mode off). Under the card a segmented control picks the background, all six of
// them: the names are one word each, each segment as wide as its name, so they fit side by side at an iPhone's
// width, and every choice stays one tap away with the card showing it at once. A note under the control says what the
// choice does; it is given the room of the longest note, so the rows under it hold still as it changes.
//
// Under the header: the rows that follow the choice (Animated's fallback, sources and its Low Data Mode switch; Fluid's
// five sliders and their Reset, which the card and the player follow as they move, SGRFluid.h), the Mini
// player section (Redesigned/NowPlayingBar/NowPlayingBarSettings.m), then the sections either look shares.
//
// Threading: main thread only.
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRFluid.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/Player/SGLastTrack.h"
#import "Player.h"
#import "SGStemsViewController.h"
#import "SGNagareDSPViewController.h"

// The card's height as a share of its width, kept between the two bounds.
static const CGFloat kCardAspect = 0.5, kCardMinHeight = 168, kCardMaxHeight = 220;
static const CGFloat kCardRadius = 26;   // continuous, the radius of the page's own cards and then some
static const CGFloat kCardPadding = 16, kCoverSide = 64;

// What each background does, in SGRPlayerBackgroundKind's order.
static NSArray<NSString *> *backgroundNotes(void) {
    return @[
        @"The cover, blurred and held still.",
        @"The cover's colors, drifting slowly.",
        @"The cover itself, blurred and slowly turning. It rests while a song is paused.",
        // @"The song's Canvas or the album's moving cover, else the fallback below. Only this background shows a song's video; the others always show themselves. The player's ⋯ menu switches between all eight backgrounds.",
        @"The song's Canvas or the album's moving cover, else the fallback below. Every background shows a song's Canvas; a background picked while it plays puts that song's away, and Animated brings it back.",
        @"The song's sound as gentle hills in the cover's colors, over Fluid held still. They settle while a song is paused.",
        @"The cover fades into progressively stronger blur over a dark tint sampled from its lower edge.",
        @"Fluid domain warping over the cover using Kawase blur and multi-octave simplex noise.",
        // @"The song's spectrum as glowing lines stacked into the distance, newest at the front, in the cover's color.",
        @"16 glowing lines stacked into the distance, each a band of the song's sound, the bass at the front, in the cover's color.",
    ];
}

@interface SGRPlayerShowcase : UIView <SGPlayerStateObserver>
- (void)reloadTrack;
- (void)reloadBackgroundAnimated:(BOOL)animated;
- (void)refreshBackgroundOpacity;
@end

@implementation SGRPlayerShowcase {
    SGRArtworkField *_field;
    UIView *_motion, *_visualiser, *_kawarp, *_pleasures;
    UIImageView *_cover;
    SGMarqueeLabel *_title, *_artist;
    UIView *_progress, *_progressFill;
    CGFloat _position;
    NSString *_artworkOf;   // the last track whose cover the card asked for
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.clipsToBounds = YES;
    self.layer.cornerRadius = kCardRadius;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.backgroundColor = SGRNeutralField();
    self.userInteractionEnabled = YES;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitImage;
    self.accessibilityLabel = @"Player preview";

    _field = [[SGRArtworkField alloc] initWithFrame:frame];
    _field.showsBackdrop = YES;
    [self addSubview:_field];

    _cover = [UIImageView new];
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    _cover.clipsToBounds = YES;
    _cover.layer.cornerRadius = 8;
    _cover.layer.cornerCurve = kCACornerCurveContinuous;
    _cover.tintColor = SGRTertiary();
    _cover.backgroundColor = SGRSolidGlassFill();
    _cover.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular];
    _cover.userInteractionEnabled = YES;
    UITapGestureRecognizer *coverTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(coverTapped)];
    [_cover addGestureRecognizer:coverTap];
    [self addSubview:_cover];

    // The card reads as one image; the words glide as the player's own do.
    _title = [SGMarqueeLabel new];
    _title.textColor = SGRPrimary();
    _title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _title.isAccessibilityElement = NO;
    [self addSubview:_title];
    _artist = [SGMarqueeLabel new];
    _artist.textColor = SGRSecondary();
    _artist.font = [UIFont systemFontOfSize:15];
    _artist.isAccessibilityElement = NO;
    [self addSubview:_artist];

    // The player's slider as it is drawn at rest: a track, and in it a fill up to where the song is.
    _progress = [UIView new];
    _progress.backgroundColor = [UIColor colorWithWhite:1 alpha:0.2];
    _progress.clipsToBounds = YES;
    _progressFill = [UIView new];
    _progressFill.backgroundColor = SGRPrimary();
    [_progress addSubview:_progressFill];
    [self addSubview:_progress];

    SGAddPlayerStateObserver(self);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(artworkChanged) name:SGRNowPlayingArtworkDidChangeNotification object:nil];
    [self reloadTrack];
    [self reloadBackgroundAnimated:NO];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self reloadTrack];
}

- (void)artworkChanged {
    NSString *identity = nil;
    UIImage *image = SGRNowPlayingArtwork(NULL, &identity);
    if (image) [self showArtwork:image identity:identity];
}

// The cover and the field from `image`, or from the placeholder for nil.
- (void)showArtwork:(UIImage *)image identity:(NSString *)identity {
    static UIImage *placeholder;
    static UIColor *tint;
    if (!image && (!placeholder || ![tint isEqual:SGGreen()])) {
        tint = SGGreen();
        placeholder = SGPlaceholderArtwork(tint);
    }
    _cover.image = image ?: placeholder;
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    [_field setArtwork:_cover.image identity:image ? identity : @"placeholder" animated:self.window != nil];
}

// The track, where it is and whether it plays, read again.
- (void)reloadTrack {
    SPTPlayerState *state = SGPlayerState();
    SGShownTrack *shown = SGShownTrackNow();
    _title.text = shown.title ?: @"Not Playing";
    _artist.text = shown.artist ?: @"";
    _position = shown.current && state.duration > 0 ? MIN(1, MAX(0, state.position / state.duration)) : 0;
    // The clip covers the field, and the hills move over it, which then holds still, as in the player.
    _field.motionHeld = state.isPaused || _motion != nil || _visualiser != nil;
    if (shown.current && SGRNowPlayingArtwork(NULL, NULL)) {
        [self artworkChanged];
    } else if (!shown.current && shown.artworkURL) {
        // The last track's cover, the placeholder until it comes.
        NSString *uri = shown.uri;
        if (![_artworkOf isEqualToString:uri]) [self showArtwork:nil identity:nil];
        _artworkOf = uri;
        __weak SGRPlayerShowcase *weakSelf = self;
        SGShownTrackArtwork(shown, ^(UIImage *image) {
            SGRPlayerShowcase *showcase = weakSelf;
            SGShownTrack *now = SGShownTrackNow();
            if (image && !now.current && [now.uri isEqualToString:uri]) [showcase showArtwork:image identity:[@"last:" stringByAppendingString:uri]];
        });
    } else {
        // Nothing ever played, or the playing track's cover still coming.
        _artworkOf = nil;
        [self showArtwork:nil identity:nil];
    }
    [self setNeedsLayout];
}

// The card on screen with Animated and no clip in it: one is looked up, and shown once it is in.
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window && !_motion && SGRPlayerBackground() == SGRPlayerBackgroundAnimated) [self reloadBackgroundAnimated:NO];
}

// The background chosen, read again; a new one crosses over when animated. The clip is the one playing, or
// looked up, when this is called: a track changed while the page shows keeps the last one until the page
// appears again. A clip is looked up only while the card is in a window.
- (void)reloadBackgroundAnimated:(BOOL)animated {
    SGRPlayerBackgroundKind kind = SGRPlayerBackground();
    __weak SGRPlayerShowcase *weakSelf = self;
    void (^arrived)(void) = !self.window ? nil : ^{
        SGRPlayerShowcase *showcase = weakSelf;
        if (!showcase) return;
        if (showcase.window && !showcase->_motion && SGRPlayerBackground() == SGRPlayerBackgroundAnimated) [showcase reloadBackgroundAnimated:YES];
    };
    void (^apply)(void) = ^{
        SGRPlayerApplyBackgroundToField(self->_field, kind);
        [self->_field refreshStyleAnimated:animated];
        [self->_motion removeFromSuperview];
        self->_motion = kind == SGRPlayerBackgroundAnimated ? SGRPlayerMotionPreview(arrived) : nil;
        if (self->_motion) [self insertSubview:self->_motion aboveSubview:self->_field];
        [self->_visualiser removeFromSuperview];
        SGRPlayerBackgroundKind effectiveKind = kind == SGRPlayerBackgroundAnimated
            ? SGRPlayerAnimatedFallback() : kind;
        self->_visualiser = effectiveKind == SGRPlayerBackgroundVisualiser && !self->_motion
            ? SGRPlayerVisualiserPreview() : nil;
        if (self->_visualiser) [self insertSubview:self->_visualiser aboveSubview:self->_field];
        [self->_kawarp removeFromSuperview];
        self->_kawarp = effectiveKind == SGRPlayerBackgroundKawarp && !self->_motion
            ? SGRPlayerKawarpPreview() : nil;
        if (self->_kawarp) [self insertSubview:self->_kawarp aboveSubview:self->_field];
        [self->_pleasures removeFromSuperview];
        self->_pleasures = effectiveKind == SGRPlayerBackgroundPleasures && !self->_motion ? SGRPlayerPleasuresPreview() : nil;
        if (self->_pleasures) [self insertSubview:self->_pleasures aboveSubview:self->_field];
        self->_field.motionHeld = SGPlayerState().isPaused || self->_motion != nil || self->_visualiser != nil || self->_kawarp != nil
            || self->_pleasures != nil;
    };
    self.accessibilityValue = [SGRPlayerBackgroundNames()[(NSUInteger)kind] stringByAppendingString:@" background"];
    if (animated && self.window) {
        // A crossfade, which Reduce Motion keeps: nothing moves.
        [UIView transitionWithView:self duration:SGRCrossfade options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowAnimatedContent
                        animations:apply completion:nil];
    } else {
        apply();
    }
    [self reloadCoverVisibilityAnimated:animated];
    [self setNeedsLayout];
}

- (void)coverTapped {
    if (SGRPlayerKawarpShowing()) {
        BOOL hidden = !SGFlag(SGRKeyKawarpCoverHidden, NO);
        SGSetEnabled(SGRKeyKawarpCoverHidden, hidden);
        SGRPlayerUpdateCoverVisibility(YES);
        [self reloadCoverVisibilityAnimated:YES];
    }
}

- (void)reloadCoverVisibilityAnimated:(BOOL)animated {
    void (^apply)(void) = ^{
        self->_cover.alpha = SGRPlayerCoverShouldBeShown() ? 1.0 : 0.01;
    };
    if (animated && self.window) {
        [UIView animateWithDuration:0.25 animations:apply];
    } else {
        apply();
    }
}

- (void)refreshBackgroundOpacity {
    SGRPlayerApplyBackgroundToField(_field, SGRPlayerBackground());
}

// The clip runs from the card's top at its width, as in the player, and its blur comes in from the
// seam under the controls, which on a card this short is over its foot, under the words.
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat w = bounds.size.width, h = bounds.size.height;
    _field.frame = bounds;
    _field.backdropHeight = h;
    _motion.frame = bounds;
    _visualiser.frame = bounds;
    _kawarp.frame = bounds;
    _pleasures.frame = bounds;

    _cover.frame = CGRectMake(kCardPadding, h - kCardPadding - kCoverSide, kCoverSide, kCoverSide);
    CGFloat x = CGRectGetMaxX(_cover.frame) + 12, width = w - kCardPadding - x;
    CGFloat line = 4, titleHeight = ceil(_title.font.lineHeight), artistHeight = ceil(_artist.font.lineHeight);
    CGFloat bottom = CGRectGetMaxY(_cover.frame);
    _progress.frame = CGRectMake(x, bottom - line - 2, width, line);
    _progress.layer.cornerRadius = line / 2;
    _progressFill.frame = CGRectMake(0, 0, round(width * _position), line);
    CGFloat textBottom = CGRectGetMinY(_progress.frame) - 10;
    _artist.frame = CGRectMake(x, textBottom - artistHeight, width, artistHeight);
    _title.frame = CGRectMake(x, CGRectGetMinY(_artist.frame) - titleHeight, width, titleHeight);
}

@end

#pragma mark - the page

@interface SGRPlayerPage : SGModPage
@property (nonatomic, strong) SGRPlayerShowcase *showcase;
@property (nonatomic, strong) UISegmentedControl *backgrounds;
@end

@implementation SGRPlayerPage {
    UIView *_header;
    UILabel *_note;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _header = [UIView new];
    [_header addSubview:self.showcase];
    [_header addSubview:self.backgrounds];
    _note = [UILabel new];
    _note.font = SGSubtitleFont();
    _note.textColor = SGGrey();
    _note.numberOfLines = 0;
    [_header addSubview:_note];
    [self showNote];
    self.tableView.tableHeaderView = _header;
}

- (void)showNote {
    _note.text = backgroundNotes()[(NSUInteger)SGRPlayerBackground()];
    [self.view setNeedsLayout];
}

// The header keeps the height it is given, so it is sized here and given back to the table only when that
// changes (a table header set on every pass lays the table out again forever). The note's room is that of
// the longest note at this width, so picking a background never moves the rows.
- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    UITableView *table = self.tableView;
    _note.font = SGSubtitleFont();
    CGFloat width = table.bounds.size.width, inset = table.layoutMargins.left;
    CGFloat cardWidth = width - 2 * inset;
    CGFloat cardHeight = round(MIN(kCardMaxHeight, MAX(kCardMinHeight, cardWidth * kCardAspect)));
    self.showcase.frame = CGRectMake(inset, 16, cardWidth, cardHeight);
    CGFloat controlHeight = MAX(32, ceil([self.backgrounds sizeThatFits:CGSizeMake(cardWidth, CGFLOAT_MAX)].height));
    self.backgrounds.frame = CGRectMake(inset, CGRectGetMaxY(self.showcase.frame) + 12, cardWidth, controlHeight);

    CGFloat noteWidth = cardWidth - 2 * 4, room = 0;
    UILabel *measure = [UILabel new];
    measure.font = _note.font;
    measure.numberOfLines = 0;
    for (NSString *text in backgroundNotes()) {
        measure.text = text;
        room = MAX(room, ceil([measure sizeThatFits:CGSizeMake(noteWidth, CGFLOAT_MAX)].height));
    }
    CGFloat noteHeight = ceil([_note sizeThatFits:CGSizeMake(noteWidth, CGFLOAT_MAX)].height);
    CGFloat noteTop = CGRectGetMaxY(self.backgrounds.frame) + 8;
    _note.frame = CGRectMake(inset + 4, noteTop, noteWidth, noteHeight);
    CGSize size = CGSizeMake(width, noteTop + room);
    if (CGSizeEqualToSize(_header.bounds.size, size)) return;
    _header.frame = (CGRect){CGPointZero, size};
    table.tableHeaderView = _header;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // The player's ⋯ menu can switch Animated and Fluid while the page is away.
    self.backgrounds.selectedSegmentIndex = SGRPlayerBackground();
    [self showNote];
    [self.showcase reloadTrack];
    [self.showcase reloadBackgroundAnimated:NO];
}

- (void)backgroundPicked {
    SGRPlayerMenuSetBackground((SGRPlayerBackgroundKind)self.backgrounds.selectedSegmentIndex);
    [self.showcase reloadBackgroundAnimated:YES];
    [self showNote];
    [self refreshVisibility];
}

@end

@interface SGRKawarpTintPicker : NSObject <UIColorPickerViewControllerDelegate>
@property (nonatomic, copy) void (^onPick)(UIColor *color);
@end

@implementation SGRKawarpTintPicker
- (void)colorPickerViewController:(UIColorPickerViewController *)viewController didSelectColor:(UIColor *)color continuously:(BOOL)continuously {
    if (self.onPick) self.onPick(color);
}
- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    if (self.onPick) self.onPick(viewController.selectedColor);
}
@end

static void chooseKawarpTint(UIViewController *host, void (^onDone)(void)) {
    NSInteger rgb = SGInt(SGRKeyKawarpTintColor, 0x28283C);
    UIColor *current = [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                                       green:((rgb >> 8) & 0xFF) / 255.0
                                        blue:(rgb & 0xFF) / 255.0 alpha:1];
    UIColorPickerViewController *picker = [UIColorPickerViewController new];
    picker.supportsAlpha = NO;
    picker.selectedColor = current;
    static SGRKawarpTintPicker *pickerDelegate;
    if (!pickerDelegate) pickerDelegate = [SGRKawarpTintPicker new];
    pickerDelegate.onPick = ^(UIColor *c) {
        CGFloat r, g, b, a;
        if ([c getRed:&r green:&g blue:&b alpha:&a]) {
            NSInteger newRGB = ((int)lround(r * 255) << 16) | ((int)lround(g * 255) << 8) | (int)lround(b * 255);
            SGSetInt(SGRKeyKawarpTintColor, newRGB);
            [[NSNotificationCenter defaultCenter] postNotificationName:@"SGRKawarpParametersDidChangeNotification" object:nil];
            if (onDone) onDone();
        }
    };
    picker.delegate = pickerDelegate;
    [host presentViewController:picker animated:YES completion:nil];
}

static SGModRow *kawarpSlider(NSString *title, NSString *key, double min, double max, double step,
                             double fallback, double divisor, NSString *formatStr,
                             BOOL (^visible)(void), void (^changed)(void)) {
    SGModRow *row = SGSliderRow(title, nil, min, max, step, ^double {
        return (double)SGInt(key, (NSInteger)lround(fallback * divisor)) / divisor;
    }, ^(double value) {
        SGSetInt(key, (NSInteger)lround(value * divisor));
        if (changed) changed();
    }, ^NSString *(double value) {
        return [NSString stringWithFormat:formatStr, value];
    });
    row.visible = visible;
    return row;
}

// One of Fluid's settings on a slider, written out with `unit` after the number.
static SGModRow *fluidSlider(NSString *title, SGRFluidSetting setting, NSString *unit) {
    SGRFluidLimits l = SGRFluidLimitsOf(setting);
    return SGSliderRow(title, nil, l.least, l.most, l.step, ^double { return SGRFluidValue(setting); },
                       ^(double value) { SGRSetFluidValue(setting, lround(value)); },
                       ^NSString *(double value) { return [NSString stringWithFormat:@"%.0f%@", value, unit]; });
}

static SGModRow *opacitySlider(NSString *title, NSString *key, BOOL (^visible)(void),
                               void (^changed)(void)) {
    SGModRow *row = SGSliderRow(title, nil, 0, 100, 5, ^double { return SGInt(key, 100); },
                                ^(double value) {
                                    SGSetInt(key, lround(value));
                                    if (changed) changed();
                                },
                                ^NSString *(double value) { return [NSString stringWithFormat:@"%.0f%%", value]; });
    row.visible = visible;
    return row;
}

UIViewController *SGRPlayerSettingsPage(NSArray *more) {
    SGRPlayerVolumeOn();
    SGRPlayerShowcase *showcase = [[SGRPlayerShowcase alloc] initWithFrame:CGRectMake(0, 0, 320, kCardMinHeight)];
    UISegmentedControl *backgrounds = [[UISegmentedControl alloc] initWithItems:SGRPlayerBackgroundNames()];
    backgrounds.selectedSegmentIndex = SGRPlayerBackground();
    backgrounds.accessibilityLabel = @"Background";
    backgrounds.apportionsSegmentWidthsByContent = YES;

    SGModRow *lowData = SGOptionRow(@"Download in Low Data Mode", @"Up to about 7 MB a song", SGKeyMotionLowData);
    // Where a song's video comes from, for every background (each shows a song's Canvas).
    SGModRow *sources = SGMotionSourcesRow();

    __block __weak UITableViewController *weakPage;
    __weak SGRPlayerShowcase *weakShowcase = showcase;
    void (^refreshBlurOpacity)(void) = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:SGRPlayerBlurOpacityDidChangeNotification object:nil];
    };
    void (^refreshArtworkOpacity)(void) = ^{
        SGRPlayerApplyBackgroundToField(SGRPlayerField(), SGRPlayerBackground());
        [weakShowcase refreshBackgroundOpacity];
    };
    BOOL (^stillOrFill)(void) = ^BOOL {
        SGRPlayerBackgroundKind kind = SGRPlayerBackground();
        if (kind == SGRPlayerBackgroundAnimated) kind = SGRPlayerAnimatedFallback();
        return kind == SGRPlayerBackgroundStill || kind == SGRPlayerBackgroundFill;
    };
    BOOL (^fluidBackdrop)(void) = ^BOOL {
        SGRPlayerBackgroundKind kind = SGRPlayerBackground();
        if (kind == SGRPlayerBackgroundAnimated) kind = SGRPlayerAnimatedFallback();
        return kind == SGRPlayerBackgroundFluid || kind == SGRPlayerBackgroundVisualiser;
    };
    BOOL (^kawarpBackdrop)(void) = ^BOOL {
        SGRPlayerBackgroundKind kind = SGRPlayerBackground();
        if (kind == SGRPlayerBackgroundAnimated) kind = SGRPlayerAnimatedFallback();
        return kind == SGRPlayerBackgroundKawarp;
    };
    BOOL (^pleasuresBackdrop)(void) = ^BOOL {
        SGRPlayerBackgroundKind kind = SGRPlayerBackground();
        if (kind == SGRPlayerBackgroundAnimated) kind = SGRPlayerAnimatedFallback();
        return kind == SGRPlayerBackgroundPleasures;
    };
    void (^refreshPleasures)(void) = ^{ SGRPlayerPleasuresUpdate(); };
    BOOL (^pleasuresBands)(void) = ^BOOL { return pleasuresBackdrop() && SGInt(SGRKeyPleasuresStyle, 0) != 0; };
    void (^refreshKawarp)(void) = ^{
        [weakShowcase reloadBackgroundAnimated:NO];
    };
    void (^refreshKawarpTextures)(void) = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:@"SGRKawarpParametersDidChangeNotification" object:nil];
        [weakShowcase reloadBackgroundAnimated:NO];
    };
    SGModRow *animatedFallback = SGChoiceRow(@"Animated fallback",
                                               @"Background shown when Canvas is unavailable or cannot play",
                                               SGRKeyPlayerAnimatedFallback,
                                               @[@"Still", @"Colors", @"Fluid", @"Visualiser", @"Fill", @"Kawarp", @"Pleasures"], 5);
    animatedFallback.visible = ^BOOL { return SGRPlayerBackground() == SGRPlayerBackgroundAnimated; };
    animatedFallback.chosen = ^(NSInteger index) {
        (void)index;
        SGRArtworkField *field = SGRPlayerField();
        SGRPlayerApplyBackgroundToField(field, SGRPlayerBackground());
        [field refreshStyleAnimated:YES];
        SGRPlayerMotionCoverLaidOut();
        SGRPlayerVisualiserUpdate();
        SGRPlayerKawarpUpdate();
        SGRPlayerPleasuresUpdate();
        SGRPlayerHoldField();
        [weakShowcase reloadBackgroundAnimated:NO];
        [weakPage.tableView reloadData];
    };
    NSArray<SGLyricsProvider *> *providers = SGLyricsAllProviders();
    NSMutableArray<NSString *> *lyricsSourceNames = [NSMutableArray arrayWithObject:@"Automatic"];
    for (SGLyricsProvider *provider in providers) [lyricsSourceNames addObject:provider.name];
    SGModRow *lyricsBlur = SGMenuRow(@"Lyrics background blur", @[@"On", @"Off"], ^NSString *{
        return SGRPlayerMotionLyricsBlurEnabled() ? @"On" : @"Off";
    }, ^(NSInteger index) {
        SGRPlayerMotionSetLyricsBlurEnabled(index == 0);
    });
    lyricsBlur.visible = ^BOOL { return SGKaraokePlayingTrack().length > 0; };
    SGModRow *lyricsSource = SGMenuRow(@"Lyrics source", lyricsSourceNames, ^NSString *{
        NSString *key = SGLyricsProviderForTrack(SGKaraokePlayingTrack());
        SGLyricsProvider *provider = SGLyricsProviderFor(key);
        return provider.name ?: @"Automatic";
    }, ^(NSInteger index) {
        NSString *track = SGKaraokePlayingTrack();
        if (!track.length) {
            SGLog(@"redesign player: cannot change lyrics source without a playing track");
            return;
        }
        NSString *key = nil;
        if (index > 0 && (NSUInteger)index <= providers.count) key = providers[(NSUInteger)index - 1].key;
        SGKaraokeSetProviderForTrack(track, key);
        SGRPlayerLyricsChanged();
        [weakPage.tableView reloadData];
    });
    lyricsSource.visible = lyricsBlur.visible;
    SGModRow *reset = SGActionRow(@"Reset", nil, ^{
        SGRResetFluidSettings();
        [weakPage.tableView reloadData];   // the sliders at once, rather than at the page's next tick
    });
    reset.color = SGRed();
    NSArray<SGModRow *> *fluid = @[
        fluidSlider(@"Speed", SGRFluidSpeed, @"%"), fluidSlider(@"Warp", SGRFluidWarp, @"%"), fluidSlider(@"Blur", SGRFluidBlur, @""),
        fluidSlider(@"Saturation", SGRFluidSaturation, @"%"), fluidSlider(@"Brightness", SGRFluidBrightness, @"%"), reset,
    ];
    for (SGModRow *row in fluid) row.visible = fluidBackdrop;

    SGModRow *kawarpReset = SGActionRow(@"Reset", nil, ^{
        SGSetInt(SGRKeyKawarpWarp, 100);
        SGSetInt(SGRKeyKawarpBlur, 8);
        SGSetInt(SGRKeyKawarpSpeed, 100);
        SGSetInt(SGRKeyKawarpTransition, 1000);
        SGSetInt(SGRKeyKawarpSaturation, 150);
        SGSetInt(SGRKeyKawarpTint, 15);
        SGSetInt(SGRKeyKawarpTintColor, 0x28283C);
        SGSetInt(SGRKeyKawarpDither, 80);
        SGSetInt(SGRKeyKawarpScale, 125);
        refreshKawarpTextures();
        [weakPage.tableView reloadData];
    });
    kawarpReset.color = SGRed();

    SGModRow *tintColorRow = SGStatActionRow(@"Tint color", nil, ^NSString *{
        NSInteger rgb = SGInt(SGRKeyKawarpTintColor, 0x28283C);
        return [NSString stringWithFormat:@"#%06X", (unsigned int)rgb];
    }, ^{
        chooseKawarpTint(weakPage, ^{
            [weakPage.tableView reloadData];
        });
    });
    tintColorRow.visible = kawarpBackdrop;

    SGModRow *kawarpFrameRate = SGChoiceRow(@"Frame rate", @"Faster and smoother the higher; 120 needs highfpslib and uses more battery",
                                            SGRKeyKawarpFrameRate, SGRKawarpFrameRates(), 2);
    kawarpFrameRate.visible = kawarpBackdrop;
    kawarpFrameRate.chosen = ^(NSInteger index) { (void)index; SGRPlayerKawarpUpdate(); };
    NSArray<SGModRow *> *kawarpRows = @[
        kawarpFrameRate,
        kawarpSlider(@"Warp", SGRKeyKawarpWarp, 0.0, 1.0, 0.01, 1.0, 100.0, @"%.2f", kawarpBackdrop, refreshKawarp),
        kawarpSlider(@"Blur", SGRKeyKawarpBlur, 1.0, 40.0, 1.0, 8.0, 1.0, @"%.0f", kawarpBackdrop, refreshKawarpTextures),
        kawarpSlider(@"Speed", SGRKeyKawarpSpeed, 0.1, 3.0, 0.1, 1.0, 100.0, @"%.1f×", kawarpBackdrop, refreshKawarp),
        kawarpSlider(@"Transition", SGRKeyKawarpTransition, 0.0, 3.0, 0.1, 1.0, 1000.0, @"%.1fs", kawarpBackdrop, refreshKawarp),
        kawarpSlider(@"Saturation", SGRKeyKawarpSaturation, 0.0, 3.0, 0.05, 1.5, 100.0, @"%.2f", kawarpBackdrop, refreshKawarp),
        kawarpSlider(@"Tint", SGRKeyKawarpTint, 0.0, 100.0, 1.0, 15.0, 1.0, @"%.0f%%", kawarpBackdrop, refreshKawarpTextures),
        tintColorRow,
        kawarpSlider(@"Dither", SGRKeyKawarpDither, 0.0, 20.0, 0.1, 8.0, 10.0, @"%.1f", kawarpBackdrop, refreshKawarp),
        kawarpSlider(@"Scale", SGRKeyKawarpScale, 0.01, 4.0, 0.01, 1.25, 100.0, @"%.2f", kawarpBackdrop, refreshKawarp),
        kawarpReset,
    ];

    SGModRow *smooth = SGSwitchRow(@"Smooth", @"120 frames a second instead of 60", SGRKeyPleasuresSmooth);
    smooth.visible = pleasuresBackdrop;
    smooth.changed = ^(BOOL on) { (void)on; SGRPlayerPleasuresUpdate(); };
    SGModRow *pleasuresStyle = SGChoiceRow(@"Style", @"The original script's look, or a line for each band of the sound",
                                           SGRKeyPleasuresStyle, @[@"Original", @"Bands"], 0);
    pleasuresStyle.visible = pleasuresBackdrop;
    pleasuresStyle.chosen = ^(NSInteger index) { (void)index; refreshPleasures(); };
    NSArray<SGModRow *> *pleasuresRows = @[
        pleasuresStyle,
        smooth,
        kawarpSlider(@"Glow", SGRKeyPleasuresGlow, 0.0, 2.0, 0.05, 1.0, 100.0, @"%.0f%%", pleasuresBackdrop, refreshPleasures),
        kawarpSlider(@"Speed", SGRKeyPleasuresSpeed, 0.1, 3.0, 0.1, 1.0, 100.0, @"%.1f×", pleasuresBackdrop, refreshPleasures),
        // // Was Player -> Tuning -> Pleasures lines (8 ... 25); the same key, so a value set there carries over.
        // kawarpSlider(@"Lines", SGRKeyTunePleasuresLines, 8.0, 60.0, 1.0, 18.0, 1.0, @"%.0f", pleasuresBackdrop, refreshPleasures),
        // Since 2026-12-11 16 lines always, one a band; Thickness takes Lines' place.
        // kawarpSlider(@"Thickness", SGRKeyPleasuresThickness, 1.0, 4.0, 0.1, 2.0, 100.0, @"%.1f×", pleasuresBackdrop, refreshPleasures),
        kawarpSlider(@"Thickness", SGRKeyPleasuresThickness, 1.0, 4.0, 0.1, 2.0, 100.0, @"%.1f×", pleasuresBands, refreshPleasures),
        kawarpSlider(@"Rotation", SGRKeyPleasuresRotation, -180.0, 180.0, 1.0, 30.0, 1.0, @"%.0f°", pleasuresBackdrop, refreshPleasures),
    ];

    NSArray<SGModRow *> *blur = @[
        opacitySlider(@"Blurred artwork opacity", SGRKeyPlayerBackdropOpacity, stillOrFill, refreshArtworkOpacity),
        opacitySlider(@"Fill artwork opacity", SGRKeyPlayerFillOpacity,
                      ^BOOL {
                          SGRPlayerBackgroundKind kind = SGRPlayerBackground();
                          if (kind == SGRPlayerBackgroundAnimated) kind = SGRPlayerAnimatedFallback();
                          return kind == SGRPlayerBackgroundFill;
                      }, refreshArtworkOpacity),
        opacitySlider(@"Fluid artwork opacity", SGRKeyPlayerFluidOpacity, fluidBackdrop, refreshArtworkOpacity),
        opacitySlider(@"Canvas blur opacity", SGRKeyPlayerCanvasBlurOpacity,
                      ^BOOL { return YES; }, refreshBlurOpacity),   // a song's video shows over every background
        opacitySlider(@"Lyrics blur opacity", SGRKeyPlayerLyricsBlurOpacity,
                      ^BOOL { return YES; }, refreshBlurOpacity),   // a song's video shows over every background
        opacitySlider(@"Visualiser lyrics blur opacity", SGRKeyPlayerVisualiserBlurOpacity,
                      ^BOOL {
                          SGRPlayerBackgroundKind kind = SGRPlayerBackground();
                          if (kind == SGRPlayerBackgroundAnimated) kind = SGRPlayerAnimatedFallback();
                          return kind == SGRPlayerBackgroundVisualiser;
                      }, refreshBlurOpacity),
    ];

    BOOL (^always)(void) = ^BOOL { return YES; };
    NSMutableArray<SGModSection *> *sections = [NSMutableArray arrayWithObjects:
        SGNotedSection(@"This song", @[lyricsBlur, lyricsSource],
                       @"Lyrics blur and source are remembered separately for each song."),
        SGSection(nil, @[animatedFallback, sources, lowData]),
        SGNotedSection(nil, fluid, @"Brightness above 100% can make white text harder to read. A paused song holds the "
                    @"background still. Animated and Visualiser use these where they show Fluid."),
        // SGNotedSection(@"Pleasures", pleasuresRows, @"Smooth runs at 120 frames a second on a ProMotion screen when highfpslib is "
        //             @"in the same build; it uses more battery and can warm the phone."),
        // SGNotedSection(@"Pleasures", pleasuresRows, @"Smooth runs at 120 frames a second on a ProMotion screen when highfpslib is "
        //             @"in the same build; it uses more battery and can warm the phone. More lines sit closer together and, "
        //             @"past 25, pass back more slowly (raise Speed to keep their pace). Rotation turns them: 0° lies level "
        //             @"with the newest at the bottom, 30° (the original) runs them from bottom left to top right, -30° from "
        //             @"bottom right to top left, 90° stands them upright, 180° turns them upside down."),
        // SGNotedSection(@"Pleasures", pleasuresRows, @"Each of the 16 lines is a band of the sound: the bass at the front, the "
        //             @"treble at the back. The middle of a line shows its band over the last second or so, the newest in the "
        //             @"middle, moving outward; Speed is how fast. Smooth runs at 120 frames a second on a ProMotion screen when "
        //             @"highfpslib is in the same build; it uses more battery and can warm the phone. Rotation turns the lines: "
        //             @"0° lies level with the bass at the bottom, 30° (the original) runs them from bottom left to top right, "
        //             @"-30° from bottom right to top left, 90° stands them upright, 180° turns them upside down."),
        SGNotedSection(@"Pleasures", pleasuresRows, @"Original is the script's own look: 25 lines, each the whole sound a moment "
                    @"later, the newest at the front, thicker and brighter on a kick. It matches the script with Glow at 100%, Speed at "
                    @"1.0× and Rotation at 30°. Bands gives each of 16 lines its own part of the sound, the bass at the front "
                    @"and the treble at the back, moving outward from its middle. Speed is how fast the shapes travel. "
                    @"Smooth runs at 120 frames a second on a ProMotion screen when "
                    @"highfpslib is in the same build; it uses more battery and can warm the phone. Rotation turns the lines: "
                    @"0° lies level with the front line at the bottom, 30° has the front at the bottom left and the back at "
                    @"the top right, -30° the front at the bottom right, 90° stands them upright, 180° turns them upside down."),
        SGNotedSection(@"Kawarp", kawarpRows, @"Kawarp domain warping and Kawase blur parameters. Tap the album thumbnail in the player to toggle its visibility."),
        SGNotedSection(@"Background opacity", blur, @"Lower opacity makes each background layer more transparent. "
                    @"Canvas and lyrics sliders reduce blur strength directly; at 0% the blur is fully transparent."),
        SGNotedSection(@"Stem Separation", @[
            SGActionRow(@"Stem Separation", @"Open 4-stem mixer with Spleeter CoreML & HPSS", ^{
                [SGStemsViewController presentFromCurrentPlayer];
            })
        ], @"Isolate Vocals, Drums, Bass, and Instruments with real-time neural and spectral separation."),
        SGNotedSection(@"Nagare Audio DSP", @[
            SGActionRow(@"Nagare Audio DSP", @"Open mastering suite, upscaler, restorer and HRTF spatializer", ^{
                [SGNagareDSPViewController presentFromCurrentPlayer];
            })
        ], @"Audiophile real-time DSP processing: SBR upscaler, dynamic restorer, 10-band EQ, and binaural HRTF."),
        SGNotedSection(@"Controls", @[
                       SGSwitchRow(@"Allow auto-lock while player is open", @"When off, keep the screen awake while the player is open",
                                   SGRKeyPlayerAllowAutoLock),
                       SGSwitchRow(@"Auto-hide portrait controls", @"Bring them back with a tap after a few seconds",
                                   SGRKeyLyricsAutoHide),
                       SGSwitchRow(@"Auto-hide landscape controls", @"Bring them back with a tap after a few seconds",
                                   SGRKeyLyricsLandscapeAutoHide),
                       SGOptionRow(@"Show Sing button", @"Karaoke control in the player lyrics", SGRKeyPlayerKaraokeButton),
                       SGOptionRow(@"Show Translate button", @"Pronunciation and translation in the player lyrics", SGRKeyPlayerTranslateButton),
                       SGOptionRow(@"Show volume slider", @"Off by default", SGRKeyPlayerVolume),
                       SGOptionRow(@"Match time slider", @"Align its width and track with song progress", SGRKeyPlayerVolumeMatchSlider),
                       SGOptionRow(@"Follow the cover", nil, SGRKeyPlayerFollowsCover)],
                       @"The volume slider controls this iPhone, or the speaker while Spotify plays on another device. "
                       @"Follow the cover paints the like, shuffle and repeat in the color of the song playing."),
        SGNotedSection(@"Tuning", @[
            kawarpSlider(@"Kawarp tap beat", SGRKeyTuneTapBeat, 0.0, 2.0, 0.1, 1.0, 100.0, @"%.1f×", always, nil),
            // kawarpSlider(@"Pleasures lines", SGRKeyTunePleasuresLines, 8.0, 25.0, 1.0, 18.0, 1.0, @"%.0f", always, nil),   // now Pleasures -> Lines
            kawarpSlider(@"Controls side inset", SGRKeyTuneControlsInset, 0.0, 40.0, 1.0, 18.0, 1.0, @"%.0f pt", always, nil),
            kawarpSlider(@"Fullscreen hold", SGRKeyTuneFullscreenHold, 0.5, 3.0, 0.1, 1.5, 1000.0, @"%.1f s", always, nil),
            SGChoiceRow(@"Stems engine", @"Applies the next time stems turn on", SGRKeyTuneStemsEngine, @[@"Neural Engine + GPU", @"GPU only"], 0),
            kawarpSlider(@"Fill height", SGRKeyTuneFillHeight, 50.0, 90.0, 1.0, 68.0, 1.0, @"%.0f%%", always, refreshArtworkOpacity),
            kawarpSlider(@"Pleasures range", SGRKeyTunePleasuresRange, 30.0, 70.0, 1.0, 50.0, 1.0, @"%.0f dB", always, nil),
            kawarpSlider(@"Pleasures treble lift", SGRKeyTunePleasuresLift, 0.0, 6.0, 0.5, 3.0, 10.0, @"%.1f dB/oct", always, nil),
            kawarpSlider(@"Pleasures punch", SGRKeyTunePleasuresPunch, 6.0, 24.0, 1.0, 12.0, 1.0, @"%.0f dB", always, nil),
            kawarpSlider(@"Pleasures settle", SGRKeyTunePleasuresSettle, 1.0, 10.0, 0.5, 3.0, 10.0, @"%.1f dB/s", always, nil),
            kawarpSlider(@"Pleasures auto-hide", SGRKeyTuneAutoHide, 0.0, 15.0, 1.0, 5.0, 1.0, @"%.0f s", always, nil),
            kawarpSlider(@"Hide button opacity", SGRKeyTuneHideButton, 0.0, 100.0, 5.0, 20.0, 1.0, @"%.0f%%", always, ^{ SGRPlayerPlaceHideButton(nil); })],
                       // @"Values still being tried. Tap beat 0 turns Kawarp's tap off; the controls inset applies when the "
                       // @"player next lays out. Once a value is settled it becomes the default and its row goes."),
                       // @"Values still being tried. Tap beat 0 turns Kawarp's tap off; the controls inset applies when the "
                       // @"player next lays out. Fill height is how far down the screen the Fill background's cover reaches "
                       // @"before it fades (it was 62%). Once a value is settled it becomes the default and its row goes."),
                       // @"Values still being tried. Tap beat 0 turns Kawarp's tap off; the controls inset applies when the "
                       // @"player next lays out. Fill height is how far down the screen the Fill background's cover reaches "
                       // @"before it fades (it was 62%). Pleasures range is how far under the song's loudest moment a sound "
                       // @"still lifts the lines: more shows quieter detail, less only the loudest. Treble lift raises the "
                       // @"highs, such as hi-hats, against the bass. Pleasures auto-hide fades the player's controls over "
                       // @"Pleasures after that many seconds without a touch while it plays (0 is off; never with VoiceOver, "
                       // @"Switch Control or Low Power Mode on); a tap brings them back. "
                       // @"Once a value is settled it becomes the default and its row goes."),
                       @"Values still being tried. Tap beat 0 turns Kawarp's tap off; the controls inset applies when the "
                       @"player next lays out. Fill height is how far down the screen the Fill background's cover reaches "
                       @"before it fades (it was 62%). "
                       // @"Each Pleasures line moves between its own band's recent loud and "
                       // @"quiet levels. Pleasures range is how far under the song's loudest moment a band can be and still "
                       @"Pleasures range, treble lift, punch and settle are for its Bands style, where each line moves between "
                       @"its own band's recent loud and quiet levels. Pleasures range is how far under the song's loudest moment a band can be and still "
                       @"move its line: more shows quieter bands, less only the loudest. Treble lift makes the highs' lines, "
                       @"such as hi-hats', bigger against the bass. Punch is the least change in loudness that takes a line "
                       @"from bottom to top: less makes every line jump more. Settle is how fast a line gets back to full "
                       @"movement after a quiet part. Pleasures auto-hide fades the player's controls over "
                       @"Pleasures after that many seconds without a touch while it plays (0 is off; never with VoiceOver, "
                       @"Switch Control or Low Power Mode on); a tap brings them back. Hide button opacity is for the eye at the "
                       @"bottom right of the player, which hides everything but the background and brings it back (0% takes it away). "
                       @"Once a value is settled it becomes the default and its row goes."),
        SGNotedSection(@"Mini player", SGRNowPlayingBarRows(),
                       @"Apple Music style moves the now playing bar in between two tabs as you scroll down. "
                       @"The device button and moving background settings apply after you restart Spotify."), nil];
    [sections addObjectsFromArray:more];
    NSString *footer = @"From the player's ⋯ menu, any background takes effect immediately. The background and opacity settings apply live; volume controls apply after you restart Spotify.";
    SGRPlayerPage *page = [[SGRPlayerPage alloc] initWithTitle:@"Player" intro:nil sections:sections footer:footer];
    weakPage = page;
    page.showcase = showcase;
    page.backgrounds = backgrounds;
    [backgrounds addTarget:page action:@selector(backgroundPicked) forControlEvents:UIControlEventValueChanged];
    return page;
}
