// Login tokens (IMPORT_LOGIN_TOKEN / EXPORT_LOGIN_TOKEN): an account's session as JSON and back.
#import <UIKit/UIKit.h>

/// Android's export screen: the warning, the account, then Copy to clipboard / Save to file.
FOUNDATION_EXPORT void PikoLoginTokenExport(UIViewController *from, UIView *source);
/// Android's import dialog: from text, from a file, or the page about the feature.
FOUNDATION_EXPORT void PikoLoginTokenImport(UIViewController *from, UIView *source);
