// The sideload fix NeoFreeBird's IPA carries as zxPluginsInject.dylib, done inside Piko: a sideloaded app is
// signed with another team, so X's keychain items need the access group its signature actually grants, its app
// groups need a folder it can reach, and CloudKit must not ask for entitlements the signature lacks. The data
// stays where zxPluginsInject put it (same keychain group, same folders), so an install updated from a build with
// zxPluginsInject keeps its sign-in and settings.
//
// Faster at launch than zxPluginsInject: only the app's own images get their keychain calls rebound (it walked
// every one of the ~900 loaded system images), and the keychain is asked for the access group on X's first
// keychain call instead of before main().
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <string.h>
#import "vendor/fishhook/fishhook.h"

@interface LSBundleProxy : NSObject
+ (instancetype)bundleProxyForCurrentProcess;
@property (readonly, nonatomic) NSDictionary *entitlements;
@property (readonly, nonatomic) NSDictionary *groupContainerURLs;
@end

typedef OSStatus (*PSAddFn)(CFDictionaryRef, CFTypeRef *);
typedef OSStatus (*PSCopyFn)(CFDictionaryRef, CFTypeRef *);
typedef OSStatus (*PSUpdateFn)(CFDictionaryRef, CFDictionaryRef);
typedef OSStatus (*PSDeleteFn)(CFDictionaryRef);

// Security's own functions, taken before any rebinding (Piko's image is rebound too).
static PSAddFn gAdd;
static PSCopyFn gCopy;
static PSUpdateFn gUpdate;
static PSDeleteFn gDelete;
static PSAddFn gAddOrig;
static PSCopyFn gCopyOrig;
static PSUpdateFn gUpdateOrig;
static PSDeleteFn gDeleteOrig;

/// The access group the signature gives new keychain items: the group of a probe item (zxPluginsInject's).
static NSString *PSAccessGroup(void) {
    static NSString *group;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrAccount: @"zxPluginsInjectGenericEntry",
            (__bridge id)kSecAttrService: @"",
            (__bridge id)kSecReturnAttributes: @YES,
        };
        CFTypeRef result = NULL;
        OSStatus status = gCopy((__bridge CFDictionaryRef)query, &result);
        if (status == errSecItemNotFound) status = gAdd((__bridge CFDictionaryRef)query, &result);
        if (status == errSecSuccess && result && CFGetTypeID(result) == CFDictionaryGetTypeID())
            group = [((__bridge NSDictionary *)result)[(__bridge id)kSecAttrAccessGroup] copy];
        if (result) CFRelease(result);
    });
    return group;
}

/// The query with the signature's access group (none when it could not be read, as zxPluginsInject).
static CFDictionaryRef PSWithGroup(CFDictionaryRef dict) CF_RETURNS_RETAINED {
    NSMutableDictionary *m = [(__bridge NSDictionary *)dict mutableCopy];
    m[(__bridge id)kSecAttrAccessGroup] = PSAccessGroup();
    return (__bridge_retained CFDictionaryRef)m;
}

static OSStatus PSSecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    CFDictionaryRef d = PSWithGroup(attributes);
    OSStatus s = gAdd(d, result);
    CFRelease(d);
    return s;
}
static OSStatus PSSecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef d = PSWithGroup(query);
    OSStatus s = gCopy(d, result);
    CFRelease(d);
    return s;
}
static OSStatus PSSecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributes) {
    CFDictionaryRef d = PSWithGroup(query);
    OSStatus s = gUpdate(d, attributes);
    CFRelease(d);
    return s;
}
static OSStatus PSSecItemDelete(CFDictionaryRef query) {
    CFDictionaryRef d = PSWithGroup(query);
    OSStatus s = gDelete(d);
    CFRelease(d);
    return s;
}

static char gBundlePath[1024];
static size_t gBundlePathLength;
static volatile BOOL gInitialImagesDone;

static BOOL PSInBundle(const char *path) {
    return path && gBundlePathLength && strncmp(path, gBundlePath, gBundlePathLength) == 0 && path[gBundlePathLength] == '/';
}

static void PSRebind(const struct mach_header *header, intptr_t slide) {
    struct rebinding r[4] = {
        { "SecItemAdd", (void *)PSSecItemAdd, (void **)&gAddOrig },
        { "SecItemCopyMatching", (void *)PSSecItemCopyMatching, (void **)&gCopyOrig },
        { "SecItemUpdate", (void *)PSSecItemUpdate, (void **)&gUpdateOrig },
        { "SecItemDelete", (void *)PSSecItemDelete, (void **)&gDeleteOrig },
    };
    rebind_symbols_image((void *)header, slide, r, 4);
}

// Images loaded later (frameworks X opens on demand). The images already loaded when this is registered are
// handed to it too: those were done by name, without a dladdr() each.
static void PSImageAdded(const struct mach_header *header, intptr_t slide) {
    if (!gInitialImagesDone) return;
    Dl_info info;
    if (dladdr(header, &info) && PSInBundle(info.dli_fname)) PSRebind(header, slide);
}

// MARK: app groups (the same folders as zxPluginsInject)

static NSURL *PSAppGroupURL(void) {
    static NSURL *url;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LSBundleProxy *proxy = [objc_getClass("LSBundleProxy") bundleProxyForCurrentProcess];
        NSDictionary *entitlements = proxy.entitlements;
        if (![entitlements isKindOfClass:NSDictionary.class]) return;
        NSArray *groups = entitlements[@"com.apple.security.application-groups"];
        if (![groups isKindOfClass:NSArray.class] || !groups.count) return;
        NSDictionary *paths = proxy.groupContainerURLs;
        if (![paths isKindOfClass:NSDictionary.class]) return;
        NSURL *u = paths[groups.firstObject];
        if ([u isKindOfClass:NSURL.class]) url = u;
    });
    return url;
}

static void PSEnsureDirectory(NSString *path) {
    static NSMutableSet *made;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        made = [NSMutableSet set];
    });
    @synchronized(made) {
        if ([made containsObject:path]) return;
        [made addObject:path];
    }
    [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
}

%group PikoSideload

%hook NSFileManager
- (NSURL *)containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    NSURL *base = PSAppGroupURL();
    NSString *path = base ? [base URLByAppendingPathComponent:groupIdentifier].path
                          : [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).lastObject
                                stringByAppendingPathComponent:groupIdentifier];
    PSEnsureDirectory(path);
    return [NSURL fileURLWithPath:path isDirectory:YES];
}
%end

%hook NSUserDefaults
- (id)_initWithSuiteName:(NSString *)suiteName container:(NSURL *)container {
    NSURL *base = PSAppGroupURL();
    if (base && [suiteName hasPrefix:@"group"]) {
        NSURL *custom = [base URLByAppendingPathComponent:suiteName];
        if (custom) return %orig(suiteName, custom);
    }
    return %orig;
}
%end

%hook CKContainer
- (id)_setupWithContainerID:(id)containerID options:(id)options {
    return nil;
}
- (id)_initWithContainerIdentifier:(id)identifier {
    return nil;
}
%end

%hook CKEntitlements
- (id)initWithEntitlementsDict:(NSDictionary *)entitlements {
    NSMutableDictionary *m = [entitlements mutableCopy];
    [m removeObjectForKey:@"com.apple.developer.icloud-container-environment"];
    [m removeObjectForKey:@"com.apple.developer.icloud-services"];
    return %orig([m copy]);
}
%end

%end

%ctor {
    // Only in a sideloaded app (Piko inside the app's own folder), and not next to zxPluginsInject.
    Dl_info me;
    NSString *bundle = NSBundle.mainBundle.bundlePath;
    if (!dladdr((const void *)&PSRebind, &me) || !bundle.length) return;
    strlcpy(gBundlePath, bundle.fileSystemRepresentation, sizeof gBundlePath);
    gBundlePathLength = strlen(gBundlePath);
    if (!PSInBundle(me.dli_fname)) return;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "/zxPluginsInject.dylib")) return;
    }
    // From Security itself, not through Piko's own symbol pointers: those are rebound below, and the compiler may
    // read them at each call instead of keeping a copy.
    void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY | RTLD_NOLOAD);
    if (!security) return;
    gAdd = (PSAddFn)dlsym(security, "SecItemAdd");
    gCopy = (PSCopyFn)dlsym(security, "SecItemCopyMatching");
    gUpdate = (PSUpdateFn)dlsym(security, "SecItemUpdate");
    gDelete = (PSDeleteFn)dlsym(security, "SecItemDelete");
    if (!gAdd || !gCopy || !gUpdate || !gDelete) return;
    _dyld_register_func_for_add_image(PSImageAdded);
    count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (PSInBundle(_dyld_get_image_name(i))) PSRebind(_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i));
    }
    gInitialImagesDone = YES;
    %init(PikoSideload);
}
