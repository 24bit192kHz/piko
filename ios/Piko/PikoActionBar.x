// A post's action bar in the timeline, as on Android:
// CUSTOM_INLINE_TABS (customisation_inlinebar_tabs): the buttons to hide, by X for Android's names
// (Customise.inlineBar), mapped to X for iOS's button classes.
// NOT_INTERESTED_BUTTON: a "Not interested" button in the action bar of posts X offers that feedback
// for, as on Android (DislikeButton.java). X for iOS has the button itself
// (TTAStatusInlineFeedbackOptionsButton) but keeps it hidden. One tap runs X's "Not interested in
// this post" and then picks the reason that doesn't name the author ("This post isn't relevant"), as
// on Android; X folds the post into its one-line confirmation. Its Undo is X's own and goes back a step
// at a time (the reason, then "Not interested"); Android's one Undo does both, which X for iOS's
// SwiftUI row doesn't offer to code.
// TIMELINE_HIDE_NUDGE_BUTTON (timeline_hide_nudge_button): the Follow / Subscribe / Follow back button
// in a post's author row goes, as on Android (HideNudgeButtonPatch). X for iOS lays the row out with a
// hidesFollowControl flag (TTAStatusAuthorViewLayoutDelegate); it is set while the setting is on, so
// the row closes up with no gap.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

@interface TTAStatusInlineActionButton : UIView
@property (readonly, nonatomic) id viewModel;
@end

@interface TFNActionItem : NSObject
@property (copy, nonatomic) NSString *identifier;
@property (copy, nonatomic) void (^action)(void);
@end

static id PNIValue(id obj, NSString *key) {
    @try {
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static BOOL PNIOn(void) {
    return [PikoDefaults() boolForKey:@"not_interested_button"];
}

/// The reply button's visibility, which the "Not interested" button shares.
static unsigned long long gPNIVisible = ULLONG_MAX;
/// When the button was tapped; X builds its menu right after.
static CFAbsoluteTime gPNITapAt;
/// X's "Not interested in this post" item, made while the tapped button's menu is built.
static __weak TFNActionItem *gPNIItem;
/// The tapped post's DontLike feedback action (its childActions are the reasons X then offers).
static id gPNIAction;
/// The timeline table and where the tapped post sat in it: X puts its feedback rows there.
static __weak UITableView *gPNITable;
static CGFloat gPNIPostY;

static BOOL PNIIsNotInterested(TFNActionItem *item) {
    Ivar iv = class_getInstanceVariable(object_getClass(item), "_identifier");
    NSString *i = iv ? object_getIvar(item, iv) : nil;
    return [i isEqualToString:@"com.twitter.activity.NotInterested"] || [i isEqualToString:@"not_interested"];
}

static void PNISawItem(TFNActionItem *item) {
    if (CFAbsoluteTimeGetCurrent() - gPNITapAt < 1.5 && gPNIItem != item && PNIIsNotInterested(item)) gPNIItem = item;
}

/// The post offers X's "Not interested in this post" (a DontLike feedback action), as on Android.
static id PNIDontLike(id viewModel) {
    for (id action in PNIValue(PNIValue(viewModel, @"feedbackInfo"), @"actions") ?: @[])
        if ([PNIValue(action, @"type") isEqual:@"DontLike"]) return action;
    return nil;
}

/// CUSTOM_INLINE_TABS: X for Android's action names (piko_array_inlinetabs_val) → X for iOS's buttons.
static NSArray *PNIHiddenButtons(void) {
    id v = [PikoDefaults() objectForKey:@"customisation_inlinebar_tabs"];
    NSArray *names = [v isKindOfClass:NSArray.class] ? v
                   : [v isKindOfClass:NSString.class] && [v length] ? [v componentsSeparatedByString:@","] : nil;
    if (!names.count) return nil;
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{@"Reply": @"TTAStatusInlineReplyButton", @"Retweet": @"TTAStatusInlineRetweetButton",
                @"Favorite": @"TTAStatusInlineFavoriteButton", @"ViewCount": @"TTAStatusInlineAnalyticsButton",
                @"AddRemoveBookmarks": @"TTAStatusInlineBookmarkButton", @"TwitterShare": @"TTAStatusInlineShareButton"};
    });
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *n in names) {
        NSString *cls = map[[n stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
        Class c = cls ? objc_getClass(cls.UTF8String) : nil;
        if (c) [out addObject:c];
    }
    return out;
}

static BOOL PNIIsFeedbackCell(UITableViewCell *c) {
    return [NSStringFromClass(c.class) rangeOfString:@"FeedbackTableCellView"].location != NSNotFound;
}

/// X puts its confirmation row, then one row per reason (in childActions order), where the post was.
/// Picks "This post isn't relevant", retrying while X lays the rows out.
static void PNIPickReason(int tries) {
    UITableView *tv = gPNITable;
    NSArray *children = PNIValue(gPNIAction, @"childActions");
    NSUInteger want = NSNotFound;
    for (NSUInteger i = 0; i < children.count; i++)
        if ([PNIValue(children[i], @"type") isEqual:@"NotRelevant"]) want = i;
    if (!tv || want == NSNotFound) return;
    // Runs of X's feedback rows on screen, top to bottom; the one nearest the dismissed post is its.
    NSArray *cells = [tv.visibleCells sortedArrayUsingComparator:^NSComparisonResult(UITableViewCell *x, UITableViewCell *y) {
        return [@(x.frame.origin.y) compare:@(y.frame.origin.y)];
    }];
    NSMutableArray *runs = [NSMutableArray array];
    NSMutableArray *run = nil;
    for (UITableViewCell *c in cells) {
        if (PNIIsFeedbackCell(c)) {
            if (!run) [runs addObject:(run = [NSMutableArray array])];
            [run addObject:c];
        } else if (c.frame.size.height > 20) {
            run = nil;  // a post ends a run (X's thin spacer rows don't)
        }
    }
    NSArray *best = nil;
    CGFloat bestD = CGFLOAT_MAX;
    for (NSArray *r in runs) {
        CGFloat d = fabs([r.firstObject frame].origin.y - gPNIPostY);
        if (r.count >= children.count + 1 && d < bestD) {
            bestD = d;
            best = r;
        }
    }
    if (!best || bestD > 400) {
        if (tries < 30)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ PNIPickReason(tries + 1); });
        else
            PikoMenuLog(@"not interested: X's reasons not found");
        return;
    }
    NSIndexPath *ip = [tv indexPathForCell:best[1 + want]];
    PikoMenuLog([NSString stringWithFormat:@"not interested: picked %@", ip]);
    gPNIAction = nil;
    if (ip && [tv.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)])
        [tv.delegate tableView:tv didSelectRowAtIndexPath:ip];
}

%group NotInterested
%hook TTAStatusInlineActionButton
- (unsigned long long)visibility {
    unsigned long long v = %orig;
    if ([self isKindOfClass:objc_getClass("TTAStatusInlineReplyButton")]) gPNIVisible = v;
    return v;
}
%end

%hook TTAStatusInlineActionsView
// The timeline's action bar (displayType 0): X's hidden feedback button on posts with "Not interested",
// then the buttons the user hides.
+ (NSArray *)_t1_inlineActionViewClassesForViewModel:(id)viewModel options:(unsigned long long)options displayType:(long long)displayType account:(id)account {
    NSArray *classes = %orig;
    if (displayType != 0 || ![classes containsObject:objc_getClass("TTAStatusInlineReplyButton")]) return classes;
    Class feedback = objc_getClass("TTAStatusInlineFeedbackOptionsButton");
    if (PNIOn() && feedback && ![classes containsObject:feedback] && PNIDontLike(viewModel))
        classes = [classes arrayByAddingObject:feedback];
    NSArray *hidden = PNIHiddenButtons();
    if (hidden.count) {
        NSMutableArray *kept = [classes mutableCopy];
        [kept removeObjectsInArray:hidden];
        classes = kept;
    }
    // Piko's download button (PikoDownloadButton.x) stays last, after "Not interested", as on Android.
    Class download = objc_getClass("PikoInlineDownloadButton");
    if (download && [classes containsObject:download] && classes.lastObject != download) {
        NSMutableArray *ordered = [classes mutableCopy];
        [ordered removeObject:download];
        [ordered addObject:download];
        classes = ordered;
    }
    return classes;
}
%end

%hook TFNActionItem
// X reads each item's identifier while it builds the menu; the one for "Not interested" is kept.
- (NSString *)identifier {
    NSString *i = %orig;
    if (gPNITapAt) PNISawItem(self);
    return i;
}

- (void)setIdentifier:(NSString *)identifier {
    %orig;
    PNISawItem(self);
}
%end

%hook UIViewController
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)animated completion:(void (^)(void))completion {
    TFNActionItem *item = gPNIItem;
    if (!item || CFAbsoluteTimeGetCurrent() - gPNITapAt >= 1.5 || !item.action) {
        %orig;
        return;
    }
    // The button runs "Not interested" at once (Android), not X's menu around it: X's item runs in
    // its menu, so the menu is shown unseen, the item run and the menu closed.
    gPNIItem = nil;
    gPNITapAt = 0;
    vc.view.alpha = 0;
    __weak UIViewController *tray = vc;
    %orig(vc, NO, ^{
        if (completion) completion();
        item.action();
        dispatch_async(dispatch_get_main_queue(), ^{
            if (tray.presentingViewController) [tray dismissViewControllerAnimated:NO completion:nil];
            PNIPickReason(0);
        });
    });
}
%end

%hook PNIFeedbackButton
+ (id)buttonImageNameForUIControlState:(unsigned long long)state viewModel:(id)viewModel options:(unsigned long long)options account:(id)account {
    return PNIOn() ? @"thumbs_down" : %orig;
}

- (void)didTap {
    gPNITapAt = CFAbsoluteTimeGetCurrent();
    gPNIAction = PNIDontLike(((TTAStatusInlineActionButton *)self).viewModel);
    for (UIView *p = (UIView *)self; p; p = p.superview) {
        if ([p isKindOfClass:UITableViewCell.class]) {
            UIView *t = p.superview;
            while (t && ![t isKindOfClass:UITableView.class]) t = t.superview;
            gPNITable = (UITableView *)t;
            gPNIPostY = p.frame.origin.y;
            break;
        }
    }
    %orig;
}

- (unsigned long long)visibility {
    unsigned long long v = %orig;
    return PNIOn() && gPNIVisible != ULLONG_MAX ? gPNIVisible : v;
}
%end
%end

static BOOL PNHide(void) { return [PikoDefaults() boolForKey:@"timeline_hide_nudge_button"]; }

%group NudgeButton
%hook TTAStatusAuthorViewLayoutDelegate
- (id)layoutStateForViewModel:(id)vm options:(unsigned long long)o account:(id)a hasSocialText:(BOOL)st displayType:(long long)t width:(double)w layoutMetrics:(id)m withPreviousLayoutState:(id)p cardAttachmentDecider:(id)d hidesAdLabel:(BOOL)ad hidesFullName:(BOOL)fn hidesFollowControl:(BOOL)fc {
    return %orig(vm, o, a, st, t, w, m, p, d, ad, fn, fc || PNHide());
}
- (id)layoutStateForViewModel:(id)vm options:(unsigned long long)o account:(id)a hasSocialText:(BOOL)st displayType:(long long)t width:(double)w layoutMetrics:(id)m withPreviousLayoutState:(id)p forceLayout:(BOOL)f cardAttachmentDecider:(id)d hidesAdLabel:(BOOL)ad hidesFullName:(BOOL)fn hidesFollowControl:(BOOL)fc {
    return %orig(vm, o, a, st, t, w, m, p, f, d, ad, fn, fc || PNHide());
}
- (BOOL)layoutState:(id)ls isValidForViewModel:(id)vm options:(unsigned long long)o account:(id)a displayType:(long long)t width:(double)w layoutMetrics:(id)m cardAttachmentDecider:(id)d hidesAdLabel:(BOOL)ad hidesFullName:(BOOL)fn hidesFollowControl:(BOOL)fc {
    return %orig(ls, vm, o, a, t, w, m, d, ad, fn, fc || PNHide());
}
%end
%hook TTAStatusAuthorView
- (BOOL)hidesFollowControl { return %orig || PNHide(); }
- (BOOL)followControlHidden { return %orig || PNHide(); }
- (void)setFollowControlHidden:(BOOL)h { %orig(h || PNHide()); }
- (void)setFollowControlSeparatorLabelHidden:(BOOL)h { %orig(h || PNHide()); }
- (void)layoutSubviews {
    %orig;
    if (!PNHide()) return;
    UIView *control = ((id (*)(id, SEL))objc_msgSend)(self, @selector(followControl));
    UIView *dot = ((id (*)(id, SEL))objc_msgSend)(self, @selector(followControlSeparatorLabel));
    if ([control isKindOfClass:UIView.class]) control.hidden = YES;
    if ([dot isKindOfClass:UIView.class]) dot.hidden = YES;
}
%end
%end

// Bigger touch targets: X's action bar is 18.7 pt tall and its buttons about 31 x 25 pt, far under Apple's
// 44 pt. A touch in the bar's band (10 pt above and below it) that hits no button goes to the nearest one by
// its column, so each button owns its whole share of the row.
%group BigTargets
%hook TTAStatusInlineActionsView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *me = (UIView *)self;
    UIView *hit = %orig;
    if (hit && hit != me) return hit;
    if (!me.userInteractionEnabled || me.hidden || point.y < -10 || point.y > me.bounds.size.height + 10 ||
        point.x < 0 || point.x > me.bounds.size.width)
        return hit;
    Class button = objc_getClass("TTAStatusInlineActionButton");
    UIView *best = nil;
    CGFloat distance = CGFLOAT_MAX;
    for (UIView *b in me.subviews) {
        if (b.hidden || b.alpha < 0.01 || !b.userInteractionEnabled || ![b isKindOfClass:button]) continue;
        CGFloat d = fabs(point.x - CGRectGetMidX(b.frame));
        if (d < distance) distance = d, best = b;
    }
    if (!best) return hit;
    CGPoint mid = CGPointMake(CGRectGetMidX(best.bounds), CGRectGetMidY(best.bounds));
    return [best hitTest:mid withEvent:event] ?: hit;
}
%end
%end

/// X for iOS 11.x's encodings of the three layout methods; anything else and the hook stays off.
static BOOL PNHookable(void) {
    Class c = objc_getClass("TTAStatusAuthorViewLayoutDelegate");
    if (!c) return NO;
    NSDictionary<NSString *, NSString *> *want = @{
        @"layoutStateForViewModel:options:account:hasSocialText:displayType:width:layoutMetrics:withPreviousLayoutState:cardAttachmentDecider:hidesAdLabel:hidesFullName:hidesFollowControl:": @"@96@0:8@16Q24@32B40q44d52@60@68@?76B84B88B92",
        @"layoutStateForViewModel:options:account:hasSocialText:displayType:width:layoutMetrics:withPreviousLayoutState:forceLayout:cardAttachmentDecider:hidesAdLabel:hidesFullName:hidesFollowControl:": @"@100@0:8@16Q24@32B40q44d52@60@68B76@?80B88B92B96",
        @"layoutState:isValidForViewModel:options:account:displayType:width:layoutMetrics:cardAttachmentDecider:hidesAdLabel:hidesFullName:hidesFollowControl:": @"B92@0:8@16@24Q32@40q48d56@64@?72B80B84B88",
    };
    for (NSString *sel in want) {
        Method m = class_getInstanceMethod(c, NSSelectorFromString(sel));
        if (!m || strcmp(method_getTypeEncoding(m), want[sel].UTF8String) != 0) return NO;
    }
    Class view = objc_getClass("TTAStatusAuthorView");
    for (NSString *sel in @[@"hidesFollowControl", @"followControlHidden", @"setFollowControlHidden:", @"setFollowControlSeparatorLabelHidden:", @"followControl", @"followControlSeparatorLabel"])
        if (![view instancesRespondToSelector:NSSelectorFromString(sel)]) return NO;
    return YES;
}

%ctor {
    if (PNHookable()) %init(NudgeButton);
    if (objc_getClass("TTAStatusInlineActionsView") && objc_getClass("TTAStatusInlineActionButton")) %init(BigTargets);
    Class feedback = objc_getClass("TTAStatusInlineFeedbackOptionsButton");
    if (feedback && objc_getClass("TTAStatusInlineActionButton")) %init(NotInterested, PNIFeedbackButton = feedback);
}
