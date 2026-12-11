#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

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

/// The share button the open share sheet came from (nil when not from a post's action bar).
@class UIView;
FOUNDATION_EXPORT UIView *PikoPostMenuSourceView(void);

/// Android's native downloader on a post (share menu "Download"): videos and GIFs through NeoFreeBird's quality
/// sheet, photos at their original size into Photos. NO when the post has no media.
FOUNDATION_EXPORT BOOL PikoDownloadPost(id viewModel);

/// Dev builds: a line in Documents/piko-menu.log (nothing in releases).
FOUNDATION_EXPORT void PikoMenuLog(NSString *line);

/// A short note at the bottom of the screen, as Android's toast.
FOUNDATION_EXPORT void PikoToast(NSString *text);
/// A toast with an action at its end (Undo), shown a little longer.
FOUNDATION_EXPORT void PikoToastAction(NSString *text, NSString *action, void (^handler)(void));

/// Piko's share sheet items (PikoPostMenuItems): their SF Symbol and action, for Piko's own sheet.
NSString *PikoPostMenuItemSymbol(id item);
void (^PikoPostMenuItemAction(id item))(void);
/// Android's share menu as a bottom sheet (PikoShareSheet.m): rows of @{title, image, action}.
UIViewController *PikoShareSheetMake(NSString *title, NSArray<NSDictionary *> *rows, UIColor *background, void (^onDismiss)(void));
