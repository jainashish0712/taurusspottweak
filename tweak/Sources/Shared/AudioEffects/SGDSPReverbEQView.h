#import <UIKit/UIKit.h>

// The reverb panel's EQ display, after Pro-R's: the Decay Rate EQ as a blue curve (how long each frequency rings,
// 25 ... 400 % of the decay, 100 % across the middle) and the Post EQ as a yellow one (dB on the wet sound), over
// 20 Hz ... 20 kHz. One of the two is edited at a time (`editingPost`):
//   double-tap   a new band there (a shelf, or for the Post EQ a cut, at either end), at most six
//   drag a dot   its frequency and value
//   pinch        the chosen band's Q
//   hold a dot   its shape, on/off, delete
// Every change is stored straight away (SGDSPSetReverbBands), which applies it. VoiceOver adjusts each band.
@interface SGDSPReverbEQView : UIView
@property (nonatomic) BOOL editingPost;
@property (nonatomic, readonly) UIPanGestureRecognizer *pan;     // for a scroll view to wait on; begins on a dot only
@property (nonatomic, copy) void (^changed)(NSString *summary);  // the chosen band in words, or a hint without one
- (void)reload;   // the stored bands again
- (void)addBand;  // a bell in the middle, for whoever cannot double-tap
@end
