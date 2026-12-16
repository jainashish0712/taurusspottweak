#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRRepaint.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Redesigned/Kit/SGRBridges.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Player/NowPlayingExtras.h"
#import "Shared/Player/PlayerEvents.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SGLastTrack.h"
#import "NowPlayingBar.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <sys/sysctl.h>
#import <unistd.h>

static const CGFloat kCardRadius = 24;
static char kGlassKey, kProgressViewKey, kProgressAlphaKey;
static __weak UIVisualEffectView *sg_cardGlass;
static __weak UIView *sg_cardArtwork;
static __weak UIView *sg_cardContent;
static NSHashTable<UIView *> *sg_progressLines;
static __weak UIView *sg_miniProgressView;
static __weak UIViewController *sg_container;
static BOOL sg_docked;
static CGRect sg_dockRow;   // window coordinates
static __weak UIView *sg_dockHost;
static NSTimer *sg_progressTimer;

CGRect SGRNowPlayingCardFrameIn(UIView *host, CGFloat *radius) {
    UIVisualEffectView *glass = sg_cardGlass;
    if (!glass.superview || !glass.window || !host) return CGRectNull;
    if (radius) *radius = MIN(kCardRadius, glass.bounds.size.height / 2);
    return [host convertRect:glass.bounds fromView:glass];
}

CGRect SGRNowPlayingArtworkFrameIn(UIView *host) {
    UIView *artwork = sg_cardArtwork;
    if (!artwork.window || !host) return CGRectNull;
    return [host convertRect:artwork.bounds fromView:artwork];
}

static UIView *detectColoredCard(UIView *bar) {
    __block UIView *best = nil;
    __block CGFloat bestArea = 0;
    SGForEachView(bar, ^(UIView *v) {
        if ([v isKindOfClass:UIVisualEffectView.class] || SGKeepsColor(v) || !SGLooksLikeCard(v, v.layer.backgroundColor)) return;
        CGFloat area = v.bounds.size.width * v.bounds.size.height;
        if (area > bestArea) { bestArea = area; best = v; }
    });
    return best;
}

// Fallback when nothing is painted: the box around artwork, text and the small buttons.
static CGRect contentBounds(UIView *bar, UIView *target) {
    __block CGRect box = CGRectNull;
    SGForEachView(bar, ^(UIView *v) {
        if (v.hidden || v.alpha == 0) return;
        CGFloat width = v.bounds.size.width;
        BOOL content = ([v isKindOfClass:UIImageView.class] && width >= 20 && width <= 120)
            || [v isKindOfClass:UILabel.class]
            || ([v isKindOfClass:UIControl.class] && width <= 100);
        if (content) box = CGRectUnion(box, SGFrameIn(v, target));
    });
    return CGRectIsNull(box) ? box : CGRectInset(box, -10, -8);
}

static void roundView(UIView *view, CGFloat radius) {
    view.layer.cornerRadius = radius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
}

static CGFloat progressThickness(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    return [defaults objectForKey:SGRKeyNowPlayingProgressThickness]
        ? MIN(5, MAX(0, [defaults doubleForKey:SGRKeyNowPlayingProgressThickness])) : 2;
}

@interface SGRMiniProgressView : UIView
- (void)setProgress:(CGFloat)progress thickness:(CGFloat)thickness;
@end

@implementation SGRMiniProgressView {
    UIView *_track;
    UIView *_fill;
    CGFloat _progress;
    CGFloat _thickness;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    self.clipsToBounds = YES;
    _track = [UIView new];
    _track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.24];
    _track.clipsToBounds = YES;   // the played part shows through the line's capsule: round where it starts, cut
    _track.layer.cornerCurve = kCACornerCurveContinuous;   // straight where it ends, as the player's seek bar is
    _fill = [UIView new];
    _fill.backgroundColor = UIColor.whiteColor;
    [self addSubview:_track];
    [_track addSubview:_fill];
    return self;
}

- (void)setProgress:(CGFloat)progress thickness:(CGFloat)thickness {
    _progress = MIN(1, MAX(0, progress));
    _thickness = MIN(5, MAX(0, thickness));
    self.hidden = _thickness <= 0;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // This view is clipped to the card's rounded corners, and the line runs kLineAbove over the bottom edge, where
    // a 24 pt corner still curves in about 12 pt: at a plain 8 pt in, both ends were cut off on the slant. Each end
    // starts kLineClear inside where the corner's curve meets the line's lower edge.
    static const CGFloat kLineAbove = 3, kLineInset = 8, kLineClear = 4;
    CGFloat corner = MIN(self.layer.cornerRadius, self.bounds.size.height / 2);
    CGFloat rise = corner - kLineAbove;
    CGFloat curveIn = rise > 0 ? corner - sqrt(corner * corner - rise * rise) : 0;
    CGFloat horizontalInset = MAX(kLineInset, curveIn + kLineClear);
    CGFloat width = MAX(0, self.bounds.size.width - horizontalInset * 2);
    CGFloat lineY = self.bounds.size.height - kLineAbove - _thickness;
    _track.frame = CGRectMake(horizontalInset, lineY, width, _thickness);
    _fill.frame = CGRectMake(0, 0, width * _progress, _thickness);
    _track.layer.cornerRadius = _thickness / 2;
}
@end

static BOOL isProgressLine(UIView *view, UIView *card) {
    if (view == card || !view.superview || [view isKindOfClass:[SGRMiniProgressView class]]) return NO;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"ProgressBar"] || [name containsString:@"SeekBar"] || [view isKindOfClass:UISlider.class]) {
        return YES;
    }
    CGSize size = view.bounds.size;
    if (size.height <= 0 || size.height > 10 || size.width < MAX(200, card.bounds.size.width * 0.7)) return NO;
    CGRect frame = [view convertRect:view.bounds toView:card];
    return CGRectGetMaxY(frame) >= card.bounds.size.height - 14;
}

static void updateMiniProgress(void) {
    UIView *custom = sg_miniProgressView;
    if (!custom) return;
    BOOL transitioning = !SGIsInside(custom, sgr_nowPlayingRoot) || SGPlayerTransitionEnds() > 0;
    for (UIView *line in sg_progressLines) {
        NSNumber *originalAlpha = objc_getAssociatedObject(line, &kProgressAlphaKey);
        BOOL hideOriginal = !transitioning && SGIsInside(line, sgr_nowPlayingRoot);
        if (originalAlpha) line.alpha = hideOriginal ? 0 : originalAlpha.doubleValue;
        if ([line isKindOfClass:UIControl.class]) line.userInteractionEnabled = !hideOriginal;
    }
    custom.hidden = transitioning || progressThickness() <= 0;
    if (transitioning) return;

    SPTPlayerState *state = SGPlayerState();
    double position = state.isPaused ? state.positionAsOfTimestamp : state.position;
    CGFloat progress = state.duration > 0 ? (CGFloat)(position / state.duration) : 0;
    [(SGRMiniProgressView *)custom setProgress:progress thickness:progressThickness()];
}

static void ensureMiniProgress(UIView *card) {
    if (!sg_progressLines) sg_progressLines = [NSHashTable weakObjectsHashTable];
    UIView *root = sgr_nowPlayingRoot ?: card;
    SGForEachView(root, ^(UIView *view) {
        if (isProgressLine(view, card)) {
            if (!objc_getAssociatedObject(view, &kProgressAlphaKey)) {
                objc_setAssociatedObject(view, &kProgressAlphaKey, @(view.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            [sg_progressLines addObject:view];
        }
    });

    SGRMiniProgressView *progress = objc_getAssociatedObject(card, &kProgressViewKey);
    if (!progress) {
        progress = [[SGRMiniProgressView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(card, &kProgressViewKey, progress, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (progress.superview != card) [card addSubview:progress];
    [card bringSubviewToFront:progress];
    progress.frame = card.bounds;
    progress.layer.cornerRadius = MIN(kCardRadius, card.bounds.size.height / 2);
    sg_miniProgressView = progress;
    updateMiniProgress();
    if (!sg_progressTimer) {
        sg_progressTimer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
            updateMiniProgress();
        }];
        [NSRunLoop.mainRunLoop addTimer:sg_progressTimer forMode:NSRunLoopCommonModes];
    }
}

static void restyleCardContent(UIView *card) {
    if (!card || !SGIsInside(card, sgr_nowPlayingRoot)) return;
    sg_cardContent = card;
    SGForEachView(card, ^(UIView *v) {
        CGSize size = v.bounds.size;
        BOOL square = size.width >= 36 && size.width <= 48 && fabs(size.width - size.height) < 1;
        if (!square || v.layer.cornerRadius <= 0) return;
        CGFloat radius = SGFlag(SGRKeyNowPlayingRoundedArtwork, NO) ? MIN(9, size.width * 0.22) : size.width / 2;
        UIView *outer = v;
        for (UIView *u = v; u && u != card && CGSizeEqualToSize(u.bounds.size, size); u = u.superview) {
            roundView(u, radius);
            u.clipsToBounds = YES;
            outer = u;
        }
        sg_cardArtwork = outer;
    });
    ensureMiniProgress(card);
}


#pragma mark - docked beside the tab bar's buttons

// Minimized, the card does not shrink into the row: scaled to fit it, its text and cover came out too small to read
// (about 0.7 of their size). The row gets a pill of the mod's own, as high as the round buttons beside it, with only
// what is needed at that size: the cover, the title on one line and play/pause. It reads the track off the player and
// the cover off the card, and every tap on it is passed on to Spotify's own card or to the player.

static const CGFloat kPillHeight = 48, kPillInset = 4, kPillGap = 10, kToggleWidth = 44;

@interface SGRMiniPlayer : UIVisualEffectView
@property (nonatomic, readonly) UIImageView *cover;
@property (nonatomic, readonly) UILabel *title;
@property (nonatomic, readonly) UIView *titleClip;
@property (nonatomic, readonly) UIButton *toggle;
@property (nonatomic, readonly) UIButton *open;
@property (nonatomic) BOOL paused;
- (void)showTitle:(NSString *)title cover:(UIImage *)cover paused:(BOOL)paused;
// Starts a long title scrolling again (an animation does not outlive the app in the background or the pill being off screen).
- (void)resumeMarquee;
// What a card of another shape does its own way (SGREarlyCard).
- (void)arrange;
- (void)layoutTitle;
- (void)opened;
- (void)toggled;
@end

static void openPlayer(void);
static void togglePlayback(void);

@implementation SGRMiniPlayer {
    NSString *_marqueeKey;
}

- (instancetype)init {
    UIVisualEffect *effect = SGGlassEffect();
    if ([effect respondsToSelector:@selector(setInteractive:)]) ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, @selector(setInteractive:), YES);
    if (!(self = [super initWithEffect:effect])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    SGShapeGlass(self, kPillHeight / 2, YES);

    // Behind everything: a touch anywhere on the pill but the button opens the player, and VoiceOver finds one element.
    _open = [UIButton buttonWithType:UIButtonTypeCustom];
    [_open addTarget:self action:@selector(opened) forControlEvents:UIControlEventTouchUpInside];
    _open.accessibilityTraits = UIAccessibilityTraitButton;
    [self.contentView addSubview:_open];

    _cover = [UIImageView new];
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    _cover.clipsToBounds = YES;
    _cover.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    _cover.userInteractionEnabled = NO;
    [self.contentView addSubview:_cover];

    // The title sits in a clip: a title that fits stays put, a longer one slides to its end and back so it can be read whole.
    _titleClip = [UIView new];
    _titleClip.clipsToBounds = YES;
    _titleClip.userInteractionEnabled = NO;
    [self.contentView addSubview:_titleClip];
    _title = [UILabel new];
    _title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _title.textColor = SGRPrimary();
    _title.lineBreakMode = NSLineBreakByTruncatingTail;
    _title.numberOfLines = 1;
    _title.userInteractionEnabled = NO;
    [_titleClip addSubview:_title];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resumeMarquee) name:UIApplicationDidBecomeActiveNotification object:nil];

    _toggle = [UIButton buttonWithType:UIButtonTypeCustom];
    _toggle.tintColor = SGRPrimary();
    [_toggle addTarget:self action:@selector(toggled) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:_toggle];
    [self setPaused:YES];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self arrange];
}

- (void)arrange {
    CGRect bounds = self.bounds;
    CGFloat side = bounds.size.height - 2 * kPillInset;
    _open.frame = bounds;
    BOOL rounded = SGFlag(SGRKeyNowPlayingRoundedArtwork, NO);
    CGFloat coverX = kPillInset + (rounded ? 2 : 0);
    _cover.frame = CGRectMake(coverX, kPillInset, side, side);
    _cover.layer.cornerRadius = rounded ? MIN(9, side * 0.22) : side / 2;
    _cover.layer.cornerCurve = kCACornerCurveContinuous;
    CGFloat toggleWidth = MIN(kToggleWidth, bounds.size.width / 3);
    _toggle.frame = CGRectMake(bounds.size.width - toggleWidth - 6, 0, toggleWidth, bounds.size.height);
    CGFloat left = CGRectGetMaxX(_cover.frame) + kPillGap;
    _titleClip.frame = CGRectMake(left, 0, MAX(0, CGRectGetMinX(_toggle.frame) - kPillGap - left), bounds.size.height);
    [self layoutTitle];
}

static const CGFloat kMarqueeSpeed = 32, kMarqueePause = 1.4, kMarqueeFade = 18;

- (void)layoutTitle {
    CGFloat clip = _titleClip.bounds.size.width, height = _titleClip.bounds.size.height;
    CGFloat text = ceil([_title.text ?: @"" sizeWithAttributes:@{NSFontAttributeName: _title.font}].width);
    BOOL overflows = text > clip + 0.5 && clip > 0;
    BOOL moves = overflows && !UIAccessibilityIsReduceMotionEnabled();
    // Under Reduce Motion a long title is cut with an ellipsis instead, as before.
    CGRect frame = CGRectMake(0, 0, moves ? text : clip, height);
    NSString *key = [NSString stringWithFormat:@"%@|%.1f|%d", _title.text, clip, moves];
    if (!CGRectEqualToRect(_title.frame, frame)) _title.frame = frame;
    BOOL running = [_title.layer animationForKey:@"marquee"] != nil;
    if ([key isEqualToString:_marqueeKey] && running == moves) return;
    _marqueeKey = key;
    [_title.layer removeAnimationForKey:@"marquee"];
    // The right edge fades out while a title runs on past it.
    if (moves) {
        CAGradientLayer *mask = [CAGradientLayer layer];
        mask.frame = _titleClip.bounds;
        mask.startPoint = CGPointMake(0, 0.5);
        mask.endPoint = CGPointMake(1, 0.5);
        mask.colors = @[(id)UIColor.blackColor.CGColor, (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor];
        mask.locations = @[@0, @(MAX(0.5, 1 - kMarqueeFade / clip)), @1];
        _titleClip.layer.mask = mask;
    } else {
        _titleClip.layer.mask = nil;
    }
    if (!moves) return;
    CGFloat travel = text - clip + kMarqueeFade / 2;
    CGFloat run = travel / kMarqueeSpeed, total = 2 * kMarqueePause + 2 * run;
    CAKeyframeAnimation *slide = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
    slide.values = @[@0, @0, @(-travel), @(-travel), @0];
    slide.keyTimes = @[@0, @(kMarqueePause / total), @((kMarqueePause + run) / total), @((2 * kMarqueePause + run) / total), @1];
    slide.timingFunctions = @[
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut],
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
        [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut],
    ];
    slide.duration = total;
    slide.repeatCount = HUGE_VALF;
    slide.removedOnCompletion = NO;
    [_title.layer addAnimation:slide forKey:@"marquee"];
}

- (void)resumeMarquee {
    _marqueeKey = nil;
    [self setNeedsLayout];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)setPaused:(BOOL)paused {
    _paused = paused;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    UIImage *glyph = [UIImage systemImageNamed:paused ? @"play.fill" : @"pause.fill" withConfiguration:config];
    if (_toggle.currentImage != glyph) [_toggle setImage:glyph forState:UIControlStateNormal];
    _toggle.accessibilityLabel = paused ? @"Play" : @"Pause";
}

- (void)showTitle:(NSString *)title cover:(UIImage *)cover paused:(BOOL)paused {
    if (title.length && ![_title.text isEqualToString:title]) {
        _title.text = title;
        [self setNeedsLayout];
    }
    _open.accessibilityLabel = _title.text;
    if (_cover.image != cover) _cover.image = cover;
    if (_paused != paused) {
        // The glyph swaps in place, so the button does not jump while the track goes on.
        [UIView transitionWithView:_toggle duration:SGRReduceMotion() ? 0 : 0.15 options:UIViewAnimationOptionTransitionCrossDissolve
                        animations:^{ [self setPaused:paused]; } completion:nil];
    }
}

- (void)opened { openPlayer(); }
- (void)toggled { togglePlayback(); }
@end

static SGRMiniPlayer *sg_mini;
static void refreshMini(void);

static SGRMiniPlayer *miniPlayer(void) {
    if (!sg_mini) {
        sg_mini = [SGRMiniPlayer new];
        sg_mini.alpha = 0;
        sg_mini.userInteractionEnabled = NO;
    }
    return sg_mini;
}

// The cover the card shows, which Spotify loads a moment after a new track: read off the card on each of its layout passes.
static UIImage *cardCover(void) {
    __block UIImage *image = nil;
    SGForEachView(sg_cardArtwork, ^(UIView *v) {
        if (!image && [v isKindOfClass:UIImageView.class]) image = ((UIImageView *)v).image;
    });
    return image;
}

static UIImage *currentCover(void) {
    SPTPlayerState *state = SGPlayerState();
    NSString *artworkTrack = nil;
    UIImage *artwork = SGRNowPlayingArtwork(&artworkTrack, NULL);
    if (artwork && [artworkTrack isEqualToString:SGURIString(state.track.URI)]) return artwork;
    return cardCover();
}

static BOOL hasTrack(void) {
    return SGPlayerState().track.trackTitle.length > 0;
}

void SGRNowPlayingBarRefresh(void) {
    if (sg_cardContent && SGIsInside(sg_cardContent, sgr_nowPlayingRoot)) restyleCardContent(sg_cardContent);
    updateMiniProgress();
    [sg_mini setNeedsLayout];
    [sg_mini layoutIfNeeded];
    refreshMini();
}

BOOL SGRNowPlayingAvailable(void) {
    return hasTrack();
}

static void refreshMini(void) {
    SGRMiniPlayer *mini = sg_mini;
    if (!mini) return;
    SPTPlayerState *state = SGPlayerState();
    [mini showTitle:state.track.trackTitle cover:currentCover() paused:state.isPaused];
}

static void togglePlayback(void) {
    id<SPTPlayer> player = SGKaraokePlayer();
    if (!player) return;
    if (SGPlayerState().isPaused) [player resume:nil];
    else [player pause:nil];
}

// A tap on the pill is the card's own: Spotify's tap recognizer sits on the card or on a view around it, and is fired
// from the card outwards so the play button's own recognizer is never reached.
static void openPlayer(void) {
    UIView *stop = sg_container.viewIfLoaded;
    for (UIView *v = sgr_nowPlayingCard ?: sg_cardArtwork; v; v = v.superview) {
        if (SGRFireTapRecognizers(v)) return;
        if (v == stop) break;
    }
    SGLog(@"now playing pill: no tap recognizer found on the card to open the player with");
}

#pragma mark - a card before Spotify has one

// After a cold start Spotify puts its bar up only once its player has said what was playing, seconds after the tab bar.
// Until then a card of the mod's own stands where the bar was last seen, with the last track on it (SGLastTrack.h). What
// is tapped on it is passed on when the player and the bar are there, and the card gives way to the bar.

#define kLastCardKey @"spotifyglass.redesign.nowPlayingBar.lastCard"
static const CFTimeInterval kEarlyCap = 10;

@interface SGREarlyCard : SGRMiniPlayer
@property (nonatomic, readonly) UILabel *artist;
@property (nonatomic) CGRect place, coverPlace;   // on the tab bar; on the card
@property (nonatomic) BOOL wantsOpen, wantsPlay;
@end

static __weak UIView *sg_tabBar;
static SGREarlyCard *sg_early;
static NSTimer *sg_awaitTimer;
static CFTimeInterval sg_awaitFrom;
static double sg_loadedAt, sg_tabBarAt, sg_stateAt;   // seconds after the process started

@implementation SGREarlyCard

- (instancetype)init {
    if (!(self = [super init])) return nil;
    // Spotify's two lines on the card, 13 pt each.
    self.title.font = [UIFont boldSystemFontOfSize:13];
    _artist = [UILabel new];
    _artist.font = [UIFont systemFontOfSize:13];
    _artist.textColor = SGRSecondary();
    _artist.userInteractionEnabled = NO;
    [self.contentView addSubview:_artist];
    return self;
}

- (void)arrange {
    CGSize size = self.bounds.size;
    CGRect cover = self.coverPlace;
    self.open.frame = self.bounds;
    self.cover.frame = cover;
    BOOL rounded = SGFlag(SGRKeyNowPlayingRoundedArtwork, NO);
    roundView(self.cover, rounded ? MIN(9, cover.size.width * 0.22) : cover.size.width / 2);
    self.toggle.frame = CGRectMake(size.width - kToggleWidth - 6, 0, kToggleWidth, size.height);
    CGFloat left = CGRectGetMaxX(cover) + 8, width = MAX(0, CGRectGetMinX(self.toggle.frame) - kPillGap - left);
    CGFloat title = ceil(self.title.font.lineHeight), artist = _artist.text.length ? ceil(_artist.font.lineHeight) : 0;
    CGFloat top = (size.height - title - artist) / 2;
    self.titleClip.frame = CGRectMake(left, top, width, title);
    _artist.frame = CGRectMake(left, top + title, width, artist);
    [self layoutTitle];
}

- (void)opened { self.wantsOpen = YES; }

- (void)toggled {
    if (hasTrack() && SGKaraokePlayer()) {
        [super toggled];
        return;
    }
    self.wantsPlay = !self.wantsPlay;
    self.paused = !self.wantsPlay;
}
@end

// A phone that started the app ahead of its first use (iOS does) makes this long; the gaps between the times still tell.
static double sinceLaunch(void) {
    struct kinfo_proc info;
    size_t size = sizeof(info);
    int name[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    if (sysctl(name, 4, &info, &size, NULL, 0) != 0) return 0;
    struct timeval start = info.kp_proc.p_starttime;
    return NSDate.date.timeIntervalSince1970 - start.tv_sec - start.tv_usec / 1e6;
}

// Spotify's bar is up: a track on it, and nothing hiding it on the way to the window.
static BOOL cardShown(void) {
    UIView *glass = sg_cardGlass;
    UIWindow *window = glass.window;
    if (!window || !sg_cardContent.window || !hasTrack()) return NO;
    for (UIView *v = sg_cardContent; v; v = v.superview) if (v.hidden || v.alpha < 0.01) return NO;
    return CGRectContainsRect(window.bounds, [window convertRect:glass.bounds fromView:glass]);
}

static NSData *smallCover(UIImage *image) {
    CGFloat scale = 120 / MAX(1, MIN(image.size.width, image.size.height));
    CGSize size = CGSizeMake(image.size.width * scale, image.size.height * scale);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer JPEGDataWithCompressionQuality:0.85 actions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
}

// What the next launch's card needs, kept while the bar stands where it belongs: not minimized, not under the player.
static void rememberCard(void) {
    UIView *bar = sg_tabBar, *glass = sg_cardGlass, *artwork = sg_cardArtwork;
    if (!bar.window || sg_docked || SGPlayerTransitionEnds() > 0 || !cardShown()) return;
    // A page that hides the tab bar slides it off the screen.
    if (CGRectGetMaxY([bar convertRect:bar.bounds toView:nil]) > bar.window.bounds.size.height + 1) return;
    CGFloat side = glass.bounds.size.height - 16;
    CGRect cover = artwork.window ? [glass convertRect:artwork.bounds fromView:artwork] : CGRectMake(8, 8, side, side);
    NSMutableDictionary *card = [@{
        @"card": NSStringFromCGRect([bar convertRect:glass.bounds fromView:glass]),
        @"cover": NSStringFromCGRect(cover),
        @"width": @(bar.bounds.size.width),
    } mutableCopy];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *last = [defaults dictionaryForKey:kLastCardKey];
    NSString *uri = SGURIString(SGPlayerState().track.URI);
    UIImage *image = currentCover();
    if (uri && [last[@"uri"] isEqual:uri]) {
        card[@"uri"] = uri;
        card[@"image"] = last[@"image"];
    } else if (uri && image) {
        card[@"image"] = smallCover(image);
        if (card[@"image"]) card[@"uri"] = uri;
    }
    if (![card isEqualToDictionary:last]) [defaults setObject:card forKey:kLastCardKey];
}

static SGREarlyCard *earlyCard(UIView *tabBar) {
    NSDictionary *last = [NSUserDefaults.standardUserDefaults dictionaryForKey:kLastCardKey];
    SGShownTrack *track = SGShownTrackNow();
    if (!last || !track.title.length || fabs([last[@"width"] doubleValue] - tabBar.bounds.size.width) > 0.5) return nil;
    SGREarlyCard *card = [SGREarlyCard new];
    card.place = CGRectFromString(last[@"card"]);
    card.coverPlace = CGRectFromString(last[@"cover"]);
    if (card.place.size.width < 100 || card.place.size.height < 30) return nil;
    SGShapeGlass(card, MIN(kCardRadius, card.place.size.height / 2), NO);
    card.artist.text = track.artist;
    BOOL kept = last[@"image"] && [last[@"uri"] isEqual:track.uri];
    [card showTitle:track.title cover:kept ? [UIImage imageWithData:last[@"image"]] : nil paused:YES];
    if (track.artist.length) card.open.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", track.title, track.artist];
    __weak SGREarlyCard *weakCard = card;
    if (!kept) SGShownTrackArtwork(track, ^(UIImage *image) { weakCard.cover.image = image; });
    return card;
}

// Kept where the bar will stand: the tab bar moves while the launch settles, and with the Offline message under it.
static void placeEarlyCard(void) {
    UIView *page = sg_early.superview, *tabBar = sg_tabBar;
    if (!page || !tabBar.window) return;
    CGRect frame = [page convertRect:sg_early.place fromView:tabBar];
    if (!CGRectEqualToRect(sg_early.frame, frame)) sg_early.frame = frame;
    if (page.subviews.lastObject != sg_early) [page bringSubviewToFront:sg_early];
}

static void awaitBar(void) {
    placeEarlyCard();
    id<SPTPlayer> player = SGKaraokePlayer();
    if (sg_early.wantsPlay && player && hasTrack()) {
        sg_early.wantsPlay = NO;
        SGLog(@"launch: Play was tapped before there was a player, passed on now");
        if (SGPlayerState().isPaused) [player resume:nil];
    }
    BOOL shown = cardShown();
    if (!shown && !sg_docked && CACurrentMediaTime() - sg_awaitFrom < kEarlyCap) return;
    [sg_awaitTimer invalidate];
    sg_awaitTimer = nil;
    SGREarlyCard *early = sg_early;
    sg_early = nil;
    SGLog(@"launch: tweak %.2f s after the process started, tab bar %.2f, player %.2f, bar %@, the mod's card %@", sg_loadedAt, sg_tabBarAt,
          sg_stateAt, shown ? [NSString stringWithFormat:@"%.2f", sinceLaunch()] : @"not seen", early ? @"stood in" : @"not needed or nothing kept");
    if (!early) return;
    if (early.wantsOpen && shown) openPlayer();
    early.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.2 animations:^{ early.alpha = 0; } completion:^(BOOL finished) { [early removeFromSuperview]; }];
}

void SGRNowPlayingBarAwait(UIView *tabBar, UIView *page) {
    sg_tabBar = tabBar;
    static BOOL started;
    if (!started) {
        started = YES;
        sg_tabBarAt = sinceLaunch();
        sg_awaitFrom = CACurrentMediaTime();
        sg_awaitTimer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) { awaitBar(); }];
        [NSRunLoop.mainRunLoop addTimer:sg_awaitTimer forMode:NSRunLoopCommonModes];
    }
    // Tried on every pass of the wait: the first ones can come before the tab bar has its width.
    if (page && sg_awaitTimer && !sg_early && !cardShown()) {
        sg_early = earlyCard(tabBar);
        if (sg_early) [page addSubview:sg_early];
    }
    placeEarlyCard();
}

@interface SGRMiniPlayerWatcher : NSObject <SGPlayerStateObserver>
@end

static NSUInteger sg_miniRefreshGeneration, sg_miniTrackGeneration;
static NSString *sg_miniTrackURI;

@implementation SGRMiniPlayerWatcher
- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (!sg_stateAt) sg_stateAt = sinceLaunch();
    NSUInteger refreshGeneration = ++sg_miniRefreshGeneration;
    NSString *trackURI = SGURIString(state.track.URI);
    BOOL trackChanged = ![trackURI isEqualToString:sg_miniTrackURI];
    if (trackChanged) {
        sg_miniTrackURI = [trackURI copy];
        sg_miniTrackGeneration++;
    }
    NSUInteger generation = sg_miniTrackGeneration;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (refreshGeneration != sg_miniRefreshGeneration) return;
        // The queue ended with the bar minimized: the pill has nothing left to show, so the whole bar comes back.
        if (!hasTrack() && SGRTabBarMinimized()) SGRSetTabBarMinimized(NO, YES);
        refreshMini();
    });
    if (!trackChanged) return;
    // A new track's cover reaches the card a little after the state does.
    for (NSNumber *delay in @[@0.3, @1, @2.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (generation == sg_miniTrackGeneration) refreshMini();
            if (generation == sg_miniTrackGeneration && delay.doubleValue > 2) rememberCard();
        });
    }
}
@end

static SGRMiniPlayerWatcher *sg_miniWatcher;
static id sg_artworkObserver;

static void applyDock(BOOL animated) {
    UIView *view = sg_container.viewIfLoaded;
    UIView *host = sg_dockHost;
    UIVisualEffectView *glass = sg_cardGlass;
    if (!view || !host || !host.window || glass.superview != view) return;

    // Nothing is playing (or the player has not reported): there is no pill, and the card stays as Spotify has it.
    BOOL docked = sg_docked && hasTrack();
    SGRMiniPlayer *mini = miniPlayer();
    if (mini.superview != host) [host addSubview:mini];
    refreshMini();

    CGRect card = [host convertRect:glass.bounds fromView:glass];
    CGRect row = [host convertRect:sg_dockRow fromView:nil];
    // The pill is as high as the buttons beside it, and keeps their middle.
    CGRect pill = CGRectMake(row.origin.x, CGRectGetMidY(row) - kPillHeight / 2, row.size.width, kPillHeight);
    CGRect target = docked ? pill : card;
    CGFloat pillAlpha = docked ? 1 : 0, cardAlpha = docked ? 0 : 1;

    BOOL settled = CGRectEqualToRect(mini.frame, target) && mini.alpha == pillAlpha && view.alpha == cardAlpha;
    mini.userInteractionEnabled = docked;
    view.userInteractionEnabled = !docked;
    if (settled) return;

    // Out of sight, the pill waits on the card, so it comes out of it on the way down and goes back into it on the way up.
    if (mini.alpha < 0.01 && docked) {
        [mini resumeMarquee];
        [UIView performWithoutAnimation:^{
            mini.frame = card;
            [mini layoutIfNeeded];
        }];
    }
    void (^apply)(void) = ^{
        mini.frame = target;
        [mini layoutIfNeeded];
        mini.alpha = pillAlpha;
        view.alpha = cardAlpha;
    };
    if (!animated) {
        [UIView performWithoutAnimation:apply];
        return;
    }
    // A spring with no bounce: nothing was thrown, and it starts from wherever the pill is now if it is turned around.
    [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:1 initialSpringVelocity:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:apply completion:nil];
}

void SGRDockNowPlayingCard(BOOL docked, CGRect row, UIView *host, BOOL animated) {
    sg_docked = docked;
    if (docked) sg_dockRow = row;
    if (host) sg_dockHost = host;
    applyDock(animated && !UIAccessibilityIsReduceMotionEnabled());
}

static void styleNowPlayingBar(UIViewController *container) {
    UIViewController *barVC = container.childViewControllers.firstObject;
    UIView *bar = barVC.viewIfLoaded ?: container.view;
    sgr_nowPlayingRoot = bar;
    sg_container = container;

    UIView *card = sgr_nowPlayingCard;
    if (!card || !SGIsInside(card, bar)) card = sgr_nowPlayingCard = detectColoredCard(bar);

    container.view.layer.backgroundColor = NULL;
    SGStripBackgrounds(bar);

    CGRect frame = card ? SGFrameIn(card, container.view) : contentBounds(bar, container.view);
    if (CGRectIsNull(frame)) return;
    frame.size.height = MIN(frame.size.height, 80);
    if (frame.size.height < 30 || frame.size.width < 100) return;

    CGFloat radius = MIN(kCardRadius, frame.size.height / 2);
    if (card) {
        roundView(card, radius);
    }
    restyleCardContent(card ?: bar);

    UIVisualEffectView *glass = SGGlassFor(container.view, &kGlassKey);
    if (glass.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) glass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    sg_cardGlass = glass;
    glass.frame = frame;
    SGShapeGlass(glass, radius, NO);
    // A new track can change the card's size and brings its cover; the pill follows them.
    if (sg_docked) applyDock(NO);
    else refreshMini();

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGLog(@"now playing card %@ at %@ (bar %@, container %@)", card.class, NSStringFromCGRect(frame),
              NSStringFromCGRect(bar.frame), NSStringFromCGRect(container.view.bounds));
    });
}

%hook _TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController
- (void)viewDidLayoutSubviews {
    %orig;
    styleNowPlayingBar((UIViewController *)self);
}
%end

%hook _TtC18NowPlaying_BarImpl27NowPlayingBarViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIViewController *parent = ((UIViewController *)self).parentViewController;
    if ([NSStringFromClass(parent.class) containsString:@"NowPlayingBarContainer"]) styleNowPlayingBar(parent);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    sg_loadedAt = sinceLaunch();
    [NSNotificationCenter.defaultCenter addObserverForName:SGPlayerTransitionNotification
                                                       object:nil
                                                       queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification *note) {
        updateMiniProgress();
    }];
    sg_miniWatcher = [SGRMiniPlayerWatcher new];
    SGAddPlayerStateObserver(sg_miniWatcher);
    sg_artworkObserver = [NSNotificationCenter.defaultCenter addObserverForName:SGRNowPlayingArtworkDidChangeNotification
                                                                          object:nil
                                                                           queue:NSOperationQueue.mainQueue
                                                                      usingBlock:^(NSNotification *note) {
        NSString *trackURI = SGURIString(SGPlayerState().track.URI);
        if ([note.userInfo[@"trackURI"] isEqualToString:trackURI]) refreshMini();
    }];
    SGRequireClasses(@[
        @"_TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController",
        @"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController",
    ]);
}
