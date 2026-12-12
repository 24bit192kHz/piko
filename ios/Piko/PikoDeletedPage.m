// A deleted post's page (Android's DeletedPostCard), on the core's "deletedPage" effect (the open conversation's post is
// known deleted). X then shows its own "This tweet has been deleted." page: the post as X drew it on the list it was
// opened from (still in memory under the page) goes above that line, as Android keeps X's drawing of the post. When X
// still shows the post itself (deleted from this app), the "This Tweet has been deleted." line goes under it.
#import <UIKit/UIKit.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import <objc/runtime.h>

static const NSInteger PDPTag = 0x50444c;  // "PDL"

static id PDPValue(id o, NSString *key) {
    if (!o || ![o respondsToSelector:NSSelectorFromString(key)]) return nil;
    @try { return [o valueForKey:key]; } @catch (__unused id e) { return nil; }
}

/// Whether a post row (a T1StatusCell) shows `postID`.
static BOOL PDPShows(UIView *v, long long postID, int depth) {
    if (depth > 6) return NO;
    id vm = PDPValue(v, @"viewModel");
    if (vm && PikoPostFromViewModel(vm).statusID == postID) return YES;
    for (UIView *s in v.subviews)
        if (PDPShows(s, postID, depth + 1)) return YES;
    return NO;
}

/// The conversation page's table on screen.
static UITableView *PDPPage(UIView *v) {
    if ([v isKindOfClass:UITableView.class] && v.window && !v.hidden) {
        UIResponder *r = v.nextResponder;
        while (r && ![r isKindOfClass:UIViewController.class]) r = r.nextResponder;
        if ([NSStringFromClass(r.class) containsString:@"ConversationTimelineViewController"]) return (UITableView *)v;
    }
    for (UIView *s in v.subviews) {
        UITableView *t = PDPPage(s);
        if (t) return t;
    }
    return nil;
}

/// Whether the page shows the post (X had it: a post deleted from this app), or X's own "deleted" state.
static BOOL PDPPageShowsPost(UITableView *page, long long postID) {
    for (UITableViewCell *cell in page.visibleCells)
        if ([NSStringFromClass(cell.class) containsString:@"StatusCell"] && PDPShows(cell, postID, 0)) return YES;
    return NO;
}

static BOOL PDPHasClass(UIView *v, NSString *name, int depth) {
    if ([NSStringFromClass(v.class) containsString:name]) return YES;
    if (depth > 4) return NO;
    for (UIView *s in v.subviews)
        if (PDPHasClass(s, name, depth + 1)) return YES;
    return NO;
}

static BOOL PDPPageEmpty(UITableView *page) {
    for (UITableViewCell *cell in page.visibleCells)
        if (!cell.hidden && PDPHasClass(cell, @"EmptyStateView", 0)) return YES;
    return NO;
}

#ifdef PIKO_DEV
/// Why no page matched: every table on screen with its controller, and the view models its post rows hold.
static void PDPDescribeIn(UIView *v, NSMutableString *out) {
    if ([v isKindOfClass:UITableView.class] && v.window) {
        UIResponder *r = v.nextResponder;
        while (r && ![r isKindOfClass:UIViewController.class]) r = r.nextResponder;
        [out appendFormat:@" | table %@ vc %@ cells %lu", NSStringFromClass(v.class), NSStringFromClass(r.class),
                          (unsigned long)((UITableView *)v).visibleCells.count];
        for (UITableViewCell *cell in ((UITableView *)v).visibleCells) {
            [out appendFormat:@" ; %@", NSStringFromClass(cell.class)];
            NSMutableArray *stack = [NSMutableArray arrayWithObject:cell];
            while (stack.count) {
                UIView *x = stack.lastObject;
                [stack removeLastObject];
                id vm = PDPValue(x, @"viewModel");
                if (vm) [out appendFormat:@" [%@ vm %@ id %lld]", NSStringFromClass(x.class), NSStringFromClass([vm class]),
                                          PikoPostFromViewModel(vm).statusID];
                [stack addObjectsFromArray:x.subviews];
            }
        }
    }
    for (UIView *s in v.subviews) PDPDescribeIn(s, out);
}


/// Dev: the view tree under `v` to Documents/deletedprobe.txt.
static void PDPDump(UIView *v, int depth, NSMutableString *out) {
    if (depth > 40 || out.length > 600000) return;
    NSMutableString *line = [NSMutableString string];
    for (int i = 0; i < depth; i++) [line appendString:@" "];
    [line appendFormat:@"%@ %@", NSStringFromClass(v.class), NSStringFromCGRect(v.frame)];
    if (v.hidden) [line appendString:@" hidden"];
    if ([v.nextResponder isKindOfClass:UIViewController.class]) [line appendFormat:@" vc=%@", NSStringFromClass(v.nextResponder.class)];
    for (NSString *sel in @[ @"text", @"attributedText", @"accessibilityLabel" ]) {
        if (![v respondsToSelector:NSSelectorFromString(sel)]) continue;
        id t = PDPValue(v, sel);
        NSString *s = [t isKindOfClass:NSAttributedString.class] ? [t string] : ([t isKindOfClass:NSString.class] ? t : nil);
        if (s.length) {
            [line appendFormat:@" %@=«%@»", sel, s.length > 60 ? [s substringToIndex:60] : s];
            break;
        }
    }
    [out appendFormat:@"%@\n", line];
    for (UIView *s in v.subviews) PDPDump(s, depth + 1, out);
}

static void PDPDescribe(long long postID) {
    NSMutableString *out = [NSMutableString stringWithFormat:@"deleted page %lld:", postID];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)scene).windows) PDPDescribeIn(w, out);
    PikoMenuLog(out.length > 4000 ? [out substringToIndex:4000] : out);
    NSMutableString *tree = [NSMutableString string];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if ([scene isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)scene).windows) PDPDump(w, 0, tree);
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [tree writeToFile:[docs stringByAppendingPathComponent:@"deletedprobe.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
#endif

static UIView *PDPLine(CGFloat width) {
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 68)];
    footer.tag = PDPTag;
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(16, 10, width - 32, 48)];
    box.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    box.backgroundColor = UIColor.secondarySystemBackgroundColor;
    box.layer.cornerRadius = 12;
    box.layer.borderWidth = 1 / UIScreen.mainScreen.scale;
    box.layer.borderColor = UIColor.separatorColor.CGColor;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectInset(box.bounds, 14, 0)];
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    label.text = PikoString(@"piko_deleted_quote");
    label.textColor = UIColor.secondaryLabelColor;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentNatural;
    [box addSubview:label];
    [footer addSubview:box];
    footer.isAccessibilityElement = YES;
    footer.accessibilityLabel = label.text;
    return footer;
}

/// X's drawing of the posts on screen when a post page opened, by post id (Android's SNAPSHOTS): X drops a row's
/// drawing once it leaves the screen, so the page's post is drawn while the list it was opened from still shows.
static NSCache *PDPSnapshots(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 30;
    });
    return cache;
}

static void PDPKeepRows(UIView *v, int depth) {
    if (depth > 30 || v.hidden) return;
    if ([v isKindOfClass:UITableViewCell.class] && [NSStringFromClass(v.class) containsString:@"StatusCell"]) {
        CGRect onScreen = [v convertRect:v.bounds toView:nil];
        if (!CGRectIntersectsRect(onScreen, v.window.bounds) || v.bounds.size.height < 1) return;
        id vm = nil;
        for (UIView *s in v.subviews.firstObject.subviews) if ((vm = PDPValue(s, @"viewModel"))) break;
        long long postID = vm ? PikoPostFromViewModel(vm).statusID : 0;
        if (postID <= 0) return;
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:v.bounds.size];
        UIImage *image = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [v.layer renderInContext:ctx.CGContext];
        }];
        if (image) [PDPSnapshots() setObject:image forKey:@(postID)];
        return;
    }
    for (UIView *s in v.subviews) PDPKeepRows(s, depth + 1);
}

static void (*PDPWillAppearOrig)(UIViewController *, SEL, BOOL);
static void PDPWillAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    PDPWillAppearOrig(self, _cmd, animated);
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"deleted_quotes"]) return;
    // The screen under the page: the navigation stack's previous controller.
    NSArray *stack = self.navigationController.viewControllers;
    UIViewController *page = self;
    while (page.parentViewController && page.parentViewController != self.navigationController) page = page.parentViewController;
    NSUInteger i = [stack indexOfObject:page];
    if (i == NSNotFound || i == 0) return;
    UIViewController *under = stack[i - 1];
    if (!under.isViewLoaded) return;
    // Next turn of the run loop: the page's push has started and the list is still on screen.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (under.view.window) PDPKeepRows(under.view, 0);
    });
}

__attribute__((constructor)) static void PDPInit(void) {
    Class c = objc_getClass("T1URTConversationTimelineViewController");
    Method m = c ? class_getInstanceMethod(c, @selector(viewWillAppear:)) : NULL;
    if (!m) return;
    // Its own method (not an inherited one), so other controllers keep theirs.
    if (class_addMethod(c, @selector(viewWillAppear:), (IMP)PDPWillAppear, method_getTypeEncoding(m)))
        PDPWillAppearOrig = (void (*)(UIViewController *, SEL, BOOL))method_getImplementation(m);
    else
        PDPWillAppearOrig = (void (*)(UIViewController *, SEL, BOOL))method_setImplementation(m, (IMP)PDPWillAppear);
}

/// The post as it was above X's "This tweet has been deleted.", as Android's card.
static UIView *PDPCard(UIImage *post, CGFloat width) {
    CGFloat h = post.size.width > 0 ? floor(post.size.height * width / post.size.width) : 0;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, h + 1)];
    header.tag = PDPTag;
    UIImageView *image = [[UIImageView alloc] initWithImage:post];
    image.frame = CGRectMake(0, 0, width, h);
    image.contentMode = UIViewContentModeScaleAspectFit;
    image.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:image];
    UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(0, h, width, 1 / UIScreen.mainScreen.scale)];
    sep.backgroundColor = UIColor.separatorColor;
    sep.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:sep];
    header.isAccessibilityElement = YES;
    header.accessibilityLabel = PikoString(@"piko_deleted_quote");
    return header;
}

static void PDPTry(long long postID, int attempt) {
    UITableView *page = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            if (!page) page = PDPPage(w);
    }
    if (page && PDPPageShowsPost(page, postID)) {
        if (page.tableFooterView.tag != PDPTag) page.tableFooterView = PDPLine(page.bounds.size.width);
        PikoMenuLog([NSString stringWithFormat:@"deleted page: %lld line shown", postID]);
        return;
    }
    if (page && PDPPageEmpty(page)) {
        if (page.tableHeaderView.tag == PDPTag) return;
        UIImage *post = [PDPSnapshots() objectForKey:@(postID)];
        if (post) page.tableHeaderView = PDPCard(post, page.bounds.size.width);
        PikoMenuLog([NSString stringWithFormat:@"deleted page: %lld %@", postID, post ? @"post shown as it was" : @"X's page (no copy of the post)"]);
        return;
    }
    if (attempt >= 8) {
        PikoMenuLog([NSString stringWithFormat:@"deleted page: %lld no page", postID]);
#ifdef PIKO_DEV
        PDPDescribe(postID);
#endif
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PDPTry(postID, attempt + 1);
    });
}

void PikoDeletedPage(NSString *postID) {
    long long id_ = postID.longLongValue;
    if (id_ <= 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        PDPTry(id_, 0);
    });
}

#ifdef PIKO_DEV
/// Dev builds: a URL written to Documents/piko-open-url is opened in the app (then the file is removed), for tests
/// that need a given post's page.
static void PDPOpenURLPoll(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [docs stringByAppendingPathComponent:@"piko-open-url"];
    NSString *s = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s.length) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        NSURL *url = [NSURL URLWithString:s];
        PikoMenuLog([@"dev open url: " stringByAppendingString:s]);
        if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ PDPOpenURLPoll(); });
}

__attribute__((constructor)) static void PDPDevInit(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ PDPOpenURLPoll(); });
}
#endif
