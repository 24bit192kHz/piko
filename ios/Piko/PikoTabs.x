// X's tab strips, as on Android (Customise.java):
// CUSTOM_PROFILE_TABS (customisation_profile_tabs): profile tabs to hide, by X for Android's tab ids
// (tweets, tweets_replies, subs, highlights, articles, media), mapped to X for iOS's profile entries.
// X for iOS groups them: [All, Posts] [Replies] [Reposts] [Photos, Videos] (+ subs, highlights,
// articles, live when the profile has them); a group with nothing left goes.
// CUSTOM_SEARCH_TABS (customisation_search_tabs): search result tabs to hide, by X for Android's
// ids (0 Top, 1 Latest, 2 People, 3 Photos, 5 Videos; X for iOS has no Media or Lists tab), found
// by each tab's scribe section. Hiding every tab hides none, as on Android.
// CUSTOM_NOTIFICATION_TABS (customisation_notification_tabs): notification tabs to hide (all,
// mentions, verified, priority); X for iOS's tab sections ("ntab:<id>") use the same ids.
// CUSTOM_SIDEBAR_TABS (customisation_sidebar_tabs): side menu entries to hide, by X for Android's
// names mapped to X for iOS's panel ids. While X works out the menu's panels, the hidden ones are
// reported as already in the tab bar, so the menu leaves them out (NeoFreeBird's own way).
// MISC_HIDE_SEARCH_SUGGESTIONS (misc_hide_search_suggestions): the recent searches under the empty
// search field go (Android empties the list read from its search history). X still records them,
// so turning it off brings them back; NeoFreeBird's no_history stops recording.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

/// A list setting's chosen values (an array, or Android's comma-joined string).
static NSArray<NSString *> *PTChosen(NSString *key) {
    id v = [PikoDefaults() objectForKey:key];
    if ([v isKindOfClass:NSArray.class]) return v;
    if ([v isKindOfClass:NSString.class] && [v length]) return [v componentsSeparatedByString:@","];
    return @[];
}

static id PTIvar(id obj, const char *name) {
    for (Class c = object_getClass(obj); c; c = class_getSuperclass(c)) {
        Ivar iv = class_getInstanceVariable(c, name);
        if (iv) return object_getIvar(obj, iv);
    }
    return nil;
}

/// X for Android's profile tab id → the provider's entries for it.
static NSArray *PTProfileEntries(id provider, NSString *tab) {
    static NSDictionary<NSString *, NSArray<NSString *> *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{@"tweets": @[@"_allPostsEntry", @"_tweetsOnlyEntry"], @"tweets_replies": @[@"_tweetsAndRepliesEntry"],
                @"subs": @[@"_superFollowEntry"], @"highlights": @[@"_highlightsEntry"],
                @"articles": @[@"_articlesEntry"], @"media": @[@"_photoEntry", @"_videoEntry"]};
    });
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *ivar in map[tab] ?: @[]) {
        id e = PTIvar(provider, ivar.UTF8String);
        if (e) [out addObject:e];
    }
    return out;
}

%hook T1ProfileDisplayNormalMainContentProvider
- (NSArray *)contentMainEntries {
    NSArray *groups = %orig;
    NSArray *hide = PTChosen(@"customisation_profile_tabs");
    if (!hide.count || ![groups isKindOfClass:NSArray.class]) return groups;
    NSHashTable *drop = [NSHashTable weakObjectsHashTable];
    for (NSString *tab in hide)
        for (id e in PTProfileEntries(self, [tab stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet])) [drop addObject:e];
    if (!drop.count) return groups;

    NSMutableArray *kept = [NSMutableArray array];
    NSMutableArray *from = [NSMutableArray array];  // the original group of each kept one
    BOOL changed = NO;
    for (NSUInteger i = 0; i < groups.count; i++) {
        id g = groups[i];
        if ([g isKindOfClass:NSArray.class]) {
            NSMutableArray *left = [NSMutableArray array];
            for (id e in g)
                if (![drop containsObject:e]) [left addObject:e];
            changed |= left.count != [g count];
            if (left.count) {
                [kept addObject:left.count == [g count] ? g : left];
                [from addObject:@(i)];
            }
        } else if ([drop containsObject:g]) {
            changed = YES;
        } else {
            [kept addObject:g];
            [from addObject:@(i)];
        }
    }
    if (!changed || !kept.count) return groups;  // never a profile without tabs

    // X keeps the chosen entry of each group by position: kept in step, within each group's size.
    NSMutableArray *active = PTIvar(self, "_groupActiveIndices");
    if ([active isKindOfClass:NSMutableArray.class]) {
        BOOL original = active.count == groups.count && active.count != kept.count;
        NSMutableArray *fixed = [NSMutableArray array];
        for (NSUInteger j = 0; j < kept.count; j++) {
            NSUInteger src = original ? [from[j] unsignedIntegerValue] : j;
            NSUInteger idx = src < active.count ? [active[src] unsignedIntegerValue] : 0;
            NSUInteger size = [kept[j] isKindOfClass:NSArray.class] ? [kept[j] count] : 1;
            [fixed addObject:@(idx < size ? idx : 0)];
        }
        [active setArray:fixed];
    }
    return kept;
}
%end

/// X for Android's search tab id → X for iOS's scribe section of that tab.
static NSString *PTSearchSection(NSString *tab) {
    static NSDictionary<NSString *, NSString *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{@"0": @"search_filter_top", @"1": @"search_filter_latest", @"2": @"search_filter_users",
                @"3": @"search_filter_photos", @"5": @"search_filter_videos"};
    });
    return map[[tab stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
}

static NSString *PTScribe(id entry, SEL sel) {
    id sc = [entry respondsToSelector:@selector(scribeContext)] ? [entry performSelector:@selector(scribeContext)] : nil;
    id v = [sc respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(sc, sel) : nil;
    return [v isKindOfClass:NSString.class] ? v : nil;
}

/// The search result tabs left after CUSTOM_SEARCH_TABS (the same list when it hides none or all).
static NSArray *PTSearchEntries(NSArray *entries) {
    NSArray *hide = PTChosen(@"customisation_search_tabs");
    if (!hide.count || ![entries isKindOfClass:NSArray.class]) return entries;
    NSMutableSet *sections = [NSMutableSet set];
    for (NSString *tab in hide) {
        NSString *s = PTSearchSection(tab);
        if (s) [sections addObject:s];
    }
    NSMutableArray *kept = [NSMutableArray array];
    for (id e in entries) {
        BOOL search = [PTScribe(e, @selector(page)) isEqualToString:@"search"];
        if (!search || ![sections containsObject:PTScribe(e, @selector(section)) ?: @""]) [kept addObject:e];
    }
    return kept.count && kept.count != entries.count ? kept : entries;
}

%group PTSearch
%hook T1URTGenericViewControllerCollection
- (id)initWithAccount:(id)account entries:(NSArray *)entries priorityQueueActions:(id)actions displayLocation:(NSInteger)location isViewControllerCachingEnabled:(BOOL)caching {
    return %orig(account, PTSearchEntries(entries), actions, location, caching);
}
%end
%end


// Notifications: X's view controller is its tab strip's data source. Piko answers with the tabs
// left (by position), asking X's own answers (sNotifRaw) for which tab sits where.
static BOOL sNotifRaw;

static NSArray<NSNumber *> *PTNotifTabs(id self, id svc) {
    NSArray *hide = PTChosen(@"customisation_notification_tabs");
    if (!hide.count) return nil;
    NSMutableSet *ids = [NSMutableSet set];
    for (NSString *t in hide) {
        NSString *bare = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        [ids addObject:bare];
        [ids addObject:[@"ntab:" stringByAppendingString:bare]];  // X for iOS's sections are "ntab:<id>"
    }
    sNotifRaw = YES;
    NSInteger n = ((NSInteger (*)(id, SEL, id))objc_msgSend)(self, @selector(numberOfTabsIn:), svc);
    NSMutableArray *kept = [NSMutableArray array];
    for (NSInteger i = 0; i < n; i++) {
        id vc = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(self, @selector(segmentedViewController:pageViewControllerAtIndex:), svc, i);
        id section = [vc respondsToSelector:@selector(scribeSection)] ? ((id (*)(id, SEL))objc_msgSend)(vc, @selector(scribeSection)) : nil;
        if (![section isKindOfClass:NSString.class] || ![ids containsObject:section]) [kept addObject:@(i)];
    }
    sNotifRaw = NO;
    return kept.count && kept.count != (NSUInteger)n ? kept : nil;
}

static NSInteger PTNotifIndex(id self, id svc, NSInteger i) {
    NSArray<NSNumber *> *tabs = PTNotifTabs(self, svc);
    return tabs && i >= 0 && i < (NSInteger)tabs.count ? tabs[i].integerValue : i;
}

%group PTNotifications
%hook T1NotificationsViewController
- (NSInteger)numberOfTabsIn:(id)svc {
    if (sNotifRaw) return %orig;
    NSArray *tabs = PTNotifTabs(self, svc);
    return tabs ? (NSInteger)tabs.count : %orig;
}
- (id)segmentedViewController:(id)svc pageViewControllerAtIndex:(NSInteger)i {
    return %orig(svc, sNotifRaw ? i : PTNotifIndex(self, svc, i));
}
- (id)segmentedViewController:(id)svc descriptorAtIndex:(NSInteger)i {
    return %orig(svc, sNotifRaw ? i : PTNotifIndex(self, svc, i));
}
%end
%end

static __thread BOOL sDashQuery;

static NSArray *PTSidebarClaim(NSArray *panels) {
    if (!sDashQuery || ![panels isKindOfClass:NSArray.class]) return panels;
    static NSDictionary<NSString *, NSArray<NSNumber *> *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // T1PanelIdentity: 2 notifications, 4 messages, 6 bookmarks, 7 lists, 8 profile, 9 communities,
        // 11 spaces, 12 creator, 13 birdwatch, 14 grok, 15 premium hub, 16 jobs, 17 payments,
        // 19 account analytics, 22 follower requests, 26 video.
        map = @{@"Profile": @[@8], @"Premium": @[@15], @"Grok": @[@14], @"Money": @[@17], @"Notifications": @[@2],
                @"DMs": @[@4], @"XChat": @[@4], @"Communities": @[@9], @"ExploreImmersive": @[@26], @"Bookmarks": @[@6],
                @"Jobs": @[@16], @"Lists": @[@7], @"BirdwatchNotes": @[@13], @"Spaces": @[@11],
                @"CreatorStudio": @[@12], @"Monetization": @[@12], @"PendingFollowers": @[@22], @"Analytics": @[@19]};
    });
    NSMutableArray *out = [panels mutableCopy];
    for (NSString *name in PTChosen(@"customisation_sidebar_tabs"))
        for (NSNumber *panel in map[[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]] ?: @[])
            if (![out containsObject:panel]) [out addObject:panel];
    return out;
}

%group PTSidebar
%hook T1DashContentController
- (void)updateVisiblePanelIDs {
    BOOL saved = sDashQuery;
    sDashQuery = YES;
    @try {
        %orig;
    } @finally {
        sDashQuery = saved;
    }
}
%end
%end


// CUSTOM_NAVBAR_TABS (customisation_navbar_tabs): bottom bar tabs to hide, by X for Android's names
// (Customise.navBar), as X for iOS's panels; by default Grok's, as on Android (Pref's list default).
// X for iOS limits its tab entries to the bar's capacity in -_t1_tabEntriesLimitedToBottomCapacity:;
// the hidden ones leave before that, so the rest move up. Home always stays. X for Android has no profile
// tab (the profile is in the side menu), so X for iOS's (panel 8, the picture at the right) always goes.
// X for iOS also shows a Communities tab (panel 9) where X for Android shows none, so while the setting was
// never changed it goes too; once the user picks tabs, their list decides. On iPad X adds Lists (panel 7) and
// Activity history (panel 24), which X for Android's bar never has (both stay in the side menu): they always go.
static NSSet<NSNumber *> *PTNavbarHidden(void) {
    static NSDictionary<NSString *, NSNumber *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{@"GUIDE": @5, @"SPACES": @11, @"COMMUNITIES": @9, @"NOTIFICATIONS": @2, @"COMMUNITY_NOTES": @13,
                @"BOOKMARKS": @6, @"DMS": @4, @"X_CHAT": @4, @"GROK": @14, @"MEDIA_TAB": @26};
    });
    NSMutableSet *ids = [NSMutableSet setWithObjects:@8, @7, @24, nil];
    if (![PikoDefaults() persistentDomainForName:@"piko"][@"customisation_navbar_tabs"]) [ids addObject:@9];
    for (NSString *name in PTChosen(@"customisation_navbar_tabs")) {
        NSNumber *n = map[[[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] uppercaseString]];
        if (n) [ids addObject:n];
    }
    return ids;
}

static long long PTEntryPanel(id entry) {
    for (NSString *k in @[ @"panelID", @"panelIdentifier", @"panel" ]) {
        if (![entry respondsToSelector:NSSelectorFromString(k)]) continue;
        @try {
            id v = [entry valueForKey:k];
            if ([v respondsToSelector:@selector(longLongValue)]) return [v longLongValue];
        } @catch (__unused id e) {}
    }
    return LLONG_MIN;
}

%group PTNavbar
%hook T1TabbedAppNavigationViewController
- (NSArray *)_t1_tabEntriesLimitedToBottomCapacity:(NSArray *)entries {
#ifdef PIKO_DEV
    NSMutableString *line = [NSMutableString stringWithString:@"tab entries:"];
    for (id e in entries) [line appendFormat:@" %@=%lld", NSStringFromClass([e class]), PTEntryPanel(e)];
    PikoMenuLog(line);
#endif
    NSSet *hidden = PTNavbarHidden();
    if (!hidden.count || ![entries isKindOfClass:NSArray.class]) return %orig;
    NSMutableArray *kept = [NSMutableArray array];
    for (id e in entries) {
        long long panel = PTEntryPanel(e);
        if (panel != LLONG_MIN && [hidden containsObject:@(panel)]) continue;
        [kept addObject:e];
    }
    return %orig(kept.count ? kept : entries);
}
%end
%end

%group PTSidebarLegacy
%hook T1TabbedAppNavigationViewController
- (NSArray *)visiblePanelIDsForAppNavigation:(id)navigation {
    return PTSidebarClaim(%orig);
}
%end
%end

%group PTSidebarSwift
%hook _TtC14T1TwitterSwift20XTabbedAppNavigation
- (NSArray *)visiblePanelIDs {
    return PTSidebarClaim(%orig);
}
%end
%end

/// The collection's initializer takes objects and integers only (checked, so a changed X can't
/// be called with the wrong arguments).
static BOOL PTSearchHookable(void) {
    Class c = objc_getClass("T1URTGenericViewControllerCollection");
    Method m = c ? class_getInstanceMethod(c, @selector(initWithAccount:entries:priorityQueueActions:displayLocation:isViewControllerCachingEnabled:)) : NULL;
    if (!m || method_getNumberOfArguments(m) != 7) return NO;
    for (unsigned i = 2; i < 7; i++) {
        char t[16];
        method_getArgumentType(m, i, t, sizeof t);
        if (!strchr("@qQlLiIBc", t[0])) return NO;
    }
    return YES;
}

%group PTSearchSuggestions
%hook TTSRecentSearchesDatastore
- (NSArray *)recentSearches {
    return [PikoDefaults() boolForKey:@"misc_hide_search_suggestions"] ? @[] : %orig;
}
%end
%end

%ctor {
    if (objc_getClass("T1ProfileDisplayNormalMainContentProvider")) %init;
    if (PTSearchHookable()) %init(PTSearch);
    if ([objc_getClass("TTSRecentSearchesDatastore") instancesRespondToSelector:@selector(recentSearches)]) %init(PTSearchSuggestions);
    if (objc_getClass("T1NotificationsViewController")) %init(PTNotifications);
    if ([objc_getClass("T1TabbedAppNavigationViewController") instancesRespondToSelector:@selector(_t1_tabEntriesLimitedToBottomCapacity:)])
        %init(PTNavbar);
    if (objc_getClass("T1DashContentController")) {
        %init(PTSidebar);
        if ([objc_getClass("T1TabbedAppNavigationViewController") instancesRespondToSelector:@selector(visiblePanelIDsForAppNavigation:)])
            %init(PTSidebarLegacy);
        if ([objc_getClass("_TtC14T1TwitterSwift20XTabbedAppNavigation") instancesRespondToSelector:@selector(visiblePanelIDs)])
            %init(PTSidebarSwift);
    }

}

// CUSTOM_TIMELINE_TABS (customisation_timeline_tabs): show_both, hide_forYou or hide_following, as
// Android's Pref.timelineTab. X for iOS's Home container is the data source of its tab strip; the
// hidden page (scribe section "home" = For You; "latest" or "ranked_following" = Following, by its sort) is left out
// of it, and every
// index the strip reports back is mapped to the container's own. The strip reads its tabs once, so
// the choice is fixed per container until X reloads its tabs (Android: "App restart is recommended").
static BOOL sHomeRaw;
static char kPTHomeTabs;
static NSArray<NSString *> *PTHomeHidden(void) {
    NSString *v = [PikoDefaults() stringForKey:@"customisation_timeline_tabs"];
    if ([v isEqualToString:@"hide_forYou"]) return @[ @"home" ];
    if ([v isEqualToString:@"hide_following"]) return @[ @"latest", @"ranked_following" ];
    return nil;
}
/// The container's indices of the strip's tabs, or nil for all of them.
static NSArray<NSNumber *> *PTHomeTabs(id self, id svc) {
    if (sHomeRaw) return nil;
    sHomeRaw = YES;
    NSInteger n = ((NSInteger (*)(id, SEL, id))objc_msgSend)(self, @selector(numberOfTabsIn:), svc);
    // Cached as @[@(n), tabs or NSNull]: worked out again only when X's own count changes.
    NSArray *cache = objc_getAssociatedObject(self, &kPTHomeTabs);
    if (!cache || [cache[0] integerValue] != n) {
        NSArray<NSString *> *hide = PTHomeHidden();
        NSMutableArray *kept = [NSMutableArray array];
        for (NSInteger i = 0; hide && i < n; i++) {
            id vc = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(self, @selector(segmentedViewController:pageViewControllerAtIndex:), svc, i);
            id section = [vc respondsToSelector:@selector(scribeSection)] ? ((id (*)(id, SEL))objc_msgSend)(vc, @selector(scribeSection)) : nil;
            if (![hide containsObject:section ?: @""]) [kept addObject:@(i)];
        }
        BOOL use = hide && kept.count && (NSInteger)kept.count != n;
#ifdef PIKO_DEV
        NSMutableArray *secs = [NSMutableArray array];
        for (NSInteger i = 0; hide && i < n; i++) {
            id vc = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(self, @selector(segmentedViewController:pageViewControllerAtIndex:), svc, i);
            [secs addObject:[NSString stringWithFormat:@"%@:%@", NSStringFromClass([vc class]),
                [vc respondsToSelector:@selector(scribeSection)] ? ((id (*)(id, SEL))objc_msgSend)(vc, @selector(scribeSection)) : @"-"]];
        }
        PikoMenuLog([NSString stringWithFormat:@"hometabs n=%ld hide=%@ kept=%@ secs=%@", (long)n, hide, kept, secs]);
#endif
        cache = @[@(n), use ? [kept copy] : NSNull.null];
        objc_setAssociatedObject(self, &kPTHomeTabs, cache, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    sHomeRaw = NO;
    return cache[1] == NSNull.null ? nil : cache[1];
}
/// The strip's index → the container's.
static NSInteger PTHomeIn(id self, id svc, NSInteger i) {
    NSArray *tabs = PTHomeTabs(self, svc);
    return tabs && i >= 0 && i < (NSInteger)tabs.count ? [tabs[i] integerValue] : i;
}

%group PTHome
%hook _TtC32TwitterHomeFeatureImplementation35HomeTimelineContainerViewController
- (NSInteger)numberOfTabsIn:(id)svc {
    NSArray *tabs = PTHomeTabs(self, svc);
    return tabs ? (NSInteger)tabs.count : %orig;
}
- (id)segmentedViewController:(id)svc pageViewControllerAtIndex:(NSInteger)i { return %orig(svc, PTHomeIn(self, svc, i)); }
- (id)segmentedViewController:(id)svc descriptorAtIndex:(NSInteger)i { return %orig(svc, PTHomeIn(self, svc, i)); }
- (BOOL)segmentedViewController:(id)svc shouldSelectViewControllerAtIndex:(NSInteger)i { return %orig(svc, PTHomeIn(self, svc, i)); }
- (void)segmentedViewController:(id)svc didTapTabAtIndex:(NSInteger)i { %orig(svc, PTHomeIn(self, svc, i)); }
- (void)segmentedViewController:(id)svc didLongPressAtIndex:(NSInteger)i { %orig(svc, PTHomeIn(self, svc, i)); }
- (BOOL)segmentedViewController:(id)svc isUnreadIndicatorTabAtIndex:(NSInteger)i { return %orig(svc, PTHomeIn(self, svc, i)); }
- (BOOL)segmentedViewController:(id)svc isPrewarmableTabAtIndex:(NSInteger)i { return %orig(svc, PTHomeIn(self, svc, i)); }
- (id)segmentedViewController:(id)svc menuForTabAtIndex:(NSInteger)i { return %orig(svc, PTHomeIn(self, svc, i)); }
- (void)segmentedViewController:(id)svc willSelectViewController:(id)vc atIndex:(NSInteger)i indexChanged:(BOOL)c {
    %orig(svc, vc, PTHomeIn(self, svc, i), c);
}
- (void)segmentedViewController:(id)svc didSelectViewController:(id)vc atIndex:(NSInteger)i previousIndex:(NSInteger)p trigger:(NSInteger)t {
    %orig(svc, vc, PTHomeIn(self, svc, i), PTHomeIn(self, svc, p), t);
}
- (void)segmentedViewController:(id)svc didScrollToFractionalIndex:(double)f {
    NSArray *tabs = PTHomeTabs(self, svc);
    if (tabs && f >= 0) {
        NSInteger lo = MIN((NSInteger)floor(f), (NSInteger)tabs.count - 1), hi = MIN(lo + 1, (NSInteger)tabs.count - 1);
        double a = [tabs[lo] doubleValue], b = [tabs[hi] doubleValue];
        f = a + (f - lo) * (b - a);
    }
    %orig(svc, f);
}
%end
%end
%ctor {
    if (objc_getClass("_TtC32TwitterHomeFeatureImplementation35HomeTimelineContainerViewController")) %init(PTHome);
}
