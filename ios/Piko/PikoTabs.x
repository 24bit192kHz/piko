// X's tab strips, as on Android (Customise.java):
// CUSTOM_PROFILE_TABS (customisation_profile_tabs): profile tabs to hide, by X for Android's tab ids
// (tweets, tweets_replies, subs, highlights, articles, media), mapped to X for iOS's profile entries.
// X for iOS groups them: [All, Posts] [Replies] [Reposts] [Photos, Videos] (+ subs, highlights,
// articles, live when the profile has them); a group with nothing left goes.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"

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

%ctor {
    if (objc_getClass("T1ProfileDisplayNormalMainContentProvider")) %init;
}
