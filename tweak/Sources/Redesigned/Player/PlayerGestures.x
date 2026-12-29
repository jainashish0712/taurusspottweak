#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Gestures/Gestures.h"
#import "Shared/Haptics/Haptics.h"
#import "Settings/SGPageStyle.h"
#import "Player.h"
#import "SGStemsViewController.h"
#import "Shared/AudioEffects/AudioEffectsPage.h"
#import <objc/runtime.h>
#import <UIKit/UIGestureRecognizerSubclass.h>

// Watches fingers come down on the player and never recognises, so every gesture under it carries on as before.
@interface SGRTouchWatcher : UIGestureRecognizer
@property (nonatomic, copy) void (^touched)(UIView *view, CGPoint point);
@end

@implementation SGRTouchWatcher
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) {
        if (self.touched && self.view) self.touched(self.view, [touch locationInView:self.view]);
    }
    self.state = UIGestureRecognizerStateFailed;
}
@end

// Watches fingers on the player from the first down to the last up, a control's included (no delegate keeps them
// out): it never recognises, and no other gesture can make it stop watching, so it sees every lift.
@interface SGRFingerWatcher : UIGestureRecognizer
@property (nonatomic, copy) void (^changed)(BOOL down);
@end

@implementation SGRFingerWatcher {
    NSUInteger _down;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    BOOL was = _down > 0;
    _down += touches.count;
    if (!was && self.changed) self.changed(YES);
}

- (void)lift:(NSSet<UITouch *> *)touches {
    _down = touches.count < _down ? _down - touches.count : 0;
    if (_down) return;
    self.state = UIGestureRecognizerStateFailed;
    if (self.changed) self.changed(NO);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self lift:touches];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self lift:touches];
}

- (void)reset {
    [super reset];
    if (!_down) return;   // cut off mid-touch (its view went away): the fingers count as lifted
    _down = 0;
    if (self.changed) self.changed(NO);
}

- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}
@end


@interface SGRStemsEdgeGestureDelegate : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)sharedDelegate;
@end

@interface SGRAudioEffectsNavController : UINavigationController
@end

@implementation SGRAudioEffectsNavController
- (void)sgr_dismiss {
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

@implementation SGRStemsEdgeGestureDelegate
+ (instancetype)sharedDelegate {
    static SGRStemsEdgeGestureDelegate *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [SGRStemsEdgeGestureDelegate new]; });
    return inst;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if ([gestureRecognizer isKindOfClass:UIScreenEdgePanGestureRecognizer.class]) {
        return [otherGestureRecognizer isKindOfClass:SGRTouchWatcher.class] ||
               [otherGestureRecognizer isKindOfClass:SGRFingerWatcher.class];
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if (![gestureRecognizer isKindOfClass:UIScreenEdgePanGestureRecognizer.class]) return NO;
    if ([otherGestureRecognizer isKindOfClass:UIScreenEdgePanGestureRecognizer.class]) return NO;
    return [otherGestureRecognizer isKindOfClass:UIPanGestureRecognizer.class] ||
           [otherGestureRecognizer isKindOfClass:UISwipeGestureRecognizer.class];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    UIView *v = touch.view;
    while (v) {
        if ([v isKindOfClass:UIControl.class] || [v isKindOfClass:UISlider.class]) {
            return NO;
        }
        v = v.superview;
    }
    return YES;
}
@end

static char kSGRStemsEdgeGestureKey;
static char kSGRAudioEffectsEdgeGestureKey;
static char kSGRKawarpTapKey;
static char kSGRAutoHideTouchKey;

#pragma mark - fullscreen

// Hold kFullscreenHold on the player's open space and everything but the background goes, a fullscreen of its own;
// the same hold brings it all back, and so does closing the player. Every view beside the background's line of
// superviews is faded out (so it takes no touches either) and faded again whenever the player or the background
// is laid out, which catches a cell Spotify brings back or sets visible again. Not from a control, the cover (its
// sides hold for 2x speed) or the lyrics (a hold there explains a line). Over Pleasures it also comes by itself after
// a while without a touch (auto-hide, below), and over any background from the bottom row's eye (the hide button, below).
static const CFTimeInterval kFullscreenHold = 1.5;
static BOOL sg_fullscreen;
static __weak UIView *sg_fullscreenHost;
static NSHashTable<UIView *> *sg_faded;
static char kSGRFullscreenHoldKey, kFadedAlphaKey;
static __weak SGRGlyphButton *sg_hideButton;   // the bottom row's eye (below): it stays, to bring the rest back

@interface SGRFullscreenHoldDelegate : NSObject <UIGestureRecognizerDelegate>
@end

@implementation SGRFullscreenHoldDelegate
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    Class lyrics = NSClassFromString(@"SGRKaraokeView");
    for (UIView *v = touch.view; v; v = v.superview) {
        if ([v isKindOfClass:UIControl.class] || (lyrics && [v isKindOfClass:lyrics])) return NO;
        if ([NSStringFromClass(v.class) containsString:@"CoverArtTilt"]) return NO;
    }
    return YES;
}
@end

void SGRPlayerFullscreenApply(void) {
    if (!sg_faded) sg_faded = [NSHashTable weakObjectsHashTable];
    UIView *host = sg_fullscreenHost, *keep = (UIView *)SGRPlayerField();
    NSMutableSet<UIView *> *fading = [NSMutableSet set];
    if (sg_fullscreen && host.window && keep.window == host.window) {
        // Up from the background to the player's view: what sits beside each step goes. The player's view and what
        // holds it never do, or the hold that brings everything back could not be reached.
        for (UIView *v = keep; v.superview && v != host; v = v.superview) {
            for (UIView *sibling in v.superview.subviews) {
                // if (sibling != v && ![host isDescendantOfView:sibling]) [fading addObject:sibling];
                if (sibling != v && sibling != sg_hideButton && ![host isDescendantOfView:sibling]) [fading addObject:sibling];
            }
        }
    }
    for (UIView *v in sg_faded.allObjects) {
        if ([fading containsObject:v]) continue;
        NSNumber *alpha = objc_getAssociatedObject(v, &kFadedAlphaKey);
        if (alpha) v.alpha = alpha.doubleValue;
        objc_setAssociatedObject(v, &kFadedAlphaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [sg_faded removeObject:v];
    }
    for (UIView *v in fading) {
        if (!objc_getAssociatedObject(v, &kFadedAlphaKey)) {
            objc_setAssociatedObject(v, &kFadedAlphaKey, @(v.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (v.alpha != 0) v.alpha = 0;
        [sg_faded addObject:v];
    }
    SGRPlayerPlaceHideButton(nil);
}

static void setFullscreen(BOOL on, BOOL animated) {
    if (sg_fullscreen == on) return;
    sg_fullscreen = on;
    if (!animated) {
        SGRPlayerFullscreenApply();
        return;
    }
    [UIView animateWithDuration:0.35 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ SGRPlayerFullscreenApply(); } completion:nil];
}

#pragma mark - auto-hide

// Over Pleasures the same fullscreen comes by itself once Player -> Tuning's wait (5 s unset, 0 off) has passed since
// the last finger left the player (never while one is on it, a scrub's included), and the next finger down ends it;
// that touch presses nothing, since faded controls take no touches. Only while the player is open (not opening or
// closing), Pleasures is what shows (no Canvas or moving cover over it) and it plays, with the lyrics closed, nothing
// presented over the player and VoiceOver off (it cannot reach faded controls); when any of that changes the controls
// come back, and the wait starts over once it holds again. A hold that starts on auto-hidden controls only brings them
// back; otherwise the hold works as it did, and its fullscreen ends only by another hold (or the hide button). Switch Control is out as
// VoiceOver is, and Low Power Mode too: Pleasures stands still then, so there is nothing to watch.
static NSTimer *sg_autoHideTimer;
static BOOL sg_autoHidden;              // the fullscreen is auto-hide's, so a touch ends it
static BOOL sg_autoHideWasAllowed;      // at the last look, so a wait starts over when it becomes allowed
static BOOL sg_playerShown;             // between the player's viewDidAppear and viewDidDisappear
static BOOL sg_fingersDown;             // a finger on the player (SGRFingerWatcher)
// static CFTimeInterval sg_autoShownAt;   // when a touch last ended auto-hide's fullscreen
static BOOL sg_shownByTouch;            // the fingers on the player now brought auto-hidden controls back
static __weak UIViewController *sg_player;

static NSTimeInterval autoHideWait(void) {
    return MIN(15, MAX(0, SGInt(SGRKeyTuneAutoHide, 5)));
}

// Whether a sheet, an alert or a page is over the player. The stems and audio effects sheets are presented from the
// window's topmost controller, which need not be the player (it may be a child of the one that presented it), so
// presentedViewController alone can miss them: walk to the top the way they do, and see whether the player is in it.
static BOOL somethingOverPlayer(UIViewController *player) {
    UIViewController *top = player.viewIfLoaded.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    UIView *view = top.viewIfLoaded;
    return !view || ![player.viewIfLoaded isDescendantOfView:view];
}

// static BOOL autoHideAllowed(void) {
//     UIViewController *player = sg_player;
//     return autoHideWait() > 0 && sg_playerShown && player.viewIfLoaded.window && !player.presentedViewController
//         && UIApplication.sharedApplication.applicationState == UIApplicationStateActive
//         && !UIAccessibilityIsVoiceOverRunning() && !SGRPlayerIsTransitioning()
//         && SGRPlayerPleasuresShowing() && !SGRPlayerMotionShowing() && !SGRPlayerLyricsOpen()
//         && !SGPlayerState().isPaused;
// }
static BOOL autoHideAllowed(void) {
    UIViewController *player = sg_player;
    return autoHideWait() > 0 && sg_playerShown && player.viewIfLoaded.window && !player.presentedViewController
        && !somethingOverPlayer(player)
        && UIApplication.sharedApplication.applicationState == UIApplicationStateActive
        && !UIAccessibilityIsVoiceOverRunning() && !UIAccessibilityIsSwitchControlRunning()
        && !NSProcessInfo.processInfo.lowPowerModeEnabled && !SGRPlayerIsTransitioning()
        && SGRPlayerPleasuresShowing() && !SGRPlayerMotionShowing() && !SGRPlayerLyricsOpen()
        && !SGPlayerState().isPaused;
}

static void armAutoHide(void);

// The wait is over: fade, if it was allowed at the last look as well as now (so a change no update saw, a sheet
// going away, still gets a whole wait); otherwise look again after another.
static void autoHideFired(void) {
    sg_autoHideTimer = nil;
    BOOL allowed = autoHideAllowed(), hide = allowed && sg_autoHideWasAllowed && !sg_fullscreen;
    sg_autoHideWasAllowed = allowed;
    if (!hide) {
        armAutoHide();
        return;
    }
    sg_autoHidden = YES;
    setFullscreen(YES, YES);
}

// A whole wait from now, while the player is open, not already fullscreen and no finger is on it (the last one up
// arms it again).
static void armAutoHide(void) {
    [sg_autoHideTimer invalidate];
    sg_autoHideTimer = nil;
    NSTimeInterval wait = autoHideWait();
    if (wait <= 0 || sg_fullscreen || !sg_playerShown || sg_fingersDown) return;
    sg_autoHideTimer = [NSTimer timerWithTimeInterval:wait repeats:NO block:^(NSTimer *timer) { autoHideFired(); }];
    [NSRunLoop.mainRunLoop addTimer:sg_autoHideTimer forMode:NSRunLoopCommonModes];
}

static void stopAutoHide(void) {
    [sg_autoHideTimer invalidate];
    sg_autoHideTimer = nil;
    sg_autoHidden = sg_autoHideWasAllowed = NO;
}

// The first finger down on the player (on a control or not) ends auto-hide's fullscreen and stops the wait; the last
// one up starts a whole wait.
static void fingersChanged(BOOL down) {
    sg_fingersDown = down;
    if (!down) sg_shownByTouch = NO;
    if (down && sg_autoHidden) {
        sg_autoHidden = NO;
        // sg_autoShownAt = CACurrentMediaTime();
        sg_shownByTouch = YES;
        setFullscreen(NO, YES);
    }
    sg_autoHideWasAllowed = autoHideAllowed();
    armAutoHide();
}

void SGRPlayerAutoHideUpdate(void) {
    SGRPlayerPlaceHideButton(nil);   // the lyrics opening or closing comes through here
    BOOL allowed = autoHideAllowed();
    if (sg_autoHidden && !allowed) {
        sg_autoHidden = NO;
        setFullscreen(NO, YES);
    }
    if (allowed != sg_autoHideWasAllowed || (!sg_autoHideTimer && !sg_fullscreen)) {
        sg_autoHideWasAllowed = allowed;
        armAutoHide();
    }
}

// The hold's fullscreen on or off, for the hold and the button.
static void toggleFullscreen(void) {
    SGPlayFeedback(SGFeedbackGrab);
    sg_autoHidden = NO;
    setFullscreen(!sg_fullscreen, YES);
    sg_autoHideWasAllowed = autoHideAllowed();
    armAutoHide();   // a whole wait once the controls are back; nothing while the fullscreen lasts
}

#pragma mark - the hide button

// The hold's fullscreen on a button, a faint eye in the player's own view at the right of the footer's row, past the
// queue. It stays there through the fullscreen. Not while the lyrics are open: they would go with the rest.
static const CGFloat kHideButtonFromEdge = 26, kHideButtonGlyphSize = 18;
static __weak UIView *sg_footerRow;
static BOOL sg_pressShowed;   // the press on the button brought auto-hidden controls back (fingersChanged), so it hides nothing

void SGRPlayerPlaceHideButton(UIView *footerRow) {
    if (footerRow) sg_footerRow = footerRow;
    UIView *host = sg_fullscreenHost, *row = sg_footerRow;
    if (!host.window || ![row isDescendantOfView:host]) return;
    SGRGlyphButton *button = sg_hideButton;
    if (button.superview != host) {
        [button removeFromSuperview];
        button = [SGRGlyphButton buttonWithSymbol:@"eye.slash" pointSize:kHideButtonGlyphSize title:@"Hide controls"];
        button.alpha = 0;
        button.glyph.tintColor = SGRPrimary();
        button.onTap = ^{
            if (!sg_pressShowed) toggleFullscreen();
            sg_pressShowed = NO;
        };
        // The finger reaches the player's watcher before the button, so this already knows.
        [button addAction:[UIAction actionWithHandler:^(UIAction *action) { sg_pressShowed = sg_shownByTouch; }] forControlEvents:UIControlEventTouchDown];
        [host addSubview:button];
        sg_hideButton = button;
    }
    CGPoint at = [row convertPoint:CGPointMake(CGRectGetMaxX(row.bounds) - kHideButtonFromEdge, CGRectGetMidY(row.bounds)) toView:host];
    // Not with an animation around this (the player opening): it would fly in from where it was made.
    if (!CGPointEqualToPoint(button.center, at)) [UIView performWithoutAnimation:^{ button.center = at; }];
    NSString *symbol = sg_fullscreen ? @"eye" : @"eye.slash";
    if (![button.glyph.symbol isEqualToString:symbol]) {
        [button.glyph setSymbol:symbol animated:YES];
        button.accessibilityLabel = button.largeContentTitle = sg_fullscreen ? @"Show controls" : @"Hide controls";
        button.largeContentImage = button.glyph.image;
    }
    CGFloat alpha = SGRPlayerLyricsOpen() ? 0 : MIN(100, MAX(0, SGInt(SGRKeyTuneHideButton, 20))) / 100.0;
    if (alpha > 0 && host.subviews.lastObject != button) [host bringSubviewToFront:button];
    if (fabs(button.alpha - alpha) > 0.001) SGRAnimate(SGRMotionFade, ^{ button.alpha = alpha; }, nil);
}

%hook _TtC19NowPlaying_ViewImpl24NowPlayingViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;

    if (!objc_getAssociatedObject(host, &kSGRStemsEdgeGestureKey)) {
        // Left swipe strictly from the right physical bezel/edge of the screen
        UIScreenEdgePanGestureRecognizer *edgePan = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(sgr_handleStemsEdgePan:)];
        edgePan.edges = UIRectEdgeRight;
        edgePan.delegate = [SGRStemsEdgeGestureDelegate sharedDelegate];
        edgePan.cancelsTouchesInView = YES;
        [host addGestureRecognizer:edgePan];
        objc_setAssociatedObject(host, &kSGRStemsEdgeGestureKey, edgePan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!objc_getAssociatedObject(host, &kSGRAudioEffectsEdgeGestureKey)) {
        // Right swipe strictly from the left physical bezel/edge of the screen
        UIScreenEdgePanGestureRecognizer *leftEdgePan = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(sgr_handleAudioEffectsEdgePan:)];
        leftEdgePan.edges = UIRectEdgeLeft;
        leftEdgePan.delegate = [SGRStemsEdgeGestureDelegate sharedDelegate];
        leftEdgePan.cancelsTouchesInView = YES;
        [host addGestureRecognizer:leftEdgePan];
        objc_setAssociatedObject(host, &kSGRAudioEffectsEdgeGestureKey, leftEdgePan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!objc_getAssociatedObject(host, &kSGRKawarpTapKey)) {
        // A finger down anywhere but on a control plays Kawarp a beat (PlayerVisualiser.m); it does nothing else.
        SGRTouchWatcher *watcher = [SGRTouchWatcher new];
        watcher.touched = ^(UIView *view, CGPoint point) { SGRPlayerKawarpTap(view, point); };
        watcher.delegate = [SGRStemsEdgeGestureDelegate sharedDelegate];
        watcher.cancelsTouchesInView = NO;
        watcher.delaysTouchesBegan = NO;
        watcher.delaysTouchesEnded = NO;
        [host addGestureRecognizer:watcher];
        objc_setAssociatedObject(host, &kSGRKawarpTapKey, watcher, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!objc_getAssociatedObject(host, &kSGRAutoHideTouchKey)) {
        // Fingers on the player hold auto-hide's wait, and the first one down ends its fullscreen.
        SGRFingerWatcher *watcher = [SGRFingerWatcher new];
        watcher.changed = ^(BOOL down) { fingersChanged(down); };
        watcher.cancelsTouchesInView = NO;
        watcher.delaysTouchesBegan = NO;
        watcher.delaysTouchesEnded = NO;
        [host addGestureRecognizer:watcher];
        objc_setAssociatedObject(host, &kSGRAutoHideTouchKey, watcher, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    sg_player = (UIViewController *)self;
    sg_fullscreenHost = host;
    UILongPressGestureRecognizer *hold = objc_getAssociatedObject(host, &kSGRFullscreenHoldKey);
    if (!hold) {
        static SGRFullscreenHoldDelegate *holdDelegate;
        if (!holdDelegate) holdDelegate = [SGRFullscreenHoldDelegate new];
        hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(sgr_fullscreenHeld:)];
        hold.delegate = holdDelegate;
        hold.cancelsTouchesInView = NO;
        [host addGestureRecognizer:hold];
        objc_setAssociatedObject(host, &kSGRFullscreenHoldKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Player -> Tuning -> Fullscreen hold, read at every layout so a new value holds the next time the player opens.
    NSTimeInterval wait = MAX(0.5, SGInt(SGRKeyTuneFullscreenHold, (NSInteger)lround(kFullscreenHold * 1000)) / 1000.0);
    if (hold.minimumPressDuration != wait) hold.minimumPressDuration = wait;
    if (sg_fullscreen) SGRPlayerFullscreenApply();
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    sg_playerShown = YES;
    SGRPlayerAutoHideUpdate();
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    sg_playerShown = NO;
    stopAutoHide();
    setFullscreen(NO, NO);
}

%new
- (void)sgr_fullscreenHeld:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    // SGPlayFeedback(SGFeedbackGrab);
    // setFullscreen(!sg_fullscreen, YES);
    // The finger that began this hold brought auto-hidden controls back (fingersChanged): the hold leaves them shown,
    // with no tick. Told by that touch itself, not by the time since: a new hold just after, or a stalled main thread,
    // fooled the time.
    // if (CACurrentMediaTime() - sg_autoShownAt < hold.minimumPressDuration + 0.25) return;
    if (sg_shownByTouch) return;
    toggleFullscreen();
}

%new
- (void)sgr_handleStemsEdgePan:(UIScreenEdgePanGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        if (((UIViewController *)self).presentedViewController) return;
        SGPlayFeedback(SGFeedbackGrab);
        [SGStemsViewController presentFromCurrentPlayer];
    }
}

%new
- (void)sgr_handleAudioEffectsEdgePan:(UIScreenEdgePanGestureRecognizer *)recognizer {
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        if (((UIViewController *)self).presentedViewController) return;
        SGPlayFeedback(SGFeedbackGrab);
        UIViewController *topVC = SGTopController() ?: (UIViewController *)self;
        if (!topVC) return;

        UIViewController *page = SGDSPSettingsPage();
        if (!page) return;

        SGRAudioEffectsNavController *nav = [[SGRAudioEffectsNavController alloc] initWithRootViewController:page];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        nav.navigationBar.tintColor = UIColor.whiteColor;
        if (@available(iOS 15.0, *)) {
            UISheetPresentationController *sheet = nav.sheetPresentationController;
            if (sheet) {
                sheet.detents = @[
                    UISheetPresentationControllerDetent.mediumDetent,
                    UISheetPresentationControllerDetent.largeDetent
                ];
                sheet.prefersGrabberVisible = YES;
                sheet.preferredCornerRadius = 24.0;
            }
        }

        page.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:nav action:@selector(sgr_dismiss)];
        [topVC presentViewController:nav animated:YES completion:nil];
    }
}
%end

%hook _TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView
- (void)handleTap {
    if (SGRPlayerKawarpShowing()) {
        BOOL hidden = !SGFlag(SGRKeyKawarpCoverHidden, NO);
        SGSetEnabled(SGRKeyKawarpCoverHidden, hidden);
        SGRPlayerUpdateCoverVisibility(YES);
        return;
    }
    if (SGFlag(SGKeyGestures, NO)) return;
    %orig;
}
%end

%hook _TtC35NowPlaying_ContentLayerPlatformImpl24AccessibleCollectionView
- (void)layoutSubviews {
    %orig;
    SGGestureAttach((UIView *)self);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[
        @"_TtC35NowPlaying_ContentLayerPlatformImpl24AccessibleCollectionView",
        @"_TtC35CreativeWorkCommons_CoverArtTiltKit16CoverArtTiltView",
        @"_TtC19NowPlaying_ViewImpl24NowPlayingViewController",
    ]);
}
