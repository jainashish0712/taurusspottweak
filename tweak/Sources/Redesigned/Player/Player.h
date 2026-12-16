#import <UIKit/UIKit.h>

@class SGRArtworkField;
@class SGModSection;

// The field behind the player.
#define SGRKeyPlayerBackground @"spotifyglass.redesign.player.background"
#define SGRKeyPlayerAnimatedFallback @"spotifyglass.redesign.player.animatedFallback"
typedef NS_ENUM(NSInteger, SGRPlayerBackgroundKind) {
    SGRPlayerBackgroundStill,
    SGRPlayerBackgroundColours,
    SGRPlayerBackgroundFluid,
    SGRPlayerBackgroundAnimated,
    SGRPlayerBackgroundVisualiser,
    SGRPlayerBackgroundFill,
    SGRPlayerBackgroundKawarp,
    SGRPlayerBackgroundPleasures,   // PlayerPleasures.m
};
SGRPlayerBackgroundKind SGRPlayerBackground(void);
SGRPlayerBackgroundKind SGRPlayerAnimatedFallback(void);
// What the player draws while no clip shows: the chosen background, or Animated's fallback. A song's Canvas or
// moving cover plays over any of them (PlayerMotion.x), so the draw side asks this plus SGRPlayerMotionShowing().
SGRPlayerBackgroundKind SGRPlayerBaseBackground(void);
NSArray<NSString *> *SGRPlayerBackgroundNames(void);

#define SGRKeyPlayerBackdropOpacity @"spotifyglass.redesign.player.backdropOpacity"
#define SGRKeyPlayerFillOpacity @"spotifyglass.redesign.player.fillOpacity"
#define SGRKeyPlayerFluidOpacity @"spotifyglass.redesign.player.fluidOpacity"
#define SGRKeyPlayerCanvasBlurOpacity @"spotifyglass.redesign.player.canvasBlurOpacity"
#define SGRKeyPlayerLyricsBlurOpacity @"spotifyglass.redesign.player.lyricsBlurOpacity"
#define SGRKeyPlayerVisualiserBlurOpacity @"spotifyglass.redesign.player.visualiserBlurOpacity"
#define SGRKeyKawarpSpeed @"spotifyglass.redesign.kawarp.speed"
#define SGRKeyKawarpWarp @"spotifyglass.redesign.kawarp.intensity"
#define SGRKeyKawarpIntensity @"spotifyglass.redesign.kawarp.intensity"
#define SGRKeyKawarpBlur @"spotifyglass.redesign.kawarp.blur"
#define SGRKeyKawarpTransition @"spotifyglass.redesign.kawarp.transition"
#define SGRKeyKawarpSaturation @"spotifyglass.redesign.kawarp.saturation"
#define SGRKeyKawarpTint @"spotifyglass.redesign.kawarp.tint"
#define SGRKeyKawarpTintColor @"spotifyglass.redesign.kawarp.tintColor"
#define SGRKeyKawarpDither @"spotifyglass.redesign.kawarp.dither"
#define SGRKeyKawarpScale @"spotifyglass.redesign.kawarp.scale"
#define SGRKeyKawarpAudioReactive @"spotifyglass.redesign.kawarp.audioReactive"
#define SGRKeyKawarpCoverHidden @"spotifyglass.redesign.kawarp.coverHidden"
// Kawarp's frame rate, an index into SGRKawarpFrameRates(): 30, 60 or 120 (120 needs highfpslib in the build), 120
// unset. The warp moves faster the higher it is, 60 being the Speed slider's own pace.
#define SGRKeyKawarpFrameRate @"spotifyglass.redesign.kawarp.frameRate"
NSArray<NSString *> *SGRKawarpFrameRates(void);
// The Pleasures background (PlayerPleasures.m): 120 frames a second instead of 60 (with highfpslib in the build;
// on until switched off),
// and its glow and speed in percent.
#define SGRKeyPleasuresSmooth @"spotifyglass.redesign.pleasures.smooth"
#define SGRKeyPleasuresGlow @"spotifyglass.redesign.pleasures.glow"
#define SGRKeyPleasuresSpeed @"spotifyglass.redesign.pleasures.speed"
// How Pleasures draws since 2026-12-16: 0 Original (unset), the owner's script as it is, every line all of the sound a
// moment later; 1 Bands, each line a band of the sound. Glow, Speed and Rotation are for both, Thickness and Tuning's
// range, treble lift, punch and settle for Bands only.
#define SGRKeyPleasuresStyle @"spotifyglass.redesign.pleasures.style"
// The way the Pleasures lines lie, in degrees clockwise from level (-180 ... 180, 30 unset): 0 is the album cover's
// (level, the newest at the bottom), 30 the script's tilt, 90 upright, 180 upside down. Its line count is
// SGRKeyTunePleasuresLines, now a Pleasures setting (8 ... 60, 18 unset). (Since 2026-12-11: 16 lines in Bands, the
// bass band at the front, the bottom at 0; 25 in Original, the newest there.)
#define SGRKeyPleasuresRotation @"spotifyglass.redesign.pleasures.rotation"
// How wide the Pleasures lines are against the script's, in percent (100 ... 400, 200 unset). Since 2026-12-11 there
// are always 16 lines, one a band, so this took the Lines slider's place. For the Bands style only (2026-12-16).
#define SGRKeyPleasuresThickness @"spotifyglass.redesign.pleasures.thickness"
// Player -> Tuning (PlayerSettings.m): values still being tried on the phone. Each goes back to a constant once the
// owner settles on it. Kawarp's tap beat in percent (0 off), Pleasures' line count (since 2026-12-09 a Pleasures
// setting, Lines, on the same key; parked 2026-12-11, 16 lines always), the playback row's extra side
// inset in points, the fullscreen hold in ms, and the stems' Core ML engine (0 Neural Engine + GPU, 1 GPU only; read
// by name in SCNetSeparator.swift, next time stems turn on).
#define SGRKeyTuneTapBeat @"spotifyglass.tuning.tapBeat"
// #define SGRKeyTunePleasuresLines @"spotifyglass.tuning.pleasuresLines"   // moved to Player -> Pleasures -> Lines (key kept)
// Parked 2026-12-11: 16 lines always, one a band (PlayerPleasures.m). Kept defined for the parked rows that name it.
#define SGRKeyTunePleasuresLines @"spotifyglass.tuning.pleasuresLines"
#define SGRKeyTuneControlsInset @"spotifyglass.tuning.controlsInset"
#define SGRKeyTuneFullscreenHold @"spotifyglass.tuning.fullscreenHold"
#define SGRKeyTuneStemsEngine @"spotifyglass.tuning.stemsEngine"
#define SGRKeyTuneFillHeight @"spotifyglass.tuning.fillHeight"   // % of the screen the Fill cover reaches
// Pleasures (PlayerPleasures.m): dB from the song's loudest point to the floor (30 ... 70, 50 unset), and the highs'
// lift in tenths of a dB an octave above 1 kHz (0 ... 60, 30 unset).
#define SGRKeyTunePleasuresRange @"spotifyglass.tuning.pleasuresRange"
#define SGRKeyTunePleasuresLift @"spotifyglass.tuning.pleasuresLift"
// Since 2026-12-15 each Pleasures line moves between its own band's recent loud and quiet levels (the two above then
// set how big a line may get): Punch is the least dB between them (6 ... 24, 12 unset; less makes a line jump more),
// Settle how fast the quiet level rises after a quiet part, in tenths of a dB a second (10 ... 100, 30 unset).
#define SGRKeyTunePleasuresPunch @"spotifyglass.tuning.pleasuresPunch"
#define SGRKeyTunePleasuresSettle @"spotifyglass.tuning.pleasuresSettle"
// Seconds without a touch before the player's controls fade over Pleasures (PlayerGestures.x); 0 is off, 5 unset.
#define SGRKeyTuneAutoHide @"spotifyglass.tuning.autoHide"
// Fades the controls over Pleasures once that long has passed without a touch, or brings them back when it no longer
// may (a pause, the lyrics, a Canvas, another background, the player closing). Main thread; cheap enough for layout.
void SGRPlayerAutoHideUpdate(void);
// The faint eye at the right of the player's bottom row: a press hides the player's controls, the next brings them back
// (PlayerGestures.x). Its opacity in percent, 20 unset; 0 takes it away.
#define SGRKeyTuneHideButton @"spotifyglass.tuning.hideButton"
// Puts it where `footerRow` is now (the footer's view; nil for the last one given) and shows it if it may show.
void SGRPlayerPlaceHideButton(UIView *footerRow);
extern NSNotificationName const SGRPlayerBlurOpacityDidChangeNotification;
void SGRPlayerApplyBackgroundToField(SGRArtworkField *field, SGRPlayerBackgroundKind kind);

#define SGRKeyPlayerMotion @"spotifyglass.redesign.player.movingBackground"
#pragma mark - the ⋯ menu (PlayerMenu.x)

void SGRPlayerMenuWatchMoreButton(UIView *button);

// The field behind the player, nil until the player has laid out once (PlayerField.x).
SGRArtworkField *SGRPlayerField(void);
void SGRPlayerHoldField(void);

#pragma mark - the cover (PlayerArtwork.x)

// The sideways list of covers behind the player, nil until one has laid out.
UIView *SGRPlayerCoverList(void);
CGRect SGRPlayerCoverFrameIn(UIView *host);
CGRect SGRPlayerArtworkAreaIn(UIView *host);
void SGRPlayerSetCoverHidden(BOOL hidden);
CGFloat SGRPlayerCoverScale(void);
BOOL SGRPlayerCoverShouldBeShown(void);
// The 1.5 s hold's fullscreen (PlayerGestures.x): fades everything beside the background again, or brings it back
// when it has ended. Called as the background is laid out, which Spotify does on every scroll frame.
void SGRPlayerFullscreenApply(void);
void SGRPlayerUpdateCoverVisibility(BOOL animated);
void SGRPlayerScaleEveryCover(BOOL animated);

#pragma mark - the lyrics in the player (PlayerLyrics.x)

// Allow the lyrics screen to rotate into its two-column landscape layout.
#define SGRKeyLandscapeLyrics @"spotifyglass.redesign.landscapeLyrics"
void SGRPlayerLyricsOrientationChanged(void);
void SGRPlayerForceLandscapeLyrics(void);

// Whether the playing track has lyrics the player can show.
BOOL SGRPlayerLyricsAvailable(void);
// Whether the player is showing them.
BOOL SGRPlayerLyricsOpen(void);
// Shows them, or puts the cover back; does nothing when there are none to show.
void SGRPlayerToggleLyrics(void);
void SGRPlayerLyricsChanged(void);
#define SGRKeyLyricsAutoHide @"spotifyglass.redesign.lyrics.autoHide"
#define SGRKeyLyricsLandscapeAutoHide @"spotifyglass.redesign.lyrics.landscapeAutoHide"
#define SGRKeyPlayerAllowAutoLock @"spotifyglass.redesign.player.allowAutoLock"
#define SGRKeyPlayerVolumeMatchSlider @"spotifyglass.redesign.player.volume.matchSlider"
#define SGRKeyPlayerKaraokeButton @"spotifyglass.redesign.player.karaokeButton"
#define SGRKeyPlayerTranslateButton @"spotifyglass.redesign.player.translateButton"

// The system volume slider below the player controls.
#define SGRKeyPlayerVolume @"spotifyglass.redesign.player.volume"
#define SGRKeyHidePlayerVolume @"spotifyglass.redesign.player.hideVolume"
#define SGRKeyHidePlayerVolumeThumb @"spotifyglass.redesign.player.hideVolumeThumb"
BOOL SGRPlayerVolumeOn(void);
BOOL SGRPlayerPlaceVolume(UIView *stack, UIView *controls, UIView *row, CGFloat margin);
// PlayerLyrics.x: whether the lyrics fade holds the given bottom-stack view; while it does,
// the lyrics own that view's alpha and the player's own layout passes leave it be.
BOOL SGRLyricsFadedView(UIView *view);

// The cover's color may tint the player's controls.
#define SGRKeyPlayerFollowsCover @"spotifyglass.redesign.player.followsCover"
BOOL SGRPlayerFollowsCover(void);
void SGRPlayerSetCoverAccent(UIColor *cover);
void SGRPlayerPaintCover(UIView *stack);

// Landscape lyrics take over the player when enabled.
#define SGRKeyLyricsLandscape @"spotifyglass.redesign.lyrics.landscape"
void SGRPlayerShowLandscape(BOOL show);

void SGRPlayerMotionLyricsChanged(void);
BOOL SGRPlayerMotionLyricsBlurEnabled(void);
void SGRPlayerMotionSetLyricsBlurEnabled(BOOL enabled);
void SGRPlayerMotionFieldLaidOut(void);
void SGRPlayerMotionCoverLaidOut(void);
BOOL SGRPlayerMotionShowing(void);
UIView *SGRPlayerMotionPreview(void (^arrived)(void));
CGFloat SGRPlayerClipDim(CGFloat luminance, BOOL contrast, BOOL lyrics);

BOOL SGRPlayerVisualiserShowing(void);
void SGRPlayerVisualiserUpdate(void);
UIView *SGRPlayerVisualiserPreview(void);

BOOL SGRPlayerKawarpShowing(void);
void SGRPlayerKawarpUpdate(void);
UIView *SGRPlayerKawarpPreview(void);
// A finger down on the player at `point` in `view`: Kawarp plays a beat (speeds up, zooms in, swells).
void SGRPlayerKawarpTap(UIView *view, CGPoint point);

BOOL SGRPlayerPleasuresShowing(void);
void SGRPlayerPleasuresUpdate(void);
UIView *SGRPlayerPleasuresPreview(void);
// The spectrum's reader on Spotify's output, counted: on while any background that reads it moves (PlayerVisualiser.m).
void SGRPlayerSpectrumNeeded(BOOL need);

void SGRPlayerMenuSetBackground(SGRPlayerBackgroundKind kind);

void SGRPlayerVanish(UIView *view);

UIViewController *SGRPlayerSettingsPage(NSArray<SGModSection *> *more);
