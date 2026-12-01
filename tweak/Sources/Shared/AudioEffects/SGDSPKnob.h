#import <UIKit/UIKit.h>

// A rotary knob over 270°, the reverb panel's (SGDSPReverbPanel.m). A drag up or right turns it up, the whole
// range over about 200 pt; a double tap goes back to `defaultValue`. Sends UIControlEventValueChanged on each
// step it lands on. VoiceOver adjusts it a twentieth of the range at a time.
@interface SGDSPKnob : UIControl
@property (nonatomic) double minimumValue, maximumValue, step, defaultValue;
@property (nonatomic) double value;                          // clamped and snapped to `step`
@property (nonatomic, copy) NSString *(^valueText)(double);  // what VoiceOver reads
@property (nonatomic) BOOL logarithmic;                     // even steps in ratio, not difference (min > 0)
@property (nonatomic) CGFloat pointerStart;                  // where the pointer starts, a share of the radius: 0.25
@property (nonatomic, readonly) UIPanGestureRecognizer *pan; // for a scroll view to wait on
@end
