// The Lyrics page's "Kinetic" animation: one word at a time, as large as it fits, springing up in faux 3D (a stack of
// darker copies behind it, tilted back), the next word waiting blurred below and the words just sung shrinking away
// above. SGRKaraokeView hands it the lines and its clock on every frame instead of laying out its own lines.
#import <UIKit/UIKit.h>
#import "Shared/Lyrics/Lyrics.h"

@interface SGRKineticView : UIView
// The song's lines and the moment, in ms, to show; called on every frame. Lines with no timing are not for it.
- (void)showLines:(NSArray<SGKaraokeLine *> *)lines at:(double)ms;
@end
