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
// HIDE_GROK (hide_grok, on): Android switches off 14 grok_* flags (FeatureSwitchPatch), among them the tab
// badge, the share attachment and share card, ads/trend analysis, the Imagine and "download Grok" prompts.
// On iOS the setting is NeoFreeBird's three Grok switches (hide_grok_analyze/create/sidebar, all on by default),
// which cover the buttons, composer and side menu; the X for iOS switches they leave on read off here while
// the matching NeoFreeBird switch is on.
#import <Foundation/Foundation.h>
#import <os/lock.h>
#import "PikoFeatureFlags.h"
#import <objc/runtime.h>
#import <dlfcn.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

/// NeoFreeBird's switches default to on (BHTSettings), so an unset key counts as on.
static BOOL PHNFBOn(NSString *key) {
    id v = [NSUserDefaults.standardUserDefaults objectForKey:key];
    return v ? [v boolValue] : YES;
}

static NSArray *gPHGrokKeys, *gPHMapKeys; // the switches Piko answers (for PHInteresting)

static NSNumber *PHGrokOverride(NSString *key) {
    static NSDictionary<NSString *, NSString *> *grok; // switch → NeoFreeBird setting (Grok, premium upsells)
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *analyze = @"hide_grok_analyze", *create = @"hide_grok_create", *sidebar = @"hide_grok_sidebar";
        grok = @{
            // the tab badge (Android grok_android_tab_badge_enabled)
            @"grok_ios_v2_dash_new_badge_enabled": sidebar,
            // share card and the Grok share entry (grok_share_attachment_enabled, grok_inline_sharecard_ask_grok_enabled)
            @"grok_sharecard_post_preview_enabled": analyze,
            @"grok_deeplinking_for_share_enabled": analyze,
            // ads and trend analysis (grok_android_analyze_ads_enabled, _trend_fetch_enabled)
            @"grok_ios_analyze_ads_button_enabled": analyze,
            @"grok_ios_author_view_analyze_button_fetch_trends_enabled": analyze,
            @"grok_ios_top_search_summary_inline_followup_enabled": analyze,
            // Imagine prompts (grok_android_imagine_cta_enabled, _imagine_create_your_own_enabled)
            @"grok_ios_imagine_2_cta_enabled": create,
            @"grok_ios_imagine_2_render_card_enabled": create,
            @"grok_timeline_create_own_is_enabled_quoted_status": create,
            @"grok_ios_grok_bot_post_cta_enabled": create,
            @"grok_ios_grok_bot_post_cta_image_enabled": create,
            @"grok_ios_grok_bot_reply_cta_enabled": create,
            @"grok_ios_grok_bot_tagged_post_cta_enabled": create,
            // "download Grok" prompts (grok_android_download_grok_cta_enabled, Play install/deep link)
            @"grok_explain_download_banner_enabled": create,
            @"grok_chat_download_standalone_button_enabled": create,
            @"grok_ios_gix_image_transfer_cta_enabled": create,
            @"grok_imagine_composer_toolbar_imagine_app_transfer_enabled": create,
            @"grok_imagine_inter_app_transfer_image_enabled": create,
            // ADS_REMOVE_PREMIUM_UPSELL (NeoFreeBird hide_premium_offer): the one subscriptions_upsells_* switch of
            // Android's list that X for iOS has and NeoFreeBird doesn't already turn off.
            @"subscriptions_upsells_user_profile_name_migration_enabled": @"hide_premium_offer",
        };
    });
    if (!gPHGrokKeys) gPHGrokKeys = grok.allKeys;
    NSString *nfb = grok[key];
    if (!nfb || !PHNFBOn(nfb)) return nil;
#ifdef PIKO_DEV
    static NSMutableSet *seen;
    static dispatch_once_t logOnce;
    dispatch_once(&logOnce, ^{ seen = [NSMutableSet set]; });
    BOOL first;
    @synchronized(seen) { first = ![seen containsObject:key]; [seen addObject:key]; }
    if (first) PikoMenuLog([@"grok switch off: " stringByAppendingString:key]);
#endif
    return @NO;
}

// MEDIA_HD_UPLOADS (on; on iOS NeoFreeBird's upload_full_hd_videos, which Piko turns on by default): as Android's
// hdUploads, photos take X's high-quality path, 4096 px on every network tier (poor, good, great and the
// "high quality images" setting) instead of X's smaller default; X for iOS has no quality switch to match Android's 85.
static NSNumber *PHUploadOverride(NSString *key) {
    if (![key hasPrefix:@"photo_upload_"] && ![key isEqualToString:@"ios_photo_upload_high_quality_enabled"]) return nil;
    if (!PHNFBOn(@"upload_full_hd_videos")) return nil;
    if ([key isEqualToString:@"ios_photo_upload_high_quality_enabled"]) return @YES;
    static NSSet *tiers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tiers = [NSSet setWithArray:@[ @"photo_upload_poor_default_resolution", @"photo_upload_good_default_resolution",
                                       @"photo_upload_great_default_resolution",
                                       @"photo_upload_high_quality_images_upload_default_resolution" ]];
    });
    if (![tiers containsObject:key]) return nil;
#ifdef PIKO_DEV
    PikoMenuLog([@"upload switch read: " stringByAppendingString:key]);
#endif
    return @4096;
}

// MISC_FEATURE_FLAGS (misc_feature_flags): the user's own switch values from the Feature flags page ("name:true,
// name:false,", Android's FeatureSwitchPatch.load), ahead of Piko's and NeoFreeBird's. MISC_FEATURE_FLAGS_SEARCH
// (misc_feature_flags_search): every switch X reads as a bool, for the page's search, saved at most every 5 s
// (X reads hundreds at launch), as Android's addFeatureFlagSearchItem.
static os_unfair_lock gPHFlagLock = OS_UNFAIR_LOCK_INIT;
static NSDictionary<NSString *, NSNumber *> *gPHUser;
static NSMutableSet<NSString *> *gPHSeen;
static NSMutableString *gPHSeenText;
static BOOL gPHSeenSaveQueued;

static void PHLoadFlagsLocked(void) {
    NSMutableDictionary *user = [NSMutableDictionary dictionary];
    for (NSString *item in [[PikoDefaults() stringForKey:@"misc_feature_flags"] ?: @"" componentsSeparatedByString:@","]) {
        NSArray *p = [item componentsSeparatedByString:@":"];
        if (p.count == 2 && [p[0] length]) user[p[0]] = @([p[1] isEqualToString:@"true"]);
    }
    gPHUser = user;
    NSString *seen = [PikoDefaults() stringForKey:@"misc_feature_flags_search"] ?: @"";
    gPHSeenText = [seen mutableCopy];
    gPHSeen = [NSMutableSet set];
    for (NSString *n in [seen componentsSeparatedByString:@","])
        if (n.length) [gPHSeen addObject:n];
}

void PikoFeatureFlagsReload(void) {
    os_unfair_lock_lock(&gPHFlagLock);
    PHLoadFlagsLocked();
    os_unfair_lock_unlock(&gPHFlagLock);
}

static NSNumber *PHUserFlag(NSString *key) {
    if (![key isKindOfClass:NSString.class]) return nil;
    os_unfair_lock_lock(&gPHFlagLock);
    if (!gPHUser) PHLoadFlagsLocked();
    NSNumber *v = gPHUser.count ? gPHUser[key] : nil;
    os_unfair_lock_unlock(&gPHFlagLock);
    return v;
}

static void PHSeenFlag(NSString *key) {
    if (![key isKindOfClass:NSString.class] || !key.length) return;
    os_unfair_lock_lock(&gPHFlagLock);
    if (!gPHSeen) PHLoadFlagsLocked();
    BOOL save = NO;
    if (![gPHSeen containsObject:key]) {
        [gPHSeen addObject:key];
        [gPHSeenText appendFormat:@"%@,", key];
        save = !gPHSeenSaveQueued;
        gPHSeenSaveQueued = YES;
    }
    os_unfair_lock_unlock(&gPHFlagLock);
    if (save)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            os_unfair_lock_lock(&gPHFlagLock);
            NSString *all = [gPHSeenText copy];
            gPHSeenSaveQueued = NO;
            os_unfair_lock_unlock(&gPHFlagLock);
            [PikoDefaults() setObject:all forKey:@"misc_feature_flags_search"];
        });
}

static NSNumber *PHOverride(NSString *key) {
    NSNumber *user = PHUserFlag(key);
    if (user) return user;
    // TIMELINE_ENABLE_VID_AUTO_ADVANCE (timeline_enable_vid_auto_advance, default off): the immersive player's
    // auto-advance threshold, 1 (on) or -1 (off), as Android's Pref.enableVidAutoAdvance.
    if ([key isKindOfClass:NSString.class] && [key isEqualToString:@"immersive_video_auto_advance_duration_threshold"])
    {
#ifdef PIKO_DEV
        static dispatch_once_t logged;
        dispatch_once(&logged, ^{ PikoMenuLog(@"auto-advance threshold read"); });
#endif
        return [PikoDefaults() boolForKey:@"timeline_enable_vid_auto_advance"] ? @1 : @-1;
    }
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
    if (!gPHMapKeys) gPHMapKeys = map.allKeys;
    NSArray *e = [key isKindOfClass:NSString.class] ? map[key] : nil;
    if (e) return [PikoDefaults() boolForKey:e[1]] ? e[0] : nil;
    return PHUploadOverride(key) ?: PHGrokOverride(key);
}

// Speed: X reads its feature switches thousands of times while it starts, and NeoFreeBird's hook on each read walks
// its 55 rules (a set lookup with the key's hash, a prefix match) before it falls through to X. For a key none of
// those rules can match, NeoFreeBird's hook only calls X's own method, so Piko calls that method directly: one set
// lookup instead of 55. X's methods are the ones NeoFreeBird keeps (its Logos __logos_orig$… variables, read from
// BHTwitter.dylib's symbol table); keys a rule matches, and anything not found, still go through NeoFreeBird.
/// X's own method under NeoFreeBird's hook ("TFSFeatureSwitches$boolForKey$"), or NULL.
static IMP PHXMethod(const char *cls, SEL sel) {
    NSString *name = [NSString stringWithFormat:@"__logos_orig$_ungrouped$%s$%@", cls, [NSStringFromSelector(sel) stringByReplacingOccurrencesOfString:@":" withString:@"$"]];
    IMP *slot = (IMP *)PikoNFBSymbol(name.UTF8String);
    return slot ? *slot : NULL;
}

/// Whether Piko or a NeoFreeBird rule (BHTFeatureSwitchRules: key sets, prefix + optional suffix) can answer the
/// key instead of X. Built once: every key either answers, then NeoFreeBird's prefixes.
static BOOL PHInteresting(NSString *key) {
    static NSSet *keys;
    static NSArray<NSArray *> *patterns;
    static BOOL ready;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *(*rulesFn)(void) = (NSArray *(*)(void))dlsym(RTLD_DEFAULT, "BHTFeatureSwitchRules");
        NSArray *rules = rulesFn ? rulesFn() : nil;
        if (![rules isKindOfClass:NSArray.class] || !rules.count) return;
        PHOverride(@"");  // fills gPHMapKeys and gPHGrokKeys
        if (!gPHMapKeys || !gPHGrokKeys) return;
        NSMutableSet *k = [NSMutableSet setWithArray:gPHMapKeys];
        [k addObjectsFromArray:gPHGrokKeys];
        [k addObjectsFromArray:@[ @"immersive_video_auto_advance_duration_threshold", @"ios_photo_upload_high_quality_enabled", @"photo_upload_poor_default_resolution",
                                  @"photo_upload_good_default_resolution", @"photo_upload_great_default_resolution",
                                  @"photo_upload_high_quality_images_upload_default_resolution" ]];
        NSMutableArray *p = [NSMutableArray array];
        @try {
            for (id r in rules) {
                NSSet *rk = [r valueForKey:@"keys"];
                if ([rk isKindOfClass:NSSet.class]) [k unionSet:rk];
                NSString *pre = [r valueForKey:@"prefix"], *suf = [r valueForKey:@"suffix"];
                if ([pre isKindOfClass:NSString.class]) [p addObject:@[ pre, [suf isKindOfClass:NSString.class] ? suf : @"" ]];
            }
        } @catch (__unused id e) { return; }
        keys = k;
        patterns = p;
        ready = YES;
    });
    if (!ready || ![key isKindOfClass:NSString.class]) return YES;
    if ([keys containsObject:key]) return YES;
    for (NSArray *pat in patterns)
        if ([key hasPrefix:pat[0]] && (![pat[1] length] || [key hasSuffix:pat[1]])) return YES;
    return NO;
}

// At the top of a hook: X's own answer for a key neither Piko nor NeoFreeBird answers.
#define PH_X(T, cls, key) do { \
    static IMP x_; static dispatch_once_t xo_; \
    dispatch_once(&xo_, ^{ x_ = PHXMethod(cls, _cmd); }); \
    if (x_ && !PHInteresting(key) && !PHUserFlag(key)) return ((T (*)(id, SEL, NSString *))x_)(self, _cmd, key); \
} while (0)

%group PHSwitches
%hook TFSFeatureSwitches
- (BOOL)boolForKey:(NSString *)key { PHSeenFlag(key); PH_X(BOOL, "TFSFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (BOOL)unsafePeekBoolForKey:(NSString *)key { PHSeenFlag(key); PH_X(BOOL, "TFSFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (NSInteger)integerForKey:(NSString *)key { PH_X(NSInteger, "TFSFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (NSInteger)unsafePeekIntegerForKey:(NSString *)key { PH_X(NSInteger, "TFSFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (double)doubleForKey:(NSString *)key { PH_X(double, "TFSFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (double)unsafePeekDoubleForKey:(NSString *)key { PH_X(double, "TFSFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (NSNumber *)numberForKey:(NSString *)key { PH_X(id, "TFSFeatureSwitches", key); return PHOverride(key) ?: %orig; }
- (id)rawValueForKey:(NSString *)key { PH_X(id, "TFSFeatureSwitches", key); return PHOverride(key) ?: %orig; }
- (BOOL)hasNonDefaultValueForKey:(NSString *)key { PH_X(BOOL, "TFSFeatureSwitches", key); return PHOverride(key) ? YES : %orig; }
%end
%end

%group PHInstrumented
%hook TFSInstrumentedFeatureSwitches
- (BOOL)boolForKey:(NSString *)key { PHSeenFlag(key); PH_X(BOOL, "TFSInstrumentedFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (BOOL)unsafePeekBoolForKey:(NSString *)key { PHSeenFlag(key); PH_X(BOOL, "TFSInstrumentedFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.boolValue : %orig; }
- (NSInteger)integerForKey:(NSString *)key { PH_X(NSInteger, "TFSInstrumentedFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (NSInteger)unsafePeekIntegerForKey:(NSString *)key { PH_X(NSInteger, "TFSInstrumentedFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.integerValue : %orig; }
- (double)doubleForKey:(NSString *)key { PH_X(double, "TFSInstrumentedFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (double)unsafePeekDoubleForKey:(NSString *)key { PH_X(double, "TFSInstrumentedFeatureSwitches", key); NSNumber *o = PHOverride(key); return o ? o.doubleValue : %orig; }
- (NSNumber *)numberForKey:(NSString *)key { PH_X(id, "TFSInstrumentedFeatureSwitches", key); return PHOverride(key) ?: %orig; }
- (id)rawValueForKey:(NSString *)key { PH_X(id, "TFSInstrumentedFeatureSwitches", key); return PHOverride(key) ?: %orig; }
- (BOOL)hasNonDefaultValueForKey:(NSString *)key { PH_X(BOOL, "TFSInstrumentedFeatureSwitches", key); return PHOverride(key) ? YES : %orig; }
%end
%end

%group PHStrings
%hook TFSFeatureSwitches
- (NSString *)stringForKey:(NSString *)key { PH_X(id, "TFSFeatureSwitches", key); return %orig; }
- (NSString *)unsafePeekStringForKey:(NSString *)key { PH_X(id, "TFSFeatureSwitches", key); return %orig; }
%end
%hook TFSInstrumentedFeatureSwitches
- (NSString *)stringForKey:(NSString *)key { PH_X(id, "TFSInstrumentedFeatureSwitches", key); return %orig; }
- (NSString *)unsafePeekStringForKey:(NSString *)key { PH_X(id, "TFSInstrumentedFeatureSwitches", key); return %orig; }
%end
%end

%group PHShutdown
%hook T1AppShutdownManager
- (void)processAppShutdown {
    if (![PikoDefaults() boolForKey:@"misc_block_update_screen"]) %orig;
}
%end
%end

// MEDIA_HD_UPLOADS, at the place X picks a photo's upload size: the upload configuration's size for each network
// tier (low, medium, high bandwidth) and for the "high quality image uploads" setting reads 4096 px.
static long long PHUploadDimension(long long orig, const char *what) {
#ifdef PIKO_DEV
    PikoMenuLog([NSString stringWithFormat:@"upload dimension %s: X %lld", what, orig]);
#endif
    return PHNFBOn(@"upload_full_hd_videos") ? MAX(orig, 4096) : orig;
}

%group PHUpload
%hook TTMUploadConfiguration
- (long long)photoLowBandwidthUploadDimension { return PHUploadDimension(%orig, "low"); }
- (long long)photoMediumBandwidthUploadDimension { return PHUploadDimension(%orig, "medium"); }
- (long long)photoHighBandwidthUploadDimension { return PHUploadDimension(%orig, "high"); }
- (long long)photoUploadHighQualityImagesUploadDefaultResolution { return PHUploadDimension(%orig, "hq"); }
%end
%end

%ctor {
    Class upload = objc_getClass("TTMUploadConfiguration");
    if ([upload instancesRespondToSelector:NSSelectorFromString(@"photoHighBandwidthUploadDimension")]) {
        %init(PHUpload);
    }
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
    BOOL strings = YES;
    for (NSString *name in @[@"TFSFeatureSwitches", @"TFSInstrumentedFeatureSwitches"])
        for (NSString *sel in @[@"stringForKey:", @"unsafePeekStringForKey:"])
            strings = strings && [objc_getClass(name.UTF8String) instancesRespondToSelector:NSSelectorFromString(sel)];
    if (strings) %init(PHStrings);
}
