// For the Mac build only (build.sh puts shim/ ahead of tweak/Sources): the one thing SGDSPLiveprog.m takes from
// the tweak's Core, without its UIKit.
#import <Foundation/Foundation.h>

void SGLogMessage(NSString *message);
#define SGLog(fmt, ...) SGLogMessage([NSString stringWithFormat:(fmt), ##__VA_ARGS__])
