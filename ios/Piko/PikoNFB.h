// NeoFreeBird as the engine under Piko on iOS. Its settings are shown and changed from Piko's own screen, in
// Android's categories; NeoFreeBird's screen is not used. Everything goes through the runtime, so a build without
// NeoFreeBird simply has none of its rows, and the settings file keeps working.
#pragma once
#import <UIKit/UIKit.h>

FOUNDATION_EXPORT BOOL PikoNFBAvailable(void);
/// The registry entry for a spec item ("key", "!key" inverted, or "action:" for a button), and its page.
FOUNDATION_EXPORT NSDictionary *PikoNFBEntry(NSString *item, NSString **page);
/// NeoFreeBird pages whose own options (those no Android setting covers) go under an Android section method
/// (e.g. "Timeline"), each as a group titled with the page's name.
FOUNDATION_EXPORT NSArray<NSString *> *PikoNFBPagesForSection(NSString *method);
FOUNDATION_EXPORT NSString *PikoNFBPageTitle(NSString *page);
FOUNDATION_EXPORT NSString *PikoNFBTitle(NSDictionary *entry);
/// The entry's description, or nil.
FOUNDATION_EXPORT NSString *PikoNFBDetail(NSDictionary *entry);
FOUNDATION_EXPORT BOOL PikoNFBIsToggle(NSDictionary *entry);
FOUNDATION_EXPORT BOOL PikoNFBBool(NSString *key);
/// Whether a registry entry is shown at an Android row already (so not again among the page's own options).
FOUNDATION_EXPORT BOOL PikoNFBCoveredByAndroid(NSDictionary *entry);

/// The settings file's NeoFreeBird part: the Android keys NeoFreeBird does (Android's types and values), and every
/// other NeoFreeBird setting as "ios_<key>" (Android keeps those untouched).
FOUNDATION_EXPORT NSDictionary<NSString *, id> *PikoNFBExport(void);
/// Applies a settings file's NeoFreeBird part (Android keys win over ios_ ones); returns the keys it used.
FOUNDATION_EXPORT NSSet<NSString *> *PikoNFBImport(NSDictionary<NSString *, id> *values);
FOUNDATION_EXPORT void PikoNFBReset(void);

/// NeoFreeBird's page controllers, kept by a Piko screen so their actions (pickers, prompts, pushes) and switch
/// side effects run as on their own screen.
@interface PikoNFBHost : NSObject
- (instancetype)initWithOwner:(UIViewController *)owner;
/// The page's rows as its own screen would show them (children of an off switch hidden).
- (NSArray<NSDictionary *> *)visibleEntries:(NSString *)page;
- (void)setToggle:(NSDictionary *)entry page:(NSString *)page on:(BOOL)on;
- (void)perform:(NSDictionary *)entry page:(NSString *)page;
/// A button's current value (timeout, sort, domain), or nil.
- (NSString *)subtitle:(NSDictionary *)entry page:(NSString *)page;
@end
