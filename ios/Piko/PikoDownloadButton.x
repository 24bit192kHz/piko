// VID_INLINE_DOWNLOAD_BUTTON (vid_inline_download_button), as on Android (InlineDownloadButton.java): a
// download button at the end of every post's action bar in the timeline. A tap downloads the post's media:
// videos and GIFs through NeoFreeBird's downloader (its quality sheet, or the highest quality at once when
// VID_NATIVE_DOWNLOADER_AUTODOWNLOAD_HIGHEST_VIDEO_RES / download_highest_quality is on), photos at their
// original size into Photos. A post without media says so, as Android's toast.
//
// X for iOS lays the bar out from a list of button classes (+_t1_inlineActionViewClassesForViewModel:…);
// the button is a subclass of X's share button added to that list, so X sizes and spaces it like the rest.
#import <UIKit/UIKit.h>
#import <Photos/Photos.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

@interface TTAStatusInlineActionButton : UIView
@property (readonly, nonatomic) id viewModel;
@end

@interface TTAStatusInlineShareButton : TTAStatusInlineActionButton
@end

@interface PikoInlineDownloadButton : TTAStatusInlineShareButton
@end

@interface DownloadInlineButton : NSObject
- (void)presentDownloadOptionsForMediaEntities:(NSArray *)mediaEntities;
@end

static BOOL PDBOn(void) {
    // NeoFreeBird's download_videos (VID_NATIVE_DOWNLOADER, on unless switched off) carries the downloader.
    id nfb = [NSUserDefaults.standardUserDefaults objectForKey:@"download_videos"];
    return [PikoDefaults() boolForKey:@"vid_inline_download_button"] && (!nfb || [nfb boolValue]);
}

static id PDBValue(id obj, NSString *key) {
    if (!obj || ![obj respondsToSelector:NSSelectorFromString(key)]) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (__unused id e) {
        return nil;
    }
}

/// The media of the post a view model shows (the reposted post for a repost).
static NSArray *PDBMedia(id viewModel) {
    NSMutableArray *candidates = [NSMutableArray array];
    for (id o in @[ viewModel ?: NSNull.null, PDBValue(viewModel, @"status") ?: NSNull.null, PDBValue(viewModel, @"tweet") ?: NSNull.null ]) {
        if (o == NSNull.null) continue;
        id shown = PDBValue(o, @"representedStatus") ?: PDBValue(o, @"retweetedStatus");
        if (shown) [candidates addObject:shown];
        [candidates addObject:o];
    }
    for (id o in candidates) {
        NSArray *media = PDBValue(PDBValue(o, @"entities"), @"media");
        if (![media isKindOfClass:NSArray.class] || !media.count) continue;
#ifdef PIKO_DEV
        PikoMenuLog([NSString stringWithFormat:@"download: %lu media from %@ (model %@)", (unsigned long)media.count,
                     NSStringFromClass([o class]), NSStringFromClass([viewModel class])]);
#endif
        return media;
    }
#ifdef PIKO_DEV
    PikoMenuLog([@"download: no media, model " stringByAppendingString:NSStringFromClass([viewModel class])]);
#endif
    return @[];
}

static void PDBSavePhotos(NSArray<NSString *> *urls) {
    dispatch_group_t group = dispatch_group_create();
    NSMutableArray<NSURL *> *files = [NSMutableArray array];
    for (NSString *u in urls) {
        NSURLComponents *c = [NSURLComponents componentsWithString:u];
        if (!c) continue;
        NSMutableArray *items = [NSMutableArray array];
        for (NSURLQueryItem *q in c.queryItems)
            if (![q.name isEqualToString:@"name"]) [items addObject:q];
        [items addObject:[NSURLQueryItem queryItemWithName:@"name" value:@"orig"]];
        c.queryItems = items;
        dispatch_group_enter(group);
        [[NSURLSession.sharedSession downloadTaskWithURL:c.URL completionHandler:^(NSURL *loc, NSURLResponse *resp, NSError *err) {
            if (loc && !err) {
                NSString *ext = u.pathExtension.length ? u.pathExtension : @"jpg";
                NSURL *dst = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
                              [NSString stringWithFormat:@"piko-%@.%@", NSUUID.UUID.UUIDString, ext]];
                if ([NSFileManager.defaultManager moveItemAtURL:loc toURL:dst error:nil]) {
                    @synchronized(files) { [files addObject:dst]; }
                }
            }
            dispatch_group_leave(group);
        }] resume];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (!files.count) {
            PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
            return;
        }
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
            for (NSURL *f in files) [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:f];
        } completionHandler:^(BOOL ok, __unused NSError *error) {
            for (NSURL *f in files) [NSFileManager.defaultManager removeItemAtURL:f error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                // As NeoFreeBird's direct save: a success tap, no message.
                if (ok) [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
                else PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
            });
        }];
    });
}

%subclass PikoInlineDownloadButton : TTAStatusInlineShareButton

+ (id)buttonImageNameForUIControlState:(unsigned long long)state viewModel:(id)viewModel options:(unsigned long long)options account:(id)account {
    return @"arrow_down_circle_stroke";
}

- (NSString *)accessibilityLabel {
    return PikoString(@"piko_pref_native_downloader_alert_title");
}

- (void)didTap {
    NSArray *media = PDBMedia(self.viewModel);
    NSMutableArray *videos = [NSMutableArray array];
    NSMutableArray<NSString *> *photos = [NSMutableArray array];
    for (id m in media) {
        NSInteger type = [PDBValue(m, @"mediaType") integerValue];
        if (type == 2 || type == 3) [videos addObject:m];
        else if (type == 1) {
            NSString *u = PDBValue(m, @"mediaURL");
            if ([u isKindOfClass:NSString.class] && u.length) [photos addObject:u];
        }
    }
    if (videos.count) {
        static char key;
        DownloadInlineButton *downloader = objc_getAssociatedObject(self, &key);
        if (!downloader) {
            downloader = [objc_getClass("DownloadInlineButton") new];
            objc_setAssociatedObject(self, &key, downloader, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (downloader) {
            [downloader presentDownloadOptionsForMediaEntities:videos];
            return;
        }
    }
    if (photos.count) {
        PDBSavePhotos(photos);
        return;
    }
    PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
}

%end

%hook TTAStatusInlineActionsView
// The timeline's action bar (displayType 0): the download button last, as on Android.
+ (NSArray *)_t1_inlineActionViewClassesForViewModel:(id)viewModel options:(unsigned long long)options displayType:(long long)displayType account:(id)account {
    NSArray *classes = %orig;
    if (displayType != 0 || !PDBOn() || ![classes containsObject:objc_getClass("TTAStatusInlineReplyButton")]) return classes;
    Class download = objc_getClass("PikoInlineDownloadButton");
    if (!download || [classes containsObject:download]) return classes;
    return [classes arrayByAddingObject:download];
}
%end

%ctor {
    if (objc_getClass("TTAStatusInlineShareButton") && objc_getClass("TTAStatusInlineActionsView")) %init;
}
