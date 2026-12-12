// VID_SUBFOLDER (vid_subfolder, default "Twitter"): Android saves downloads into <public folder>/<subfolder>;
// X for iOS's downloads go to Photos (NeoFreeBird's +[BHTManager save:] / saveGIF:), and Piko files each one into
// a Photos album of that name as well. Albums need full Photos access, asked for when the subfolder is set on the
// Piko screen: with only add-to-Photos access, or an empty name, a download is saved as before. VID_PUBLIC_FOLDER has no iOS
// counterpart (Photos has no top-level folders).
#import <Photos/Photos.h>
#import <objc/runtime.h>
#import "PikoBridge.h"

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

/// YES when saved into the album (with the asset); NO to leave it to NeoFreeBird.
static BOOL PASaveInAlbum(NSURL *url, BOOL video) {
    NSString *name = [[PikoDefaults() stringForKey:@"vid_subfolder"]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length || [PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite] != PHAuthorizationStatusAuthorized)
        return NO;
    PHAssetCollection *album = PAAlbum(name);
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
    if (!PASaveInAlbum(url, YES)) PAOrigSave(self, _cmd, url);
}
static void PASaveGIF(id self, SEL _cmd, NSURL *url) {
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
