#import <Foundation/Foundation.h>

/// This build's version (the package's control Version).
FOUNDATION_EXPORT NSString *PikoUpdatesCurrentVersion(void);
/// The settings button: ask GitHub now, also offering a skipped or put-off version.
FOUNDATION_EXPORT void PikoUpdatesCheckNow(void);
FOUNDATION_EXPORT void PikoOpenChangelogs(void);
