#import "Core/SGCore.h"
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
    return YES;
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

#pragma mark - fullscreen

// Hold kFullscreenHold on the player's open space and everything but the background goes, a fullscreen of its own;
// the same hold brings it all back, and so does closing the player. Every view beside the background's line of
// superviews is faded out (so it takes no touches either) and faded again whenever the player or the background
// is laid out, which catches a cell Spotify brings back or sets visible again. Not from a control, the cover (its
// sides hold for 2x speed) or the lyrics (a hold there explains a line).
static const CFTimeInterval kFullscreenHold = 1.5;
static BOOL sg_fullscreen;
static __weak UIView *sg_fullscreenHost;
static NSHashTable<UIView *> *sg_faded;
static char kSGRFullscreenHoldKey, kFadedAlphaKey;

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
                if (sibling != v && ![host isDescendantOfView:sibling]) [fading addObject:sibling];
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
        edgePan.cancelsTouchesInView = NO;
        [host addGestureRecognizer:edgePan];
        objc_setAssociatedObject(host, &kSGRStemsEdgeGestureKey, edgePan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (!objc_getAssociatedObject(host, &kSGRAudioEffectsEdgeGestureKey)) {
        // Right swipe strictly from the left physical bezel/edge of the screen
        UIScreenEdgePanGestureRecognizer *leftEdgePan = [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(sgr_handleAudioEffectsEdgePan:)];
        leftEdgePan.edges = UIRectEdgeLeft;
        leftEdgePan.delegate = [SGRStemsEdgeGestureDelegate sharedDelegate];
        leftEdgePan.cancelsTouchesInView = NO;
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

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    setFullscreen(NO, NO);
}

%new
- (void)sgr_fullscreenHeld:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    SGPlayFeedback(SGFeedbackGrab);
    setFullscreen(!sg_fullscreen, YES);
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
