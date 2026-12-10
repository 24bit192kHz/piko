// Login tokens (IMPORT_LOGIN_TOKEN / EXPORT_LOGIN_TOKEN), as Android's ImportExportLoginTokenPatch: an
// account's session as JSON, copied or saved to a file, and signed in again from that JSON (text or file).
// Android's JSON keeps its fields ("username", "token", "secret", "userdata"); an iOS account signs in through
// NeoFreeBird's web login, so its session is the x.com cookies, under "web" (auth_token, ct0, twid, auth_multi).
// Import hands that session to NeoFreeBird's own WebLoginViewController, exactly as its cookie scan does, so the
// account is registered by NeoFreeBird's code. X Android's OAuth tokens belong to the Android app and cannot sign
// in X for iOS: a JSON without a web session is refused, as Android refuses one without its tokens.
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoLoginToken.h"
#import "PikoMenu.h"

static NSString *const kPLTAbout = @"https://github.com/crimera/piko/blob/dev/docs/about_login_token_patch.md";

static id PLTSend(id target, NSString *selector) {
    SEL sel = NSSelectorFromString(selector);
    return [target respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(target, sel) : nil;
}

static NSArray *PLTAccounts(void) {
    @try {
        NSArray *accounts = PLTSend(PLTSend(objc_getClass("TFNTwitter"), @"sharedTwitter"), @"accounts");
        return [accounts isKindOfClass:NSArray.class] ? accounts : @[];
    } @catch (__unused NSException *e) {
        return @[];
    }
}

static NSString *PLTUserID(id account) {
    SEL sel = @selector(userID);
    Method m = class_getInstanceMethod([account class], sel);
    if (!m) return nil;
    char type[8] = {0};
    method_getReturnType(m, type, sizeof type);
    if (type[0] == '@') return [((id (*)(id, SEL))objc_msgSend)(account, sel) description];
    return [NSString stringWithFormat:@"%lld", ((long long (*)(id, SEL))objc_msgSend)(account, sel)];
}

static NSString *PLTString(id v) {
    return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}

/// The x.com session cookies, by name.
static NSDictionary<NSString *, NSString *> *PLTCookies(void) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *site in @[ @"https://x.com", @"https://twitter.com" ])
        for (NSHTTPCookie *c in [NSHTTPCookieStorage.sharedHTTPCookieStorage cookiesForURL:[NSURL URLWithString:site]])
            if (!out[c.name] && c.value.length) out[c.name] = c.value;
    return out;
}

/// The user id in a twid cookie ("u=123" or "u%3D123").
static NSString *PLTTwidUser(NSString *twid) {
    NSString *t = [[twid stringByRemovingPercentEncoding] ?: twid stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
    return [t hasPrefix:@"u="] ? [t substringFromIndex:2] : nil;
}

/// An account's web session: the signed-in one's cookies, another's auth_token from auth_multi ("id:token|…").
static NSDictionary *PLTWebSession(NSString *uid) {
    NSDictionary<NSString *, NSString *> *c = PLTCookies();
    NSMutableDictionary *web = [NSMutableDictionary dictionary];
    if ([PLTTwidUser(c[@"twid"]) isEqualToString:uid] && c[@"auth_token"]) {
        web[@"auth_token"] = c[@"auth_token"];
        if (c[@"ct0"]) web[@"ct0"] = c[@"ct0"];
        web[@"twid"] = c[@"twid"];
    } else {
        NSString *multi = [[c[@"auth_multi"] stringByRemovingPercentEncoding] ?: c[@"auth_multi"] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
        for (NSString *entry in [multi componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"|,"]]) {
            NSRange colon = [entry rangeOfString:@":"];
            if (colon.location != NSNotFound && [[entry substringToIndex:colon.location] isEqualToString:uid])
                web[@"auth_token"] = [entry substringFromIndex:NSMaxRange(colon)];
        }
        if (web[@"auth_token"]) web[@"twid"] = [@"u%3D" stringByAppendingString:uid];
    }
    return web[@"auth_token"] ? web : nil;
}

/// Android's createAccountJsonText, plus the web session.
static NSString *PLTJson(id account) {
    NSString *uid = PLTUserID(account);
    NSMutableDictionary *json = [NSMutableDictionary dictionary];
    json[@"username"] = PLTString(PLTSend(account, @"username")) ?: @"";
    id credentials = PLTSend(account, @"credentials");
    json[@"token"] = PLTString(PLTSend(credentials, @"token")) ?: @"";
    json[@"secret"] = PLTString(PLTSend(credentials, @"secret")) ?: @"";
    json[@"userdata"] = uid ? @{ @"account_user_id": uid } : @{};
    NSDictionary *web = uid ? PLTWebSession(uid) : nil;
    if (web) json[@"web"] = web;
    NSData *d = [NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
    PikoMenuLog([NSString stringWithFormat:@"login token export: %@ fields, web %@", @(json.count), web ? [web.allKeys componentsJoinedByString:@","] : @"-"]);
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
}

static void PLTSay(UIViewController *from, NSString *title, NSString *message) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [from presentViewController:a animated:YES completion:nil];
}

static NSString *PLTAccountsTitle(void) {
    return PikoXText(@"T1Strings_T1Strings", @"ACCOUNTS_TITLE") ?: @"Accounts";
}

#pragma mark - Export (ExportLoginTokenFragment)

static void PLTExportAccount(UIViewController *from, UIView *source, id account) {
    NSString *json = PLTJson(account);
    if (!json) {
        PLTSay(from, [NSString stringWithFormat:PikoString(@"piko_pref_export_failed"), PLTAccountsTitle()], nil);
        return;
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:[@"@" stringByAppendingString:PLTString(PLTSend(account, @"username")) ?: @""]
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_login_token_export_copy_to_clipboard") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        // Android marks the clip sensitive; iOS keeps it off Universal Clipboard and drops it after 10 minutes.
        [UIPasteboard.generalPasteboard setItems:@[ @{ UTTypeUTF8PlainText.identifier: json } ]
                                         options:@{ UIPasteboardOptionLocalOnly: @YES,
                                                    UIPasteboardOptionExpirationDate: [NSDate dateWithTimeIntervalSinceNow:600] }];
        PikoMenuLog(@"login token export: copied");
        PikoToast(PikoXText(@"T1Strings_T1Strings", @"COPIED_TO_CLIPBOARD_LABEL"));
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_login_token_export_save_to_file") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        NSString *name = [NSString stringWithFormat:@"piko_account_%@.json", PLTString(PLTSend(account, @"username")) ?: @"account"];
        NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:name];
        if (![json writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
            PLTSay(from, [NSString stringWithFormat:PikoString(@"piko_pref_export_failed"), PLTAccountsTitle()], nil);
            return;
        }
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ file ] applicationActivities:nil];
        share.popoverPresentationController.sourceView = source ?: from.view;
        __weak UIViewController *weakFrom = from;
        share.completionWithItemsHandler = ^(__unused UIActivityType type, BOOL completed, __unused NSArray *items, __unused NSError *error) {
            [NSFileManager.defaultManager removeItemAtURL:file error:nil];
            if (completed && weakFrom) PLTSay(weakFrom, PikoString(@"piko_pref_export_success"), nil);
        };
        [from presentViewController:share animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = source ?: from.view;
    [from presentViewController:sheet animated:YES completion:nil];
}

void PikoLoginTokenExport(UIViewController *from, UIView *source) {
    NSArray *accounts = PLTAccounts();
    NSString *about = PikoString(@"piko_login_token_export_screen_description");
    if (!accounts.count) {
        PLTSay(from, PikoString(@"piko_pref_export_login_token"), PikoString(@"piko_login_token_export_no_accounts_message"));
        return;
    }
    // Android's screen: the warning, the account to export, then Copy / Save.
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:PikoString(@"piko_login_token_select_account")
                                                                   message:about
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    for (id account in accounts) {
        NSString *name = [@"@" stringByAppendingString:PLTString(PLTSend(account, @"username")) ?: @"?"];
        [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
            dispatch_async(dispatch_get_main_queue(), ^{ PLTExportAccount(from, source, account); });
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = source ?: from.view;
    [from presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - Import (ImportLoginTokenDialogFragment, ImportExportLoginTokenPatch.addAccount)

static void PLTAdd(UIViewController *from, NSString *text) {
    NSData *data = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] dataUsingEncoding:NSUTF8StringEncoding];
    NSError *error = nil;
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
    if (![json isKindOfClass:NSDictionary.class]) {
        PLTSay(from, [@"Failed to parse JSON: " stringByAppendingString:error.localizedDescription ?: @"not an object"], nil);
        return;
    }
    NSString *username = PLTString(json[@"username"]);
    NSDictionary *web = [json[@"web"] isKindOfClass:NSDictionary.class] ? json[@"web"] : @{};
    NSDictionary *userdata = [json[@"userdata"] isKindOfClass:NSDictionary.class] ? json[@"userdata"] : @{};
    NSString *authToken = PLTString(web[@"auth_token"]), *ct0 = PLTString(web[@"ct0"]), *twid = PLTString(web[@"twid"]);
    NSString *uid = PLTString(userdata[@"account_user_id"]) ?: PLTTwidUser(twid);
    PikoMenuLog([NSString stringWithFormat:@"login token import: username %d, web %@, user id %d", username != nil,
                                           web.count ? [[web.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","] : @"-", uid != nil]);
    if (!username || !authToken || !uid) {
        PLTSay(from, PikoString(@"piko_login_token_import_failed_missing_info"), nil);
        return;
    }
    for (id account in PLTAccounts())
        if ([PLTUserID(account) isEqualToString:uid]) {
            PikoMenuLog(@"login token import: account already there");
            PLTSay(from, PikoString(@"piko_login_token_import_failed_already_exist"), nil);
            return;
        }
    Class loginClass = objc_getClass("WebLoginViewController");
    SEL finish = NSSelectorFromString(@"finishWithUserID:username:authToken:ct0:twid:authMulti:existingAccount:");
    if (![loginClass instancesRespondToSelector:finish]) {
        PLTSay(from, [NSString stringWithFormat:PikoString(@"piko_pref_import_failed"), PLTAccountsTitle()], nil);
        return;
    }
    // The cookies first, as NeoFreeBird's web view would have left them.
    NSMutableDictionary *pairs = [NSMutableDictionary dictionaryWithDictionary:@{ @"auth_token": authToken, @"twid": twid ?: [@"u%3D" stringByAppendingString:uid] }];
    if (ct0) pairs[@"ct0"] = ct0;
    for (NSString *domain in @[ @".x.com", @".twitter.com" ])
        [pairs enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, __unused BOOL *stop) {
            NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{
                NSHTTPCookieDomain: domain, NSHTTPCookiePath: @"/", NSHTTPCookieName: name, NSHTTPCookieValue: value,
                NSHTTPCookieSecure: @"TRUE", NSHTTPCookieExpires: [NSDate dateWithTimeIntervalSinceNow:3e7]}];
            if (cookie) [NSHTTPCookieStorage.sharedHTTPCookieStorage setCookie:cookie];
        }];
    // From NeoFreeBird's login screen, that screen finishes (it closes and switches); elsewhere a new one does.
    UIViewController *login = nil;
    if ([from isKindOfClass:UINavigationController.class])
        for (UIViewController *vc in ((UINavigationController *)from).viewControllers)
            if ([vc isKindOfClass:loginClass]) login = vc;
    if (!login) login = [loginClass new];
    @try {
        ((void (*)(id, SEL, id, id, id, id, id, id, id))objc_msgSend)(login, finish, uid, username, authToken, ct0 ?: @"",
                                                                    pairs[@"twid"], PLTString(web[@"auth_multi"]), nil);
    } @catch (NSException *e) {
        PikoMenuLog([@"login token import: " stringByAppendingString:e.reason ?: e.name]);
        PLTSay(from, [NSString stringWithFormat:PikoString(@"piko_pref_import_failed"), PLTAccountsTitle()], nil);
        return;
    }
    PikoMenuLog(@"login token import: handed to NeoFreeBird");
    PikoToast(PikoString(@"piko_pref_import_success"));
}

@interface PLTPicker : NSObject <UIDocumentPickerDelegate>
@property (weak, nonatomic) UIViewController *from;
@end

@implementation PLTPicker
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    UIViewController *from = self.from;
    objc_setAssociatedObject(controller, @selector(documentPicker:didPickDocumentsAtURLs:), nil, OBJC_ASSOCIATION_RETAIN);
    if (!from) return;
    if (!url) {
        PLTSay(from, PikoString(@"piko_pref_import_no_uri"), nil);
        return;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *text = [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil];
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!text) {
        PLTSay(from, [NSString stringWithFormat:PikoString(@"piko_pref_import_failed"), PLTAccountsTitle()], nil);
        return;
    }
    PLTAdd(from, text);
}
@end

static void PLTImportText(UIViewController *from) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:PikoString(@"piko_login_token_import_from_text")
                                                               message:nil
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f) {
        f.placeholder = @"{ \"username\": … }";
        f.autocorrectionType = UITextAutocorrectionTypeNo;
        f.autocapitalizationType = UITextAutocapitalizationTypeNone;
        f.text = UIPasteboard.generalPasteboard.hasStrings && [UIPasteboard.generalPasteboard.string containsString:@"\"username\""]
                     ? UIPasteboard.generalPasteboard.string : nil;
    }];
    [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *wa = a;
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        NSString *text = wa.textFields.firstObject.text ?: @"";
        dispatch_async(dispatch_get_main_queue(), ^{ PLTAdd(from, text); });
    }]];
    [from presentViewController:a animated:YES completion:nil];
}

void PikoLoginTokenImport(UIViewController *from, UIView *source) {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:PikoString(@"piko_pref_import_login_token")
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_login_token_import_from_text") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        dispatch_async(dispatch_get_main_queue(), ^{ PLTImportText(from); });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_login_token_import_from_file") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        UIDocumentPickerViewController *picker =
            [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeJSON, UTTypeText, UTTypeData ] asCopy:YES];
        PLTPicker *delegate = [PLTPicker new];
        delegate.from = from;
        picker.delegate = delegate;
        objc_setAssociatedObject(picker, @selector(documentPicker:didPickDocumentsAtURLs:), delegate, OBJC_ASSOCIATION_RETAIN);
        [from presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_login_token_import_about") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:kPLTAbout] options:@{} completionHandler:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = source ?: from.view;
    [from presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - The login screen (Android: "Login through token json" on X's login screen)

@interface WebLoginViewController : UIViewController
@end

@interface UIViewController (PLTLogin)
- (void)piko_importToken:(UIBarButtonItem *)sender;
@end

%hook WebLoginViewController
- (void)viewDidLoad {
    %orig;
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"key"]
                                                             style:UIBarButtonItemStylePlain
                                                            target:self
                                                            action:@selector(piko_importToken:)];
    item.accessibilityLabel = PikoString(@"piko_login_token_import_token_button_text");
    self.navigationItem.rightBarButtonItems = [@[ item ] arrayByAddingObjectsFromArray:self.navigationItem.rightBarButtonItems ?: @[]];
}

%new
- (void)piko_importToken:(UIBarButtonItem *)sender {
    UIViewController *vc = (UIViewController *)self;
    PikoLoginTokenImport(vc.navigationController ?: vc, nil);
}
%end

void PikoLoginTokenInstall(void) {
    static BOOL done;
    if (done || !objc_getClass("WebLoginViewController")) return;
    done = YES;
    %init;
}

%ctor {
    // NeoFreeBird's login screen may load after Piko: hooked once the app has launched.
    PikoLoginTokenInstall();
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(__unused NSNotification *n) { PikoLoginTokenInstall(); }];
}
