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
#import <os/lock.h>
#import <stdatomic.h>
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

// MARK: the access group

static os_unfair_lock gGroupLock = OS_UNFAIR_LOCK_INIT;
static NSString *gGroup;
static __thread BOOL gInProbe;

/// The first usable group of the keychain-access-groups entitlement, else the application identifier (used only while
/// the probe item can't be read). Wildcard entries (TEAMID.*) and empty ones can't name an item's group.
static NSString *PSEntitlementGroup(void) {
    Class cls = objc_getClass("LSBundleProxy");
    if (![cls respondsToSelector:@selector(bundleProxyForCurrentProcess)]) return nil;
    LSBundleProxy *proxy = [cls bundleProxyForCurrentProcess];
    if (![proxy respondsToSelector:@selector(entitlements)]) return nil;
    NSDictionary *e = proxy.entitlements;
    if (![e isKindOfClass:NSDictionary.class]) return nil;
    NSArray *groups = e[@"keychain-access-groups"];
    if ([groups isKindOfClass:NSArray.class]) {
        for (id g in groups) {
            if ([g isKindOfClass:NSString.class] && [g length] && ![g containsString:@"*"]) return g;
        }
    }
    id g = e[@"application-identifier"];
    return [g isKindOfClass:NSString.class] && [g length] && ![g containsString:@"*"] ? g : nil;
}

/// The access group the signature gives new keychain items: the group of a probe item (zxPluginsInject's). Only a
/// group that was read is kept; while the keychain can't answer (locked device at a background wake) the
/// entitlement's group is used and the probe is tried again on the next call. No lock is held while the keychain
/// is asked, so a keychain call from another thread, or from a framework's +load, can't deadlock on it.
static NSString *PSAccessGroup(void) {
    os_unfair_lock_lock(&gGroupLock);
    NSString *g = gGroup;
    os_unfair_lock_unlock(&gGroupLock);
    if (g || gInProbe) return g ?: PSEntitlementGroup();
    gInProbe = YES;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrAccount: @"zxPluginsInjectGenericEntry",
        (__bridge id)kSecAttrService: @"",
        (__bridge id)kSecReturnAttributes: @YES,
    };
    CFTypeRef result = NULL;
    @try {
        OSStatus status = gCopy((__bridge CFDictionaryRef)query, &result);
        if (status == errSecItemNotFound) {
            NSMutableDictionary *add = [query mutableCopy];
            add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
            status = gAdd((__bridge CFDictionaryRef)add, &result);
            if (status == errSecDuplicateItem) {  // another process (an extension) made it meanwhile
                if (result) { CFRelease(result); result = NULL; }
                status = gCopy((__bridge CFDictionaryRef)query, &result);
            }
        }
        if (status == errSecSuccess && result && CFGetTypeID(result) == CFDictionaryGetTypeID()) {
            id read = ((__bridge NSDictionary *)result)[(__bridge id)kSecAttrAccessGroup];
            if ([read isKindOfClass:NSString.class] && [read length]) g = [read copy];
        }
    } @finally {  // an exception must not leave this thread marked as probing (it would never probe again)
        if (result) CFRelease(result);
        gInProbe = NO;
    }
    if (g) {
        os_unfair_lock_lock(&gGroupLock);
        if (!gGroup) gGroup = g;
        g = gGroup;
        os_unfair_lock_unlock(&gGroupLock);
        return g;
    }
    return PSEntitlementGroup();
}

/// The query with the signature's access group. NULL stays NULL (Security answers errSecParam itself).
static NSDictionary *PSWithGroup(CFDictionaryRef dict) {
    if (!dict) return nil;
    NSMutableDictionary *m = [(__bridge NSDictionary *)dict mutableCopy];
    NSString *group = PSAccessGroup();
    if (group) m[(__bridge id)kSecAttrAccessGroup] = group;
    else [m removeObjectForKey:(__bridge id)kSecAttrAccessGroup];  // X's own team group would be refused
    return m;
}

static OSStatus PSSecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    NSDictionary *d = PSWithGroup(attributes);
    return gAdd((__bridge CFDictionaryRef)d, result);
}
static OSStatus PSSecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    NSDictionary *d = PSWithGroup(query);
    return gCopy((__bridge CFDictionaryRef)d, result);
}
static OSStatus PSSecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributes) {
    NSDictionary *d = PSWithGroup(query);
    // An update that moves items to X's own group would be refused: it goes to the signature's group instead.
    NSDictionary *a = (__bridge NSDictionary *)attributes;
    if (a[(__bridge id)kSecAttrAccessGroup]) a = PSWithGroup(attributes);
    return gUpdate((__bridge CFDictionaryRef)d, (__bridge CFDictionaryRef)a);
}
static OSStatus PSSecItemDelete(CFDictionaryRef query) {
    NSDictionary *d = PSWithGroup(query);
    return gDelete((__bridge CFDictionaryRef)d);
}

// MARK: rebinding the app's own images

static char gBundlePath[1024];
static size_t gBundlePathLength;
static os_unfair_lock gRebindLock = OS_UNFAIR_LOCK_INIT;
static __thread BOOL gRegistering;

static BOOL PSInBundle(const char *path) {
    return path && gBundlePathLength && strncmp(path, gBundlePath, gBundlePathLength) == 0 && path[gBundlePathLength] == '/';
}

static void PSRebind(const struct mach_header *header, intptr_t slide) {
    struct rebinding r[4] = {
        { "SecItemAdd", (void *)PSSecItemAdd, NULL },
        { "SecItemCopyMatching", (void *)PSSecItemCopyMatching, NULL },
        { "SecItemUpdate", (void *)PSSecItemUpdate, NULL },
        { "SecItemDelete", (void *)PSSecItemDelete, NULL },
    };
    os_unfair_lock_lock(&gRebindLock);
    rebind_symbols_image((void *)header, slide, r, 4);
    os_unfair_lock_unlock(&gRebindLock);
}

static void PSHookCloudKit(void);

// Images loaded after start-up (frameworks X opens on demand). dyld also replays the images already loaded to the
// thread that registers this: those are done by name in PikoSideloadInit instead, without a dladdr() each, but an
// image another thread loads meanwhile still arrives here.
static void PSImageAdded(const struct mach_header *header, intptr_t slide) {
    if (gRegistering) return;
    Dl_info info;
    if (!dladdr(header, &info) || !info.dli_fname) return;
    if (PSInBundle(info.dli_fname)) PSRebind(header, slide);
    else if (strstr(info.dli_fname, "/CloudKit.framework/")) PSHookCloudKit();
}

// MARK: app groups (the same folders as zxPluginsInject)

static NSURL *PSAppGroupURL(void) {
    static NSURL *url;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = objc_getClass("LSBundleProxy");
        if (![cls respondsToSelector:@selector(bundleProxyForCurrentProcess)]) return;
        LSBundleProxy *proxy = [cls bundleProxyForCurrentProcess];
        if (![proxy respondsToSelector:@selector(entitlements)] || ![proxy respondsToSelector:@selector(groupContainerURLs)]) return;
        NSDictionary *entitlements = proxy.entitlements;
        if (![entitlements isKindOfClass:NSDictionary.class]) return;
        NSArray *groups = entitlements[@"com.apple.security.application-groups"];
        if (![groups isKindOfClass:NSArray.class]) return;
        NSDictionary *paths = proxy.groupContainerURLs;
        if (![paths isKindOfClass:NSDictionary.class]) return;
        // the first group with a folder (the first one, as zxPluginsInject, when it has one)
        for (id g in groups) {
            NSURL *u = [g isKindOfClass:NSString.class] ? paths[g] : nil;
            if ([u isKindOfClass:NSURL.class]) { url = u; break; }
        }
    });
    return url;
}

/// A group's folder inside the signature's own group container (Documents without one), made if missing.
/// nil for a missing or unsafe id, as the system answers for an unknown group.
static NSString *PSGroupPath(NSString *groupIdentifier) {
    if (![groupIdentifier isKindOfClass:NSString.class] || !groupIdentifier.length ||
        [groupIdentifier containsString:@"/"] || [groupIdentifier isEqualToString:@".."] || [groupIdentifier isEqualToString:@"."])
        return nil;
    NSURL *base = PSAppGroupURL();
    NSString *root = base ? base.path : NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).lastObject;
    if (!root.length) return nil;
    NSString *path = [root stringByAppendingPathComponent:groupIdentifier];
    static NSMutableSet *made;
    static os_unfair_lock madeLock = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&madeLock);
    if (!made) made = [NSMutableSet set];
    // made before anyone gets the path, so no caller can open a file in a folder that isn't there yet
    if (![made containsObject:path] &&
        [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil])
        [made addObject:path];
    os_unfair_lock_unlock(&madeLock);
    return path;
}

%group PikoSideload

%hook NSFileManager
- (NSURL *)containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    NSString *path = PSGroupPath(groupIdentifier);
    return path ? [NSURL fileURLWithPath:path isDirectory:YES] : nil;
}
%end

%hook NSUserDefaults
- (id)_initWithSuiteName:(NSString *)suiteName container:(NSURL *)container {
    // only with a group container, as zxPluginsInject (moving the suites of other installs would lose settings)
    if (PSAppGroupURL() && [suiteName isKindOfClass:NSString.class] && [suiteName hasPrefix:@"group"]) {
        NSString *path = PSGroupPath(suiteName);
        if (path) return %orig(suiteName, [NSURL fileURLWithPath:path isDirectory:YES]);
    }
    return %orig;
}
%end

%end

// CloudKit is loaded on demand (only a framework X opens later links it), so these hooks go in when it arrives.
%group PikoSideloadCloudKit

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
    if (![entitlements isKindOfClass:NSDictionary.class]) return %orig;
    NSMutableDictionary *m = [entitlements mutableCopy];
    [m removeObjectForKey:@"com.apple.developer.icloud-container-environment"];
    [m removeObjectForKey:@"com.apple.developer.icloud-services"];
    return %orig([m copy]);
}
%end

%end

static atomic_bool gCloudKitHooked;
static void PSHookCloudKit(void) {
    // Either class alone is hooked (Logos skips a missing one): a renamed private CKEntitlements must not cost the
    // CKContainer hook.
    if (atomic_load(&gCloudKitHooked) || (!objc_getClass("CKContainer") && !objc_getClass("CKEntitlements"))) return;
    if (!atomic_exchange(&gCloudKitHooked, true)) %init(PikoSideloadCloudKit);
}

// Run from +load (below), before any of Piko's initialisers can load a framework that uses the keychain: dyld runs an
// image's +load methods before its initialisers, while constructor priorities don't order initialisers on Mach-O.
static void PikoSideloadInit(void) {
    // Only in a sideloaded app (Piko inside the app's own folder), and not next to zxPluginsInject. The app's folder
    // as dyld names it (from the main executable's path), so the image paths compare in the same form.
    const char *exe = _dyld_get_image_name(0);
    const char *slash = exe ? strrchr(exe, '/') : NULL;
    if (!slash || slash == exe || (size_t)(slash - exe) >= sizeof gBundlePath) return;
    memcpy(gBundlePath, exe, (size_t)(slash - exe));
    gBundlePath[slash - exe] = '\0';
    gBundlePathLength = (size_t)(slash - exe);
    Dl_info me;
    if (!dladdr((const void *)&PSRebind, &me) || !PSInBundle(me.dli_fname)) return;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "/zxPluginsInject.dylib")) return;
    }
    // From Security itself, not through Piko's own symbol pointers: those are rebound below, and the compiler may
    // read them at each call instead of keeping a copy.
    void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY | RTLD_LOCAL);
    if (!security) return;
    gAdd = (PSAddFn)dlsym(security, "SecItemAdd");
    gCopy = (PSCopyFn)dlsym(security, "SecItemCopyMatching");
    gUpdate = (PSUpdateFn)dlsym(security, "SecItemUpdate");
    gDelete = (PSDeleteFn)dlsym(security, "SecItemDelete");
    if (!gAdd || !gCopy || !gUpdate || !gDelete) return;
    // Registered before the walk below, so an image loaded meanwhile is either in the walk or reported (or both:
    // rebinding twice is harmless). This thread's replay of the images already loaded is skipped.
    gRegistering = YES;
    _dyld_register_func_for_add_image(PSImageAdded);
    gRegistering = NO;
    count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if (PSInBundle(_dyld_get_image_name(i))) PSRebind(_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i));
    }
    %init(PikoSideload);
    PSHookCloudKit();
}

@interface PikoSideloadLoader : NSObject
@end

@implementation PikoSideloadLoader
+ (void)load {
    PikoSideloadInit();
}
@end
