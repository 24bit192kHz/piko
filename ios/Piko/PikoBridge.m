#import "PikoBridge.h"
#import <UIKit/UIKit.h>
#import <time.h>
#import "PikoCore.h"
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import "PikoSettings.gen.h"
#import "PikoLookup.h"
#import "PikoHiddenLog.h"
#import "PikoMenu.h"

void PikoDeletedPage(NSString *postID);
#ifdef PIKO_DEV
#import "PikoDevLogin.h"
#endif

NSUserDefaults *PikoDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = [[NSUserDefaults alloc] initWithSuiteName:@"piko"];
    });
    return defaults;
}

#pragma mark - Strings

NSBundle *PikoBundle(void) {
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

NSString *PikoXText(NSString *where, NSString *key) {
    NSArray *p = [where componentsSeparatedByString:@"/"];
    NSBundle *in = NSBundle.mainBundle;
    if (p.count == 2) in = [NSBundle bundleWithPath:[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:p.firstObject]];
    NSBundle *b = [NSBundle bundleWithPath:[in pathForResource:p.lastObject ofType:@"bundle"]];
    if (!b) return nil;
    NSString *t = [b localizedStringForKey:key value:nil table:nil];
    if (t.length && ![t isEqualToString:key]) return t;
    // X's tables leave some keys out in some languages (German has no DARK_MODE_SYSTEM); X then shows English.
    NSString *en = [b pathForResource:@"Localizable" ofType:@"strings" inDirectory:nil forLocalization:@"en"];
    id v = en ? [NSDictionary dictionaryWithContentsOfFile:en][key] : nil;
    return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}

/// One of Piko's string tables, read from the file: NSBundle's lookup is hooked by NeoFreeBird's "Twitter names"
/// option, which renames words in every bundle but its own ("Premium" became "Blue" on the Piko screen). Piko's
/// texts are Android's, so they skip that renaming.
static NSDictionary<NSString *, NSString *> *PikoTable(NSString *localization) {
    NSString *p = localization ? [PikoBundle() pathForResource:@"Piko" ofType:@"strings" inDirectory:nil
                                               forLocalization:localization] : nil;
    NSDictionary *d = p ? [NSDictionary dictionaryWithContentsOfFile:p] : nil;
    return [d isKindOfClass:NSDictionary.class] ? d : @{};
}

NSString *PikoString(NSString *key) {
    if (key.length == 0) return @"";
    static NSDictionary<NSString *, NSString *> *mine, *english;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = PikoBundle();
        NSString *lang = [NSBundle preferredLocalizationsFromArray:bundle.localizations
                                                    forPreferences:NSLocale.preferredLanguages].firstObject;
        mine = PikoTable(lang);
        english = PikoTable(@"en");  // a string not translated yet: English, as on Android
    });
    id s = mine[key];
    if ([s isKindOfClass:NSString.class] && [s length]) return s;
    s = english[key];
    return [s isKindOfClass:NSString.class] && [s length] ? s : key;
}

#pragma mark - Self-test (test builds only)

#ifdef PIKO_SELFTEST
#import <QuartzCore/QuartzCore.h>

static NSString *selfTestSummary;

static NSString *Fnv(const uint8_t *p, size_t n) {
    uint64_t h = 0xcbf29ce484222325ULL;
    for (size_t i = 0; i < n; i++) {
        h ^= p[i];
        h *= 0x100000001b3ULL;
    }
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)h];
}

static NSUInteger CountEntries(const uint8_t *p, size_t n) {
    static const char needle[] = "\"entryId\"";
    const size_t k = sizeof(needle) - 1;
    NSUInteger c = 0;
    for (size_t i = 0; i + k <= n; i++) {
        if (p[i] == '"' && memcmp(p + i, needle, k) == 0) c++;
    }
    return c;
}

/// Replays ios/selftest/selftest.json (written by the core on Linux, i.e. the
/// Android build's code) through the same call the response hook makes, before
/// X sends any request. Fingerprints must match run for run.
static NSString *PikoSelfTestRun(void) {
    NSString *dir = [PikoBundle().bundlePath stringByAppendingPathComponent:@"selftest"];
    NSData *planData = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"selftest.json"]];
    NSDictionary *plan = planData ? [NSJSONSerialization JSONObjectWithData:planData options:0 error:nil] : nil;
    if (!plan) return @"Piko self-test: no selftest.json in Piko.bundle";

    NSString *db = [NSTemporaryDirectory() stringByAppendingPathComponent:@"piko_selftest.db"];
    for (NSString *ext in @[@"", @"-wal", @"-shm"]) {
        [NSFileManager.defaultManager removeItemAtPath:[db stringByAppendingString:ext] error:nil];
    }
    piko_init(db.UTF8String);
    for (NSArray *seed in plan[@"seeds"]) {
        piko_store_put([seed[0] UTF8String], [seed[1] UTF8String], true, PIKO_SOURCE_X);
    }
    NSMutableDictionary *configs = [NSMutableDictionary dictionary];
    for (NSDictionary *c in plan[@"configs"]) configs[c[@"name"]] = c[@"json"];
    NSMutableDictionary<NSString *, NSData *> *bodies = [NSMutableDictionary dictionary];
    for (NSString *f in plan[@"fixtures"]) {
        bodies[f] = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
    }

    NSArray *runs = plan[@"runs"];
    NSMutableArray<NSNumber *> *ms = [NSMutableArray array];
    NSMutableArray *misses = [NSMutableArray array];
    NSString *current = nil;
    NSUInteger ok = 0;
    double bytes = 0;
    for (NSDictionary *run in runs) {
        if (![run[@"config"] isEqual:current]) {
            current = run[@"config"];
            piko_update_config([configs[current] UTF8String]);
        }
        NSData *body = bodies[run[@"fixture"]];
        if (!body.length) {
            [misses addObject:[NSString stringWithFormat:@"missing %@", run[@"fixture"]]];
            continue;
        }
        id vars = run[@"variables"];
        uint8_t *out = NULL;
        size_t outLen = 0;
        char *fx = NULL;
        CFTimeInterval t0 = CACurrentMediaTime();
        int32_t rc = piko_rewrite_request([run[@"url"] UTF8String], [vars isKindOfClass:NSString.class] ? [vars UTF8String] : NULL,
                                          body.bytes, body.length, &out, &outLen, &fx);
        [ms addObject:@((CACurrentMediaTime() - t0) * 1000.0)];
        bytes += body.length;
        const uint8_t *res = rc == 1 && out ? out : body.bytes;
        size_t resLen = rc == 1 && out ? outLen : body.length;
        NSString *hash = Fnv(res, resLen);
        NSUInteger entries = CountEntries(res, resLen);
        NSUInteger logs = 0;
        if (fx) {
            NSDictionary *e = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:fx length:strlen(fx)] options:0 error:nil];
            logs = [e[@"logs"] count];
            piko_free_string(fx);
        }
        if (out) piko_free_bytes(out, outLen);
        BOOL same = [hash isEqualToString:run[@"hash"]] && (rc == 1) == [run[@"changed"] boolValue] &&
                    logs == [run[@"logs"] unsignedIntegerValue] && entries == [run[@"entries"] unsignedIntegerValue];
        if (same) {
            ok++;
        } else if (misses.count < 5) {
            [misses addObject:[NSString stringWithFormat:@"%@ %@ %@: hash %@/%@ logs %lu/%@ entries %lu/%@", current,
                               run[@"fixture"], [run[@"url"] lastPathComponent], hash, run[@"hash"], (unsigned long)logs,
                               run[@"logs"], (unsigned long)entries, run[@"entries"]]];
        }
    }
    NSArray *sorted = [ms sortedArrayUsingSelector:@selector(compare:)];
    double median = sorted.count ? [sorted[sorted.count / 2] doubleValue] : 0;
    double p95 = sorted.count ? [sorted[MIN(sorted.count - 1, sorted.count * 95 / 100)] doubleValue] : 0;
    double max = sorted.count ? [sorted.lastObject doubleValue] : 0;
    double total = [[ms valueForKeyPath:@"@sum.self"] doubleValue];
    NSString *summary = [NSString stringWithFormat:
        @"%@ %lu/%lu runs match the Android core.\n%.1f MB in %.0f ms: median %.2f ms, p95 %.2f ms, max %.2f ms per response (avg %.0f KB).%@%@",
        ok == runs.count ? @"PASS" : @"FAIL", (unsigned long)ok, (unsigned long)runs.count, bytes / 1e6, total, median, p95, max,
        runs.count ? bytes / runs.count / 1024 : 0, misses.count ? @"\n" : @"", [misses componentsJoinedByString:@"\n"]];
    NSLog(@"[Piko self-test] %@", summary);
    NSURL *docs = [[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] firstObject];
    [summary writeToURL:[docs URLByAppendingPathComponent:@"piko-selftest.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return summary;
}

static void PikoSelfTestShow(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIWindow *w = nil;
            for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
                if ([s isKindOfClass:UIWindowScene.class]) w = ((UIWindowScene *)s).windows.firstObject ?: w;
            }
            UIViewController *top = w.rootViewController;
            while (top.presentedViewController) top = top.presentedViewController;
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Piko self-test" message:selfTestSummary
                                                                preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [top presentViewController:a animated:YES completion:nil];
        });
    });
}
#endif

#pragma mark - Settings

static NSString *JSONString(id obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    return d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
}

/// Your account id, for the rules that need it (0 until known).
static long long PikoMe(void) {
    // X's host controller only on the main thread (the first config is sent from the core's opening queue).
    if (NSThread.isMainThread) @try {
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
    // X 12.50 has no host-controller account getter: the signed-in session's twid cookie
    // ("u=<id>", which NeoFreeBird's login sets) names the same account.
    for (NSHTTPCookie *c in NSHTTPCookieStorage.sharedHTTPCookieStorage.cookies) {
        if (![c.name isEqualToString:@"twid"] || ![c.domain hasSuffix:@"x.com"]) continue;
        NSString *v = [c.value.stringByRemovingPercentEncoding stringByTrimmingCharactersInSet:
                       [NSCharacterSet characterSetWithCharactersInString:@"\""]];
        NSRange eq = [v rangeOfString:@"="];
        long long id_ = (eq.location == NSNotFound ? v : [v substringFromIndex:eq.location + 1]).longLongValue;
        if (id_ > 0) return id_;
    }
    return 0;
}

static NSString *lastConfig; // the config the core has now (also written with each capture)
static BOOL haveMe;          // your account id has reached the core

void PikoSyncConfig(void) {
    PikoWaitReady();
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
    // Explore tabs to hide (CUSTOM_EXPLORE_TABS): a list setting, sent comma-joined.
    id tabs = [d objectForKey:@"customisation_explore_tabs"];
    json[@"exploreTabsHidden"] = [tabs isKindOfClass:NSArray.class] ? [tabs componentsJoinedByString:@","]
                               : [tabs isKindOfClass:NSString.class] ? tabs : @"";
    // Search type-ahead sections to empty (CUSTOM_SEARCH_TYPE_AHEAD), comma-joined like the above.
    id ahead = [d objectForKey:@"customisation_search_type_ahead"];
    json[@"typeaheadHidden"] = [ahead isKindOfClass:NSArray.class] ? [ahead componentsJoinedByString:@","]
                             : [ahead isKindOfClass:NSString.class] ? ahead : @"";
    json[@"deletedQuoteText"] = PikoString(@"piko_deleted_quote");
    long long me = PikoMe();
    haveMe = me > 0;
    json[@"me"] = @(me);
    NSString *s = JSONString(json);
    // Any write to Piko's defaults (the hidden-posts log too) lands here: send only changes.
    @synchronized (PikoDefaults()) {
        if (!s || [s isEqualToString:lastConfig]) return;
        lastConfig = s;
    }
    piko_update_config(s.UTF8String);
}

/// NeoFreeBird's settings whose Android counterparts are on by default (Settings.java): their defaults here,
/// in the registration domain, so a choice made in the settings still wins. NeoFreeBird reads them from
/// the standard defaults and falls back to its own default only when nothing is there.
static void PikoRegisterNFBDefaults(void) {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        @"download_highest_quality": @YES,  // VID_NATIVE_DOWNLOADER_AUTODOWNLOAD_HIGHEST_VIDEO_RES
        @"no_history": @YES,                // MISC_PAUSE_SEARCH_SUGGESTIONS
        @"upload_full_hd_videos": @YES,     // MEDIA_HD_UPLOADS
        @"disable_immersive_scroll": @YES,  // TIMELINE_HIDE_IMMERSIVE_PLAYER
        @"tweet_to_image": @YES,            // SHARE_IMAGE_ENABLED
        @"direct_save": @YES,               // Android saves downloads without asking
        @"default_reply_sort": @1,          // REPLY_SORTING_LAST_FILTER: Android starts on Relevance
        @"undo_tweet_timeout": @0,          // NATIVE_UNDO_POSTS: off on Android until turned on (then 10 s)
        @"sharing_domain": @"x.com",        // CUSTOM_SHARING_DOMAIN: Android shares x.com links by default
    }];
}

__attribute__((constructor)) static void PikoNFBDefaultsInit(void) { PikoRegisterNFBDefaults(); }

static dispatch_group_t gPikoReady;
static dispatch_queue_t gPikoInitQueue;
static char gPikoInitKey;

void PikoWaitReady(void) {
    // On the opening queue itself the core is being opened: no waiting there.
    if (gPikoReady && !dispatch_get_specific(&gPikoInitKey)) dispatch_group_wait(gPikoReady, DISPATCH_TIME_FOREVER);
}

static void PikoResponseLogStart(void);

/// SHARE_IMAGE_AUTOCLEANUP (share_image_autocleanup): as Android deletes its shared-post captures older than a day at
/// launch, the post images NeoFreeBird shares or saves (NSTemporaryDirectory/<UUID>.png) go after 24 hours.
static void PikoSweepSharedImages(void) {
    if (![PikoDefaults() boolForKey:@"share_image_autocleanup"]) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *tmp = [NSURL fileURLWithPath:NSTemporaryDirectory()];
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-24 * 3600];
    for (NSURL *f in [fm contentsOfDirectoryAtURL:tmp includingPropertiesForKeys:@[ NSURLContentModificationDateKey ] options:0 error:nil]) {
        NSString *name = f.lastPathComponent;
        if (![name.pathExtension.lowercaseString isEqualToString:@"png"] || ![[NSUUID alloc] initWithUUIDString:name.stringByDeletingPathExtension]) continue;
        NSDate *m = nil;
        [f getResourceValue:&m forKey:NSURLContentModificationDateKey error:nil];
        if (m && [m compare:cutoff] == NSOrderedAscending) [fm removeItemAtURL:f error:nil];
    }
}

/// Opens the core: Piko's settings and their defaults, the country store, the first config. Off the main thread
/// while X launches (it took ~0.4 s of the emulated iPhone's main thread): calls into the core wait for it.
static void PikoOpen(void) {
    PikoSettingsRegisterDefaults(PikoDefaults());
#ifdef PIKO_DEV
    // Dev builds: settings for a device test, from Documents/piko-set.plist (applied once).
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *set = [docs URLByAppendingPathComponent:@"piko-set.plist"];
    NSDictionary *values = [NSDictionary dictionaryWithContentsOfURL:set];
    // "__reset": back to Piko's defaults first (the test sets only what it names).
    if ([values[@"__reset"] boolValue]) [PikoDefaults() removePersistentDomainForName:@"piko"];
    [values enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
        if (![k hasPrefix:@"__"]) [PikoDefaults() setObject:v forKey:k];
    }];
    if (values) [NSFileManager.defaultManager removeItemAtURL:set error:nil];
#endif
#ifdef PIKO_DEV
    // Dev builds: in Documents with the captures, so a replay can use the phone's own store.
    NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory
                                                       inDomains:NSUserDomainMask] firstObject];
#else
    NSURL *dir = [[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                       inDomains:NSUserDomainMask] firstObject];
#endif
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
#ifdef PIKO_DEV
    PikoDevSnapshotStore([dir URLByAppendingPathComponent:@"piko_countries.db"]);
#endif
    piko_init([dir URLByAppendingPathComponent:@"piko_countries.db"].path.UTF8String);
    PikoSyncConfig();
    PikoSweepSharedImages();
    PikoResponseLogStart();
}

void PikoStart(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
#ifdef PIKO_SELFTEST
        // Test builds open the core at once, the self-test first: before X sends anything, and the core keeps the
        // first database it opens (the seeded test one).
        PikoSettingsRegisterDefaults(PikoDefaults());
        selfTestSummary = PikoSelfTestRun();
        PikoOpen();
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(__unused NSNotification *n) { PikoSelfTestShow(); }];
#else
        gPikoReady = dispatch_group_create();
        gPikoInitQueue = dispatch_queue_create("piko.open", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
        dispatch_queue_set_specific(gPikoInitQueue, &gPikoInitKey, &gPikoInitKey, NULL);
        dispatch_group_async(gPikoReady, gPikoInitQueue, ^{ PikoOpen(); });
#endif
#ifdef PIKO_DEV
        dispatch_group_notify(gPikoReady ?: dispatch_group_create(), dispatch_get_main_queue(), ^{ PikoDevLoginInstall(); });
#endif
        [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(NSNotification *n) { if (n.object == PikoDefaults()) PikoSyncConfig(); }];
        // Your id is known once the account is: send it again when the app is up.
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(__unused NSNotification *n) { PikoSyncConfig(); }];
    });
}

#pragma mark - NeoFreeBird's symbols

void *PikoNFBSymbol(const char *name) {
    // One pass over BHTwitter.dylib's symbol table (it keeps its local symbols), for the names Piko uses: X's methods
    // under NeoFreeBird's feature-switch hooks (__logos_orig$_ungrouped$TFS…) and the web helper's state.
    static NSDictionary<NSString *, NSValue *> *found;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static const char *const exact[] = { "_WebHelperInFlight", "_WebHelperWebView" };
        static const char prefix[] = "__logos_orig$_ungrouped$TFS";
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *path = _dyld_get_image_name(i);
            if (!path || !strstr(path, "/BHTwitter.dylib")) continue;
            const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(i);
            intptr_t slide = _dyld_get_image_vmaddr_slide(i);
            const struct load_command *lc = (const struct load_command *)(h + 1);
            const struct symtab_command *st = NULL;
            uintptr_t linkedit = 0;
            for (uint32_t c = 0; c < h->ncmds; c++, lc = (const struct load_command *)((const char *)lc + lc->cmdsize)) {
                if (lc->cmd == LC_SYMTAB) st = (const struct symtab_command *)lc;
                else if (lc->cmd == LC_SEGMENT_64 && !strcmp(((const struct segment_command_64 *)lc)->segname, "__LINKEDIT")) {
                    const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
                    linkedit = (uintptr_t)(seg->vmaddr + slide - seg->fileoff);
                }
            }
            if (!st || !linkedit) break;
            const struct nlist_64 *syms = (const struct nlist_64 *)(linkedit + st->symoff);
            const char *strs = (const char *)(linkedit + st->stroff);
            for (uint32_t k = 0; k < st->nsyms; k++) {
                if (syms[k].n_type & N_STAB || !syms[k].n_value || syms[k].n_un.n_strx >= st->strsize) continue;
                const char *n = strs + syms[k].n_un.n_strx;
                BOOL want = !strncmp(n, prefix, sizeof prefix - 1);
                for (size_t e = 0; !want && e < sizeof exact / sizeof *exact; e++) want = !strcmp(n, exact[e]);
                if (want) out[@(n)] = [NSValue valueWithPointer:(void *)(syms[k].n_value + slide)];
            }
            break;
        }
        found = out;
    });
    return [found[@(name)] pointerValue];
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
    if ([fx[@"countriesChanged"] boolValue] || [fx[@"learned"] count]) PikoCountriesChanged();
    if ([fx[@"deletedPage"] isKindOfClass:NSString.class]) PikoDeletedPage(fx[@"deletedPage"]);
}

/// Debug ("piko_debug" on): each GraphQL response with its request and the core's config goes to
/// tmp/piko-capture, the newest 300 kept, so it can be replayed through the same core on a computer
/// (core/examples/replay.rs). Also logs how long the core took.
static uint64_t CaptureFnv(const uint8_t *b, size_t n) {
    uint64_t h = 0xcbf29ce484222325ULL;
    for (size_t i = 0; i < n; i++) { h ^= b[i]; h *= 0x100000001b3ULL; }
    return h;
}

static BOOL CaptureOn(void) {
#ifdef PIKO_DEV
    return YES;
#else
    return [PikoDefaults() boolForKey:@"piko_debug"];
#endif
}

static void Capture(NSString *url, NSString *variables, NSData *body, size_t outLen, uint64_t outHash, uint64_t ns, long long startMs) {
    static dispatch_queue_t q;
    static unsigned long seq;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("piko.capture", DISPATCH_QUEUE_SERIAL); });
    NSString *config = lastConfig ?: @"{}";
    NSLog(@"[piko] %.2f ms %lu→%zu B %@", ns / 1e6, (unsigned long)body.length, outLen, request_op(url));
    dispatch_async(q, ^{
#ifdef PIKO_DEV
        // Dev builds share Documents (UIFileSharingEnabled) so a computer can pull the captures.
        NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject
                         stringByAppendingPathComponent:@"piko-capture"];
#else
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"piko-capture"];
#endif
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *base = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%013.0f-%04lu",
                                                             NSDate.date.timeIntervalSince1970 * 1000, seq++ % 10000]];
        NSDictionary *meta = @{@"url": url, @"variables": variables ?: NSNull.null, @"config": config,
                               @"ns": @(ns), @"in": @(body.length), @"out": @(outLen), @"t": @(startMs),
                               @"hash": [NSString stringWithFormat:@"%016llx", outHash]};
        [[NSJSONSerialization dataWithJSONObject:meta options:0 error:nil] writeToFile:[base stringByAppendingString:@".json"] atomically:NO];
        [body writeToFile:[base stringByAppendingString:@".body"] atomically:NO];
        NSArray *all = [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)];
        for (NSUInteger i = 0; all.count > 600 && i < all.count - 600; i++)
            [fm removeItemAtPath:[dir stringByAppendingPathComponent:all[i]] error:nil];
    });
}

// LOG_RES (logging_response) and LOG_RES_OVRD (logging_response_overwrite_file), as Android's ResponseLogger: each
// server response X loads through Piko (GraphQL, search type-ahead) is appended to Server-Response-Log.txt, except
// token answers; with "overwrite" the file starts empty at each launch. Android writes it to Download/Piko; here it
// is in Piko's cache folder and the Logging section shares it (X's Documents folder holds its sign-in data, so it is
// not opened to the Files app).
NSURL *PikoResponseLogURL(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [[caches URLByAppendingPathComponent:@"Piko" isDirectory:YES] URLByAppendingPathComponent:@"Server-Response-Log.txt"];
}

static dispatch_queue_t PikoResponseLogQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("piko.response-log", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static void PikoResponseLogStart(void) {
    if (![PikoDefaults() boolForKey:@"logging_response_overwrite_file"]) return;
    dispatch_async(PikoResponseLogQueue(), ^{
        [NSFileManager.defaultManager removeItemAtURL:PikoResponseLogURL() error:nil];
    });
}

static void PikoResponseLog(NSData *body) {
    if (![PikoDefaults() boolForKey:@"logging_response"] || body.length < 16) return;
    const char *b = body.bytes;
    if (!strncmp(b + 2, "session_token", 13) || !strncmp(b + 2, "guest_token", 11)) return;
    NSData *copy = [body copy];
    dispatch_async(PikoResponseLogQueue(), ^{
        NSURL *url = PikoResponseLogURL();
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtURL:url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        if (![fm fileExistsAtPath:url.path]) [NSData.data writeToURL:url atomically:NO];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingToURL:url error:nil];
        [h seekToEndOfFile];
        [h writeData:copy];
        [h writeData:[@"\n\n" dataUsingEncoding:NSUTF8StringEncoding]];
        [h closeFile];
    });
}

#ifdef PIKO_DEV
/// Dev builds: Documents/piko-fake-deleted holds a post id; its page's answers become X's answer for a deleted post
/// (the post's entry without the post), the deleted-post page test without deleting anything.
static NSData *DevFakeDeleted(NSString *url, NSString *variables, NSData *data) {
    if ([url rangeOfString:@"/ConversationTimeline"].location == NSNotFound) return data;
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *fake = [[NSString stringWithContentsOfFile:[docs stringByAppendingPathComponent:@"piko-fake-deleted"]
                                                encoding:NSUTF8StringEncoding error:nil]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!fake.length || [variables rangeOfString:[NSString stringWithFormat:@"\"focal_tweet_id\":\"%@\"", fake]].location == NSNotFound ||
        [variables rangeOfString:@"\"cursor\""].location != NSNotFound)
        return data;
    NSString *gone = [NSString stringWithFormat:
        @"{\"data\":{\"threaded_conversation_with_injections_v2\":{\"id\":\"RankedRepliesProduct-Timeline\",\"instructions\":["
        @"{\"__typename\":\"TimelineClearCache\"},{\"__typename\":\"TimelineAddEntries\",\"entries\":[{\"content\":"
        @"{\"__typename\":\"TimelineTimelineItem\",\"client_event_info\":{\"component\":\"tweet\",\"element\":\"tweet\"},"
        @"\"content\":{\"__typename\":\"TimelineTweet\",\"timeline_tweet_display_type\":\"Tweet\",\"tweet_results\":"
        @"{\"rest_id\":\"%@\"}}},\"entry_id\":\"tweet-%@\",\"sort_index\":\"2\"}]},"
        @"{\"__typename\":\"TimelineTerminateTimeline\",\"direction\":\"Top\"},"
        @"{\"__typename\":\"TimelineTerminateTimeline\",\"direction\":\"Bottom\"}]}}}", fake, fake];
    PikoMenuLog([@"fake deleted: " stringByAppendingString:fake]);
    return [gone dataUsingEncoding:NSUTF8StringEncoding];
}
#endif

NSData *PikoRewrite(NSURLRequest *request, NSData *data) {
    if (data.length == 0) return nil;
    NSString *url = request.URL.absoluteString;
    // GraphQL, plus the REST search type-ahead (CUSTOM_SEARCH_TYPE_AHEAD).
    if ([url rangeOfString:@"/graphql/"].location == NSNotFound &&
        [url rangeOfString:@"/search/typeahead"].location == NSNotFound) return nil;
    uint8_t *out = NULL;
    size_t outLen = 0;
    char *effects = NULL;
    // Signed in after launch: send your id with the first response that follows.
    if (!haveMe) PikoSyncConfig();
    NSString *variables = Variables(request);
#ifdef PIKO_DEV
    NSData *original = data;
    data = DevFakeDeleted(url, variables, data);
#endif
    long long startMs = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    int32_t changed = piko_rewrite_request(url.UTF8String, variables.UTF8String, data.bytes, data.length,
                                           &out, &outLen, &effects);
    if ([url rangeOfString:@"/HomeTimeline"].location != NSNotFound || [url rangeOfString:@"/HomeLatestTimeline"].location != NSNotFound)
        PikoSpeedHomeLoaded();
    uint64_t ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0;
    PikoResponseLog(data);
    if (CaptureOn()) {
        BOOL c = changed == 1 && out;
        Capture(url, variables, data, c ? outLen : data.length,
                c ? CaptureFnv(out, outLen) : CaptureFnv(data.bytes, data.length), ns, startMs);
    }
    if (effects) {
        ApplyEffects(effects);
        piko_free_string(effects);
    }
#ifdef PIKO_DEV
    if ((changed != 1 || !out) && data != original) return data;
#endif
    if (changed != 1 || !out) return nil;
    NSData *result = [NSData dataWithBytes:out length:outLen];
    piko_free_bytes(out, outLen);
    return result;
}
