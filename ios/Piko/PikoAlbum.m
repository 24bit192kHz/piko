// VID_SUBFOLDER (vid_subfolder, default "Twitter"): Android saves downloads into <public folder>/<subfolder>;
// X for iOS's downloads go to Photos (NeoFreeBird's +[BHTManager save:] / saveGIF:), and Piko files each one into
// a Photos album of that name as well. Albums need full Photos access, asked for when the subfolder is set on the
// Piko screen: with only add-to-Photos access, or an empty name, a download is saved as before. VID_PUBLIC_FOLDER has no iOS
// counterpart (Photos has no top-level folders).
#import <Photos/Photos.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import "PikoAlbum.h"

static void (*PAOrigSave)(id, SEL, NSURL *);
static void (*PAOrigSaveGIF)(id, SEL, NSURL *);

static PHAssetCollection *PAAlbum(NSString *name) {
    PHFetchOptions *o = [PHFetchOptions new];
    o.predicate = [NSPredicate predicateWithFormat:@"localizedTitle == %@", name];
    PHAssetCollection *album = [PHAssetCollection fetchAssetCollectionsWithType:PHAssetCollectionTypeAlbum
                                                                        subtype:PHAssetCollectionSubtypeAlbumRegular
                                                                        options:o].firstObject;
    if (album) return album;
    __block NSString *created = nil;
    [PHPhotoLibrary.sharedPhotoLibrary performChangesAndWait:^{
        created = [PHAssetCollectionChangeRequest creationRequestForAssetCollectionWithTitle:name]
                      .placeholderForCreatedAssetCollection.localIdentifier;
    } error:nil];
    return created ? [PHAssetCollection fetchAssetCollectionsWithLocalIdentifiers:@[ created ] options:nil].firstObject : nil;
}

#pragma mark - File names (VID_NATIVE_DOWNLOADER_FILENAME)

// Android names a download after its post (NativeDownloader.generateFileName); Photos keeps a file's name as the
// asset's original file name (shown when it is exported, shared or AirDropped), and the share sheet path saves the
// file under it. The post is the one a Piko download button or menu item started from (NeoFreeBird's own buttons
// keep their names).
static NSString *gPAName;
static CFAbsoluteTime gPAAt;
static NSInteger gPASaved;

static id PAValue(id obj, NSString *key) {
    @try { return obj && key ? [obj valueForKey:key] : nil; } @catch (__unused NSException *e) { return nil; }
}

void PikoDownloadFrom(id viewModel) {
    PikoPost *post = PikoPostFromViewModel(viewModel);
    NSString *sid = post.statusID ? [NSString stringWithFormat:@"%lld", post.statusID] : nil;
    NSString *name = nil;
    switch ([[PikoDefaults() stringForKey:@"vid_native_downloader_filename"] integerValue]) {
        case 1: name = post.handle.length && sid ? [NSString stringWithFormat:@"%@_%@", post.handle, sid] : sid; break;
        case 2: {
            id shown = PAValue(viewModel, @"representedStatus") ?: viewModel;
            NSString *full = nil;
            for (NSString *k in @[ @"fromUserFullName", @"fromUserDisplayName" ]) {
                id v = PAValue(shown, k);
                if ([v isKindOfClass:NSString.class] && [v length]) { full = v; break; }
            }
            name = full && sid ? [NSString stringWithFormat:@"%@_%@", full, sid] : sid;
            break;
        }
        case 3: name = post.authorID && sid ? [NSString stringWithFormat:@"%lld_%@", post.authorID, sid] : sid; break;
        case 5: {
            NSDateFormatter *f = [NSDateFormatter new];
            f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            f.dateFormat = @"yyyyMMdd_HHmmss";
            name = [f stringFromDate:NSDate.date];
            break;
        }
        default: name = sid; break;
    }
    // what a file name can't hold
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@"/\\:?*\"<>|\n\r\t"];
    name = [[name componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
    @synchronized (PikoDefaults()) {
        gPAName = name.length ? name : nil;
        gPAAt = CFAbsoluteTimeGetCurrent();
        gPASaved = 0;
    }
}

NSURL *PikoDownloadNamed(NSURL *file, NSUInteger index, NSUInteger count) {
    NSString *name;
    NSInteger n;
    @synchronized (PikoDefaults()) {
        if (!gPAName || CFAbsoluteTimeGetCurrent() - gPAAt > 600 || !file.isFileURL) return file;
        name = gPAName;
        n = count > 1 ? (NSInteger)index + 1 : ++gPASaved;  // Android: _1, _2 … when a post has several
    }
    if (count > 1 || n > 1) name = [NSString stringWithFormat:@"%@_%ld", name, (long)n];
    NSString *ext = file.pathExtension.length ? file.pathExtension : @"mp4";
    NSURL *dir = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[@"piko-dl-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSURL *dst = [[dir URLByAppendingPathComponent:name] URLByAppendingPathExtension:ext];
    if (![NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil] ||
        ![NSFileManager.defaultManager moveItemAtURL:file toURL:dst error:nil])
        return file;
#ifdef PIKO_DEV
    PikoMenuLog([NSString stringWithFormat:@"download: named %@", dst.lastPathComponent]);
#endif
    return dst;
}

PHAssetCollection *PikoDownloadAlbum(void) {
    NSString *name = [[PikoDefaults() stringForKey:@"vid_subfolder"]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length || [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite] != PHAuthorizationStatusAuthorized)
        return nil;
    return PAAlbum(name);
}

/// YES when saved into the album (with the asset); NO to leave it to NeoFreeBird.
static BOOL PASaveInAlbum(NSURL *url, BOOL video) {
    PHAssetCollection *album = PikoDownloadAlbum();
    if (!album) return NO;
    NSError *error = nil;
    BOOL ok = [PHPhotoLibrary.sharedPhotoLibrary performChangesAndWait:^{
        PHAssetChangeRequest *r = video ? [PHAssetChangeRequest creationRequestForAssetFromVideoAtFileURL:url]
                                        : [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:url];
        if (r.placeholderForCreatedAsset)
            [[PHAssetCollectionChangeRequest changeRequestForAssetCollection:album] addAssets:@[ r.placeholderForCreatedAsset ]];
    } error:&error];
    return ok && !error;
}

static void PASave(id self, SEL _cmd, NSURL *url) {
    url = PikoDownloadNamed(url, 0, 1);
    if (!PASaveInAlbum(url, YES)) PAOrigSave(self, _cmd, url);
}
static void PASaveGIF(id self, SEL _cmd, NSURL *url) {
    url = PikoDownloadNamed(url, 0, 1);
    if (!PASaveInAlbum(url, NO)) PAOrigSaveGIF(self, _cmd, url);
}

__attribute__((constructor)) static void PikoAlbumInit(void) {
    // NeoFreeBird's dylib may load after this one: its class is looked up once the app runs.
    dispatch_async(dispatch_get_main_queue(), ^{
        Class manager = objc_getClass("BHTManager");
        Method save = manager ? class_getClassMethod(manager, @selector(save:)) : NULL;
        Method gif = manager ? class_getClassMethod(manager, @selector(saveGIF:)) : NULL;
        if (save) { PAOrigSave = (void *)method_getImplementation(save); method_setImplementation(save, (IMP)PASave); }
        if (gif) { PAOrigSaveGIF = (void *)method_getImplementation(gif); method_setImplementation(gif, (IMP)PASaveGIF); }
    });
}
