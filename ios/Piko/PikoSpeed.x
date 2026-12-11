// Launch speed: work X + NeoFreeBird do on the main thread while the app starts, which Piko can do once or later
// without changing what anyone sees (measured with ios/probe/sampler on the emulated iPhone).
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <objc/message.h>
#import <dlfcn.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

// 1. Strings. Every string X shows goes through -[NSBundle localizedStringForKey:value:table:], and NeoFreeBird's
// hook on it (Twitter's names: Post → Tweet…) rewrites each result again, every time it is asked. Within one run the
// answer for a bundle, table, key and default value never changes (the language and NeoFreeBird's setting apply
// after a restart), so the first answer is kept. Only outermost calls use the cache: a call made while one is being
// answered (NeoFreeBird reading its own words) goes through as before.
static os_unfair_lock gPSLock = OS_UNFAIR_LOCK_INIT;
static __thread int gPSDepth;
static char gPSKey;

%group PSStrings
%hook NSBundle
- (NSString *)localizedStringForKey:(NSString *)key value:(NSString *)value table:(NSString *)table {
    if (gPSDepth > 0 || ![key isKindOfClass:NSString.class] || (value && ![value isKindOfClass:NSString.class])) return %orig;
    NSString *k = [NSString stringWithFormat:@"%@\x1f%@\x1f%@", table ?: @"", key, value ?: @"\x1e"];
    os_unfair_lock_lock(&gPSLock);
    NSMutableDictionary *cache = objc_getAssociatedObject(self, &gPSKey);
    if (!cache) {
        cache = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(self, &gPSKey, cache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSString *hit = cache[k];
    os_unfair_lock_unlock(&gPSLock);
    if (hit) return hit;
    gPSDepth++;
    NSString *s = %orig;
    gPSDepth--;
    if ([s isKindOfClass:NSString.class]) {
        s = [s copy];
        os_unfair_lock_lock(&gPSLock);
        cache[k] = s;
        os_unfair_lock_unlock(&gPSLock);
    }
    return s;
}
%end
%end

// 2. NeoFreeBird empties its download leftovers (.mp4/.mov/.tmp, empty folders in tmp) right after X finishes
// launching, on the main thread. Piko runs it 10 s later on a background queue: the same files go.
%group PSClean
%hook BHTManager
+ (void)cleanCache {
    static BOOL inside;
    if (inside) { %orig; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        inside = YES;
        ((void (*)(id, SEL))objc_msgSend)(objc_getClass("BHTManager"), NSSelectorFromString(@"cleanCache"));
        inside = NO;
    });
}
%end
%end


// 3. NeoFreeBird asks +[BHTSettings boolForKey:] for its settings from its hooks all the time, and each answer is
// a standard-defaults read plus a lookup in its settings table. Piko keeps the answers until any defaults change
// (NSUserDefaultsDidChangeNotification, sent on the thread that made the change before anyone reads again).
static NSMutableDictionary<NSString *, NSNumber *> *gPSBools;
static os_unfair_lock gPSBoolsLock = OS_UNFAIR_LOCK_INIT;

%group PSSettings
%hook BHTSettings
+ (BOOL)boolForKey:(NSString *)key {
    if (![key isKindOfClass:NSString.class]) return %orig;
    os_unfair_lock_lock(&gPSBoolsLock);
    NSNumber *hit = gPSBools[key];
    os_unfair_lock_unlock(&gPSBoolsLock);
    if (hit) return hit.boolValue;
    BOOL v = %orig;
    os_unfair_lock_lock(&gPSBoolsLock);
    gPSBools[key] = @(v);
    os_unfair_lock_unlock(&gPSBoolsLock);
    return v;
}
%end
%end

// 4. NeoFreeBird's web helper: with its web login it builds a hidden WKWebView when the app becomes active (to
// refresh the web cookies and the IDs its web posting needs), on the main thread right while Home loads its first
// posts. Piko holds it back (NeoFreeBird's own "already in flight" flag) until X has the first Home page, then lets
// NeoFreeBird do the same prewarm 2 s later (10 s after launch at the latest).
static BOOL *gPSInFlight;
static BOOL gPSHeld;

static void PSReleaseWebHelper(void) {
    if (!gPSHeld) return;
    gPSHeld = NO;
    *gPSInFlight = NO;
    void (*prewarm)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "prewarmWebCookiesIfNeeded");
    if (prewarm) prewarm();
    PikoMenuLog(@"speed: web helper released");
}

void PikoSpeedHomeLoaded(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ PSReleaseWebHelper(); });
    });
}

%ctor {
    %init(PSStrings);
    if ([objc_getClass("BHTManager") respondsToSelector:NSSelectorFromString(@"cleanCache")]) %init(PSClean);
    if ([objc_getClass("BHTSettings") respondsToSelector:NSSelectorFromString(@"boolForKey:")]) {
        gPSBools = [NSMutableDictionary dictionary];
        [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil
                                                    usingBlock:^(__unused NSNotification *n) {
            os_unfair_lock_lock(&gPSBoolsLock);
            [gPSBools removeAllObjects];
            os_unfair_lock_unlock(&gPSBoolsLock);
        }];
        %init(PSSettings);
    }
    gPSInFlight = (BOOL *)PikoNFBSymbol("_WebHelperInFlight");
    void **webView = (void **)PikoNFBSymbol("_WebHelperWebView");
    if (gPSInFlight && webView && !*webView && !*gPSInFlight && dlsym(RTLD_DEFAULT, "prewarmWebCookiesIfNeeded")) {
        *gPSInFlight = YES;
        gPSHeld = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ PSReleaseWebHelper(); });
    }
}
