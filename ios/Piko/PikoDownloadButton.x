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
#import "PikoAlbum.h"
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
        if (![media isKindOfClass:NSArray.class] || !media.count) media = PDBValue(o, @"representedMediaEntities");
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

/// The mp4 variant of a video or GIF with the most pixels (from the "/WxH/" in its URL), as NeoFreeBird's
/// highest-quality download picks it.
static NSString *PDBBestMP4(id media) {
    NSString *best = nil;
    long long bestPixels = -1;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"/(\\d+)x(\\d+)/" options:0 error:nil];
    for (id v in PDBValue(PDBValue(media, @"videoInfo"), @"variants")) {
        NSString *u = PDBValue(v, @"url");
        if (![u isKindOfClass:NSString.class] || ![PDBValue(v, @"contentType") isEqual:@"video/mp4"]) continue;
        NSTextCheckingResult *m = [re firstMatchInString:u options:0 range:NSMakeRange(0, u.length)];
        long long px = m ? [[u substringWithRange:[m rangeAtIndex:1]] longLongValue] * [[u substringWithRange:[m rangeAtIndex:2]] longLongValue] : 0;
        if (px > bestPixels) { bestPixels = px; best = u; }
    }
    PikoMenuLog([NSString stringWithFormat:@"download: %lu video variants, best %@", (unsigned long)[PDBValue(PDBValue(media, @"videoInfo"), @"variants") count], best]);
    return best;
}

/// A photo URL at its original size.
static NSURL *PDBOriginal(NSString *u) {
    NSURLComponents *c = [NSURLComponents componentsWithString:u];
    if (!c) return nil;
    NSMutableArray *items = [NSMutableArray array];
    for (NSURLQueryItem *q in c.queryItems)
        if (![q.name isEqualToString:@"name"]) [items addObject:q];
    [items addObject:[NSURLQueryItem queryItemWithName:@"name" value:@"orig"]];
    c.queryItems = items;
    return c.URL;
}

/// Downloads every file and saves them to Photos in one change, in the post's order: @[url, isVideo] pairs.
static void PDBSaveToPhotos(NSArray<NSArray *> *items) {
    dispatch_group_t group = dispatch_group_create();
    NSMutableArray *files = [NSMutableArray array];
    for (NSUInteger i = 0; i < items.count; i++) [files addObject:NSNull.null];
    [items enumerateObjectsUsingBlock:^(NSArray *item, NSUInteger i, __unused BOOL *stop) {
        NSURL *url = item[0];
        BOOL video = [item[1] boolValue];
        dispatch_group_enter(group);
        [[NSURLSession.sharedSession downloadTaskWithURL:url completionHandler:^(NSURL *loc, __unused NSURLResponse *resp, NSError *err) {
            if (loc && !err) {
                NSString *ext = video ? @"mp4" : (url.pathExtension.length ? url.pathExtension : @"jpg");
                NSURL *dst = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:
                              [NSString stringWithFormat:@"piko-%@.%@", NSUUID.UUID.UUIDString, ext]];
                if ([NSFileManager.defaultManager moveItemAtURL:loc toURL:dst error:nil]) {
                    NSURL *named = PikoDownloadNamed(dst, i, items.count);
                    @synchronized(files) { files[i] = @[ named, @(video) ]; }
                }
            }
            dispatch_group_leave(group);
        }] resume];
    }];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        NSMutableArray<NSArray *> *got = [NSMutableArray array];
        for (id f in files) if (f != NSNull.null) [got addObject:f];
        if (!got.count) {
            PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
            return;
        }
        PHAssetCollection *album = PikoDownloadAlbum();
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
            NSMutableArray *added = [NSMutableArray array];
            for (NSArray *f in got) {
                PHAssetChangeRequest *r = [f[1] boolValue] ? [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:f[0]]
                                                           : [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:f[0]];
                if (r.placeholderForCreatedAsset) [added addObject:r.placeholderForCreatedAsset];
            }
            if (album && added.count) [[PHAssetCollectionChangeRequest changeRequestForAssetCollection:album] addAssets:added];
        } completionHandler:^(BOOL ok, __unused NSError *error) {
            for (NSArray *f in got) [NSFileManager.defaultManager removeItemAtURL:f[0] error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
#ifdef PIKO_DEV
                PikoMenuLog([NSString stringWithFormat:@"download: saved %lu of %lu to Photos ok=%d", (unsigned long)got.count,
                             (unsigned long)items.count, ok]);
#endif
                // As NeoFreeBird's direct save: a success tap, no message.
                if (ok) [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
                else PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
            });
        }];
    });
}

static void PDBSavePhotos(NSArray<NSString *> *urls) {
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *u in urls) {
        NSURL *url = PDBOriginal(u);
        if (url) [items addObject:@[ url, @NO ]];
    }
    PDBSaveToPhotos(items);
}

/// Android's long press (NativeDownloader.downloadAllFromTweet): every photo, video and GIF of the post at its
/// best quality, without the quality sheet.
static void PDBDownloadAll(NSArray *media) {
    NSMutableArray *items = [NSMutableArray array];
    for (id m in media) {
        NSInteger type = [PDBValue(m, @"mediaType") integerValue];
        if (type == 2 || type == 3) {
            NSString *u = PDBBestMP4(m);
            if (u) [items addObject:@[ [NSURL URLWithString:u], @YES ]];
        } else if (type == 1) {
            NSString *u = PDBValue(m, @"mediaURL");
            NSURL *url = [u isKindOfClass:NSString.class] ? PDBOriginal(u) : nil;
            if (url) [items addObject:@[ url, @NO ]];
        }
    }
    if (!items.count) {
        PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
        return;
    }
    PikoToast(PikoString(@"piko_download_started"));
    PDBSaveToPhotos(items);
}

static BOOL PDBDownload(id viewModel, id owner) {
    NSArray *media = PDBMedia(viewModel);
    PikoDownloadFrom(viewModel);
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
        DownloadInlineButton *downloader = objc_getAssociatedObject(owner, &key);
        if (!downloader) {
            downloader = [objc_getClass("DownloadInlineButton") new];
            objc_setAssociatedObject(owner, &key, downloader, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (downloader) {
            [downloader presentDownloadOptionsForMediaEntities:videos];
            return YES;
        }
    }
    if (photos.count) {
        PDBSavePhotos(photos);
        return YES;
    }
    return NO;
}

BOOL PikoDownloadPost(id viewModel) {
    if (!PDBMedia(viewModel).count) return NO;
    // NeoFreeBird's downloader is kept alive by the app (one share sheet at a time).
    return PDBDownload(viewModel, UIApplication.sharedApplication);
}

%subclass PikoInlineDownloadButton : TTAStatusInlineShareButton

+ (id)buttonImageNameForUIControlState:(unsigned long long)state viewModel:(id)viewModel options:(unsigned long long)options account:(id)account {
    return @"arrow_down_circle_stroke";
}

// X's action buttons already carry a long press (didLongPressActionButton:); the share button's is NeoFreeBird's
// "post as image", which this subclass replaces with Android's "download all".
- (void)didLongPressActionButton:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    [[UIImpactFeedbackGenerator new] impactOccurred];
    PikoDownloadFrom(self.viewModel);
    PDBDownloadAll(PDBMedia(self.viewModel));
}

- (NSString *)accessibilityLabel {
    return PikoString(@"piko_pref_native_downloader_alert_title");
}

- (void)didTap {
    if (!PDBDownload(self.viewModel, self)) PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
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

// Hold to download (iOS): holding a post's video, GIF or album opens X's own media menu with "Download media"
// first (the quality sheet for videos, photos straight to Photos). It keeps the action bar to X's own buttons,
// so each keeps a usable touch target; the action-bar button stays a setting.
static BOOL PDBHoldOn(void) {
    id nfb = [NSUserDefaults.standardUserDefaults objectForKey:@"download_videos"];
    return !nfb || [nfb boolValue];
}

/// The post a media view belongs to: its own view model, else the one its post's action bar shows.
static id PDBPostOf(UIView *v) {
    Class actions = objc_getClass("TTAStatusInlineActionsView");
    for (UIView *s = v; s; s = s.superview) {
        for (NSString *k in @[ @"viewModel", @"statusViewModel" ]) {
            id m = PDBValue(s, k);
            if (m && PDBMedia(m).count) return m;
        }
        for (UIView *c in s.subviews) {
            if (![c isKindOfClass:actions]) continue;
            for (UIView *b in c.subviews) {
                id m = PDBValue(b, @"viewModel");
                if (m) return m;
            }
        }
        if ([s isKindOfClass:UITableViewCell.class] || [s isKindOfClass:UICollectionViewCell.class]) break;
    }
    return nil;
}

// X's own hold menu on media (UIContextMenuInteraction: Tweet Video, Copy Video Link, Save Photo, …).
static NSMutableDictionary<NSString *, NSValue *> *gPDBMenuOrig;

/// X's media views in a post: photos and videos (T1StatusPhotoVideoForwardView), GIFs and older layouts.
static UIView *PDBMediaContainer(UIView *v) {
    static NSArray<Class> *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *k = [NSMutableArray array];
        for (NSString *n in @[ @"T1StatusPhotoVideoForwardView", @"T1InlineMediaContainerView", @"T1InlineMediaView", @"T1InlineVideoView" ]) {
            Class c = objc_getClass(n.UTF8String);
            if (c) [k addObject:c];
        }
        kinds = k;
    });
    for (UIView *s = v; s; s = s.superview) {
        for (Class c in kinds)
            if ([s isKindOfClass:c]) return s;
        if ([s isKindOfClass:UITableViewCell.class] || [s isKindOfClass:UICollectionViewCell.class]) break;
    }
    return nil;
}

static UIContextMenuConfiguration *PDBMenuConfig(id self, SEL _cmd, UIContextMenuInteraction *interaction, CGPoint location) {
    IMP orig = NULL;
    for (Class c = object_getClass(self); c && !orig; c = class_getSuperclass(c))
        orig = [gPDBMenuOrig[NSStringFromClass(c)] pointerValue];
    UIContextMenuConfiguration *config =
        orig ? ((UIContextMenuConfiguration * (*)(id, SEL, id, CGPoint))orig)(self, _cmd, interaction, location) : nil;
    if (!config || !PDBHoldOn()) return config;
    // X serves the menu from the list (TFNTableView), so the media is the view under the finger.
    UIView *under = [interaction.view hitTest:location withEvent:nil];
    UIView *media = PDBMediaContainer(under ?: interaction.view);
#ifdef PIKO_DEV
    NSMutableString *chain = [NSMutableString string];
    for (UIView *v = under; v && chain.length < 600; v = v.superview) [chain appendFormat:@" < %@", NSStringFromClass(v.class)];
    PikoMenuLog([NSString stringWithFormat:@"menu config %@ media=%d post=%d%@", NSStringFromClass(object_getClass(self)), media != nil, (media ? PDBPostOf(media) : nil) != nil, chain]);
#endif
    id post = media ? PDBPostOf(media) : nil;
    NSArray *found = post ? PDBMedia(post) : nil;
    BOOL moving = NO;
    for (id m in found) { NSInteger t = [PDBValue(m, @"mediaType") integerValue]; if (t == 2 || t == 3) moving = YES; }
    // X's own menu already saves a single photo ("Save Photo"); add ours for videos, GIFs and albums.
    if (!found.count || (!moving && found.count < 2)) return config;
    // UIKit keeps the providers in ivars without public getters (and refuses key-value access to them).
    UIContextMenuActionProvider actions = nil;
    UIContextMenuContentPreviewProvider preview = nil;
    unsigned int n = 0;
    Ivar *ivars = class_copyIvarList(UIContextMenuConfiguration.class, &n);
#ifdef PIKO_DEV
    NSMutableString *names = [NSMutableString string];
#endif
    for (unsigned int i = 0; i < n; i++) {
        const char *name = ivar_getName(ivars[i]);
#ifdef PIKO_DEV
        [names appendFormat:@" %s", name];
#endif
        if (!strcmp(name, "_actionProvider")) actions = object_getIvar(config, ivars[i]);
        else if (!strcmp(name, "_previewProvider")) preview = object_getIvar(config, ivars[i]);
    }
    free(ivars);
#ifdef PIKO_DEV
    PikoMenuLog([NSString stringWithFormat:@"menu config ivars%@", names]);
#endif
    UIContextMenuActionProvider wrapped = ^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        UIMenu *menu = actions ? actions(suggested) : [UIMenu menuWithChildren:suggested];
        UIAction *download = [UIAction actionWithTitle:PikoString(@"piko_pref_native_downloader_alert_title")
                                                 image:[UIImage systemImageNamed:@"arrow.down.circle"]
                                            identifier:nil
                                               handler:^(__unused UIAction *a) {
            if (!PikoDownloadPost(post)) PikoToast(PikoString(@"piko_pref_native_downloader_no_media"));
        }];
        return [menu menuByReplacingChildren:[@[ download ] arrayByAddingObjectsFromArray:menu.children ?: @[]]];
    };
    // A new configuration with X's identifier (the row) and preview: its action list can't be swapped in place.
    UIContextMenuConfiguration *mine = [UIContextMenuConfiguration configurationWithIdentifier:config.identifier
                                                                               previewProvider:preview
                                                                                actionProvider:wrapped];
#ifdef PIKO_DEV
    PikoMenuLog([NSString stringWithFormat:@"menu config wrapped actions=%d preview=%d", actions != nil, preview != nil]);
#endif
    return mine ?: config;
}

/// Wraps the menu method of each class that serves context menus, the first time one is made.
static void PDBHookMenuDelegate(id delegate) {
    SEL sel = @selector(contextMenuInteraction:configurationForMenuAtLocation:);
    Class cls = object_getClass(delegate);
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m) return;
    @synchronized(NSObject.class) {
        if (!gPDBMenuOrig) gPDBMenuOrig = [NSMutableDictionary dictionary];
        NSString *name = NSStringFromClass(cls);
        IMP old = method_getImplementation(m);
        if (gPDBMenuOrig[name] || old == (IMP)PDBMenuConfig) return;
        gPDBMenuOrig[name] = [NSValue valueWithPointer:(const void *)old];
#ifdef PIKO_DEV
        PikoMenuLog([NSString stringWithFormat:@"menu delegate hooked %@", name]);
#endif
        if (!class_addMethod(cls, sel, (IMP)PDBMenuConfig, method_getTypeEncoding(m)))
            method_setImplementation(m, (IMP)PDBMenuConfig);
    }
}

%group MediaMenu
%hook UIContextMenuInteraction
- (instancetype)initWithDelegate:(id)delegate {
    if (delegate) PDBHookMenuDelegate(delegate);
    return %orig;
}
%end
%end

%ctor {
    if (objc_getClass("TTAStatusInlineShareButton") && objc_getClass("TTAStatusInlineActionsView")) %init;
    %init(MediaMenu);
}
