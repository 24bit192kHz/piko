// "Mute" in the text selection menu (MUTE_SELECTION_MENU), as Android's MutedWords: the selected
// words go on Piko's muted words list (the shared core hides posts containing them in every
// timeline from then on), the post itself is hidden by its id, its page closes, and a toast offers
// Undo. The word is cleaned and the list edited by the core (core/src/muted.rs), as on Android.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import "piko_core.h"

@interface NSObject (PMSStream)
- (void)deleteItemAtIndexPath:(id)path withRowAnimation:(long long)animation;
- (void)insertItem:(id)item atIndexPath:(id)path withRowAnimation:(long long)animation;
- (id)indexPathForItem:(id)item;
@end

static NSString *PMSTake(char *s) {
    if (!s) return nil;
    NSString *out = [NSString stringWithUTF8String:s];
    piko_free_string(s);
    return out;
}

/// Android's cap on muted post ids.
static const NSUInteger kPMSIdsCap = 500;

/// The post a view belongs to: the first view up the chain whose view model is a post.
static long long PMSPostID(UIView *view) {
    for (UIView *v = view; v; v = v.superview) {
        if (![v respondsToSelector:@selector(viewModel)]) continue;
        id vm = ((id (*)(id, SEL))objc_msgSend)(v, @selector(viewModel));
        PikoPost *post = vm ? PikoPostFromViewModel(vm) : nil;
        if (post.statusID) return post.statusID;
    }
    return 0;
}

static UIViewController *PMSController(UIView *view) {
    for (UIResponder *r = view; r; r = r.nextResponder)
        if ([r isKindOfClass:UIViewController.class]) return (UIViewController *)r;
    return nil;
}

static NSMutableArray<NSString *> *PMSIds(void) {
    NSMutableArray *ids = [NSMutableArray array];
    for (NSString *s in [[PikoDefaults() stringForKey:@"piko_muted_ids"] ?: @"" componentsSeparatedByString:@","])
        if (s.longLongValue > 0) [ids addObject:s];
    return ids;
}

static void PMSSetIds(NSArray<NSString *> *ids) {
    [PikoDefaults() setObject:[ids componentsJoinedByString:@","] forKey:@"piko_muted_ids"];
}

static void PMSSetWords(NSString *raw) {
    [PikoDefaults() setObject:raw ?: @"" forKey:@"mute_muted_words"];
}

static id PMSValue(id obj, NSString *key) {
    @try {
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

/// The post a timeline stream object shows (the object itself, or the post it wraps).
static PikoPost *PMSStreamPost(id obj) {
    PikoPost *p = PikoPostFromViewModel(obj);
    for (NSString *key in @[ @"status", @"tweet", @"statusViewModel", @"twitterStatus" ])
        if (!p) p = PikoPostFromViewModel(PMSValue(obj, key));
    return p;
}

static void PMSTimelines(UIViewController *vc, Class base, NSMutableArray *out) {
    if (!vc) return;
    if ([vc isKindOfClass:base] && ![out containsObject:vc]) [out addObject:vc];
    for (UIViewController *c in vc.childViewControllers) PMSTimelines(c, base, out);
    if ([vc isKindOfClass:UINavigationController.class])
        for (UIViewController *c in ((UINavigationController *)vc).viewControllers) PMSTimelines(c, base, out);
    if (vc.presentedViewController) PMSTimelines(vc.presentedViewController, base, out);
}

/// Android's recheckOnScreen: the timelines already loaded (home, profiles, search, lists: all of X's
/// TFNItemsDataViewControllers) drop the posts the muted words and ids now hide, as the core decides
/// for new pages, without waiting for a refresh.
/// Returns what it removed, for Undo: [timeline (weak), item, index path], top to bottom.
static NSArray *PMSRecheckTimelines(void) {
    NSMutableArray *removed = [NSMutableArray array];
    Class base = NSClassFromString(@"TFNItemsDataViewController");
    if (!base) return removed;
    NSMutableArray *vcs = [NSMutableArray array];
    for (UIWindow *w in UIApplication.sharedApplication.windows) PMSTimelines(w.rootViewController, base, vcs);
    for (UIViewController *vc in vcs) {
        NSArray *sections = PMSValue(vc, @"sections");
        if (![sections isKindOfClass:NSArray.class]) continue;
        NSMutableArray<NSIndexPath *> *hit = [NSMutableArray array];
        NSUInteger posts = 0;
        NSString *shape = nil;
        for (NSUInteger s = 0; s < sections.count; s++) {
            id sec = sections[s];
            NSArray *items = [sec isKindOfClass:NSArray.class] ? sec : PMSValue(sec, @"items");
            if (![items isKindOfClass:NSArray.class]) continue;
            for (NSUInteger i = 0; i < items.count; i++) {
                PikoPost *post = PMSStreamPost(items[i]);
                if (!shape && items.count) shape = [NSString stringWithFormat:@"%@/%@", NSStringFromClass([sec class]), NSStringFromClass([items[i] class])];
                if (!post) continue;
                posts++;
                char *reason = piko_muted_reason(post.text.UTF8String, post.statusID);
                if (!reason) continue;
                piko_free_string(reason);
                [hit addObject:[NSIndexPath indexPathForRow:i inSection:s]];
            }
        }
        if ([vc respondsToSelector:@selector(deleteItemAtIndexPath:withRowAnimation:)])
            for (NSIndexPath *path in hit.reverseObjectEnumerator) {
                NSArray *items = [sections[path.section] isKindOfClass:NSArray.class] ? sections[path.section] : PMSValue(sections[path.section], @"items");
                NSPointerArray *weakVC = [NSPointerArray weakObjectsPointerArray];
                [weakVC addPointer:(__bridge void *)vc];
                [removed insertObject:@[ weakVC, items[path.row], path ] atIndex:0];
                ((void (*)(id, SEL, id, long long))objc_msgSend)(vc, @selector(deleteItemAtIndexPath:withRowAnimation:), path, UITableViewRowAnimationFade);
            }
        PikoMenuLog([NSString stringWithFormat:@"mute recheck: %@ %lu sections (%@), %lu posts, %lu removed", NSStringFromClass(vc.class),
                                               (unsigned long)sections.count, shape ?: @"-", (unsigned long)posts, (unsigned long)hit.count]);
    }
    return removed;
}

/// Undo puts the removed posts back where they were (Android's recheck shows them again), except one
/// that is still hidden (another muted word) or that the timeline no longer has room for.
static NSUInteger PMSRestore(NSArray *removed) {
    NSUInteger back = 0;
    for (NSArray *entry in removed) {
        UIViewController *vc = (__bridge UIViewController *)[(NSPointerArray *)entry[0] pointerAtIndex:0];
        id item = entry[1];
        NSIndexPath *path = entry[2];
        if (!vc || [vc indexPathForItem:item]) continue;
        PikoPost *post = PMSStreamPost(item);
        char *reason = post ? piko_muted_reason(post.text.UTF8String, post.statusID) : NULL;
        if (reason) {
            piko_free_string(reason);
            continue;
        }
        NSArray *sections = PMSValue(vc, @"sections");
        if (![sections isKindOfClass:NSArray.class] || path.section >= (NSInteger)sections.count) continue;
        id sec = sections[path.section];
        NSArray *items = [sec isKindOfClass:NSArray.class] ? sec : PMSValue(sec, @"items");
        if (![items isKindOfClass:NSArray.class] || path.row > (NSInteger)items.count) continue;
        [vc insertItem:item atIndexPath:path withRowAnimation:UITableViewRowAnimationFade];
        back++;
    }
    return back;
}

static void PMSMute(UITextView *tv) {
    NSString *selected = [tv textInRange:tv.selectedTextRange];
    NSString *word = PMSTake(piko_mute_clean(selected.UTF8String ?: ""));
    if (!word.length) return;
    NSString *before = [PikoDefaults() stringForKey:@"mute_muted_words"] ?: @"";
    NSString *after = PMSTake(piko_mute_add(before.UTF8String, word.UTF8String));
    BOOL added = after != nil;
    if (added) PMSSetWords(after);
    long long pid = PMSPostID(tv);
    NSString *idText = pid ? [NSString stringWithFormat:@"%lld", pid] : nil;
    if (idText) {
        NSMutableArray *ids = PMSIds();
        [ids removeObject:idText];
        [ids addObject:idText];
        while (ids.count > kPMSIdsCap) [ids removeObjectAtIndex:0];
        PMSSetIds(ids);
    }
    PikoSyncConfig();
    PikoMenuLog([NSString stringWithFormat:@"mute selection: \"%@\" added %d post %lld -> \"%@\"", word, added, pid,
                                           [PikoDefaults() stringForKey:@"mute_muted_words"]]);
    tv.selectedRange = NSMakeRange(0, 0);
    // The post's page closes, back to where it was opened from (Android finishes the screen).
    UIViewController *vc = PMSController(tv);
    UINavigationController *nav = vc.navigationController;
    if (pid && nav.viewControllers.count > 1) [nav popViewControllerAnimated:YES];
    NSArray *removed = PMSRecheckTimelines();
    NSString *label = [PikoString(@"piko_mute_selection_done") stringByReplacingOccurrencesOfString:@"%s" withString:word];
    NSString *undo = PikoXText(@"T1Strings_T1Strings", @"FEEDBACK_UNDO");
    PikoToastAction(label, undo, ^{
        if (added) PMSSetWords(PMSTake(piko_mute_remove(([PikoDefaults() stringForKey:@"mute_muted_words"] ?: @"").UTF8String, word.UTF8String)));
        if (idText) {
            NSMutableArray *ids = PMSIds();
            [ids removeObject:idText];
            PMSSetIds(ids);
        }
        PikoSyncConfig();
        NSUInteger back = PMSRestore(removed);
        PikoMenuLog([NSString stringWithFormat:@"mute selection undone: \"%@\" -> \"%@\", %lu restored", word,
                                               [PikoDefaults() stringForKey:@"mute_muted_words"], (unsigned long)back]);
    });
}

/// The menu offers Mute on read-only text (a post's), not in the composer or other fields.
static BOOL PMSAllowed(UITextView *tv) {
    if (tv.editable || ![PikoDefaults() boolForKey:@"mute_selection_menu"]) return NO;
    NSString *selected = [tv textInRange:tv.selectedTextRange];
    return [selected stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
}

%hook UITextView
- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    if (action == @selector(piko_muteSelection:)) return PMSAllowed(self);
    return %orig;
}

%new
- (void)piko_muteSelection:(id)sender {
    PMSMute(self);
}
%end

%ctor {
    %init;
    dispatch_async(dispatch_get_main_queue(), ^{
        // X's text views show the shared menu's custom items next to Copy (iOS 16+ keeps them too).
        UIMenuItem *item = [[UIMenuItem alloc] initWithTitle:PikoString(@"piko_mute_selection") action:@selector(piko_muteSelection:)];
        UIMenuController *menu = UIMenuController.sharedMenuController;
        menu.menuItems = [(menu.menuItems ?: @[]) arrayByAddingObject:item];
    });
}
