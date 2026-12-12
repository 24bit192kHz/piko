#import <UIKit/UIKit.h>

/// Android's Feature flags page (FeatureFlagsFragment): X's feature switches the user turns on or off, kept as
/// misc_feature_flags ("name:true,name:false,", the Android format) and applied by PikoSwitches.x.
FOUNDATION_EXPORT UIViewController *PikoFeatureFlagsEditor(void);
FOUNDATION_EXPORT void PikoFeatureFlagsImport(UIViewController *from);
FOUNDATION_EXPORT void PikoFeatureFlagsExport(UIViewController *from, UIView *source);
FOUNDATION_EXPORT void PikoFeatureFlagsReset(UIViewController *from);
/// Re-reads misc_feature_flags (PikoSwitches.x).
FOUNDATION_EXPORT void PikoFeatureFlagsReload(void);
