#import <UIKit/UIKit.h>

// The reverb as knobs, after FabFilter Pro-R: Space as the big dial with its time in the middle, Decay rate, Stereo
// width and Mix (with Lock Mix) beside it, Brightness, Character and Distance below, then the Decay Rate EQ and
// Post EQ display (SGDSPReverbEQView). Pushed from the
// Reverb card of Audio effects; every knob reads and writes the same keys as the card's sliders.
UIViewController *SGDSPReverbPanel(void);
