// Reader mode (NATIVE_READER_MODE…), as on Android (nativeFeatures/readerMode): a thread unrolled by
// twitter-thread.com, as one page built by the shared core (core/src/reader.rs) and shown in a web
// view, with Android's options (text only, no quoted posts, no Grok links, theme) and cache.
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import "PikoCore.h"

void PikoToast(NSString *text);

static NSString *PRTake(char *s) {
    if (!s) return nil;
    NSString *out = [NSString stringWithUTF8String:s];
    piko_free_string(s);
    return out;
}

static NSURL *PRCacheDir(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"Threads" isDirectory:YES];
}

/// Android's cache file name (threads_<format version>_<id>.html).
static NSURL *PRCacheFile(NSString *sid) {
    return [PRCacheDir() URLByAppendingPathComponent:[NSString stringWithFormat:@"threads_v2_%@.html", sid]];
}

/// "Delete reader mode's cache" (RESET_READER_MODE_CACHE).
void PikoReaderClearCache(void) {
    NSError *err = nil;
    BOOL gone = ![NSFileManager.defaultManager fileExistsAtPath:PRCacheDir().path]
                || [NSFileManager.defaultManager removeItemAtURL:PRCacheDir() error:&err];
    PikoToast(PikoString(gone ? @"piko_native_reader_mode_cache_delete_success" : @"piko_native_reader_mode_cache_delete_failed"));
}

/// The page's theme class: the setting, or for "system" the app's look (X's dark look = lights out).
static NSString *PRTheme(UITraitCollection *traits) {
    NSString *t = [PikoDefaults() stringForKey:@"native_reader_mode_theme"] ?: @"system";
    // A class name only (a restored backup may hold anything): it goes into the page's HTML.
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:
                            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"] invertedSet];
    if (t.length == 0 || t.length > 32 || [t rangeOfCharacterFromSet:bad].location != NSNotFound) t = @"system";
    if (![t isEqualToString:@"system"]) return t;
    return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? @"dark" : @"light";
}

/// Forwards the page's messages without keeping the screen (the content controller keeps its handlers).
@interface PRRelay : NSObject <WKScriptMessageHandler>
- (instancetype)initWithTarget:(id<WKScriptMessageHandler>)target;
@end

@implementation PRRelay {
    __weak id<WKScriptMessageHandler> _target;
}
- (instancetype)initWithTarget:(id<WKScriptMessageHandler>)target {
    if ((self = [super init])) _target = target;
    return self;
}
- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m {
    [_target userContentController:c didReceiveScriptMessage:m];
}
@end

/// A link from the page, handed to the system: web links only (no app schemes).
static void PROpen(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

@interface PikoReaderViewController : UIViewController <WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler>
@end

@implementation PikoReaderViewController {
    NSString *_sid;
    WKWebView *_web;
    UIActivityIndicatorView *_spinner;
}

- (instancetype)initWithStatusID:(NSString *)sid {
    if ((self = [super init])) {
        _sid = sid;
        self.title = PikoString(@"piko_title_native_reader_mode");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                          target:self action:@selector(close)];
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config.userContentController addScriptMessageHandler:[[PRRelay alloc] initWithTarget:self] name:@"piko"];
    _web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:config];
    _web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _web.navigationDelegate = self;
    _web.UIDelegate = self;
    _web.opaque = NO;
    _web.backgroundColor = UIColor.clearColor;
    [self.view addSubview:_web];
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    _spinner.center = CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
    _spinner.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin
                              | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [self.view addSubview:_spinner];
    [_spinner startAnimating];
    [self load];
}

- (void)close {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)show:(NSString *)html {
    [_spinner stopAnimating];
    html = [html stringByReplacingOccurrencesOfString:@"{themeClassName}" withString:PRTheme(self.traitCollection)];
    [_web loadHTMLString:html baseURL:[NSURL URLWithString:@"https://twitter-thread.com/"]];
}

- (void)load {
    NSString *cached = [NSString stringWithContentsOfURL:PRCacheFile(_sid) encoding:NSUTF8StringEncoding error:nil];
    if (cached.length) {
        [self show:cached];
        return;
    }
    NSString *sid = _sid;
    NSURL *url = [NSURL URLWithString:[@"https://twitter-thread.com/api/unroll-thread?id=" stringByAppendingString:sid]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    __weak PikoReaderViewController *weakSelf = self;
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSString *html = nil;
        if (data.length) {
            NSString *date = @"";
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            id thread = [json isKindOfClass:NSDictionary.class] ? json[@"thread"] : nil;
            id created = [thread isKindOfClass:NSDictionary.class] ? thread[@"createdAt"] : nil;
            if ([created isKindOfClass:NSNumber.class]) {
                NSDateFormatter *f = [NSDateFormatter new];
                f.dateFormat = @"EEE MMM dd, yyyy";  // Android's pattern, in the app's language and time zone
                date = [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:[created doubleValue] / 1000.0]];
            }
            NSDictionary *labels = @{
                @"grokThread": PikoString(@"piko_native_reader_mode_grok_thread"),
                @"grokAuthor": PikoString(@"piko_native_reader_mode_grok_author"),
                @"source": PikoString(@"piko_native_reader_mode_source"),
                @"published": PikoString(@"piko_native_reader_mode_published"),
                @"totalPosts": PikoString(@"piko_native_reader_mode_total_post"),
                @"copyPost": PikoString(@"piko_native_reader_mode_copy_post"),
            };
            NSData *lj = [NSJSONSerialization dataWithJSONObject:labels options:0 error:nil];
            html = PRTake(piko_reader_page(data.bytes, data.length, date.UTF8String,
                                           [[NSString alloc] initWithData:lj encoding:NSUTF8StringEncoding].UTF8String));
            if (html) {
                [NSFileManager.defaultManager createDirectoryAtURL:PRCacheDir() withIntermediateDirectories:YES attributes:nil error:nil];
                [html writeToURL:PRCacheFile(sid) atomically:YES encoding:NSUTF8StringEncoding error:nil];
            } else {
                id e = [json isKindOfClass:NSDictionary.class] ? json[@"error"] : nil;
                html = PRTake(piko_reader_message([e isKindOfClass:NSString.class] ? [e UTF8String] : NULL));
            }
        } else {
            html = PRTake(piko_reader_message(err.localizedDescription.UTF8String));
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf show:html ?: @""]; });
    }] resume];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    NSUserDefaults *d = PikoDefaults();
    NSString *js = PRTake(piko_reader_script([d boolForKey:@"native_reader_mode_text_only_mode"],
                                             [d boolForKey:@"native_reader_mode_hide_quoted_post"],
                                             [d boolForKey:@"native_reader_mode_no_grok"]));
    if (js) [webView evaluateJavaScript:js completionHandler:nil];
}

/// Links (target=_blank) leave the page: opened by the system, as Android hands them to the browser.
- (WKWebView *)webView:(WKWebView *)webView createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
   forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    if (action.request.URL) PROpen(action.request.URL);
    return nil;
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    if (action.navigationType == WKNavigationTypeLinkActivated && action.request.URL) {
        PROpen(action.request.URL);
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    // Only the page itself loads here (loadHTMLString's base URL); any other navigation is refused.
    NSURL *u = action.request.URL;
    BOOL own = [u.absoluteString isEqualToString:@"https://twitter-thread.com/"] || [u.scheme isEqualToString:@"about"];
    decisionHandler(own && action.targetFrame.isMainFrame ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}

/// The page's "Copy post link" button (Android toasts X's own "copied" text, as here).
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (!message.frameInfo.isMainFrame || ![message.body isKindOfClass:NSString.class]
        || ![(NSString *)message.body hasPrefix:@"https://x.com/"]) return;
    UIPasteboard.generalPasteboard.string = message.body;
    PikoToast(PikoXText(@"T1Strings_T1Strings", @"COPIED_TO_CLIPBOARD_LABEL") ?: PikoString(@"piko_native_reader_mode_copy_post"));
}

@end

void PikoReaderOpen(UIViewController *from, long long statusID) {
    if (statusID <= 0 || !from) return;
    PikoReaderViewController *vc = [[PikoReaderViewController alloc] initWithStatusID:[NSString stringWithFormat:@"%lld", statusID]];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    // A chosen theme also sets the bar's look (Android's reader screen is all in the page's colors).
    NSString *theme = [PikoDefaults() stringForKey:@"native_reader_mode_theme"];
    if ([theme isEqualToString:@"light"]) nav.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    else if (theme.length && ![theme isEqualToString:@"system"]) nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [from presentViewController:nav animated:YES completion:nil];
}
