// Piko's entries in a post's share menu (Android: nativeFeatures/shareMenu/BottomSheetBuilder,
// in the same order and with the same keys for "items to hide").
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import "PikoObjectBrowser.h"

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
void PikoReaderOpen(UIViewController *from, long long statusID);

/// Runs a toast's action button (a block kept on the button).
@interface PPToastButton : UIButton
@property (copy, nonatomic) void (^handler)(void);
@end

@implementation PPToastButton
- (void)run {
    void (^h)(void) = self.handler;
    self.handler = nil;
    UIView *pill = self.superview;
    while (pill && ![pill isKindOfClass:UIVisualEffectView.class]) pill = pill.superview;
    [pill removeFromSuperview];
    if (h) h();
}
@end

void PikoToastAction(NSString *text, NSString *action, void (^handler)(void)) {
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
        label.textAlignment = action.length ? NSTextAlignmentNatural : NSTextAlignmentCenter;
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        label.textColor = UIColor.labelColor;
        // An action (Undo) sits at the end in the app's tint, as in X's own toasts.
        PPToastButton *button = nil;
        CGFloat buttonW = 0;
        if (action.length && handler) {
            button = [PPToastButton buttonWithType:UIButtonTypeSystem];
            [button setTitle:action forState:UIControlStateNormal];
            button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
            button.handler = handler;
            [button addTarget:button action:@selector(run) forControlEvents:UIControlEventTouchUpInside];
            [button sizeToFit];
            buttonW = button.bounds.size.width + 12;
        }
        CGFloat maxW = host.bounds.size.width - 64;
        CGSize size = [label sizeThatFits:CGSizeMake(maxW - 32 - buttonW, CGFLOAT_MAX)];
        CGFloat w = MIN(maxW, size.width + 32 + buttonW), h = MAX(size.height, button.bounds.size.height) + 20;
        pill.frame = CGRectMake((host.bounds.size.width - w) / 2, host.bounds.size.height - host.safeAreaInsets.bottom - 90 - h, w, h);
        label.frame = CGRectMake(16, (h - size.height) / 2, w - 32 - buttonW, size.height);
        [pill.contentView addSubview:label];
        if (button) {
            button.frame = CGRectMake(w - 16 - button.bounds.size.width, (h - button.bounds.size.height) / 2,
                                      button.bounds.size.width, button.bounds.size.height);
            [pill.contentView addSubview:button];
        }
        pill.alpha = 0;
        pill.accessibilityLabel = text;
        [host addSubview:pill];
        if (button) {
            CGRect r = [button convertRect:button.bounds toView:host];
            PikoMenuLog([NSString stringWithFormat:@"toast action at %.0f,%.0f", CGRectGetMidX(r), CGRectGetMidY(r)]);
        }
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, text);
        // The fade starts only after the wait: a delayed alpha animation sets alpha 0 at once, and a view
        // with alpha 0 takes no touches, so the action could never be tapped.
        [UIView animateWithDuration:0.2 animations:^{ pill.alpha = 1; }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((button ? 4.0 : 2.0) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [UIView animateWithDuration:0.3 animations:^{ pill.alpha = 0; } completion:^(BOOL d) { [pill removeFromSuperview]; }];
        });
    });
}

void PikoToast(NSString *text) {
    PikoToastAction(text, nil, nil);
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

/// "Native share menu items to hide" (a multi-select: an array, or Android's comma-joined string).
static BOOL PPHidden(NSString *key) {
    id v = [PikoDefaults() objectForKey:@"native_share_menu_to_hide"];
    if ([v isKindOfClass:NSArray.class]) return [v containsObject:key];
    return [PPList(@"native_share_menu_to_hide") containsObject:key];
}

/// X for iOS's own text: <bundle> in the app, or <Framework>.framework/<bundle>.
static NSString *PPX(NSString *where, NSString *key) {
    return PikoXText(where, key);
}

// MARK: - Native translator (Android: nativeFeatures/translator, same providers and requests)

static NSString *PPQuery(NSString *s) {
    NSMutableCharacterSet *ok = [NSCharacterSet.alphanumericCharacterSet mutableCopy];
    [ok addCharactersInString:@"-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:ok];
}

/// One translation: done(text, provider name, source language code or nil) or done(nil, nil, nil) on failure.
static void PPTranslate(PikoPost *post, NSString *to, NSInteger provider, void (^done)(NSString *, NSString *, NSString *)) {
    NSString *url, *name;
    if (provider == 2) {
        url = [NSString stringWithFormat:@"https://api.fxtwitter.com/piko/status/%lld/%@", post.statusID, PPQuery(to)];
        name = @"FxTwitter";
    } else if (provider == 1) {
        url = [NSString stringWithFormat:@"https://ftapi.pythonanywhere.com/translate?dl=%@&text=%@", PPQuery(to), PPQuery(post.text)];
        name = PikoString(@"piko_native_translator_google_v2");
    } else {
        url = [NSString stringWithFormat:@"https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=%@&dj=1&dt=t&dt=bd&source=popup5&q=%@",
               PPQuery(to), PPQuery(post.text)];
        name = PikoString(@"piko_native_translator_google");
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    if (provider != 2) {
        [req setValue:@"Mozilla/5.0 (X11; Ubuntu; Linux i686; rv:56.0) Gecko/20100101 Firefox/56.0" forHTTPHeaderField:@"User-Agent"];
        [req setValue:@"text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8" forHTTPHeaderField:@"Accept"];
    }
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSString *text = nil, *source = nil, *by = name;
        id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if ([json isKindOfClass:NSDictionary.class]) {
            if (provider == 2) {
                id t = json[@"tweet"];
                id tr = [t isKindOfClass:NSDictionary.class] ? t[@"translation"] : nil;
                if ([tr isKindOfClass:NSDictionary.class]) {
                    text = [tr[@"text"] isKindOfClass:NSString.class] ? tr[@"text"] : nil;
                    if ([tr[@"provider"] isKindOfClass:NSString.class]) by = tr[@"provider"];
                    if ([tr[@"source_lang"] isKindOfClass:NSString.class]) source = tr[@"source_lang"];
                }
            } else if (provider == 1) {
                text = [json[@"destination-text"] isKindOfClass:NSString.class] ? json[@"destination-text"] : nil;
            } else {
                NSMutableString *all = [NSMutableString string];
                id sentences = json[@"sentences"];
                if ([sentences isKindOfClass:NSArray.class])
                    for (id one in sentences)
                        if ([one isKindOfClass:NSDictionary.class] && [one[@"trans"] isKindOfClass:NSString.class]) [all appendString:one[@"trans"]];
                text = all.length ? all : nil;
                if ([json[@"src"] isKindOfClass:NSString.class]) source = json[@"src"];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ text ? done(text, by, source) : done(nil, nil, nil); });
    }] resume];
}

static void PPShowTranslation(PikoPost *post) {
    NSString *to = [PikoDefaults() stringForKey:@"native_translator_language"] ?: @"en";
    NSInteger provider = [[PikoDefaults() stringForKey:@"native_translator_providers"] integerValue];
    PPTranslate(post, to, provider, ^(NSString *text, NSString *by, NSString *source) {
        if (!text) {
            PikoToast(PPX(@"T1Strings_T1Strings", @"TRANSLATION_FETCH_FAILED") ?: @"Translation failed");
            return;
        }
        NSString *lang = source.length ? [NSLocale.currentLocale localizedStringForLanguageCode:source] : nil;
        NSString *title = lang.length
            ? [[(PPX(@"T1Strings_T1Strings", @"TRANSLATED_BUTTON_TITLE_FORMAT") ?: @"Translated from %1$@ by %2$@")
                  stringByReplacingOccurrencesOfString:@"%1$@" withString:lang] stringByReplacingOccurrencesOfString:@"%2$@" withString:by]
            : [(PPX(@"T1Strings_T1Strings", @"TRANSLATED_NO_ORIGINAL_LANGUAGE_BUTTON_TITLE_FORMAT") ?: @"Translated by %1$@")
                  stringByReplacingOccurrencesOfString:@"%1$@" withString:by];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:text preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:PPX(@"T1Strings_T1Strings", @"COPY_TWEET_TEXT_ACCESSIBILITY_LABEL") ?: @"Copy text" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
            UIPasteboard.generalPasteboard.string = text;
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [PPTop() presentViewController:a animated:YES completion:nil];
    });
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

static char kPPSymbol, kPPAction;

static id PPItemTitled(NSString *title, NSString *key, NSString *symbol, void (^action)(void)) {
    TFNActionItem *item = [objc_getClass("TFNActionItem") actionItemWithTitle:title imageName:nil action:action];
    item.image = PPTile(symbol);
    item.identifier = [@"piko." stringByAppendingString:key];
    // for Piko's own share sheet (PikoShareSheet.m): the plain icon and the action
    objc_setAssociatedObject(item, &kPPSymbol, symbol, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(item, &kPPAction, action, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return item;
}

NSString *PikoPostMenuItemSymbol(id item) { return objc_getAssociatedObject(item, &kPPSymbol); }
void (^PikoPostMenuItemAction(id item))(void) { return objc_getAssociatedObject(item, &kPPAction); }

static id PPItem(NSString *key, NSString *symbol, void (^action)(void)) {
    return PPItemTitled(PikoString(key), key, symbol, action);
}

/// "Allow ads from account" (share sheet and profile menu): the account joins or leaves the list.
void PikoAllowAdsToggle(NSString *handle) {
    handle = [handle stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"@ "]].lowercaseString;
    if (!handle.length) return;
    BOOL added = PPToggle(@"ads_allowed_accounts", handle);
    PikoToast(PPFormat(added ? @"piko_ads_allowed_account_added" : @"piko_ads_allowed_account_removed", [@"@" stringByAppendingString:handle]));
}

/// The post as a picture (NeoFreeBird's tweet_to_image rendering: the post's view as it is on screen), handed to
/// the iOS share sheet; Android's "Share post as image".
static void PPShareAsImage(UIView *button) {
    UIView *statusView = button.superview;
    while (statusView && ![statusView respondsToSelector:NSSelectorFromString(@"eventHandler")]) statusView = statusView.superview;
    UIView *postView = nil;
    @try {
        id handler = [statusView valueForKey:@"eventHandler"];
        if ([handler isKindOfClass:UIView.class]) postView = handler;
    } @catch (__unused id e) {}
    if (!postView) {
        UIView *a = button.superview;
        while (a && ![a isKindOfClass:UITableViewCell.class] && ![a isKindOfClass:UICollectionViewCell.class]) a = a.superview;
        postView = a;
    }
    if (!postView.window) return;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat formatForTraitCollection:postView.traitCollection];
    format.opaque = YES;
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:postView.bounds.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [(postView.backgroundColor ?: UIColor.systemBackgroundColor) setFill];
        [ctx fillRect:postView.bounds];
        [postView drawViewHierarchyInRect:postView.bounds afterScreenUpdates:NO];
    }];
    NSURL *png = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".png"]];
    [UIImagePNGRepresentation(image) writeToURL:png atomically:YES];
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ png ] applicationActivities:nil];
    share.popoverPresentationController.sourceView = button;
    share.popoverPresentationController.sourceRect = button.bounds;
    PikoMenuLog([NSString stringWithFormat:@"share as image: %@ %@", NSStringFromClass(postView.class), NSStringFromCGSize(image.size)]);
    [PPTop() presentViewController:share animated:YES completion:nil];
}

/// X's share sheet runs an item's action as it closes: the next screen comes once it is gone.
static void PPAfterSheet(void (^block)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

NSArray *PikoPostMenuItems(PikoPost *post) {
    NSMutableArray *items = [NSMutableArray array];
    NSUserDefaults *d = PikoDefaults();
    NSUserDefaults *nfb = NSUserDefaults.standardUserDefaults;
    id downloads = [nfb objectForKey:@"download_videos"];
    if ((!downloads || [downloads boolValue]) && post.viewModel && !PPHidden(@"piko_title_native_downloader")) {
        id model = post.viewModel;
        NSArray *media = nil;
        @try { media = [model valueForKeyPath:@"entities.media"]; } @catch (__unused id e) {}
        if ([media isKindOfClass:NSArray.class] && media.count)
            [items addObject:PPItem(@"piko_title_native_downloader", @"arrow.down.circle", ^{
                PPAfterSheet(^{
                    if (!PikoDownloadPost(model)) PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
                });
            })];
    }
    // EXTERNAL_DOWNLOADER: Android hands the post link to a chosen app; iOS has no package names, so the system
    // share sheet comes up with the link and the downloader app is picked there.
    if ([d boolForKey:@"external_downloader"] && post.statusID > 0 && !PPHidden(@"piko_pref_external_downloader_text")) {
        NSString *domain = [[d stringForKey:@"sharing_domain"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *link = [NSString stringWithFormat:@"https://%@/%@/status/%lld", domain.length ? domain : @"x.com",
                                                    post.handle.length ? post.handle : @"i", post.statusID];
        [items addObject:PPItem(@"piko_pref_external_downloader_text", @"square.and.arrow.down.on.square", ^{
            PPAfterSheet(^{
                UIViewController *top = PPTop();
                UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ [NSURL URLWithString:link] ]
                                                                                   applicationActivities:nil];
                share.popoverPresentationController.sourceView = top.view;
                share.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMaxY(top.view.bounds), 1, 1);
                [top presentViewController:share animated:YES completion:nil];
            });
        })];
    }
    if ([d boolForKey:@"native_translator"] && post.text.length && !PPHidden(@"piko_title_native_translator")) {
        PikoPost *p = post;
        NSString *title = PPX(@"XServiceLibraries.framework/TwitterSharedStrings_TwitterSharedStrings", @"TRANSLATION_BUTTON_TITLE")
                          ?: PikoString(@"piko_title_native_translator");
        [items addObject:PPItemTitled(title, @"piko_title_native_translator", @"character.bubble", ^{ PPShowTranslation(p); })];
    }
    if ([d boolForKey:@"native_reader_mode"] && post.statusID > 0 && !PPHidden(@"piko_title_native_reader_mode")) {
        long long sid = post.statusID;
        [items addObject:PPItem(@"piko_title_native_reader_mode", @"doc.plaintext", ^{ PikoReaderOpen(PPTop(), sid); })];
    }
    if ([d boolForKey:@"ads_allow_ads_button"] && post.handle.length) {
        NSString *handle = post.handle;
        [items addObject:PPItem(@"piko_allow_ads_from_account", @"megaphone", ^{ PikoAllowAdsToggle(handle); })];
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
    UIView *button = PikoPostMenuSourceView();
    if ([nfb boolForKey:@"tweet_to_image"] && button && !PPHidden(@"piko_share_image_title")) {
        __weak UIView *source = button;
        [items addObject:PPItem(@"piko_share_image_title", @"photo.on.rectangle", ^{
            PPAfterSheet(^{
                if (source) PPShareAsImage(source);
            });
        })];
    }
    // Android's "Piko debug" item (piko_debug on): the post's object in the object browser.
    if ([d boolForKey:@"piko_debug"] && post.viewModel && !PPHidden(@"piko_debug")) {
        id model = post.viewModel;
        [items addObject:PPItem(@"piko_debug", @"flask", ^{
            PPAfterSheet(^{
                UIViewController *browser = PikoObjectBrowser(model);
                if (browser) [PPTop() presentViewController:browser animated:YES completion:nil];
            });
        })];
    }
    return items;
}
