// Android's MORE_INFO_ON_PROFILE (MoreProfileInfo): the profile's counts row also shows the account's posts,
// media and likes, and the account's numeric ID sits under the @handle.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

static BOOL PPIOn(void) {
    NSUserDefaults *d = PikoDefaults();
    return ![d objectForKey:@"more_info_on_profile"] || [d boolForKey:@"more_info_on_profile"];
}

static id PPIValue(id o, NSString *k) {
    if (!o) return nil;
    @try { return [o valueForKey:k]; } @catch (__unused id e) { return nil; }
}

/// The profile's user (TFNTwitterUser), from the header of the profile screen the view is on.
static id PPIUser(UIView *from) {
    UIView *top = from;
    while (top.superview && ![NSStringFromClass(top.class) isEqualToString:@"T1ProfileHeaderView"]) top = top.superview;
    if (![NSStringFromClass(top.class) isEqualToString:@"T1ProfileHeaderView"]) {
        // The counts row is not inside the header view: find it from the profile screen.
        UIResponder *r = from;
        while (r && ![NSStringFromClass(r.class) isEqualToString:@"T1ProfileViewController"]) r = r.nextResponder;
        if (!r) return nil;
        NSMutableArray *stack = [NSMutableArray arrayWithObject:[(UIViewController *)r view]];
        top = nil;
        while (stack.count && !top) {
            UIView *v = stack.lastObject;
            [stack removeLastObject];
            if ([NSStringFromClass(v.class) isEqualToString:@"T1ProfileHeaderView"]) top = v;
            else [stack addObjectsFromArray:v.subviews];
        }
    }
    id user = PPIValue(PPIValue(top, @"userDataSource"), @"user");
    return [user respondsToSelector:@selector(userID)] ? user : nil;
}

static NSString *PPICount(long long n) {
    static NSNumberFormatter *f;
    if (!f) {
        f = [NSNumberFormatter new];
        f.numberStyle = NSNumberFormatterDecimalStyle;
        f.maximumFractionDigits = 1;
    }
    // As X writes counts: 999, 1,1K, 9,7K, 2M (the app's locale).
    if (n < 1000) return [f stringFromNumber:@(n)];
    if (n < 1000000) return [[f stringFromNumber:@(n >= 100000 ? floor(n / 1000.0) : floor(n / 100.0) / 10.0)] stringByAppendingString:@"K"];
    if (n < 1000000000) return [[f stringFromNumber:@(floor(n / 100000.0) / 10.0)] stringByAppendingString:@"M"];
    return [[f stringFromNumber:@(floor(n / 100000000.0) / 10.0)] stringByAppendingString:@"B"];
}

/// "   11 Posts   8 Media   10 Likes" for the user (only counts above zero, as Android), or nil.
static NSString *PPIStatsText(id user) {
    NSArray *stats = @[
        @[ PPIValue(user, @"statusesCountNumber") ?: @0, PikoXText(@"T1Strings_T1Strings", @"USER_TWEETS_COUNT_LABEL") ?: @"Posts" ],
        @[ PPIValue(user, @"mediaCountNumber") ?: @0, PikoXText(@"TwitterCommunities_TwitterCommunitiesStrings", @"COMMUNITIES_MEDIA_TAB_LABEL") ?: @"Media" ],
        @[ PPIValue(user, @"favoritesCountNumber") ?: @0, PikoXText(@"T1Strings_T1Strings", @"USER_LIKE_TWEETS_COUNT_LABEL") ?: @"Likes" ],
    ];
    NSMutableString *out = [NSMutableString string];
    for (NSArray *st in stats) {
        long long n = [st[0] longLongValue];
        // A stat wraps as one piece: no-break spaces inside it, plain spaces between stats.
        NSString *label = [[st[1] stringByReplacingOccurrencesOfString:@" " withString:@"\u00a0"]
            stringByReplacingOccurrencesOfString:@"-" withString:@"\u2011"];
        if (n > 0) [out appendFormat:@"   %@\u00a0%@", PPICount(n), label];
    }
    return out.length ? out : nil;
}

/// X's text with the stats after it, in X's styles: numbers as X's numbers, labels as X's labels.
static NSAttributedString *PPIAppend(NSAttributedString *orig, NSString *stats) {
    if (!orig.length || !stats.length || [orig.string hasSuffix:stats]) return orig;
    NSString *plain = orig.string;
    NSDictionary *numberAttrs = [orig attributesAtIndex:0 effectiveRange:NULL];
    NSRange space = [plain rangeOfString:@" "];
    NSDictionary *labelAttrs = space.location != NSNotFound && NSMaxRange(space) < plain.length
        ? [orig attributesAtIndex:NSMaxRange(space) effectiveRange:NULL] : numberAttrs;
    NSMutableAttributedString *s = [orig mutableCopy];
    NSUInteger start = s.length;
    [s appendAttributedString:[[NSAttributedString alloc] initWithString:stats attributes:labelAttrs]];
    // Each number in the stats takes the number style.
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(?<=   )\\S+" options:0 error:nil];
    for (NSTextCheckingResult *m in [re matchesInString:stats options:0 range:NSMakeRange(0, stats.length)])
        [s setAttributes:numberAttrs range:NSMakeRange(start + m.range.location, m.range.length)];
    return s;
}


%hook T1ProfileFriendsFollowingViewModel
// The counts row's text ("1 Following 0 Followers"): X lays the row out from it, so the stats ride along.
- (id)followCountsAttributedString {
    id a = %orig;
    if (!PPIOn() || ![a isKindOfClass:NSAttributedString.class]) return a;
    id user = PPIValue(PPIValue(PPIValue((id)self, @"profileViewModel"), @"userDataSource"), @"user");
    if (![user respondsToSelector:@selector(userID)]) return a;
    NSString *stats = PPIStatsText(user);
    return stats ? PPIAppend(a, stats) : a;
}
%end


static NSString *PPIBare(NSString *s) {
    NSCharacterSet *marks = [NSCharacterSet characterSetWithCharactersInString:@"⁦⁧⁨⁩‪‫‬‎‏\uFFFC"];
    return [[s componentsSeparatedByCharactersInSet:marks] componentsJoinedByString:@""];
}

%hook T1ProfileSummaryView
- (void)layoutSubviews {
    if (PPIOn()) {
        id user = PPIUser((UIView *)self);
        NSString *handle = [PPIValue(user, @"username") isKindOfClass:NSString.class] ? PPIValue(user, @"username") : PPIValue(user, @"screenName");
        long long uid = [PPIValue(user, @"userID") longLongValue];
        if (handle.length && uid > 0) {
            NSString *idLine = [PikoString(@"piko_pref_account_id") stringByReplacingOccurrencesOfString:@"%s" withString:@(uid).stringValue];
            NSMutableArray *stack = [NSMutableArray arrayWithObject:self];
            while (stack.count) {
                UIView *v = stack.lastObject;
                [stack removeLastObject];
                if ([v isMemberOfClass:UILabel.class]) {
                    UILabel *l = (UILabel *)v;
                    NSString *bare = PPIBare(l.text ?: @"");
                    if ([bare isEqualToString:[@"@" stringByAppendingString:handle]]) {
                        l.text = [NSString stringWithFormat:@"%@ · %@", l.text, idLine];
                    }
                }
                [stack addObjectsFromArray:v.subviews];
            }
        }
    }
    %orig;
}
%end

// Android's MISC_HIDE_RECOMMENDED_USERS (hideRecommendedUsers): the accounts X recommends on a profile after you
// follow it are left out (X shows the module only when the list has entries).
%hook T1ProfileUserViewModel
- (NSArray *)clusterFollowRecommendations {
    NSUserDefaults *d = PikoDefaults();
    BOOL hide = ![d objectForKey:@"misc_hide_recommended_users"] || [d boolForKey:@"misc_hide_recommended_users"];
    return hide ? @[] : %orig;
}
%end

// Android's Selectable Text (SelectableTextPatch: the profile's name and bio are selectable): on iOS a long press on
// the name or the bio copies it. X's own long press (a link in the bio) goes first; ours only when that one fails.
static NSString *PPIViewText(UIView *v) {
    for (NSString *k in @[ @"attributedText", @"text" ]) {
        id t = [v respondsToSelector:NSSelectorFromString(k)] ? PPIValue(v, k) : nil;
        if ([t isKindOfClass:NSAttributedString.class]) t = [t string];
        if ([t isKindOfClass:NSString.class] && [t length]) return t;
    }
    for (NSString *k in @[ @"textModel", @"textModel.attributedString", @"textModel.text", @"textModel.plainText" ]) {
        id t = nil;
        @try { t = [v valueForKeyPath:k]; } @catch (__unused id e) {}
        if ([t isKindOfClass:NSAttributedString.class]) t = [t string];
        if ([t isKindOfClass:NSString.class] && [t length]) return t;
    }
    return v.accessibilityLabel.length ? v.accessibilityLabel : nil;
}

static BOOL PPIInside(UIView *v, NSString *cls) {
    for (UIView *s = v.superview; s; s = s.superview)
        if ([NSStringFromClass(s.class) isEqualToString:cls]) return YES;
    return NO;
}

@interface PPICopyPress : NSObject
@end
@implementation PPICopyPress
+ (instancetype)shared { static PPICopyPress *p; if (!p) p = [PPICopyPress new]; return p; }
- (void)press:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSString *t = [PPIBare(PPIViewText(g.view) ?: @"") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!t.length) return;
    UIPasteboard.generalPasteboard.string = t;
    [[UIImpactFeedbackGenerator new] impactOccurred];
    PikoToast(PikoXText(@"T1Strings_T1Strings", @"COPIED_TO_CLIPBOARD_LABEL") ?: @"Copied");
    PikoMenuLog([NSString stringWithFormat:@"selectable text: copied %lu chars from %@", (unsigned long)t.length, NSStringFromClass(g.view.class)]);
}
@end

static void PPIMakeCopyable(UIView *v) {
    static char key;
    if (objc_getAssociatedObject(v, &key)) return;
    UILongPressGestureRecognizer *g = [[UILongPressGestureRecognizer alloc] initWithTarget:PPICopyPress.shared action:@selector(press:)];
    g.cancelsTouchesInView = NO;
    for (UIGestureRecognizer *o in v.gestureRecognizers)
        if ([o isKindOfClass:UILongPressGestureRecognizer.class]) [g requireGestureRecognizerToFail:o];
    v.userInteractionEnabled = YES;
    [v addGestureRecognizer:g];
    objc_setAssociatedObject(v, &key, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
#ifdef PIKO_DEV
    PikoMenuLog([NSString stringWithFormat:@"selectable text: %@ in %@ text=%lu", NSStringFromClass(v.class),
                 NSStringFromClass(v.superview.class), (unsigned long)PPIViewText(v).length]);
#endif
}

%hook T1ProfileHeaderView
- (void)layoutSubviews {
    %orig;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:self];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        NSString *c = NSStringFromClass(v.class);
        if ([c isEqualToString:@"T1AccessibleBadgesLabel"] && PPIInside(v, @"T1ProfileSummaryView")) {
            PPIMakeCopyable(v);
            continue;
        }
        [stack addObjectsFromArray:v.subviews];
    }
}
%end

// The bio: the info view's own text view (its other rows are buttons: location, link, birthday, joined).
%hook T1ProfileUserInfoView
- (void)layoutSubviews {
    %orig;
    for (UIView *v in ((UIView *)self).subviews)
        if ([NSStringFromClass(v.class) isEqualToString:@"TFNAttributedTextView"]) PPIMakeCopyable(v);
}
%end
