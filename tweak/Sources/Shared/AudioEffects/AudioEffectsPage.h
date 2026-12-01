#import <UIKit/UIKit.h>
#import "AudioEffects.h"

UIViewController *SGDSPSettingsPage(void);
// What the Mod Settings row reads out: Off, On, or how many effects are on.
NSString *SGDSPSummary(void);

// The pages the effects' rows push (AudioEffectsLibraryPage.m).
UIViewController *SGDSPLibraryPage(SGDSPFileKind kind);
UIViewController *SGDSPGraphicEqPage(void);
// The effects' presets, built in and the user's (AudioEffectsPresetsPage.m), and what their row reads out.
UIViewController *SGDSPPresetsPage(void);
NSString *SGDSPPresetsSummary(void);
// The user's reverb presets (AudioEffectsPresetsPage.m), and what the Reverb card's row reads out.
UIViewController *SGDSPReverbPresetsPage(void);
NSString *SGDSPReverbPresetsSummary(void);
// The choice of a file effect's library, "None" when there is none.
NSString *SGDSPChosenFile(SGDSPFileKind kind);

@interface SGDSPSliderCell : UITableViewCell
- (void)showSlider:(NSString *)title key:(NSString *)key unit:(NSString *)unit tag:(NSInteger)tag;
@end
