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
        [h writeData:[[NSString stringWithFormat:@"%@ %@\n", NSDate.date, line] dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES] ?: NSData.data];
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

/// The post of the last share sheet, for the link X makes afterwards (copy, share via).
static PikoPost *gPMSharedPost;
static CFAbsoluteTime gPMSharedAt;

/// Legacy share links (Android Urls.hookShareSheetLink): a link to the shared post names its
/// author, https://<host>/<author>/status/<id>, whatever X put there (X's links read /i/status
/// or another name). Only the shared post's own link changes; the host is left to the sharing
/// domain setting.
static NSString *PMLegacyText(NSString *s) {
    PikoPost *post = gPMSharedPost;
    if (!s.length || !post.handle.length || CFAbsoluteTimeGetCurrent() - gPMSharedAt > 600) return nil;
    NSString *pattern = [NSString stringWithFormat:@"(https?://[^/\\s]+/)[^/\\s]+(/status/%lld)(?![0-9])", post.statusID];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
    NSString *out = [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length)
                                            withTemplate:[NSString stringWithFormat:@"$1%@$2", [NSRegularExpression escapedTemplateForString:post.handle]]];
    if ([out isEqualToString:s]) return nil;
    PMLog(@"share link %@ -> %@", s, out);
    return out;
}

static id PMLegacyObject(id item) {
    if ([item isKindOfClass:NSString.class]) return PMLegacyText(item) ?: item;
    if ([item isKindOfClass:NSURL.class]) {
        NSString *t = PMLegacyText([item absoluteString]);
        return t ? ([NSURL URLWithString:t] ?: item) : item;
    }
    return item;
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

/// NATIVE_SHARE_MENU_ITEMS_TO_HIDE: X's share sheet is iOS's native share menu; the entries Android
/// lets you hide, by X's identifiers (spec/ios-options.txt lists the ones iOS has).
static NSSet<NSString *> *PMHiddenShareItems(void) {
    NSUserDefaults *d = PikoDefaults();
    if (![d boolForKey:@"native_share_menu"]) return nil;
    id v = [d objectForKey:@"native_share_menu_to_hide"];
    NSArray *a = [v isKindOfClass:NSArray.class] ? v : [v isKindOfClass:NSString.class] && [v length] ? [v componentsSeparatedByString:@","] : nil;
    return a.count ? [NSSet setWithArray:a] : nil;
}

static id PMWithoutHidden(id list, NSSet<NSString *> *hide) {
    if (!hide || ![list isKindOfClass:NSArray.class]) return list;
    NSMutableArray *out = [NSMutableArray array];
    for (id item in list) {
        id ident = PMValue(item, @"identifier");
        NSString *key = nil;
        if ([ident isKindOfClass:NSString.class]) {
            if ([ident isEqualToString:@"CopyLink"]) key = @"copy_tweet_link";
            else if ([ident isEqualToString:@"SystemShareSheet"]) key = @"share_tweet_sheet_title";
            else if ([ident rangeOfString:@"Instagram" options:NSCaseInsensitiveSearch].location != NSNotFound) key = @"piko_share_image_instagram_stories";
        }
        if (!key || ![hide containsObject:key]) [out addObject:item];
    }
    return out;
}

#ifdef PIKO_DEV
static NSString *PMDescribe(id list) {
    if (!list) return @"nil";
    NSMutableString *out = [NSMutableString stringWithFormat:@"%@[", NSStringFromClass([list class])];
    id arr = list;
    if (![arr isKindOfClass:NSArray.class]) {
        unsigned int n = 0;
        Ivar *iv = class_copyIvarList([list class], &n);
        for (unsigned int i = 0; i < n; i++) [out appendFormat:@" ivar %s:%s", ivar_getName(iv[i]), ivar_getTypeEncoding(iv[i])];
        free(iv);
        unsigned int m = 0;
        objc_property_t *pr = class_copyPropertyList([list class], &m);
        for (unsigned int i = 0; i < m; i++) [out appendFormat:@" prop %s", property_getName(pr[i])];
        free(pr);
        return [out stringByAppendingString:@"]"];
    }
    for (id i in arr) {
        [out appendFormat:@" {%@ title=%@ id=%@ img=%@}", NSStringFromClass([i class]), PMValue(i, @"title"), PMValue(i, @"identifier"), PMValue(i, @"imageName")];
    }
    return [out stringByAppendingString:@"]"];
}
#endif

static __weak UIView *gPMShareButton;

UIView *PikoPostMenuSourceView(void) {
    return CFAbsoluteTimeGetCurrent() - gPMAt < 30 ? gPMShareButton : nil;
}

// NATIVE_SHARE_MENU (on): Android's share menu replaces X's (BottomSheetBuilder): Copy link, Share via, Chat, then
// Piko's items, shown bottom-up as Android lists them. X's sheet is still built, for its actions: its Copy link and
// Share via run as the rows, and Chat opens X's sheet itself (its chat list). The swap happens when X presents it.
static __weak UIViewController *gPMXSheet;
static NSArray<NSDictionary *> *gPMSheetRows;

static void (^PMItemAction(id item))(void) {
    void (^a)(void) = PikoPostMenuItemAction(item);
    if (a) return a;
    for (NSString *k in @[ @"action", @"actionBlock", @"handler" ]) {
        id b = PMValue(item, k);
        if (b) return b;
    }
    return nil;
}

static UIImage *PMRowImage(id item, NSString *fallbackSymbol) {
    NSString *symbol = PikoPostMenuItemSymbol(item);
    if (symbol) return [UIImage systemImageNamed:symbol];
    NSString *name = PMValue(item, @"imageName");
    UIImage *x = [name isKindOfClass:NSString.class] ? [UIImage imageNamed:name] : nil;
    return x ?: [UIImage systemImageNamed:fallbackSymbol];
}

static NSDictionary *PMRow(id item, NSString *fallbackSymbol) {
    NSString *title = PMValue(item, @"title");
    void (^action)(void) = PMItemAction(item);
    if (![title isKindOfClass:NSString.class] || !action) return nil;
    return @{ @"title": title, @"image": PMRowImage(item, fallbackSymbol) ?: [UIImage new], @"action": action };
}

static id PMItemWithID(id list, NSString *ident) {
    if (![list isKindOfClass:NSArray.class]) return nil;
    for (id item in list) {
        id i = PMValue(item, @"identifier");
        if ([i isKindOfClass:NSString.class] && [i rangeOfString:ident options:NSCaseInsensitiveSearch].location != NSNotFound) return item;
    }
    return nil;
}

static void PMPlanSheet(id sheet, NSArray *custom, id inApp, id off) {
    gPMXSheet = nil;
    gPMSheetRows = nil;
    NSUserDefaults *d = PikoDefaults();
    if (![d boolForKey:@"native_share_menu"] || ![sheet isKindOfClass:UIViewController.class]) return;
    NSSet *hide = PMHiddenShareItems() ?: [NSSet set];
    NSMutableArray *rows = [NSMutableArray array];
    NSDictionary *r;
    if (![hide containsObject:@"copy_tweet_link"] && (r = PMRow(PMItemWithID(inApp, @"CopyLink"), @"link"))) [rows addObject:r];
    if (![hide containsObject:@"share_tweet_sheet_title"] && (r = PMRow(PMItemWithID(inApp, @"SystemShareSheet"), @"square.and.arrow.up"))) [rows addObject:r];
    if (![hide containsObject:@"label_chat"]) {
        __strong UIViewController *x = sheet;
        NSString *title = PikoXText(@"XServiceLibraries.framework/TwitterSharedStrings_TwitterSharedStrings", @"SHARE_VIA_DIRECT_MESSAGE_ACTION_LABEL") ?: @"Chat";
        [rows addObject:@{ @"title": title, @"image": [UIImage systemImageNamed:@"envelope"], @"action": ^{
            UIViewController *top = UIApplication.sharedApplication.keyWindow.rootViewController;
            while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
            [top presentViewController:x animated:YES completion:nil];
        } }];
    }
    if (![hide containsObject:@"piko_share_image_instagram_stories"] && (r = PMRow(PMItemWithID(off, @"Instagram"), @"camera"))) [rows addObject:r];
    for (id item in custom)
        if (PikoPostMenuItemAction(item) && (r = PMRow(item, @"circle"))) [rows addObject:r];
#ifdef PIKO_DEV
    id first = [inApp isKindOfClass:NSArray.class] ? [inApp firstObject] : nil;
    if (first) PMLog(@"share sheet: X item %@", PMDescribe(first));
#endif
    gPMSheetRows = rows.reverseObjectEnumerator.allObjects;  // Android: Collections.reverse(actions)
    gPMXSheet = sheet;
    PMLog(@"share sheet: Piko's sheet planned, %lu rows, X's sheet %@", (unsigned long)rows.count, NSStringFromClass([sheet class]));
}

static UIColor *PMSheetBackground(UIViewController *from) {
    for (UIView *v = from.view; v; v = v.superview) {
        UIColor *c = v.backgroundColor;
        CGFloat a = 0;
        if (c && [c getRed:NULL green:NULL blue:NULL alpha:&a] && a > 0.9) return c;
    }
    return nil;
}

%group PostMenu
%hook UIViewController
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)animated completion:(void (^)(void))completion {
    UIViewController *x = gPMXSheet;
    if (x && gPMSheetRows.count && (vc == x || [vc.childViewControllers containsObject:x])) {
        NSArray *rows = gPMSheetRows;
        gPMXSheet = nil;
        gPMSheetRows = nil;
        UIViewController *mine = PikoShareSheetMake(PikoString(@"share_tweet_sheet_title"), rows, PMSheetBackground(self), nil);
        PMLog(@"share sheet: Piko's sheet instead of %@ (%lu rows)", NSStringFromClass([vc class]), (unsigned long)rows.count);
        %orig(mine, animated, completion);
        return;
    }
    %orig;
}
%end

// The share button's own control fires first; its post is kept for the menu X builds next.
%hook TFNAnimatableButton
- (void)sendAction:(SEL)action to:(id)target forEvent:(UIEvent *)event {
    UIView *v = ((UIView *)self).superview;
    for (int i = 0; v && i < 3; v = v.superview, i++) {
        if ([v isKindOfClass:objc_getClass("TTAStatusInlineShareButton")]) {
            gPMViewModel = ((TTAStatusInlineShareButton *)v).viewModel;
            gPMAccount = ((TTAStatusInlineShareButton *)v).account;
            gPMAt = CFAbsoluteTimeGetCurrent();
            gPMShareButton = v;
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
    if (!gPMBuilding) {
        gPMSharedPost = PMPostFromStatus(status);
        gPMSharedAt = CFAbsoluteTimeGetCurrent();
    }
    NSSet *hide = PMHiddenShareItems();
    inApp = PMWithoutHidden(inApp, hide);
    off = PMWithoutHidden(off, hide);
#ifdef PIKO_DEV
    PMLog(@"sheet custom=%@ inApp=%@ off=%@ items=%@", PMDescribe(custom), PMDescribe(inApp), PMDescribe(off), PMDescribe(items));
#endif
    gPMBuilding++;
    id sheet = %orig(custom, inApp, off, account, link, shareable, status, provider, items, alt, block);
    gPMBuilding--;
    if (!gPMBuilding) PMPlanSheet(sheet, custom, inApp, off);
    return sheet;
}

+ (id)buildShareSheetWithCustomActions:(NSArray *)custom inAppActions:(id)inApp offPlatformActions:(id)off account:(id)account link:(id)link shareable:(id)shareable status:(id)status useAlternateBackgroundColor:(BOOL)alt didDismissBlock:(id)block {
    NSArray *extra = gPMBuilding ? nil : PMSheetItems(status, account);
    if (extra.count) custom = [custom isKindOfClass:NSArray.class] ? [custom arrayByAddingObjectsFromArray:extra] : extra;
    if (!gPMBuilding) {
        gPMSharedPost = PMPostFromStatus(status);
        gPMSharedAt = CFAbsoluteTimeGetCurrent();
    }
    NSSet *hide = PMHiddenShareItems();
    inApp = PMWithoutHidden(inApp, hide);
    off = PMWithoutHidden(off, hide);
#ifdef PIKO_DEV
    PMLog(@"sheet2 custom=%@ inApp=%@ off=%@", PMDescribe(custom), PMDescribe(inApp), PMDescribe(off));
#endif
    gPMBuilding++;
    id sheet = %orig(custom, inApp, off, account, link, shareable, status, alt, block);
    gPMBuilding--;
    if (!gPMBuilding) PMPlanSheet(sheet, custom, inApp, off);
    return sheet;
}
%end


%hook UIActivityViewController
- (instancetype)initWithActivityItems:(NSArray *)items applicationActivities:(NSArray *)activities {
    if (gPMSharedPost && [items isKindOfClass:NSArray.class]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id i in items) [out addObject:PMLegacyObject(i)];
        items = out;
    }
    return %orig(items, activities);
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


// MARK: - Profile menu: "Allow ads from account" (Android: the profile menu's button)

void PikoAllowAdsToggle(NSString *handle);

/// Text without the bidi marks X wraps names in (U+200E/F, U+202A–E, U+2066–9).
static NSString *PMPlain(NSString *s) {
    static NSCharacterSet *marks;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *m = [NSMutableCharacterSet characterSetWithRange:NSMakeRange(0x202A, 5)];
        [m addCharactersInRange:NSMakeRange(0x2066, 4)];
        [m addCharactersInRange:NSMakeRange(0x200E, 2)];
        marks = m;
    });
    return [[s componentsSeparatedByCharactersInSet:marks] componentsJoinedByString:@""];
}

/// The account a profile's "…" menu is about, read off X's own "@name share via…" entry
/// (SHARE_PROFILE_VIA_ACTION_FORMAT, which only that menu has), or nil for any other menu.
static NSString *PMProfileHandle(NSArray *children, NSUInteger *at) {
    static NSString *prefix, *suffix;
    if (!prefix) {
        NSString *f = [PikoXText(@"T1Strings_T1Strings", @"SHARE_PROFILE_VIA_ACTION_FORMAT") stringByReplacingOccurrencesOfString:@"…" withString:@"..."];
        NSRange r = f ? [f rangeOfString:@"%@"] : NSMakeRange(NSNotFound, 0);
        if (r.location == NSNotFound) return nil;
        suffix = [f substringFromIndex:NSMaxRange(r)];
        prefix = [f substringToIndex:r.location];
    }
    NSUInteger i = 0;
    for (UIMenuElement *e in children) {
        if ([e isKindOfClass:UIMenu.class]) {
            NSString *h = PMProfileHandle(((UIMenu *)e).children, NULL);
            if (h) { if (at) *at = NSNotFound; return h; }
        } else if ([e respondsToSelector:@selector(title)]) {
            NSString *t = [PMPlain(e.title) stringByReplacingOccurrencesOfString:@"…" withString:@"..."];
            // (hasPrefix:/hasSuffix: are NO for an empty string: German's format starts with the name)
            if (t.length > prefix.length + suffix.length && (!prefix.length || [t hasPrefix:prefix]) && (!suffix.length || [t hasSuffix:suffix])) {
                if (at) *at = i;
                return [t substringWithRange:NSMakeRange(prefix.length, t.length - prefix.length - suffix.length)];
            }
        }
        i++;
    }
    return nil;
}

static BOOL PMHasPikoAction(NSArray *children) {
    for (UIMenuElement *e in children) {
        if ([e isKindOfClass:UIAction.class] && [((UIAction *)e).identifier hasPrefix:@"piko."]) return YES;
        if ([e isKindOfClass:UIMenu.class] && PMHasPikoAction(((UIMenu *)e).children)) return YES;
    }
    return NO;
}

/// The profile menu's entries with Piko's after X's "share via", or nil to keep X's.
static NSArray *PMProfileChildren(NSArray *children) {
    if (![children isKindOfClass:NSArray.class] || !children.count || ![PikoDefaults() boolForKey:@"ads_allow_ads_button"]) return nil;
    if (PMHasPikoAction(children)) return nil;
    NSUInteger at = NSNotFound;
    NSString *handle = PMProfileHandle(children, &at);
    if (!handle.length) return nil;
    UIAction *allow = [UIAction actionWithTitle:PikoString(@"piko_allow_ads_from_account") image:[UIImage systemImageNamed:@"megaphone"]
                                     identifier:@"piko.allow_ads" handler:^(__kindof UIAction *a) { PikoAllowAdsToggle(handle); }];
    NSMutableArray *out = [children mutableCopy];
    [out insertObject:allow atIndex:at == NSNotFound ? out.count : at + 1];
    PMLog(@"profile menu: +allow ads for %@", handle);
    return out;
}

%group ProfileMenu
%hook UIMenu
+ (UIMenu *)menuWithTitle:(NSString *)title image:(UIImage *)image identifier:(UIMenuIdentifier)identifier options:(UIMenuOptions)options children:(NSArray *)children {
    return %orig(title, image, identifier, options, PMProfileChildren(children) ?: children);
}
+ (UIMenu *)menuWithChildren:(NSArray *)children {
    return %orig(PMProfileChildren(children) ?: children);
}
- (UIMenu *)menuByReplacingChildren:(NSArray *)children {
    return %orig(PMProfileChildren(children) ?: children);
}
%end

// X fills the menu when it opens: the entries reach UIKit through a deferred element's completion.
%hook UIDeferredMenuElement
+ (instancetype)elementWithProvider:(void (^)(void (^)(NSArray *)))provider {
    if (!provider) return %orig;
    return %orig(^(void (^done)(NSArray *)) {
        provider(^(NSArray *elements) { done(PMProfileChildren(elements) ?: elements); });
    });
}
+ (instancetype)elementWithUncachedProvider:(void (^)(void (^)(NSArray *)))provider {
    if (!provider) return %orig;
    return %orig(^(void (^done)(NSArray *)) {
        provider(^(NSArray *elements) { done(PMProfileChildren(elements) ?: elements); });
    });
}
%end
%end

%group Pasteboard
// Copy link and Share via: the link as it leaves the app.
%hook PMPasteboard
- (void)setString:(NSString *)string {
    PMLog(@"pasteboard string %@", string);
    %orig(PMLegacyObject(string));
}

- (void)setURL:(NSURL *)url {
    %orig(PMLegacyObject(url));
}

- (void)setValue:(id)value forPasteboardType:(NSString *)type {
    PMLog(@"pasteboard value %@ type %@", value, type);
    %orig(PMLegacyObject(value), type);
}

- (void)setItems:(NSArray<NSDictionary *> *)items options:(NSDictionary *)options {
    PMLog(@"pasteboard items+options %@", items);
    if (gPMSharedPost && [items isKindOfClass:NSArray.class]) {
        NSMutableArray *out = [NSMutableArray array];
        for (NSDictionary *d in items) {
            if (![d isKindOfClass:NSDictionary.class]) { [out addObject:d]; continue; }
            NSMutableDictionary *m = [NSMutableDictionary dictionary];
            [d enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) { m[k] = PMLegacyObject(v); }];
            [out addObject:m];
        }
        items = out;
    }
    %orig(items, options);
}

- (void)setObjects:(NSArray *)objects {
    PMLog(@"pasteboard objects %@", objects);
    NSMutableArray *out = [NSMutableArray array];
    for (id o in objects) [out addObject:PMLegacyObject(o)];
    %orig(out);
}

- (void)setItemProviders:(NSArray *)providers {
    PMLog(@"pasteboard providers %@", providers);
    %orig;
}

- (void)setItems:(NSArray<NSDictionary *> *)items {
    PMLog(@"pasteboard items %@", items);
    if (gPMSharedPost && [items isKindOfClass:NSArray.class]) {
        NSMutableArray *out = [NSMutableArray array];
        for (NSDictionary *d in items) {
            if (![d isKindOfClass:NSDictionary.class]) { [out addObject:d]; continue; }
            NSMutableDictionary *m = [NSMutableDictionary dictionary];
            [d enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) { m[k] = PMLegacyObject(v); }];
            [out addObject:m];
        }
        items = out;
    }
    %orig(items);
}
%end
%end

@interface PMPasteboard : UIPasteboard
@end

%ctor {
    if (objc_getClass("T1ShareMenuActionItemProvider") && objc_getClass("TFNAnimatableButton") && objc_getClass("T1ShareSheetBuilder")) %init(PostMenu);
    %init(ProfileMenu);
    // The general pasteboard is a private subclass that overrides the setters: hook its own class.
    %init(Pasteboard, PMPasteboard = object_getClass(UIPasteboard.generalPasteboard));
}
