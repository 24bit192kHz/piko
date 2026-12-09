// Dev builds only (make PIKO_DEV=1, ios/dev-ipa.sh): sign in from a session the
// developer exported, for emulators whose web views cannot load x.com/login.
// NeoFreeBird's WebLoginViewController is handed the session exactly as its own
// cookie scan would hand it (finishWithUserID:…), so the account is registered
// by NeoFreeBird's code, not ours. The session file lives only in the local IPA.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "PikoDevLogin.h"

static NSDictionary *DevSession(void) {
    NSString *p = [[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Piko.bundle"]
                   stringByAppendingPathComponent:@"devlogin.json"];
    NSData *d = [NSData dataWithContentsOfFile:p];
    id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    return [j isKindOfClass:NSDictionary.class] ? j : nil;
}

static void DevLogin(UIViewController *vc) {
    static BOOL done;
    NSDictionary *s = DevSession();
    if (done || !s) return;
    for (NSDictionary *c in s[@"cookies"]) {
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{
            NSHTTPCookieDomain: c[@"domain"], NSHTTPCookiePath: @"/", NSHTTPCookieName: c[@"name"],
            NSHTTPCookieValue: c[@"value"], NSHTTPCookieSecure: @"TRUE",
            NSHTTPCookieExpires: [NSDate dateWithTimeIntervalSinceNow:3e7]}];
        if (cookie) [NSHTTPCookieStorage.sharedHTTPCookieStorage setCookie:cookie];
    }
    id existing = nil;
    SEL ex = NSSelectorFromString(@"existingAccountForUserID:");
    if ([vc respondsToSelector:ex])
        existing = ((id (*)(id, SEL, long long))objc_msgSend)(vc, ex, [s[@"user_id"] longLongValue]);
    SEL fin = NSSelectorFromString(@"finishWithUserID:username:authToken:ct0:twid:authMulti:existingAccount:");
    if (![vc respondsToSelector:fin]) {
        NSLog(@"[piko-dev] NeoFreeBird login API missing");
        return;
    }
    done = YES;
    NSLog(@"[piko-dev] signing in as %@ (%@)", s[@"username"], existing ? @"existing account" : @"new account");
    ((void (*)(id, SEL, id, id, id, id, id, id, id))objc_msgSend)(
        vc, fin, s[@"user_id"], s[@"username"], s[@"auth_token"], s[@"ct0"], s[@"twid"],
        s[@"auth_multi"], existing);
}

static void Install(void) {
    static BOOL installed;
    Class cls = objc_getClass("WebLoginViewController");
    if (installed || !cls || !DevSession()) return;
    installed = YES;
    SEL sel = @selector(viewDidAppear:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    __block IMP orig = method_getImplementation(m);
    IMP repl = imp_implementationWithBlock(^(UIViewController *vc, BOOL animated) {
        ((void (*)(id, SEL, BOOL))orig)(vc, sel, animated);
        __weak UIViewController *weak = vc;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (weak) DevLogin(weak);
        });
    });
    // WebLoginViewController defines viewDidAppear: itself, so replacing it touches no superclass.
    if (!class_addMethod(cls, sel, repl, method_getTypeEncoding(m))) orig = method_setImplementation(m, repl);
}

void PikoDevLoginInstall(void) {
    Install();
    // NeoFreeBird may load after Piko: try again once the app has launched.
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(__unused NSNotification *n) { Install(); }];
}

static NSString *CaptureDir(void) {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
                     stringByAppendingPathComponent:@"piko-capture"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

void PikoDevSnapshotStore(NSURL *db) {
    NSFileManager *fm = NSFileManager.defaultManager;
    // One folder = one app run: the earlier run's captures go.
    [fm removeItemAtPath:CaptureDir() error:nil];
    NSString *to = [CaptureDir() stringByAppendingPathComponent:@"store-at-launch"];
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *suffix in @[@"", @"-wal", @"-shm"]) {
        NSString *from = [db.path stringByAppendingString:suffix];
        if ([fm fileExistsAtPath:from])
            [fm copyItemAtPath:from toPath:[to stringByAppendingPathComponent:[@"piko_countries.db" stringByAppendingString:suffix]] error:nil];
    }
}

void PikoDevStorePut(NSString *handle, NSString *country, BOOL accurate) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("piko.dev.store", DISPATCH_QUEUE_SERIAL); });
    NSDictionary *line = @{@"t": @((long long)(NSDate.date.timeIntervalSince1970 * 1000)), @"handle": handle ?: @"",
                           @"country": country ?: NSNull.null, @"accurate": @(accurate)};
    NSMutableData *d = [[NSJSONSerialization dataWithJSONObject:line options:0 error:nil] mutableCopy];
    [d appendBytes:"\n" length:1];
    dispatch_async(q, ^{
        NSString *p = [CaptureDir() stringByAppendingPathComponent:@"store-puts.jsonl"];
        if (![NSFileManager.defaultManager fileExistsAtPath:p]) [NSData.data writeToFile:p atomically:NO];
        NSFileHandle *f = [NSFileHandle fileHandleForWritingAtPath:p];
        [f seekToEndOfFile];
        [f writeData:d];
        [f closeFile];
    });
}
