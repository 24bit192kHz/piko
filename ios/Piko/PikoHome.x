// TIMELINE_DISABLE_AUTO_SCROLL (timeline_disable_auto_scroll): on a cold launch the home timeline
// stays where you left it instead of starting again from the newest posts, as on Android
// (DisableAutoScrollPatch, RestoreTimelinePosition). X for iOS decides this with its own feature
// switches: how long in the background or how old the cache may be before it restarts from the top,
// and whether it cuts the cached timeline down at launch. While the setting is on they read
// "never" / off; nothing else changes.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "PikoBridge.h"

static NSNumber *PHOverride(NSString *key) {
    static NSDictionary<NSString *, NSNumber *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"home_timeline_cold_start_restart_from_top_min_background_minutes": @525600,
            @"home_timeline_cold_start_stale_cache_threshold_minutes": @525600,
            @"home_timeline_cold_start_early_cache_truncation_enabled": @NO,
            @"home_timeline_cold_start_cache_truncation_navigation_instruction_enabled": @NO,
            @"home_timeline_cold_start_viewport_aware_cache_clearing": @NO,
        };
    });
    if (![key isKindOfClass:NSString.class] || !map[key]) return nil;
    return [PikoDefaults() boolForKey:@"timeline_disable_auto_scroll"] ? map[key] : nil;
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

%ctor {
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
