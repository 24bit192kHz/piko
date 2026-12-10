// TIMELINE_HIDE_NAVBAR_BADGE, TIMELINE_HIDE_POST_INLINE_METRICS / TIMELINE_HIDE_POST_DETAILED_METRICS: the counts next to a
// post's action buttons (replies, reposts, likes, views…), as on Android. X for iOS asks each
// button class whether it shows its count (-shouldShowCount); a button on a post's own page sits
// in T1ConversationFocalStatusView, so the detailed setting answers there, the inline one elsewhere.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"

static BOOL PMHideCount(UIView *button) {
    NSUserDefaults *d = PikoDefaults();
    BOOL inlineOff = [d boolForKey:@"timeline_hide_post_inline_metrics"];
    BOOL detailOff = [d boolForKey:@"timeline_hide_post_detailed_metrics"];
    if (!inlineOff && !detailOff) return NO;
    static Class focal;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ focal = objc_getClass("T1ConversationFocalStatusView"); });
    BOOL detailed = NO;
    UIView *v = button.superview;
    for (int i = 0; v && i < 8; v = v.superview, i++) {
        if (focal && [v isKindOfClass:focal]) {
            detailed = YES;
            break;
        }
    }
    return detailed ? detailOff : inlineOff;
}

static void PMWrap(Class cls, SEL sel) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    // Only a class's own implementation (a subclass without one inherits the wrapped parent).
    unsigned int n = 0;
    Method *own = class_copyMethodList(cls, &n);
    BOOL mine = NO;
    for (unsigned int i = 0; i < n; i++)
        if (own[i] == m) mine = YES;
    free(own);
    if (!mine) return;
    BOOL (*orig)(id, SEL) = (BOOL (*)(id, SEL))method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^BOOL(UIView *self) {
        return PMHideCount(self) ? NO : orig(self, sel);
    }));
}

/// TIMELINE_HIDE_NAVBAR_BADGE: X's tab bar badges (TFNBadgeView on a T1TabView, XNavigation's Swift ones and
/// T1TabView's new-content dot) (the dots and counts on its tabs), hidden
/// whenever X lays them out, shows them, attaches them or draws them.
static BOOL PMBadgesOff(void) {
    return [PikoDefaults() boolForKey:@"timeline_hide_navbar_badge"];
}

static void PMSwap(Class cls, SEL sel, id block) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP imp = imp_implementationWithBlock(block);
    if (!class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) method_setImplementation(m, imp);
}

/// TFNBadgeView is X's general badge; only the ones on the tab bar's tabs are navbar badges.
static BOOL PMInTabBar(UIView *v) {
    static Class tab;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tab = objc_getClass("T1TabView"); });
    for (UIView *p = v.superview; p && tab; p = p.superview)
        if ([p isKindOfClass:tab]) return YES;
    return NO;
}

static void PMHideBadges(Class cls, BOOL tabOnly) {
    SEL layout = @selector(layoutSubviews), move = @selector(didMoveToWindow), hide = @selector(setHidden:), draw = @selector(drawRect:);
    void (*origLayout)(id, SEL) = (void (*)(id, SEL))class_getMethodImplementation(cls, layout);
    void (*origMove)(id, SEL) = (void (*)(id, SEL))class_getMethodImplementation(cls, move);
    void (*origHide)(id, SEL, BOOL) = (void (*)(id, SEL, BOOL))class_getMethodImplementation(cls, hide);
    void (*origDraw)(id, SEL, CGRect) = (void (*)(id, SEL, CGRect))class_getMethodImplementation(cls, draw);
    PMSwap(cls, hide, ^(UIView *self, BOOL h) { origHide(self, hide, h || (PMBadgesOff() && (!tabOnly || PMInTabBar(self)))); });
    PMSwap(cls, layout, ^(UIView *self) {
        origLayout(self, layout);
        if (PMBadgesOff() && (!tabOnly || PMInTabBar(self))) self.hidden = YES;
    });
    PMSwap(cls, move, ^(UIView *self) {
        origMove(self, move);
        if (PMBadgesOff() && (!tabOnly || PMInTabBar(self))) self.hidden = YES;
    });
    // Only where X draws the badge itself: a drawRect: added to a view costs it a backing store.
    if (!tabOnly && class_getMethodImplementation(cls, draw) != class_getMethodImplementation(UIView.class, draw)) {
        PMSwap(cls, draw, ^(UIView *self, CGRect r) {
            if (!PMBadgesOff()) origDraw(self, draw, r);
        });
    }
}

__attribute__((constructor)) static void PikoMetricsInit(void) {
    for (NSString *name in @[@"_TtC11XNavigation15TabBarBadgeView", @"_TtC11XNavigation18TabBarBadgeOverlay"]) {
        Class badge = NSClassFromString(name);
        if (badge) PMHideBadges(badge, NO);
    }
    Class tfn = objc_getClass("TFNBadgeView");
    if (tfn) PMHideBadges(tfn, YES);
    // The dot on a tab with new content (T1TabView's unreadIndicatorImageView), not a TFNBadgeView.
    Class tabView = objc_getClass("T1TabView");
    SEL unread = NSSelectorFromString(@"setHasUnreadContent:animated:");
    Method m = tabView ? class_getInstanceMethod(tabView, unread) : NULL;
    if (m) {
        void (*orig)(id, SEL, BOOL, BOOL) = (void (*)(id, SEL, BOOL, BOOL))method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^(id self, BOOL has, BOOL animated) {
            orig(self, unread, has && !PMBadgesOff(), animated);
        }));
    }
    for (NSString *name in @[@"TTAStatusInlineActionButton", @"TTAStatusInlineReplyButton", @"TTAStatusInlineRetweetButton",
                             @"TTAStatusInlineFavoriteButton", @"TTAStatusInlineBookmarkButton", @"TTAStatusInlineShareButton",
                             @"TTAStatusInlineAnalyticsButton", @"TTAStatusInlineGrokButton", @"TTAStatusInlineDownvoteButton",
                             @"TTAStatusInlineFeedbackOptionsButton"]) {
        Class c = NSClassFromString(name);
        if (!c) continue;
        PMWrap(c, @selector(shouldShowCount));
        PMWrap(c, NSSelectorFromString(@"showCount"));
    }
}
