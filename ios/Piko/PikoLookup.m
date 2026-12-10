#import "PikoLookup.h"
#import <stdatomic.h>
#import "PikoBridge.h"
#import "piko_core.h"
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
    if (!handles.count || ![PikoDefaults() boolForKey:@"country_cloud_lookup"]) return;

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
            }
            if (changed) PikoCountriesChanged();
            ScheduleCloud(kDelay);
        });
    }] resume];
}

void PikoLookupRequest(NSString *handle) {
    if (!handle.length) return;
    dispatch_async(Queue(), ^{
        if (!cloudQueue) cloudQueue = [NSMutableOrderedSet orderedSet];
        if (![PikoDefaults() boolForKey:@"country_cloud_lookup"]) return;
        if (!piko_store_needs(handle.UTF8String, PIKO_SOURCE_CLOUD, NowMs())) return;
        [cloudQueue addObject:handle];
        ScheduleCloud(kFastDelay);
    });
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
