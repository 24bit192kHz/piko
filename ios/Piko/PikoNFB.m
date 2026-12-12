#import "PikoNFB.h"
#import "PikoSettings.gen.h"
#import <objc/message.h>
#import <objc/runtime.h>

// Every NeoFreeBird page, in its own order, and the Android section (ScreenBuilder build method) its own options go
// under. Its presets page (its own export, import and reset) is left out: Piko's backup carries NeoFreeBird's
// settings and Piko's reset resets them.
static NSArray<NSArray<NSString *> *> *PikoNFBPages(void) {
    return @[
        @[ @"general", @"Misc" ], @[ @"appearance", @"Customise" ], @[ @"timelines", @"Timeline" ], @[ @"grok", @"Ads" ],
        @[ @"media_downloads", @"Download" ], @[ @"profiles", @"Customise" ], @[ @"chat", @"Misc" ],
        @[ @"tweets", @"Timeline" ], @[ @"search", @"Misc" ], @[ @"branding", @"Customise" ],
        @[ @"experimental", @"Misc" ], @[ @"web", @"Misc" ], @[ @"debug", @"Logging" ],
    ];
}

static Class PikoNFBPageClass(NSString *page) {
    NSDictionary *own = @{
        @"appearance": @"AppearanceSettingsViewController", @"timelines": @"TimelinesSettingsViewController",
        @"profiles": @"ProfilesSettingsViewController", @"tweets": @"TweetsSettingsViewController",
        @"experimental": @"ExperimentalSettingsViewController", @"debug": @"DebugSettingsViewController",
        @"web": @"WebSettingsViewController", @"chat": @"ChatSettingsViewController",
    };
    return objc_getClass([own[page] ?: @"ModernSettingsPageViewController" UTF8String]);
}

static id PikoNFBSend(const char *cls, NSString *sel, id arg) {
    Class c = objc_getClass(cls);
    SEL s = NSSelectorFromString(sel);
    if (![c respondsToSelector:s]) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(c, s, arg);
}

BOOL PikoNFBAvailable(void) {
    return objc_getClass("BHTSettings") && objc_getClass("ModernSettingsPageViewController");
}

static NSArray<NSDictionary *> *PikoNFBRegistry(NSString *page) {
    id s = PikoNFBSend("BHTSettings", @"settingsForPage:", page);
    return [s isKindOfClass:NSArray.class] ? s : @[];
}

static NSString *PikoNFBString(NSString *key) {
    if (!key.length) return nil;
    id bundle = PikoNFBSend("BHTBundle", @"sharedBundle", nil);
    SEL s = NSSelectorFromString(@"localizedStringForKey:");
    if (![bundle respondsToSelector:s]) return nil;
    NSString *v = ((id (*)(id, SEL, id))objc_msgSend)(bundle, s, key);
    return [v isKindOfClass:NSString.class] && v.length && ![v isEqualToString:key] ? v : nil;
}

static NSString *PikoNFBBare(NSString *item) {
    return [item hasPrefix:@"!"] ? [item substringFromIndex:1] : item;
}

NSDictionary *PikoNFBEntry(NSString *item, NSString **page) {
    if (!PikoNFBAvailable()) return nil;
    NSString *bare = PikoNFBBare(item);
    BOOL action = [bare hasSuffix:@":"];
    for (NSArray *p in PikoNFBPages()) {
        for (NSDictionary *e in PikoNFBRegistry(p[0])) {
            if (action ? [e[@"action"] isEqual:bare] : [e[@"key"] isEqual:bare]) {
                if (page) *page = p[0];
                return e;
            }
        }
    }
    return nil;
}

NSArray<NSString *> *PikoNFBPagesForSection(NSString *method) {
    if (!PikoNFBAvailable()) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSArray *p in PikoNFBPages())
        if ([p[1] isEqualToString:method]) [out addObject:p[0]];
    return out;
}

NSString *PikoNFBPageTitle(NSString *page) {
    return PikoNFBString(PikoNFBSend("BHTSettings", @"titleKeyForPage:", page)) ?: page;
}

NSString *PikoNFBTitle(NSDictionary *entry) {
    NSString *key = entry[@"titleKey"] ?: [NSString stringWithFormat:@"%@_TITLE", [entry[@"key"] uppercaseString]];
    return PikoNFBString(key) ?: entry[@"key"] ?: key;
}

NSString *PikoNFBDetail(NSDictionary *entry) {
    if (!entry[@"key"]) return nil;
    return PikoNFBString([NSString stringWithFormat:@"%@_DETAIL", [entry[@"key"] uppercaseString]]);
}

BOOL PikoNFBIsToggle(NSDictionary *entry) {
    NSString *type = entry[@"type"];
    return entry[@"key"] && !entry[@"action"] && (!type || [type isEqualToString:@"toggle"]);
}

/// As NeoFreeBird reads it: the stored value, else the registry's default.
BOOL PikoNFBBool(NSString *key) {
    Class c = objc_getClass("BHTSettings");
    SEL s = NSSelectorFromString(@"boolForKey:");
    if ([c respondsToSelector:s]) return ((BOOL (*)(id, SEL, id))objc_msgSend)(c, s, key);
    return [NSUserDefaults.standardUserDefaults boolForKey:key];
}

static NSInteger PikoNFBInteger(NSString *key) {
    Class c = objc_getClass("BHTSettings");
    SEL s = NSSelectorFromString(@"integerForKey:");
    if ([c respondsToSelector:s]) return ((NSInteger (*)(id, SEL, id))objc_msgSend)(c, s, key);
    return [NSUserDefaults.standardUserDefaults integerForKey:key];
}

BOOL PikoNFBCoveredByAndroid(NSDictionary *entry) {
    static NSSet *covered;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Only those with a row on the screen: an Android setting with none (promoted trends) leaves
        // NeoFreeBird's switches for it in their own place.
        NSMutableSet *s = [NSMutableSet set];
        for (NSDictionary *section in PikoSettingsLayout())
            for (NSDictionary *row in section[@"rows"])
                for (NSString *i in row[@"nfb"]) [s addObject:PikoNFBBare(i)];
        covered = s;
    });
    return [covered containsObject:entry[@"key"] ?: @""] || [covered containsObject:entry[@"action"] ?: @""];
}

#pragma mark - Settings file

// Android's CUSTOM_DEF_REPLY_SORTING values by NeoFreeBird's default_reply_sort (0: X's own choice, which is
// Android's "last position").
static NSArray<NSString *> *PikoNFBReplySorts(void) {
    return @[ @"LastPostion", @"Relevance", @"Recency", @"Likes" ];
}

static BOOL PikoIsBool(id v) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID();
}

NSDictionary<NSString *, id> *PikoNFBExport(void) {
    if (!PikoNFBAvailable()) return @{};
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    NSDictionary *current = PikoNFBSend("BHTSettingsTransfer", @"currentSettings", nil);
    [current enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, __unused BOOL *stop) {
        NSString *name = [@"ios_" stringByAppendingString:k];
        // Android's file holds booleans, strings and string lists: other numbers go as their text.
        if (PikoIsBool(v) || [v isKindOfClass:NSString.class]) out[name] = v;
        else if ([v isKindOfClass:NSNumber.class]) out[name] = [v stringValue];
        else if ([v isKindOfClass:NSArray.class] && [[v filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id o, id b) {
                     return ![o isKindOfClass:NSString.class];
                 }]] count] == 0)
            out[name] = v;
    }];
    [PikoSettingsNFB() enumerateKeysAndObjectsUsingBlock:^(NSString *android, NSArray<NSString *> *items, __unused BOOL *stop) {
        NSString *item = items.firstObject, *key = PikoNFBBare(item);
        if ([key hasSuffix:@":"]) return;
        if ([key isEqualToString:@"undo_tweet_timeout"]) out[android] = @((BOOL)(PikoNFBInteger(key) > 0));
        else if ([key isEqualToString:@"default_reply_sort"]) {
            NSInteger i = PikoNFBInteger(key);
            out[android] = PikoNFBReplySorts()[i >= 0 && i < 4 ? i : 0];
        } else if ([key isEqualToString:@"sharing_domain"]) {
            NSString *v = [NSUserDefaults.standardUserDefaults stringForKey:key];
            if (v.length) out[android] = v;
        } else {
            out[android] = @((BOOL)(PikoNFBBool(key) != [item hasPrefix:@"!"]));
        }
    }];
    return out;
}

static id PikoNFBImportValue(NSString *key, id v) {
    // Numbers came as their text: back to numbers where NeoFreeBird keeps one.
    if (![v isKindOfClass:NSString.class]) return v;
    id def = [PikoNFBSend("BHTSettings", @"settingForKey:", key) objectForKey:@"default"];
    if ([def isKindOfClass:NSString.class]) return v;
    NSScanner *sc = [NSScanner scannerWithString:v];
    long long n;
    if ([sc scanLongLong:&n] && sc.isAtEnd) return @(n);
    return v;
}

NSSet<NSString *> *PikoNFBImport(NSDictionary<NSString *, id> *values) {
    NSMutableSet *used = [NSMutableSet set];
    if (!PikoNFBAvailable()) return used;
    NSMutableDictionary *nfb = [NSMutableDictionary dictionary];
    [values enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, __unused BOOL *stop) {
        if (![k hasPrefix:@"ios_"]) return;
        [used addObject:k];
        nfb[[k substringFromIndex:4]] = PikoNFBImportValue([k substringFromIndex:4], v);
    }];
    // Android's keys last: a file from Android carries the iOS values it was given earlier, and its own newer ones.
    [PikoSettingsNFB() enumerateKeysAndObjectsUsingBlock:^(NSString *android, NSArray<NSString *> *items, __unused BOOL *stop) {
        id v = values[android];
        if (!v) return;
        [used addObject:android];
        for (NSString *item in items) {
            NSString *key = PikoNFBBare(item);
            if ([key hasSuffix:@":"]) continue;
            if ([key isEqualToString:@"undo_tweet_timeout"]) {
                if (!PikoIsBool(v)) continue;
                NSInteger now = PikoNFBInteger(key);
                nfb[key] = @([v boolValue] ? (now > 0 ? now : 10) : 0);
            } else if ([key isEqualToString:@"default_reply_sort"]) {
                NSUInteger i = [v isKindOfClass:NSString.class] ? [PikoNFBReplySorts() indexOfObject:v] : NSNotFound;
                if (i != NSNotFound) nfb[key] = @(i);
            } else if ([key isEqualToString:@"sharing_domain"]) {
                if ([v isKindOfClass:NSString.class]) nfb[key] = v;
            } else if (PikoIsBool(v)) {
                nfb[key] = @((BOOL)([v boolValue] != [item hasPrefix:@"!"]));
            }
        }
    }];
    if (!nfb.count) return used;
    // Through NeoFreeBird's own import: it checks every value's type and applies what is cached elsewhere
    // (accent colour, app icon).
    NSDictionary *payload = @{ @"format": @"neofreebird-settings", @"formatVersion": @1, @"settings": nfb };
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"piko-nfb-import.json"];
    if (json && [json writeToURL:file atomically:YES]) {
        Class c = objc_getClass("BHTSettingsTransfer");
        SEL s = NSSelectorFromString(@"importSettingsFromFileAtURL:error:");
        if ([c respondsToSelector:s]) ((NSInteger (*)(id, SEL, id, NSError **))objc_msgSend)(c, s, file, NULL);
        [NSFileManager.defaultManager removeItemAtURL:file error:nil];
    }
    return used;
}

void PikoNFBReset(void) {
    PikoNFBSend("BHTSettingsTransfer", @"resetAllSettings", nil);
}

#pragma mark - Page controllers

static id PikoNFBAccount(void) {
    Class host = objc_getClass("T1HostViewController");
    if (![host respondsToSelector:NSSelectorFromString(@"sharedHostViewController")]) return nil;
    id h = ((id (*)(id, SEL))objc_msgSend)(host, NSSelectorFromString(@"sharedHostViewController"));
    return [h respondsToSelector:NSSelectorFromString(@"currentAccount")]
        ? ((id (*)(id, SEL))objc_msgSend)(h, NSSelectorFromString(@"currentAccount")) : nil;
}

@implementation PikoNFBHost {
    __weak UIViewController *_owner;
    NSMutableDictionary<NSString *, UIViewController *> *_pages;
    NSMutableSet<NSString *> *_attached;
}

- (instancetype)initWithOwner:(UIViewController *)owner {
    if ((self = [super init])) {
        _owner = owner;
        _pages = [NSMutableDictionary dictionary];
        _attached = [NSMutableSet set];
    }
    return self;
}

- (UIViewController *)page:(NSString *)key {
    UIViewController *p = _pages[key];
    if (p || !PikoNFBAvailable()) return p;
    Class cls = PikoNFBPageClass(key);
    SEL withKey = NSSelectorFromString(@"initWithAccount:pageKey:");
    if (!cls || ![cls instancesRespondToSelector:withKey]) return nil;
    p = ((id (*)(id, SEL, id, id))objc_msgSend)([cls alloc], withKey, PikoNFBAccount(),
                                                  cls == objc_getClass("ModernSettingsPageViewController") ? key : nil);
    if (p) _pages[key] = p;
    return p;
}

/// A page that is about to present or push: a child of the Piko screen, so its navigation controller and
/// presentations are the Piko screen's. Its view is loaded and hidden, without its table, so the page's own
/// row reloads after a prompt go nowhere.
- (UIViewController *)attached:(NSString *)key {
    UIViewController *p = [self page:key];
    UIViewController *owner = _owner;
    if (!p || !owner || [_attached containsObject:key]) return p;
    [owner addChildViewController:p];
    UIView *v = p.view;
    if ([p respondsToSelector:NSSelectorFromString(@"tableView")]) {
        UIView *table = [p valueForKey:@"tableView"];
        [table removeFromSuperview];
        [p setValue:nil forKey:@"tableView"];
    }
    v.hidden = YES;
    v.frame = CGRectZero;
    v.userInteractionEnabled = NO;
    [owner.view addSubview:v];
    [p didMoveToParentViewController:owner];
    [_attached addObject:key];
    return p;
}

- (NSArray<NSDictionary *> *)visibleEntries:(NSString *)key {
    UIViewController *p = [self page:key];
    SEL update = NSSelectorFromString(@"updateVisibleToggles");
    if (![p respondsToSelector:update]) return @[];
    ((void (*)(id, SEL))objc_msgSend)(p, update);
    id v = [p valueForKey:@"visibleToggles"];
    return [v isKindOfClass:NSArray.class] ? v : @[];
}

- (void)setToggle:(NSDictionary *)entry page:(NSString *)key on:(BOOL)on {
    NSString *pref = entry[@"key"];
    if (!pref) return;
    UIViewController *p = [self attached:key];
    SEL set = NSSelectorFromString(@"setToggleKey:on:");
    if ([p respondsToSelector:set]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(p, set, pref, on);
    else [NSUserDefaults.standardUserDefaults setBool:on forKey:pref];
}

- (void)perform:(NSDictionary *)entry page:(NSString *)key {
    SEL action = NSSelectorFromString(entry[@"action"] ?: @"");
    UIViewController *p = [self attached:key];
    if (!entry[@"action"] || ![p respondsToSelector:action]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(p, action, entry);
}

- (NSString *)subtitle:(NSDictionary *)entry page:(NSString *)key {
    UIViewController *p = [self page:key];
    NSString *pref = entry[@"key"];
    if ([pref isEqualToString:@"undo_tweet_timeout"] && [p respondsToSelector:NSSelectorFromString(@"undoTimeoutSubtitle")])
        return ((id (*)(id, SEL))objc_msgSend)(p, NSSelectorFromString(@"undoTimeoutSubtitle"));
    if ([pref isEqualToString:@"default_reply_sort"] && [p respondsToSelector:NSSelectorFromString(@"labelForReplySort:")])
        return ((id (*)(id, SEL, NSInteger))objc_msgSend)(p, NSSelectorFromString(@"labelForReplySort:"), PikoNFBInteger(pref));
    NSString *sub = entry[@"prefKeyForSubtitle"];
    if (!sub) return nil;
    NSString *def = entry[@"subtitleDefaultKey"] ? PikoNFBString(entry[@"subtitleDefaultKey"]) : entry[@"subtitleDefault"];
    id v = [NSUserDefaults.standardUserDefaults objectForKey:sub];
    NSString *s = [v isKindOfClass:NSString.class] && [v length] ? v : def;
    if ([entry[@"isSecure"] boolValue] && s.length && ![s isEqualToString:def]) return @"••••••••••••••••";
    return s;
}

- (void)dealloc {
    for (UIViewController *p in _pages.allValues) {
        if (!p.parentViewController) continue;
        [p willMoveToParentViewController:nil];
        [p.viewIfLoaded removeFromSuperview];
        [p removeFromParentViewController];
    }
}

@end
