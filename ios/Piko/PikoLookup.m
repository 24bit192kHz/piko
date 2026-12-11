#import "PikoLookup.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdatomic.h>
#import "PikoBridge.h"
#import "piko_core.h"
#import "PikoMenu.h"
#ifdef PIKO_DEV
#import "PikoDevLogin.h"
#endif

// The Android app's numbers (CountryLookup.java).
static NSString *const kLookupURL = @"https://x-posed-cache.xaitax.workers.dev/lookup?users=";
static NSString *const kContributeURL = @"https://x-posed-cache.xaitax.workers.dev/contribute";
static const NSUInteger kBatch = 100;
static const double kDelay = 1.5, kFastDelay = 0.2, kBackoff = 300;
static const NSUInteger kMaxPerMinute = 30;
static const double kContributeDelay = 10, kContributeAgain = 86400, kContributeBackoff = 300;
static const NSUInteger kContributeBatch = 200;

static dispatch_queue_t Queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("piko.lookup", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static NSURLSession *Session(void) {
    // Plain HTTPS without the app's cookies or headers: the cache never sees an X identity.
    static NSURLSession *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.HTTPCookieStorage = nil;
        c.HTTPShouldSetCookies = NO;
        c.URLCache = nil;
        c.timeoutIntervalForRequest = 15;
        s = [NSURLSession sessionWithConfiguration:c];
    });
    return s;
}

NSNotificationName const PikoCountriesChangedNotification = @"PikoCountriesChanged";

void PikoCountriesChanged(void) {
    static atomic_bool queued;
    if (atomic_exchange(&queued, true)) return;
    // Coalesced as Android's recheck (250 ms).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        atomic_store(&queued, false);
        [NSNotificationCenter.defaultCenter postNotificationName:PikoCountriesChangedNotification object:nil];
    });
}

static int64_t NowMs(void) { return (int64_t)(NSDate.date.timeIntervalSince1970 * 1000); }

#pragma mark - Shared cache

static NSMutableOrderedSet<NSString *> *cloudQueue;
static BOOL cloudScheduled;
static NSTimeInterval cloudPausedUntil, cloudWindowStart;
static NSUInteger cloudWindowCount;

static void FlushCloud(void);
static void QueueX(NSString *handle);

static void ScheduleCloud(double delay) {
    if (cloudScheduled || cloudQueue.count == 0) return;
    cloudScheduled = YES;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    double wait = MAX(now + delay, cloudPausedUntil) - now;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, wait) * NSEC_PER_SEC)), Queue(), ^{ FlushCloud(); });
}

static void FlushCloud(void) {
    cloudScheduled = NO;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (now - cloudWindowStart >= 60) {
        cloudWindowStart = now;
        cloudWindowCount = 0;
    }
    if (cloudWindowCount >= kMaxPerMinute) {
        cloudPausedUntil = MAX(cloudPausedUntil, cloudWindowStart + 60);
        ScheduleCloud(0);
        return;
    }
    cloudWindowCount++;
    NSMutableArray<NSString *> *handles = [NSMutableArray array];
    while (cloudQueue.count && handles.count < kBatch) {
        [handles addObject:cloudQueue.firstObject];
        [cloudQueue removeObjectAtIndex:0];
    }
    if (!handles.count) return;
    if (![PikoDefaults() boolForKey:@"country_cloud_lookup"]) {
        for (NSString *h in handles) QueueX(h);
        return;
    }

    NSMutableArray *encoded = [NSMutableArray array];
    for (NSString *h in handles) {
        [encoded addObject:[h stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: h];
    }
    NSURL *url = [NSURL URLWithString:[kLookupURL stringByAppendingString:[encoded componentsJoinedByString:@","]]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [[Session() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(Queue(), ^{
            NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
            NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (err || code < 200 || code >= 300 || ![json isKindOfClass:NSDictionary.class]) {
                cloudPausedUntil = NSDate.timeIntervalSinceReferenceDate + kBackoff;
                [cloudQueue addObjectsFromArray:handles];
                ScheduleCloud(kDelay);
                return;
            }
            NSDictionary *results = [json[@"results"] isKindOfClass:NSDictionary.class] ? json[@"results"] : nil;
            NSMutableArray<NSString *> *unknown = [NSMutableArray array];
            BOOL changed = NO;
            for (NSString *h in handles) {
                NSDictionary *e = results[h];
                if (!e) {
                    for (NSString *k in results) {
                        if ([k caseInsensitiveCompare:h] == NSOrderedSame) e = results[k];
                    }
                }
                NSString *country = [e isKindOfClass:NSDictionary.class] && [e[@"l"] isKindOfClass:NSString.class] ? e[@"l"] : nil;
                BOOL accurate = ![e isKindOfClass:NSDictionary.class] || !e[@"a"] || [e[@"a"] boolValue];
                changed |= piko_store_put(h.UTF8String, country.UTF8String, accurate, PIKO_SOURCE_CLOUD);
#ifdef PIKO_DEV
                PikoDevStorePut(h, country, accurate);
#endif
                if (!country) [unknown addObject:h];
            }
            if (changed) PikoCountriesChanged();
            for (NSString *h in unknown) QueueX(h);
            ScheduleCloud(kDelay);
        });
    }] resume];
}

static NSTimeInterval lastSeenAt;

void PikoLookupRequest(NSString *handle) {
    if (!handle.length) return;
    dispatch_async(Queue(), ^{
        lastSeenAt = NSDate.timeIntervalSinceReferenceDate;
        if (!cloudQueue) cloudQueue = [NSMutableOrderedSet orderedSet];
        if ([PikoDefaults() boolForKey:@"country_cloud_lookup"] && piko_store_needs(handle.UTF8String, PIKO_SOURCE_CLOUD, NowMs())) {
            [cloudQueue addObject:handle];
            ScheduleCloud(kFastDelay);
        } else {
            QueueX(handle);
        }
    });
}

#pragma mark - X (COUNTRY_X_LOOKUP)

// As Android's CountryLookup: a handle the shared cache doesn't know is asked of X (AboutProfileByScreenNameQuery,
// the query behind "About this account"), through X's own request signing for the signed-in account. X allows 50
// of these per 15 minutes per account; this spends 30, 1.5 s apart, newest handle first, only while posts are being
// seen, and stops until the window ends on any failure. An error answer is asked again in an hour, not in 30 days.
static NSString *const kXAboutURL = @"https://api.twitter.com/graphql/HIynt5JR8LxNmexRTYFn0w/AboutProfileByScreenNameQuery";
static const NSTimeInterval kXWindow = 15 * 60, kXGap = 1.5, kXActive = 2 * 60;
static const NSUInteger kXPerWindow = 30, kXQueueCap = 300;
static const int64_t kXRetryMs = 30LL * 86400000LL;

static NSMutableOrderedSet<NSString *> *xQueue;
static BOOL xScheduled;
static NSTimeInterval xWindowStart, xPausedUntil, lastXLookup;
static NSUInteger xWindowCount;

// X's signer and the account it last signed for (captured from X's own requests).
static __weak id gXAuthenticator;
static NSString *gXAccountID;

static void RunX(void);

static void ScheduleX(void) {
    if (xScheduled || xQueue.count == 0) return;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (now - xWindowStart >= kXWindow) {
        xWindowStart = now;
        xWindowCount = 0;
    }
    NSTimeInterval due = MAX(lastXLookup + kXGap, xPausedUntil);
    if (xWindowCount >= kXPerWindow) due = MAX(due, xWindowStart + kXWindow);
    xScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, due - now) * NSEC_PER_SEC)), Queue(), ^{ RunX(); });
}

static void QueueX(NSString *handle) {
    if (![PikoDefaults() boolForKey:@"country_x_lookup"]) return;
    if (!piko_store_needs(handle.UTF8String, PIKO_SOURCE_X, NowMs())) {
#ifdef PIKO_DEV
        PikoMenuLog([@"x lookup: not needed for " stringByAppendingString:handle]);
#endif
        return;
    }
    if (!xQueue) xQueue = [NSMutableOrderedSet orderedSet];
    [xQueue removeObject:handle];
    [xQueue addObject:handle]; // newest last: asked first
    while (xQueue.count > kXQueueCap) [xQueue removeObjectAtIndex:0];
    ScheduleX();
}

/// The answer's about_profile: @[country or NSNull, accurate], or nil for an error answer.
static NSArray *XAbout(NSDictionary *json) {
    NSDictionary *data = [json[@"data"] isKindOfClass:NSDictionary.class] ? json[@"data"] : nil;
    if (!data) return nil;
    id user = data[@"user_result_by_screen_name"];
    NSDictionary *result = [user isKindOfClass:NSDictionary.class] && [user[@"result"] isKindOfClass:NSDictionary.class] ? user[@"result"] : nil;
    NSDictionary *about = [result[@"about_profile"] isKindOfClass:NSDictionary.class] ? result[@"about_profile"] : nil;
    NSString *country = [about[@"account_based_in"] isKindOfClass:NSString.class] && [about[@"account_based_in"] length] ? about[@"account_based_in"] : nil;
    id acc = about[@"location_accurate"];
    BOOL accurate = ![acc isKindOfClass:NSNumber.class] || [acc boolValue];
    return @[ country ?: (id)NSNull.null, @(accurate) ];
}

static void RunX(void) {
    xScheduled = NO;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (![PikoDefaults() boolForKey:@"country_x_lookup"]) {
        [xQueue removeAllObjects];
        return;
    }
    // Only while the app is being used; resumes when posts are seen again.
    if (now - lastSeenAt > kXActive || xQueue.count == 0) return;
    id auth = gXAuthenticator;
    NSString *account = gXAccountID;
    if (!auth || !account.length) {  // X hasn't signed a request yet
        xPausedUntil = now + 5;
        ScheduleX();
        return;
    }
    if (now - xWindowStart >= kXWindow) {
        xWindowStart = now;
        xWindowCount = 0;
    }
    if (xWindowCount >= kXPerWindow || now < xPausedUntil) {
        ScheduleX();
        return;
    }
    NSString *handle = xQueue.lastObject;
    [xQueue removeObject:handle];
    if (!piko_store_needs(handle.UTF8String, PIKO_SOURCE_X, NowMs())) {
        ScheduleX();
        return;
    }
    xWindowCount++;
    lastXLookup = now;
    piko_store_mark_asked(handle.UTF8String, PIKO_SOURCE_X, NowMs());

    NSData *vars = [NSJSONSerialization dataWithJSONObject:@{@"screen_name": handle} options:0 error:nil];
    NSString *variables = [[NSString alloc] initWithData:vars encoding:NSUTF8StringEncoding];
    NSURLComponents *c = [NSURLComponents componentsWithString:kXAboutURL];
    c.queryItems = @[ [NSURLQueryItem queryItemWithName:@"variables" value:variables] ];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:c.URL];
    req.HTTPMethod = @"GET";
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    void (^fail)(NSString *) = ^(NSString *why) {
        dispatch_async(Queue(), ^{
#ifdef PIKO_DEV
            PikoMenuLog([NSString stringWithFormat:@"x lookup: %@ failed (%@)", handle, why]);
#endif
            xPausedUntil = xWindowStart + kXWindow;
            ScheduleX();
        });
    };
    SEL sign = @selector(signRequest:parameters:accountID:authContext:completion:);
    if (![auth respondsToSelector:sign]) return fail(@"no signer");
    void (^signed_)(NSString *, NSError *) = ^(NSString *authorization, NSError *error) {
        if (!authorization.length || error) return fail(@"signing");
        [req setValue:authorization forHTTPHeaderField:@"Authorization"];
        [[Session() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            dispatch_async(Queue(), ^{
                NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
                if (err || code == 429 || code == 401 || code == 403 || code >= 500 || code == 0) {
                    fail([NSString stringWithFormat:@"HTTP %ld", (long)code]);
                    return;
                }
                NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                NSArray *about = [json isKindOfClass:NSDictionary.class] ? XAbout(json) : nil;
                if (!about) {
                    // An error answer: ask X again in an hour, not in 30 days.
                    piko_store_mark_asked(handle.UTF8String, PIKO_SOURCE_X, NowMs() - kXRetryMs + 3600000LL);
#ifdef PIKO_DEV
                    PikoMenuLog([NSString stringWithFormat:@"x lookup: %@ error answer HTTP %ld", handle, (long)code]);
#endif
                } else {
                    NSString *country = about[0] == NSNull.null ? nil : about[0];
                    BOOL accurate = [about[1] boolValue];
                    if (piko_store_put(handle.UTF8String, country.UTF8String, accurate, PIKO_SOURCE_X)) PikoCountriesChanged();
#ifdef PIKO_DEV
                    PikoMenuLog([NSString stringWithFormat:@"x lookup: %@ -> %@%@", handle, country ?: @"(none)", accurate ? @"" : @" (inaccurate)"]);
                    PikoDevStorePut(handle, country, accurate);
#endif
                    if (country) PikoLookupContribute(handle, country, accurate);
                }
                ScheduleX();
            });
        }] resume];
    };
    @try {
        ((void (*)(id, SEL, id, id, id, id, id))objc_msgSend)(auth, sign, req, @{@"variables": variables}, account, nil, signed_);
    } @catch (__unused id e) {
        fail(@"signer threw");
    }
}

// X's signer: remembered whenever X signs one of its own requests for an account.
static void (*XSignOrig)(id, SEL, id, id, id, id, id);
static void XSign(id self, SEL _cmd, id request, id params, id accountID, id authContext, id completion) {
    if ([accountID isKindOfClass:NSString.class] && [accountID length]) {
        gXAuthenticator = self;
        gXAccountID = [accountID copy];
    }
    XSignOrig(self, _cmd, request, params, accountID, authContext, completion);
}

__attribute__((constructor)) static void XSignInit(void) {
    Class c = objc_getClass("TFSTwitterAPIAuthenticator");
    Method m = c ? class_getInstanceMethod(c, @selector(signRequest:parameters:accountID:authContext:completion:)) : NULL;
    if (m && strcmp(method_getTypeEncoding(m), "v56@0:8@16@24@32@40@?48") == 0) XSignOrig = (void *)method_setImplementation(m, (IMP)XSign);
}

#pragma mark - Contributions

static NSMutableDictionary<NSString *, NSDictionary *> *contributeQueue;
static NSMutableDictionary<NSString *, NSArray *> *contributed; // handle -> @[country, date]
static BOOL contributeScheduled;
static NSTimeInterval contributePausedUntil;

static void FlushContributions(void);

static void ScheduleContributions(double delay) {
    if (contributeScheduled || contributeQueue.count == 0) return;
    contributeScheduled = YES;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    double wait = MAX(now + delay, contributePausedUntil) - now;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, wait) * NSEC_PER_SEC)), Queue(), ^{ FlushContributions(); });
}

static void FlushContributions(void) {
    contributeScheduled = NO;
    if (![PikoDefaults() boolForKey:@"country_contribute"]) {
        [contributeQueue removeAllObjects];
        return;
    }
    NSMutableDictionary *batch = [NSMutableDictionary dictionary];
    for (NSString *h in contributeQueue.allKeys) {
        if (batch.count >= kContributeBatch) break;
        batch[h] = contributeQueue[h];
        [contributeQueue removeObjectForKey:h];
    }
    if (!batch.count) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kContributeURL]];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"entries": batch} options:0 error:nil];
    [[Session() dataTaskWithRequest:req completionHandler:^(__unused NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(Queue(), ^{
            NSInteger code = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
            if (err || code < 200 || code >= 300) {
                contributePausedUntil = NSDate.timeIntervalSinceReferenceDate + kContributeBackoff;
                for (NSString *h in batch) {
                    if (!contributeQueue[h]) contributeQueue[h] = batch[h];
                }
            } else {
                for (NSString *h in batch) contributed[h] = @[batch[h][@"l"], NSDate.date];
            }
            ScheduleContributions(kContributeDelay);
        });
    }] resume];
}

void PikoLookupContribute(NSString *handle, NSString *country, BOOL accurate) {
    if (!handle.length || !country.length) return;
    dispatch_async(Queue(), ^{
        if (![PikoDefaults() boolForKey:@"country_contribute"]) return;
        if (!contributeQueue) contributeQueue = [NSMutableDictionary dictionary];
        if (!contributed) contributed = [NSMutableDictionary dictionary];
        NSArray *last = contributed[handle];
        if (last && [last[0] isEqualToString:country] && -[last[1] timeIntervalSinceNow] < kContributeAgain) return;
        NSString *l = country.length > 60 ? [country substringToIndex:60] : country;
        contributeQueue[handle] = @{@"l": l, @"a": @(accurate)};
        ScheduleContributions(contributeQueue.count >= kContributeBatch ? 0 : kContributeDelay);
    });
}
