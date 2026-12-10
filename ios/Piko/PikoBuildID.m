// Dev builds only: the build's id (make PIKO_BUILD_ID=…) at launch in Documents/piko-menu.log, so a
// device test can tell which build it runs.
#ifdef PIKO_DEV
#ifndef PIKO_BUILD_ID
#define PIKO_BUILD_ID "unknown"
#endif
#import <Foundation/Foundation.h>
#import "PikoMenu.h"

__attribute__((constructor)) static void PikoProbeInit(void) {
    PikoMenuLog([NSString stringWithFormat:@"build %s", PIKO_BUILD_ID]);
}
#endif
