// Piko's entries in a post's share menu (Android: nativeFeatures/shareMenu/BottomSheetBuilder,
// in the same order and with the same keys for "items to hide").
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

@interface TFNActionItem : NSObject
+ (instancetype)actionItemWithTitle:(NSString *)title imageName:(NSString *)imageName action:(void (^)(void))action;
@property (retain, nonatomic) UIImage *image;
@property (copy, nonatomic) NSString *identifier;
@end

@interface T1MuteKeywordFormViewController : UIViewController
- (instancetype)initWithAccount:(id)account delegate:(id)delegate scribeContext:(id)context;
@end

static NSString *PPFormat(NSString *key, NSString *arg) {
    return [PikoString(key) stringByReplacingOccurrencesOfString:@"%s" withString:arg ?: @""];
}

static UIViewController *PPTop(void) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows)
            if (w.isKeyWindow) window = w;
    }
    UIViewController *vc = window.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

/// A short note at the bottom of the screen, as Android's toast (system material, fades out).
void PikoToast(NSString *text) {
    PikoMenuLog([@"toast: " stringByAppendingString:text ?: @""]);
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *host = PPTop().view.window;
        if (!host || !text.length) return;
        UIVisualEffectView *pill = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        pill.layer.cornerRadius = 20;
        pill.layer.cornerCurve = kCACornerCurveContinuous;
        pill.clipsToBounds = YES;
        UILabel *label = [UILabel new];
        label.text = text;
        label.numberOfLines = 2;
        label.textAlignment = NSTextAlignmentCenter;
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        label.textColor = UIColor.labelColor;
        CGFloat maxW = host.bounds.size.width - 64;
        CGSize size = [label sizeThatFits:CGSizeMake(maxW - 32, CGFLOAT_MAX)];
        CGFloat w = MIN(maxW, size.width + 32), h = size.height + 20;
        pill.frame = CGRectMake((host.bounds.size.width - w) / 2, host.bounds.size.height - host.safeAreaInsets.bottom - 90 - h, w, h);
        label.frame = CGRectMake(16, 10, w - 32, size.height);
        [pill.contentView addSubview:label];
        pill.alpha = 0;
        pill.accessibilityLabel = text;
        [host addSubview:pill];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, text);
        [UIView animateWithDuration:0.2 animations:^{ pill.alpha = 1; } completion:^(BOOL done) {
            [UIView animateWithDuration:0.3 delay:2.0 options:0 animations:^{ pill.alpha = 0; } completion:^(BOOL d) { [pill removeFromSuperview]; }];
        }];
    });
}

static NSArray<NSString *> *PPList(NSString *key) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *part in [[PikoDefaults() stringForKey:key] ?: @"" componentsSeparatedByString:@","]) {
        NSString *t = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (t.length && ![out containsObject:t]) [out addObject:t];
    }
    return out;
}

/// Adds or removes one entry of a ", " list setting; YES when it was added.
static BOOL PPToggle(NSString *key, NSString *value) {
    NSMutableArray *list = [PPList(key) mutableCopy];
    BOOL added = ![list containsObject:value];
    if (added) [list addObject:value]; else [list removeObject:value];
    [PikoDefaults() setObject:[list componentsJoinedByString:@", "] forKey:key];
    PikoSyncConfig();
    PikoMenuLog([NSString stringWithFormat:@"%@ %@ %@ -> \"%@\"", key, added ? @"+" : @"-", value, [list componentsJoinedByString:@", "]]);
    return added;
}

static BOOL PPHidden(NSString *key) {
    return [PPList(@"native_share_menu_to_hide") containsObject:key];
}

/// A round tile as X's share strip draws its own actions (light circle, dark glyph), in both
/// appearances.
static UIImage *PPTile(NSString *symbol) {
    UIImage *(^draw)(UITraitCollection *) = ^UIImage *(UITraitCollection *traits) {
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat formatForTraitCollection:traits];
        CGFloat side = 56;
        return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [[UIColor.secondarySystemBackgroundColor resolvedColorWithTraitCollection:traits] setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, side, side)] fill];
            UIImage *glyph = [[UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightMedium]]
                imageWithTintColor:[UIColor.labelColor resolvedColorWithTraitCollection:traits] renderingMode:UIImageRenderingModeAlwaysOriginal];
            CGSize g = glyph.size;
            [glyph drawInRect:CGRectMake((side - g.width) / 2, (side - g.height) / 2, g.width, g.height)];
        }];
    };
    UITraitCollection *light = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleLight];
    UITraitCollection *dark = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
    UIImage *image = draw(light);
    UIImageAsset *asset = [UIImageAsset new];
    [asset registerImage:image withTraitCollection:light];
    [asset registerImage:draw(dark) withTraitCollection:dark];
    return [asset imageWithTraitCollection:UITraitCollection.currentTraitCollection] ?: image;
}

static id PPItem(NSString *key, NSString *symbol, void (^action)(void)) {
    TFNActionItem *item = [objc_getClass("TFNActionItem") actionItemWithTitle:PikoString(key) imageName:nil action:action];
    item.image = PPTile(symbol);
    item.identifier = [@"piko." stringByAppendingString:key];
    return item;
}

NSArray *PikoPostMenuItems(PikoPost *post) {
    NSMutableArray *items = [NSMutableArray array];
    NSUserDefaults *d = PikoDefaults();
    if ([d boolForKey:@"ads_allow_ads_button"] && post.handle.length) {
        NSString *handle = post.handle.lowercaseString;
        [items addObject:PPItem(@"piko_allow_ads_from_account", @"megaphone", ^{
            BOOL added = PPToggle(@"ads_allowed_accounts", handle);
            PikoToast(PPFormat(added ? @"piko_ads_allowed_account_added" : @"piko_ads_allowed_account_removed", [@"@" stringByAppendingString:handle]));
        })];
    }
    if ([d boolForKey:@"mute_add_muted_word_menu"]) {
        id account = post.account;
        [items addObject:PPItem(@"piko_mute_add_muted_word", @"speaker.slash", ^{
            // X's own muted word composer, as on Android (X's list, which X itself applies).
            Class form = objc_getClass("T1MuteKeywordFormViewController");
            if (!form || !account) return;
            UIViewController *vc = [[form alloc] initWithAccount:account delegate:nil scribeContext:nil];
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
            [PPTop() presentViewController:nav animated:YES completion:nil];
        })];
    }
    {
        long long target = post.quotedID ?: post.statusID;
        [items addObject:PPItem(@"piko_mute_quotes", @"quote.bubble", ^{
            BOOL added = PPToggle(@"mute_muted_quotes", [NSString stringWithFormat:@"%lld", target]);
            PikoToast(PikoString(added ? @"piko_mute_quotes_added" : @"piko_mute_quotes_removed"));
        })];
    }
    return items;
}
