// Android's Updates.java on iOS: when the app comes to the front (first time, then at most hourly; 10 minutes
// after a failed check) ask GitHub for the newest release and offer Update / Not now / Skip this version.
// "Update" hands the .ipa to SideStore (or AltStore), which installs it over this copy; without either it
// opens the download page, which offers the other ways.
#import <UIKit/UIKit.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import "PikoUpdates.h"

#ifndef PIKO_VERSION
#define PIKO_VERSION "0"
#endif

static NSString *const kRepo = @"24bit192kHz/piko-ios";
static NSString *const kSite = @"https://24bit192khz.github.io/piko-plus/";
static const NSTimeInterval kInterval = 3600, kRetry = 600, kSnooze = 86400;
static NSTimeInterval gNextCheck;
static BOOL gBusy, gShowing;

NSString *PikoUpdatesCurrentVersion(void) { return @PIKO_VERSION; }

// "3.11.1-plus.17" (the release tag) and "3.11.1.17" (this build) both give 3, 11, 1, 17: words are skipped.
static NSArray<NSNumber *> *Parts(NSString *v) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *p in [v componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@".-+"]]) {
        NSScanner *s = [NSScanner scannerWithString:p];
        NSInteger n;
        if ([s scanInteger:&n] && s.isAtEnd) [out addObject:@(n)];
    }
    return out;
}

static BOOL Newer(NSString *candidate, NSString *current) {
    NSArray *a = Parts(candidate), *b = Parts(current);
    for (NSUInteger i = 0; i < MAX(a.count, b.count); i++) {
        NSInteger x = i < a.count ? [a[i] integerValue] : 0, y = i < b.count ? [b[i] integerValue] : 0;
        if (x != y) return x > y;
    }
    return NO;
}

static UIViewController *Top(void) {
    UIViewController *top = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows)
        if (w.isKeyWindow) top = w.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}

static void OpenFirst(NSArray<NSURL *> *urls) {
    if (!urls.count) return;
    [UIApplication.sharedApplication openURL:urls.firstObject options:@{} completionHandler:^(BOOL ok) {
        if (!ok) OpenFirst([urls subarrayWithRange:NSMakeRange(1, urls.count - 1)]);
    }];
}

static void Install(NSString *ipa) {
    NSString *q = [ipa stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    NSMutableArray *urls = [NSMutableArray array];
    if (q.length) {
        [urls addObject:[NSURL URLWithString:[@"sidestore://install?url=" stringByAppendingString:q]]];
        [urls addObject:[NSURL URLWithString:[@"altstore://install?url=" stringByAppendingString:q]]];
    }
    [urls addObject:[NSURL URLWithString:kSite]];
    OpenFirst(urls);
}

static void Offer(NSString *tag, NSString *version, NSString *ipa, long long size) {
    UIViewController *top = Top();
    if (!top || gShowing) return;
    NSString *mb = size > 0 ? [NSString stringWithFormat:@" (%lld MB)", (long long)llround(size / 1048576.0)] : @"";
    NSString *message = PikoString(@"piko_update_message");
    NSRange r = [message rangeOfString:@"%s"];
    if (r.location != NSNotFound) message = [message stringByReplacingCharactersInRange:r withString:[NSString stringWithFormat:@"⁦%@⁩", version]];
    message = [message stringByReplacingOccurrencesOfString:@"%s" withString:mb];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:PikoString(@"piko_update_title") message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    NSUserDefaults *d = PikoDefaults();
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_update_now") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        gShowing = NO;
        Install(ipa);
    }]];
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_update_later") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *x) {
        gShowing = NO;
        [d setObject:tag forKey:@"update_snoozed_tag"];
        [d setDouble:NSDate.date.timeIntervalSince1970 + kSnooze forKey:@"update_snoozed_until"];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_update_skip") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        gShowing = NO;
        [d setObject:tag forKey:@"update_skipped_tag"];
    }]];
    gShowing = YES;
    [top presentViewController:a animated:YES completion:nil];
}

// manual: the settings button (also offers a skipped or snoozed version, and says when there is nothing new).
static void Check(BOOL manual) {
    if (gBusy) return;
    gBusy = YES;
    if (manual) PikoToast(PikoString(@"piko_update_checking"));
    NSString *api = [NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", kRepo];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:api]];
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    req.timeoutInterval = 20;
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *j = nil;
        if (!err && [(NSHTTPURLResponse *)resp statusCode] == 200) j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSString *tag = [j isKindOfClass:NSDictionary.class] ? j[@"tag_name"] : nil;
        NSString *ipa = nil;
        long long size = -1;
        if ([tag isKindOfClass:NSString.class])
            for (NSDictionary *asset in j[@"assets"])
                if ([asset isKindOfClass:NSDictionary.class] && [asset[@"name"] hasSuffix:@".ipa"]) {
                    ipa = asset[@"browser_download_url"];
                    size = [asset[@"size"] longLongValue];
                    break;
                }
        dispatch_async(dispatch_get_main_queue(), ^{
            gBusy = NO;
            NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
            if (!ipa) {
                gNextCheck = now + kRetry;
                if (manual) PikoToast(PikoString(@"piko_update_check_failed"));
                PikoMenuLog([NSString stringWithFormat:@"update check failed: %@", err.localizedDescription ?: @"no release"]);
                return;
            }
            gNextCheck = now + kInterval;
            NSString *version = [tag hasPrefix:@"ios-v"] ? [tag substringFromIndex:5] : [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
            PikoMenuLog([NSString stringWithFormat:@"update check: latest %@, this %@", version, PikoUpdatesCurrentVersion()]);
            if (!Newer(version, PikoUpdatesCurrentVersion())) {
                if (manual) PikoToast([PikoString(@"piko_update_latest") stringByReplacingOccurrencesOfString:@"%s"
                                          withString:[NSString stringWithFormat:@"⁦%@⁩", PikoUpdatesCurrentVersion()]]);
                return;
            }
            NSUserDefaults *d = PikoDefaults();
            if (!manual) {
                if ([[d stringForKey:@"update_skipped_tag"] isEqualToString:tag]) return;
                if ([[d stringForKey:@"update_snoozed_tag"] isEqualToString:tag]
                    && NSDate.date.timeIntervalSince1970 < [d doubleForKey:@"update_snoozed_until"]) return;
            }
            Offer(tag, version, ipa, size);
        });
    }] resume];
}

void PikoUpdatesCheckNow(void) { Check(YES); }

static void Maybe(void) {
    NSUserDefaults *d = PikoDefaults();
    if ([d objectForKey:@"auto_update"] && ![d boolForKey:@"auto_update"]) return;
    if (NSDate.timeIntervalSinceReferenceDate < gNextCheck) return;
    Check(NO);
}

__attribute__((constructor)) static void PikoUpdatesInit(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *n) {
        // Let the first frame settle before touching the network.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ Maybe(); });
    }];
}

void PikoOpenChangelogs(void) {
    // Android shows the release notes in a dialog; here, the releases page.
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases", kRepo]];
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
