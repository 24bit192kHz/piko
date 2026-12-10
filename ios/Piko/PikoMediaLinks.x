// The native downloader's copy icon (VID_NATIVE_DOWNLOADER_SHOW_COPY_ICON), as Android's DownloadDialog:
// each quality of a video can have its link copied instead of downloaded. On iOS the download sheet is
// NeoFreeBird's (X's own TFNMenuSheetViewController, one item per quality); Piko adds a "Copy link" entry
// that opens the same qualities, each copying its link instead. The links are the ones
// NeoFreeBird reads while it builds the sheet (+[BHTManager getVideoQuality:] gets each mp4 link).
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

@interface TFNActionItem : NSObject
+ (instancetype)actionItemWithTitle:(NSString *)title imageName:(NSString *)imageName action:(void (^)(void))action;
@property (copy, nonatomic) NSString *title;
@property (copy, nonatomic) NSString *imageName;
@end

@interface TFNMenuSheetViewController : UIViewController
- (instancetype)initWithActionItems:(NSArray *)items;
- (void)tfnPresentedCustomPresentFromViewController:(UIViewController *)vc animated:(BOOL)animated completion:(id)completion;
@end

/// The mp4 links NeoFreeBird just looked at, in its order: @[quality, link].
static NSMutableArray<NSArray<NSString *> *> *gPMLSeen;
static CFAbsoluteTime gPMLAt;

static BOOL PMLOn(void) {
    return [PikoDefaults() boolForKey:@"vid_native_downloader_show_copy_icon"];
}

static void PMLCopy(NSString *link) {
    UIPasteboard.generalPasteboard.string = link;
    PikoMenuLog([@"media link copied: " stringByAppendingString:link]);
    PikoToast(PikoXText(@"T1Strings_T1Strings", @"COPIED_TO_CLIPBOARD_LABEL"));
}

static NSString *(*PMLQualityOrig)(id, SEL, NSString *);
static NSString *PMLQuality(id cls, SEL sel, NSString *link) {
    NSString *quality = PMLQualityOrig(cls, sel, link);
    if (NSThread.isMainThread && link.length && quality.length) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (!gPMLSeen) gPMLSeen = [NSMutableArray array];
        if (now - gPMLAt > 1.0) [gPMLSeen removeAllObjects];
        gPMLAt = now;
        BOOL known = NO;
        for (NSArray *pair in gPMLSeen) known = known || [pair[1] isEqualToString:link];
        if (!known) [gPMLSeen addObject:@[ quality, link ]];
    }
    return quality;
}

static UIViewController *PMLTop(void) {
    UIViewController *top = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows)
        if (w.isKeyWindow) top = w.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}

static void PMLPresent(NSArray *items) {
    UIViewController *top = PMLTop();
    if (!top) return;
    TFNMenuSheetViewController *sheet = [[objc_getClass("TFNMenuSheetViewController") alloc] initWithActionItems:items];
    [sheet tfnPresentedCustomPresentFromViewController:top animated:YES completion:nil];
}

/// NeoFreeBird's download sheet (built right after it read the links) gets a "Copy link" entry.
static NSArray *PMLItems(NSArray *items) {
    if (!gPMLSeen.count || CFAbsoluteTimeGetCurrent() - gPMLAt > 1.0 || !PMLOn()) return items;
    NSArray *seen = [gPMLSeen copy];
    [gPMLSeen removeAllObjects];
    // The sheet is NeoFreeBird's when its items are the qualities just read (a GIF's are titled
    // "Download as MP4/GIF" instead: one link, still this sheet).
    NSMutableSet<NSString *> *qualities = [NSMutableSet set];
    for (NSArray *pair in seen) [qualities addObject:pair[0]];
    BOOL sheet = NO;
    for (id item in items)
        if ([item respondsToSelector:@selector(title)] && [qualities containsObject:((TFNActionItem *)item).title]) sheet = YES;
    if (!sheet && seen.count != 1) return items;
    Class itemClass = objc_getClass("TFNActionItem");
    NSMutableArray *links = [NSMutableArray array];
    for (NSArray *pair in seen) {
        NSString *link = pair[1];
        [links addObject:[itemClass actionItemWithTitle:pair[0] imageName:@"copy_stroke" action:^{ PMLCopy(link); }]];
    }
    NSString *title = PikoXText(@"T1Strings_T1Strings", @"COPY_LINK_ACTION_LABEL");
    // The menu sheet has no submenus: several links open a second sheet once this one has closed, as
    // NeoFreeBird's own video picker does.
    NSArray *choices = [links copy];
    TFNActionItem *copy = [itemClass actionItemWithTitle:title imageName:@"copy_stroke" action:^{
        if (choices.count == 1) {
            PMLCopy(seen[0][1]);
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            PMLPresent(choices);
        });
    }];
    PikoMenuLog([NSString stringWithFormat:@"download sheet: %lu items, %lu links", (unsigned long)items.count, (unsigned long)links.count]);
    return [items arrayByAddingObject:copy];
}

%hook TFNMenuSheetViewController
- (id)initWithActionItems:(NSArray *)items {
    return %orig(PMLItems(items));
}
%end

%ctor {
    %init;
    // NeoFreeBird's dylib may load after this one: its class is looked up once the app runs.
    dispatch_async(dispatch_get_main_queue(), ^{
        Class manager = objc_getClass("BHTManager");
        Method m = manager ? class_getClassMethod(manager, @selector(getVideoQuality:)) : NULL;
        if (!m) return;
        PMLQualityOrig = (NSString * (*)(id, SEL, NSString *))method_getImplementation(m);
        method_setImplementation(m, (IMP)PMLQuality);
    });
}
