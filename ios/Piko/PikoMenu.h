#import <Foundation/Foundation.h>

/// The post a menu is for (X's status view model, read once).
@interface PikoPost : NSObject
@property (nonatomic) long long statusID;
@property (nonatomic) long long authorID;
@property (nonatomic, copy) NSString *handle;
@property (nonatomic, copy) NSString *text;
@property (nonatomic) long long quotedID;
@property (nonatomic, strong) id viewModel;
@property (nonatomic, strong) id account;
@end

FOUNDATION_EXPORT PikoPost *PikoPostFromViewModel(id viewModel);

/// Piko's entries for a post's menu (TFNActionItems), as the settings ask for.
FOUNDATION_EXPORT NSArray *PikoPostMenuItems(PikoPost *post);

/// Dev builds: a line in Documents/piko-menu.log (nothing in releases).
FOUNDATION_EXPORT void PikoMenuLog(NSString *line);

/// A short note at the bottom of the screen, as Android's toast.
FOUNDATION_EXPORT void PikoToast(NSString *text);
/// A toast with an action at its end (Undo), shown a little longer.
FOUNDATION_EXPORT void PikoToastAction(NSString *text, NSString *action, void (^handler)(void));
