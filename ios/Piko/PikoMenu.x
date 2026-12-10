// Piko's entries in a post's share menu, as on Android: X's share button hands its post's view model
// here, then X builds the menu with T1ShareMenuActionItemProvider, whose "additional" items get
// Piko's entries for that post.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

#ifdef PIKO_DEV
static void PMLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void PMLog(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *path = [docs URLByAppendingPathComponent:@"piko-menu.log"].path;
    @synchronized (NSFileManager.class) {
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) [NSData.data writeToFile:path atomically:NO];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        [h seekToEndOfFile];
        [h writeData:[[NSString stringWithFormat:@"%@ %@\n", NSDate.date, line] dataUsingEncoding:NSUTF8StringEncoding]];
        [h closeFile];
    }
}
void PikoMenuLog(NSString *line) {
    PMLog(@"%@", line);
}
#else
#define PMLog(...) do { } while (0)
void PikoMenuLog(NSString *line) {
}
#endif

@interface TFNActionItem : NSObject
+ (instancetype)actionItemWithTitle:(NSString *)title imageName:(NSString *)imageName action:(void (^)(void))action;
@property (copy, nonatomic) NSString *title;
@end

@interface PMShareSheetActionItem : NSObject
- (instancetype)initWithTitle:(NSString *)title image:(UIImage *)image action:(void (^)(void))action;
@end

/// The post whose share button was pressed, while X builds its menu (main thread only).
static id gPMViewModel;
static id gPMAccount;
static CFAbsoluteTime gPMAt;
static int gPMBuilding;  // the builders call each other: Piko's items are added once

static id PMValue(id obj, NSString *key) {
    @try {
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

@implementation PikoPost
@end

/// "@name" as X shows it (with bidi isolates) → "name".
static NSString *PMCleanHandle(NSString *h) {
    if (![h isKindOfClass:NSString.class]) return nil;
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < h.length; i++) {
        unichar c = [h characterAtIndex:i];
        if ((c >= 0x200E && c <= 0x200F) || (c >= 0x202A && c <= 0x202E) || (c >= 0x2066 && c <= 0x2069) || c == '@' || c == ' ') continue;
        [out appendFormat:@"%C", c];
    }
    return out.length ? out : nil;
}

PikoPost *PikoPostFromViewModel(id vm) {
    if (!vm) return nil;
    id shown = PMValue(vm, @"representedStatus") ?: vm;  // a repost's own post
    PikoPost *p = [PikoPost new];
    p.statusID = [PMValue(shown, @"statusID") longLongValue];
    p.authorID = [PMValue(shown, @"fromUserID") longLongValue];
    p.handle = PMCleanHandle(PMValue(shown, @"fromUserName"));
    p.text = PMValue(shown, @"text");
    p.viewModel = shown;
    long long quoted = [PMValue(shown, @"quotedStatusID") longLongValue];
    if (!quoted) quoted = [PMValue(PMValue(shown, @"quotedStatus"), @"statusID") longLongValue];
    p.quotedID = quoted;
    return p.statusID ? p : nil;
}

/// A post from X's status object handed to the share sheet (its classes differ by screen).
static PikoPost *PMPostFromStatus(id status) {
    if (!status) return nil;
    long long wrappedID = 0;
    if ([NSStringFromClass([status class]) isEqualToString:@"ShareSheetStatus"]) {
        // Swift ivars: id (Int64), urlString (String), twitterStatus (the post object)
        Ivar idIvar = class_getInstanceVariable([status class], "id");
        Ivar st = class_getInstanceVariable([status class], "twitterStatus");
        if (idIvar) wrappedID = *(long long *)((char *)(__bridge void *)status + ivar_getOffset(idIvar));
        id inner = st ? object_getIvar(status, st) : nil;
        PMLog(@"ShareSheetStatus id %lld twitterStatus %@", wrappedID, inner ? NSStringFromClass([inner class]) : @"nil");
        status = inner;
        if (!status) return nil;
    }
    id shown = PMValue(status, @"representedStatus") ?: status;
    PikoPost *p = [PikoPost new];
    p.statusID = [PMValue(shown, @"statusID") longLongValue] ?: wrappedID;
    p.authorID = [PMValue(shown, @"fromUserID") longLongValue];
    p.handle = PMCleanHandle(PMValue(shown, @"fromUserName") ?: PMValue(shown, @"fromUserScreenName") ?: PMValue(PMValue(shown, @"fromUser"), @"username") ?: PMValue(PMValue(shown, @"fromUser"), @"screenName"));
    p.text = PMValue(shown, @"text");
    p.quotedID = [PMValue(shown, @"quotedStatusID") longLongValue];
    p.viewModel = shown;
    PMLog(@"share sheet status %@: %lld @%@ quoted %lld", NSStringFromClass([status class]), p.statusID, p.handle, p.quotedID);
    return p.statusID ? p : nil;
}

/// Piko's entries as items of X's share sheet strip.
static NSArray *PMSheetItems(id status, id account) {
    PikoPost *post = nil;
    id vm = gPMViewModel;
    if (vm && CFAbsoluteTimeGetCurrent() - gPMAt < 3.0) post = PikoPostFromViewModel(vm);
    gPMViewModel = nil;
    PikoPost *fromStatus = PMPostFromStatus(status);
    if (!post || (fromStatus && fromStatus.statusID != post.statusID && fromStatus.statusID != 0)) post = fromStatus ?: post;
    if (!post) return nil;
    post.account = account ?: gPMAccount;
    NSArray *out = PikoPostMenuItems(post);  // X turns custom TFNActionItems into strip tiles
    PMLog(@"share sheet: +%lu Piko items for %lld @%@", (unsigned long)out.count, post.statusID, post.handle);
    return out;
}

static NSArray *PMWithPiko(NSArray *items) {
    id vm = gPMViewModel;
    if (!vm || CFAbsoluteTimeGetCurrent() - gPMAt > 3.0) return items;
    gPMViewModel = nil;
    PikoPost *post = PikoPostFromViewModel(vm);
    post.account = gPMAccount;
    NSArray *extra = post ? PikoPostMenuItems(post) : nil;
    PMLog(@"share menu: %lu X items, post %lld @%@, +%lu Piko", (unsigned long)[items count], post.statusID, post.handle, (unsigned long)extra.count);
    if (!extra.count) return items;
    return [items isKindOfClass:NSArray.class] ? [items arrayByAddingObjectsFromArray:extra] : extra;
}

@interface TTAStatusInlineShareButton : UIView
@property (readonly, nonatomic) id viewModel;
@property (readonly, nonatomic) id account;
@end

%group PostMenu
// The share button's own control fires first; its post is kept for the menu X builds next.
%hook TFNAnimatableButton
- (void)sendAction:(SEL)action to:(id)target forEvent:(UIEvent *)event {
    UIView *v = ((UIView *)self).superview;
    for (int i = 0; v && i < 3; v = v.superview, i++) {
        if ([v isKindOfClass:objc_getClass("TTAStatusInlineShareButton")]) {
            gPMViewModel = ((TTAStatusInlineShareButton *)v).viewModel;
            gPMAccount = ((TTAStatusInlineShareButton *)v).account;
            gPMAt = CFAbsoluteTimeGetCurrent();
            break;
        }
    }
    %orig;
}
%end

%hook T1ShareSheetBuilder
+ (id)buildShareSheetWithCustomActions:(NSArray *)custom inAppActions:(id)inApp offPlatformActions:(id)off account:(id)account link:(id)link shareable:(id)shareable status:(id)status previewProvider:(id)provider actionItems:(id)items useAlternateBackgroundColor:(BOOL)alt didDismissBlock:(id)block {
    NSArray *extra = gPMBuilding ? nil : PMSheetItems(status, account);
    if (extra.count) custom = [custom isKindOfClass:NSArray.class] ? [custom arrayByAddingObjectsFromArray:extra] : extra;
    gPMBuilding++;
    id sheet = %orig(custom, inApp, off, account, link, shareable, status, provider, items, alt, block);
    gPMBuilding--;
    return sheet;
}

+ (id)buildShareSheetWithCustomActions:(NSArray *)custom inAppActions:(id)inApp offPlatformActions:(id)off account:(id)account link:(id)link shareable:(id)shareable status:(id)status useAlternateBackgroundColor:(BOOL)alt didDismissBlock:(id)block {
    NSArray *extra = gPMBuilding ? nil : PMSheetItems(status, account);
    if (extra.count) custom = [custom isKindOfClass:NSArray.class] ? [custom arrayByAddingObjectsFromArray:extra] : extra;
    gPMBuilding++;
    id sheet = %orig(custom, inApp, off, account, link, shareable, status, alt, block);
    gPMBuilding--;
    return sheet;
}
%end

%hook T1ShareMenuActionItemProvider
+ (id)shareMenuActionItemsWithTweetActionItemDetailsProvider:(id)a shareViaDMActionItemDetailsProvider:(id)b shareViaActionItemDetailsProvider:(id)c additionalActionItems:(NSArray *)items presentingViewController:(id)vc sourceView:(id)view account:(id)account scribeContext:(id)context completion:(id)completion {
    return %orig(a, b, c, PMWithPiko(items), vc, view, account, context, completion);
}

+ (id)shareMenuActionItemsWithTweetActionItemDetailsProvider:(id)a shareViaDMActionItemDetailsProvider:(id)b shareViaActionItemDetailsProvider:(id)c additionalActionItems:(NSArray *)items presentingViewController:(id)vc popoverSourceInfo:(id)info account:(id)account scribeContext:(id)context completion:(id)completion {
    return %orig(a, b, c, PMWithPiko(items), vc, info, account, context, completion);
}
%end
%end

%ctor {
    if (objc_getClass("T1ShareMenuActionItemProvider") && objc_getClass("TFNAnimatableButton") && objc_getClass("T1ShareSheetBuilder")) %init(PostMenu);
}
