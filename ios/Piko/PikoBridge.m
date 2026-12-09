#import "PikoBridge.h"
#import <UIKit/UIKit.h>
#import <time.h>
#import "piko_core.h"
#import "PikoSettings.gen.h"
#import "PikoLookup.h"
#import "PikoHiddenLog.h"

NSUserDefaults *PikoDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = [[NSUserDefaults alloc] initWithSuiteName:@"piko"];
    });
    return defaults;
}

#pragma mark - Strings

static NSBundle *PikoBundle(void) {
    static NSBundle *bundle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *paths = @[
            [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Piko.bundle"],
            @"/var/jb/Library/Application Support/Piko.bundle",
            @"/Library/Application Support/Piko.bundle",
        ];
        for (NSString *p in paths) {
            bundle = [NSBundle bundleWithPath:p];
            if (bundle) break;
        }
    });
    return bundle;
}

NSString *PikoString(NSString *key) {
    if (key.length == 0) return @"";
    NSBundle *bundle = PikoBundle();
    NSString *s = [bundle localizedStringForKey:key value:nil table:@"Piko"];
    if (s.length && ![s isEqualToString:key]) return s;
    // A string not translated yet: English, as on Android.
    static NSBundle *english;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *p = [bundle pathForResource:@"en" ofType:@"lproj"];
        english = p ? [NSBundle bundleWithPath:p] : nil;
    });
    s = [english localizedStringForKey:key value:nil table:@"Piko"];
    return s.length ? s : key;
}

#pragma mark - Settings

static NSString *JSONString(id obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
}

/// Your account id, for the rules that need it (0 until known).
static long long PikoMe(void) {
    @try {
        Class host = NSClassFromString(@"T1HostViewController");
        if (![host respondsToSelector:@selector(sharedHostViewController)]) return 0;
        id h = [host performSelector:@selector(sharedHostViewController)];
        id account = [h respondsToSelector:@selector(currentAccount)] ? [h performSelector:@selector(currentAccount)] : nil;
        for (NSString *k in @[@"userID", @"userId", @"accountID"]) {
            id v = [account respondsToSelector:NSSelectorFromString(k)] ? [account valueForKey:k] : nil;
            long long id_ = [v respondsToSelector:@selector(longLongValue)] ? [v longLongValue] : 0;
            if (id_ > 0) return id_;
        }
    } @catch (__unused NSException *e) {
    }
    return 0;
}

static NSString *lastConfig; // the config the core has now (also written with each capture)

void PikoSyncConfig(void) {
    NSUserDefaults *d = PikoDefaults();
    // The settings spec/core-config.json lists (generated), then the derived ones,
    // exactly as the Android app's PikoCore.syncConfig sends them.
    NSMutableDictionary *json = PikoCoreConfig(d);
    NSString *blocked = [d stringForKey:@"country_blocked"] ?: @"";
    BOOL blockEnabled = [d boolForKey:@"country_block_enabled"] &&
        [blocked stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
    json[@"countryBlockEnabled"] = @(blockEnabled);
    json[@"blockedCountries"] = blockEnabled ? blocked : @"";
    json[@"mutedIds"] = [d stringForKey:@"piko_muted_ids"] ?: @"";
    json[@"me"] = @(PikoMe());
    NSString *s = JSONString(json);
    // Any write to Piko's defaults (the hidden-posts log too) lands here: send only changes.
    @synchronized (PikoDefaults()) {
        if (!s || [s isEqualToString:lastConfig]) return;
        lastConfig = s;
    }
    piko_update_config(s.UTF8String);
}

void PikoStart(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        PikoSettingsRegisterDefaults(PikoDefaults());
        NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                           inDomains:NSUserDomainMask] firstObject];
        [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
        piko_init([dir URLByAppendingPathComponent:@"piko_countries.db"].path.UTF8String);
        PikoSyncConfig();
        [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification
                                                        object:PikoDefaults()
                                                         queue:nil
                                                    usingBlock:^(__unused NSNotification *n) { PikoSyncConfig(); }];
        // Your id is known once the account is: send it again when the app is up.
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(__unused NSNotification *n) { PikoSyncConfig(); }];
    });
}

#pragma mark - Responses

/// The request's GraphQL "variables" JSON: the URL's query or the POST body.
static NSString *Variables(NSURLRequest *request) {
    NSURLComponents *c = [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO];
    for (NSURLQueryItem *q in c.queryItems) {
        if ([q.name isEqualToString:@"variables"]) return q.value;
    }
    NSData *body = request.HTTPBody;
    if (body.length) {
        id json = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        id vars = [json isKindOfClass:NSDictionary.class] ? json[@"variables"] : nil;
        if ([vars isKindOfClass:NSString.class]) return vars;
        if ([vars isKindOfClass:NSDictionary.class]) return JSONString(vars);
    }
    return nil;
}

/// "…/graphql/<hash>/HomeTimeline?…" → "HomeTimeline"
static NSString *request_op(NSString *url) {
    NSString *path = [NSURL URLWithString:url].path ?: url;
    return path.lastPathComponent;
}

static void ApplyEffects(const char *effects) {
    NSData *d = [NSData dataWithBytes:effects length:strlen(effects)];
    NSDictionary *fx = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![fx isKindOfClass:NSDictionary.class]) return;
    for (NSArray *log in fx[@"logs"]) {
        if (![log isKindOfClass:NSArray.class] || log.count < 3) continue;
        id user = log[1], text = log[2];
        PikoHiddenLogRecord(log[0], [user isKindOfClass:NSString.class] ? user : nil,
                            [text isKindOfClass:NSString.class] ? text : nil);
    }
    for (NSArray *e in fx[@"learned"]) {
        if ([e isKindOfClass:NSArray.class] && e.count >= 3) PikoLookupContribute(e[0], e[1], [e[2] boolValue]);
    }
    for (NSString *h in fx[@"lookups"]) {
        if ([h isKindOfClass:NSString.class]) PikoLookupRequest(h);
    }
}

/// Debug ("piko_debug" on): each GraphQL response with its request and the core's config goes to
/// tmp/piko-capture, the newest 300 kept, so it can be replayed through the same core on a computer
/// (core/examples/replay.rs). Also logs how long the core took.
static void Capture(NSString *url, NSString *variables, NSData *body, size_t outLen, uint64_t ns) {
    static dispatch_queue_t q;
    static unsigned long seq;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("piko.capture", DISPATCH_QUEUE_SERIAL); });
    NSString *config = lastConfig ?: @"{}";
    NSLog(@"[piko] %.2f ms %lu→%zu B %@", ns / 1e6, (unsigned long)body.length, outLen, request_op(url));
    dispatch_async(q, ^{
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"piko-capture"];
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *base = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%013.0f-%04lu",
                                                             NSDate.date.timeIntervalSince1970 * 1000, seq++ % 10000]];
        NSDictionary *meta = @{@"url": url, @"variables": variables ?: NSNull.null, @"config": config,
                               @"ns": @(ns), @"in": @(body.length), @"out": @(outLen)};
        [[NSJSONSerialization dataWithJSONObject:meta options:0 error:nil] writeToFile:[base stringByAppendingString:@".json"] atomically:NO];
        [body writeToFile:[base stringByAppendingString:@".body"] atomically:NO];
        NSArray *all = [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)];
        for (NSUInteger i = 0; all.count > 600 && i < all.count - 600; i++)
            [fm removeItemAtPath:[dir stringByAppendingPathComponent:all[i]] error:nil];
    });
}

NSData *PikoRewrite(NSURLRequest *request, NSData *data) {
    if (data.length == 0) return nil;
    NSString *url = request.URL.absoluteString;
    if ([url rangeOfString:@"/graphql/"].location == NSNotFound) return nil;
    uint8_t *out = NULL;
    size_t outLen = 0;
    char *effects = NULL;
    NSString *variables = Variables(request);
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    int32_t changed = piko_rewrite_request(url.UTF8String, variables.UTF8String, data.bytes, data.length,
                                           &out, &outLen, &effects);
    uint64_t ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0;
    if ([PikoDefaults() boolForKey:@"piko_debug"]) Capture(url, variables, data, changed == 1 ? outLen : data.length, ns);
    if (effects) {
        ApplyEffects(effects);
        piko_free_string(effects);
    }
    if (changed != 1 || !out) return nil;
    NSData *result = [NSData dataWithBytes:out length:outLen];
    piko_free_bytes(out, outLen);
    return result;
}
