// Settings X for iOS decides by its own feature switches (TFSFeatureSwitches): while a setting is on,
// its switches read Piko's values; nothing else changes.
//
// TIMELINE_DISABLE_AUTO_SCROLL (timeline_disable_auto_scroll): on a cold launch the home timeline
// stays where you left it instead of starting again from the newest posts, as on Android
// (DisableAutoScrollPatch, RestoreTimelinePosition). X for iOS decides this with its own feature
// switches: how long in the background or how old the cache may be before it restarts from the top,
// and whether it cuts the cached timeline down at launch. While the setting is on they read
// "never" / off.
// MISC_BLOCK_UPDATE_SCREEN (misc_block_update_screen): X's "This version of X is out of date" screen
// (APP_SHUTDOWN_PROMPT, T1AppShutdownManager) stays away, as on Android (BlockUpdateScreenPatch): its
// switch restricted_client_shutdown_enabled reads off and the shutdown step is skipped.
// PREMIUM_ENABLE_FORCE_PIP (premium_enable_force_pip): videos go on in picture-in-picture when you
// leave the app, as on Android (EnableForcePipPatch): X's native PiP switches read on, including the
// one that gives it to accounts without Premium.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "PikoBridge.h"

static NSNumber *PHOverride(NSString *key) {
    static NSDictionary<NSString *, NSArray *> *map; // switch → [value, Piko setting]
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *home = @"timeline_disable_auto_scroll", *update = @"misc_block_update_screen", *pip = @"premium_enable_force_pip";
        map = @{
            @"home_timeline_cold_start_restart_from_top_min_background_minutes": @[@525600, home],
            @"home_timeline_cold_start_stale_cache_threshold_minutes": @[@525600, home],
            @"home_timeline_cold_start_early_cache_truncation_enabled": @[@NO, home],
            @"home_timeline_cold_start_cache_truncation_navigation_instruction_enabled": @[@NO, home],
            @"home_timeline_cold_start_viewport_aware_cache_clearing": @[@NO, home],
            @"restricted_client_shutdown_enabled": @[@NO, update],
            @"native_picture_in_picture": @[@YES, pip],
            @"media_tab_free_native_pip": @[@YES, pip],
        };
    });
    NSArray *e = [key isKindOfClass:NSString.class] ? map[key] : nil;
    return e && [PikoDefaults() boolForKey:e[1]] ? e[0] : nil;
}

%group PHSwitches
%hook TFSFeatureSwitches
- (BOOL)boolForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (BOOL)unsafePeekBoolForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (NSInteger)integerForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (NSInteger)unsafePeekIntegerForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (double)doubleForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (double)unsafePeekDoubleForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (NSNumber *)numberForKey:(NSString *)key { return PHOverride(key) ?: %orig; }
- (id)rawValueForKey:(NSString *)key { return PHOverride(key) ?: %orig; }
- (BOOL)hasNonDefaultValueForKey:(NSString *)key { return PHOverride(key) ? YES : %orig; }
%end
%end

%group PHInstrumented
%hook TFSInstrumentedFeatureSwitches
- (BOOL)boolForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (BOOL)unsafePeekBoolForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (NSInteger)integerForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (NSInteger)unsafePeekIntegerForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (double)doubleForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (double)unsafePeekDoubleForKey:(NSString *)key { NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (NSNumber *)numberForKey:(NSString *)key { return PHOverride(key) ?: %orig; }
- (id)rawValueForKey:(NSString *)key { return PHOverride(key) ?: %orig; }
- (BOOL)hasNonDefaultValueForKey:(NSString *)key { return PHOverride(key) ? YES : %orig; }
%end
%end

%group PHShutdown
%hook T1AppShutdownManager
- (void)processAppShutdown {
    if (![PikoDefaults() boolForKey:@"misc_block_update_screen"]) %orig;
}
%end
%end

%ctor {
    Method shutdown = class_getInstanceMethod(objc_getClass("T1AppShutdownManager"), @selector(processAppShutdown));
    if (shutdown && strcmp(method_getTypeEncoding(shutdown), "v16@0:8") == 0) %init(PHShutdown);
    NSArray *sels = @[@"boolForKey:", @"unsafePeekBoolForKey:", @"integerForKey:", @"unsafePeekIntegerForKey:", @"doubleForKey:",
                      @"unsafePeekDoubleForKey:", @"numberForKey:", @"rawValueForKey:", @"hasNonDefaultValueForKey:"];
    for (NSString *name in @[@"TFSFeatureSwitches", @"TFSInstrumentedFeatureSwitches"]) {
        Class c = objc_getClass(name.UTF8String);
        BOOL all = c != nil;
        for (NSString *s in sels) all = all && [c instancesRespondToSelector:NSSelectorFromString(s)];
        if (!all) continue;
        if (c == objc_getClass("TFSFeatureSwitches")) %init(PHSwitches);
        else %init(PHInstrumented);
    }
}
