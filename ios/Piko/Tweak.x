// Piko for iOS: the Android app's rules (the shared Rust core) applied to X's
// responses, next to NeoFreeBird. NeoFreeBird stays unmodified: Piko is a
// second dylib, so updating either is a version bump.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoSettingsViewController.h"

@interface TNLResponseInfo : NSObject
@end

@interface T1ProfileDisplayNormalSubheaderContentProvider : NSObject
@end

@interface ModernSettingsViewController : UIViewController
@property (nonatomic, strong) NSArray *sections;
@end

// Every finished request passes here before X parses it (NeoFreeBird hooks the
// same initializer; the hooks chain).
%group Responses
%hook TNLResponseInfo
- (instancetype)initWithFinalURLRequest:(NSURLRequest *)request
                            URLResponse:(NSURLResponse *)response
                                 source:(NSInteger)source
                                   data:(NSData *)data
                     temporarySavedFile:(id)temporarySavedFile {
    NSData *rewritten = nil;
    @try {
        rewritten = PikoRewrite(request, data);
    } @catch (__unused NSException *e) {
    }
    return %orig(request, response, source, rewritten ?: data, temporarySavedFile);
}
%end
%end

// MISC_HIDE_SOCIAL_PROOF: Android returns early from SocialProofView.setSocialProofData
// (the "Followed by …" line under a profile); here that line's subheader entry is left
// out. The "Followers you know" list itself stays, as on Android.
%group SocialProof
%hook T1ProfileDisplayNormalSubheaderContentProvider
- (id)contentSubheaderEntries {
    id entries = %orig;
    if (![entries isKindOfClass:NSArray.class] || ![PikoDefaults() boolForKey:@"misc_hide_social_proof"]) return entries;
    id proof = nil;
    @try {
        proof = [self valueForKey:@"friendsFollowingSocialProofSubheaderEntry"];
    } @catch (__unused NSException *e) {
    }
    if (!proof) return entries;
    NSMutableArray *kept = [entries mutableCopy];
    [kept removeObjectIdenticalTo:proof];
    return kept;
}
%end
%end

// "Piko" first in NeoFreeBird's settings.
%group NeoFreeBirdSettings
%hook ModernSettingsViewController
- (void)setupSections {
    %orig;
    NSMutableArray *sections = [self.sections mutableCopy] ?: [NSMutableArray array];
    [sections insertObject:@{
        @"title": @"Piko",
        @"subtitle": PikoString(@"piko_title_ads"),
        @"icon": @"settings_stroke",
        @"action": @"piko_showSettings"
    } atIndex:0];
    self.sections = sections;
}

%new
- (void)piko_showSettings {
    PikoSettingsViewController *vc = [PikoSettingsViewController new];
    if (self.navigationController) {
        [self.navigationController pushViewController:vc animated:YES];
    } else {
        [self presentViewController:[[UINavigationController alloc] initWithRootViewController:vc] animated:YES completion:nil];
    }
}
%end
%end

%ctor {
    PikoStart();
    %init(Responses);
    if (objc_getClass("T1ProfileDisplayNormalSubheaderContentProvider")) {
        %init(SocialProof);
    }
    if (objc_getClass("ModernSettingsViewController")) {
        %init(NeoFreeBirdSettings);
    }
}
