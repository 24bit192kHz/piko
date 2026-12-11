// Dev builds only: the view tree of the first posts on Home (classes, frames, texts), written to
// Documents/viewprobe.txt 25 s after launch, for finding the views a feature has to hook.
#ifdef PIKO_DEV
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <ImageIO/ImageIO.h>
#import <Photos/Photos.h>
#import "PikoMenu.h"

static void PVPDump(UIView *v, int depth, NSMutableString *out) {
    if (depth > 30 || out.length > 400000) return;
    NSMutableString *line = [NSMutableString string];
    for (int i = 0; i < depth; i++) [line appendString:@"  "];
    [line appendFormat:@"%@ %@", NSStringFromClass(v.class), NSStringFromCGRect(v.frame)];
    if (v.hidden) [line appendString:@" hidden"];
    for (NSString *sel in @[ @"text", @"attributedText", @"accessibilityLabel" ]) {
        if (![v respondsToSelector:NSSelectorFromString(sel)]) continue;
        id t = nil;
        @try { t = [v valueForKey:sel]; } @catch (__unused id e) {}
        NSString *s = [t isKindOfClass:NSAttributedString.class] ? [t string] : ([t isKindOfClass:NSString.class] ? t : nil);
        if (s.length) {
            [line appendFormat:@" %@=«%@»", sel, s.length > 80 ? [s substringToIndex:80] : s];
            break;
        }
    }
    [out appendFormat:@"%@\n", line];
    for (UIView *s in v.subviews) PVPDump(s, depth + 1, out);
}

static UITableView *PVPTable(UIView *v) {
    if ([v isKindOfClass:UITableView.class] && v.window) {
        for (UIResponder *r = v; r; r = r.nextResponder)
            if ([NSStringFromClass(r.class) containsString:@"TimelineEngineViewController"]) return (UITableView *)v;
    }
    for (UIView *s in v.subviews) {
        UITableView *t = PVPTable(s);
        if (t) return t;
    }
    return nil;
}

__attribute__((constructor)) static void PVPInit(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSMutableString *out = [NSMutableString string];
        {
            UIViewController *root = UIApplication.sharedApplication.keyWindow.rootViewController;
            [out appendFormat:@"=== root %@", NSStringFromClass(root.class)];
            for (UIViewController *c in root.childViewControllers) [out appendFormat:@" child %@", NSStringFromClass(c.class)];
            [out appendString:@"\n"];
        }
        for (NSString *k in @[ @"download_highest_quality", @"no_history", @"upload_full_hd_videos", @"disable_immersive_scroll", @"tweet_to_image" ]) {
            NSDictionary *persisted = [NSUserDefaults.standardUserDefaults persistentDomainForName:NSBundle.mainBundle.bundleIdentifier];
            [out appendFormat:@"=== nfb %@ = %@ (set by user: %@)\n", k, [NSUserDefaults.standardUserDefaults objectForKey:k], persisted[k] ?: @"no"];
        }
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            UITableView *t = PVPTable(w);
            if (!t) continue;
            int n = 0;
            for (UITableViewCell *c in t.visibleCells) {
                if (n++ >= 3) break;
                [out appendFormat:@"=== cell %d\n", n];
                PVPDump(c, 0, out);
            }
        }
        // The first author view's model: its class and accessors about the author.
        NSMutableArray *stack = [NSMutableArray arrayWithArray:UIApplication.sharedApplication.windows];
        id vm = nil;
        while (stack.count && !vm) {
            UIView *v = stack.lastObject;
            [stack removeLastObject];
            if ([NSStringFromClass(v.class) isEqualToString:@"TTAStatusAuthorView"] && v.window) vm = [v valueForKey:@"viewModel"];
            [stack addObjectsFromArray:v.subviews];
        }
        // The header's layout state: what its name fields hold, and the layout metrics' fonts.
        {
            NSMutableArray *st = [NSMutableArray arrayWithArray:UIApplication.sharedApplication.windows];
            UIView *av = nil;
            while (st.count && !av) {
                UIView *v = st.lastObject;
                [st removeLastObject];
                if ([NSStringFromClass(v.class) isEqualToString:@"TTAStatusAuthorView"] && v.window) av = v;
                [st addObjectsFromArray:v.subviews];
            }
            for (Class c = av.class; c && c != UIView.class; c = class_getSuperclass(c)) {
                unsigned n = 0;
                Ivar *iv = class_copyIvarList(c, &n);
                for (unsigned i = 0; i < n; i++) {
                    const char *t = ivar_getTypeEncoding(iv[i]);
                    if (t[0] != '@') continue;
                    id val = object_getIvar(av, iv[i]);
                    if (![NSStringFromClass([val class]) containsString:@"LayoutState"]) continue;
                    [out appendFormat:@"=== state ivar %s of %@: %@\n", ivar_getName(iv[i]), NSStringFromClass(c), NSStringFromClass([val class])];
                    for (NSString *k in @[ @"fullName", @"truncatedFullName", @"displayUsername", @"truncatedUsername", @"layoutMetrics" ]) {
                        id f = nil;
                        @try { f = [val valueForKey:k]; } @catch (__unused id e) {}
                        [out appendFormat:@"  %@ = %@ «%@»\n", k, NSStringFromClass([f class]), [[f description] substringToIndex:MIN((NSUInteger)300, [f description].length)]];
                    }
                    id lm = nil;
                    @try { lm = [val valueForKey:@"layoutMetrics"]; } @catch (__unused id e) {}
                    for (Class mc = [lm class]; mc && mc != NSObject.class; mc = class_getSuperclass(mc)) {
                        unsigned mn = 0;
                        Method *ms = class_copyMethodList(mc, &mn);
                        for (unsigned i2 = 0; i2 < mn; i2++) {
                            NSString *sel = NSStringFromSelector(method_getName(ms[i2]));
                            if ([sel.lowercaseString containsString:@"name"] || [sel.lowercaseString containsString:@"font"])
                                [out appendFormat:@"  metrics %@ - %@ %s\n", NSStringFromClass(mc), sel, method_getTypeEncoding(ms[i2])];
                        }
                        free(ms);
                    }
                }
                free(iv);
            }
        }
        if (vm) {
            [out appendFormat:@"=== viewModel %@\n", NSStringFromClass([vm class])];
            for (Class c = [vm class]; c && c != NSObject.class; c = class_getSuperclass(c)) {
                unsigned n = 0;
                Method *ms = class_copyMethodList(c, &n);
                for (unsigned i = 0; i < n; i++) {
                    NSString *sel = NSStringFromSelector(method_getName(ms[i]));
                    NSString *l = sel.lowercaseString;
                    if (!([l containsString:@"user"] || [l containsString:@"author"] || [l containsString:@"screen"] || [l containsString:@"name"])) continue;
                    NSString *val = @"";
                    if (method_getNumberOfArguments(ms[i]) == 2 && method_getTypeEncoding(ms[i])[0] == '@') {
                        @try { id r = ((id (*)(id, SEL))objc_msgSend)(vm, method_getName(ms[i])); val = [[r description] substringToIndex:MIN((NSUInteger)60, [r description].length)]; } @catch (__unused id e) {}
                    }
                    [out appendFormat:@"  %@ - %@ %s = %@\n", NSStringFromClass(c), sel, method_getTypeEncoding(ms[i]), val];
                }
                free(ms);
            }
        }
        // Classes about the post header's layout, with their methods.
        {
            Dl_info info;
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            if (dladdr((__bridge void *)NSClassFromString(@"TTAStatusAuthorView"), &info) && info.dli_fname) {
                unsigned cn = 0;
                const char **all = objc_copyClassNamesForImage(info.dli_fname, &cn);
                [out appendFormat:@"=== image %s: %u classes\n", info.dli_fname, cn];
                for (unsigned k = 0; k < cn; k++) {
                    NSString *name = @(all[k]);
                    if ([name containsString:@"StatusAuthor"] || [name containsString:@"AuthorLayout"] || [name hasPrefix:@"TFNLayoutable"]) [names addObject:name];
                }
                free(all);
            }
            for (NSString *name in names) {
                Class cls = NSClassFromString(name);
                if (!cls) continue;
                [out appendFormat:@"=== layoutclass %@ : %@\n", name, NSStringFromClass(class_getSuperclass(cls))];
                unsigned n = 0;
                Method *ms = class_copyMethodList(cls, &n);
                for (unsigned i = 0; i < n; i++)
                    [out appendFormat:@"  - %@ %s\n", NSStringFromSelector(method_getName(ms[i])), method_getTypeEncoding(ms[i])];
                free(ms);
                Method *cms = class_copyMethodList(object_getClass(cls), &n);
                for (unsigned i = 0; i < n; i++)
                    [out appendFormat:@"  + %@ %s\n", NSStringFromSelector(method_getName(cms[i])), method_getTypeEncoding(cms[i])];
                free(cms);
            }
        }
        for (NSString *name in @[ @"T1TabbedAppNavigationViewController", @"_TtC14T1TwitterSwift34XTabbedAppNavigationViewController", @"T1TabView", @"_TtC14T1TwitterSwift20XTabbedAppNavigation" ]) {
            Class cls = NSClassFromString(name);
            [out appendFormat:@"=== tabclass %@ : %@\n", name, cls ? NSStringFromClass(class_getSuperclass(cls)) : @"(none)"];
            for (Class c = cls; c && c != UIViewController.class && c != UIView.class && c != NSObject.class; c = class_getSuperclass(c)) {
                unsigned n = 0;
                Method *ms = class_copyMethodList(c, &n);
                for (unsigned i = 0; i < n; i++) {
                    NSString *sel = NSStringFromSelector(method_getName(ms[i]));
                    NSString *l = sel.lowercaseString;
                    if ([l containsString:@"panel"] || [l containsString:@"tab"] || [l containsString:@"visible"])
                        [out appendFormat:@"  %@ - %@ %s\n", NSStringFromClass(c), sel, method_getTypeEncoding(ms[i])];
                }
                free(ms);
            }
        }
        for (NSString *name in @[ @"TTAStatusAuthorView", @"TFNLayoutableView" ]) {
            Class cls = NSClassFromString(name);
            if (!cls) continue;
            [out appendFormat:@"=== class %@ : %@\n", name, NSStringFromClass(class_getSuperclass(cls))];
            unsigned n = 0;
            Method *ms = class_copyMethodList(cls, &n);
            for (unsigned i = 0; i < n; i++)
                [out appendFormat:@"  - %@ %s\n", NSStringFromSelector(method_getName(ms[i])), method_getTypeEncoding(ms[i])];
            free(ms);
            Ivar *iv = class_copyIvarList(cls, &n);
            for (unsigned i = 0; i < n; i++) [out appendFormat:@"  ivar %s %s\n", ivar_getName(iv[i]), ivar_getTypeEncoding(iv[i])];
            free(iv);
            objc_property_t *ps = class_copyPropertyList(cls, &n);
            for (unsigned i = 0; i < n; i++) [out appendFormat:@"  prop %s %s\n", property_getName(ps[i]), property_getAttributes(ps[i])];
            free(ps);
        }
        // X's request and OAuth classes (COUNTRY_X_LOOKUP).
        for (NSString *name in @[ @"TFSAPIRequest", @"TFSAPIRequestOperation", @"TFSAuthOAuth1RequestAuthorizer", @"TFSTwitterAPIAuthenticator",
                                  @"TFSAuthAccountOAuth1Credential", @"T1APIRequestHeaderProvider", @"TFSTwitterAPICommand", @"TFSTwitterAPIAuthorizationStateUpdateCommand" ]) {
            Class cls = NSClassFromString(name);
            [out appendFormat:@"=== apiclass %@ : %@\n", name, cls ? NSStringFromClass(class_getSuperclass(cls)) : @"(none)"];
            if (!cls) continue;
            unsigned n = 0;
            Method *ms = class_copyMethodList(cls, &n);
            for (unsigned i = 0; i < n; i++) [out appendFormat:@"  - %@ %s\n", NSStringFromSelector(method_getName(ms[i])), method_getTypeEncoding(ms[i])];
            free(ms);
            Method *cms = class_copyMethodList(object_getClass(cls), &n);
            for (unsigned i = 0; i < n; i++) [out appendFormat:@"  + %@ %s\n", NSStringFromSelector(method_getName(cms[i])), method_getTypeEncoding(cms[i])];
            free(cms);
            objc_property_t *ps = class_copyPropertyList(cls, &n);
            for (unsigned i = 0; i < n; i++) [out appendFormat:@"  prop %s %s\n", property_getName(ps[i]), property_getAttributes(ps[i])];
            free(ps);
        }
        {
            Dl_info info;
            if (dladdr((__bridge void *)NSClassFromString(@"TFSAPIRequest"), &info) && info.dli_fname) {
                unsigned cn = 0;
                const char **all = objc_copyClassNamesForImage(info.dli_fname, &cn);
                for (unsigned k = 0; k < cn; k++) {
                    NSString *name = @(all[k]);
                    if ([name containsString:@"APICommand"] || [name containsString:@"RequestOperation"] || [name containsString:@"GraphQL"] ||
                        [name containsString:@"APIClient"] || [name containsString:@"RequestController"])
                        [out appendFormat:@"apiname %@ : %@\n", name, NSStringFromClass(class_getSuperclass(NSClassFromString(name)))];
                }
                free(all);
            }
        }
        for (NSString *name in @[ @"TFNTwitterAccount", @"TFSTwitterAccount" ]) {
            Class cls = NSClassFromString(name);
            [out appendFormat:@"=== account %@\n", name];
            for (Class c = cls; c && c != NSObject.class; c = class_getSuperclass(c)) {
                unsigned n = 0;
                Method *ms = class_copyMethodList(c, &n);
                for (unsigned i = 0; i < n; i++) {
                    NSString *l = NSStringFromSelector(method_getName(ms[i])).lowercaseString;
                    if ([l containsString:@"request"] || [l containsString:@"credential"] || [l containsString:@"api"] || [l containsString:@"queue"] || [l containsString:@"oauth"] || [l containsString:@"authoriz"])
                        [out appendFormat:@"  %@ - %@ %s\n", NSStringFromClass(c), NSStringFromSelector(method_getName(ms[i])), method_getTypeEncoding(ms[i])];
                }
                free(ms);
            }
        }
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        [out writeToFile:[docs stringByAppendingPathComponent:@"viewprobe.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}
#endif

#ifdef PIKO_DEV
// Dev: the panel ids X builds the bottom bar from.
#import <objc/runtime.h>
static void (*PVPUpdOrig)(id, SEL, id);
static void PVPUpd(id self, SEL _cmd, id ids) {
    NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", NSStringFromClass([self class]), NSStringFromSelector(_cmd), [[ids description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "]];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [docs stringByAppendingPathComponent:@"tabprobe.txt"];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!h) { [@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; h = [NSFileHandle fileHandleForWritingAtPath:path]; }
    [h seekToEndOfFile]; [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
    PVPUpdOrig(self, _cmd, ids);
}
static void (*PVPUpd2Orig)(id, SEL, id);
static void PVPUpd2(id self, SEL _cmd, id ids) {
    NSString *line = [NSString stringWithFormat:@"%@ %@: %@\n", NSStringFromClass([self class]), NSStringFromSelector(_cmd), [[ids description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "]];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [docs stringByAppendingPathComponent:@"tabprobe.txt"];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!h) { [@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; h = [NSFileHandle fileHandleForWritingAtPath:path]; }
    [h seekToEndOfFile]; [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
    PVPUpd2Orig(self, _cmd, ids);
}
__attribute__((constructor)) static void PVPTabInit(void) {
    Class c = objc_getClass("T1TabbedAppNavigationViewController");
    Method m = c ? class_getInstanceMethod(c, @selector(_t1_updateTabContentWithUpdatedPanelIDs:)) : NULL;
    if (m) PVPUpdOrig = (void *)method_setImplementation(m, (IMP)PVPUpd);
    Method m2 = c ? class_getInstanceMethod(c, @selector(recalculateVisiblePanelsWithUpdatedPanelIDs:)) : NULL;
    if (m2) PVPUpd2Orig = (void *)method_setImplementation(m2, (IMP)PVPUpd2);
}
#endif

#ifdef PIKO_DEV
// The photo upload size, seen where X renders the picked photo for upload (no post needed): the maxDimension X
// asks for, and the pixel size of what comes back.
static NSString *PVPDescribe(id o) {
    if ([o isKindOfClass:UIImage.class]) {
        UIImage *im = o;
        return [NSString stringWithFormat:@"UIImage %.0fx%.0f px", im.size.width * im.scale, im.size.height * im.scale];
    }
    if ([o isKindOfClass:NSData.class]) return [NSString stringWithFormat:@"NSData %lu bytes", (unsigned long)[o length]];
    if ([o isKindOfClass:NSURL.class]) {
        NSURL *u = o;
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
        NSDictionary *props = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : nil;
        if (src) CFRelease(src);
        return [NSString stringWithFormat:@"file %@ %@x%@ px", u.lastPathComponent, props[@"PixelWidth"], props[@"PixelHeight"]];
    }
    return o ? NSStringFromClass([o class]) : @"nil";
}
typedef void (^PVPDone)(void *, void *, void *);
// A block's type signature (clang's block ABI), e.g. "v24@?0@8@16": which arguments are objects.
struct PVPBlockDesc { unsigned long reserved, size; void *copy, *dispose; const char *sig; };
struct PVPBlock { void *isa; int flags, reserved; void *invoke; struct PVPBlockDesc *desc; };
static NSString *PVPBlockSig(id block) {
    struct PVPBlock *b = (__bridge void *)block;
    if (!(b->flags & (1 << 30))) return nil;
    struct PVPBlockDesc *d = b->desc;
    const char *sig = (b->flags & (1 << 25)) ? d->sig : (const char *)d->copy;
    return sig ? @(sig) : nil;
}
static NSString *PVPArg(NSMethodSignature *ms, NSUInteger i, void *v) {
    if (!ms || i >= ms.numberOfArguments) return @"-";
    const char *t = [ms getArgumentTypeAtIndex:i];
    if (t[0] == '@' && t[1] != '?') return PVPDescribe((__bridge id)v);
    return [NSString stringWithFormat:@"%s:%p", t, v];
}
static PVPDone PVPWrap(NSString *what, PVPDone done) {
    if (!done) return nil;
    NSString *sig = PVPBlockSig(done);
    NSMethodSignature *ms = nil;
    @try { ms = sig ? [NSMethodSignature signatureWithObjCTypes:sig.UTF8String] : nil; } @catch (__unused id e) {}
    PikoMenuLog([NSString stringWithFormat:@"upload render %@: completion signature %@", what, sig]);
    BOOL plain = ms && ms.numberOfArguments <= 4;
    for (NSUInteger i = 1; plain && i < ms.numberOfArguments; i++) {
        char t = [ms getArgumentTypeAtIndex:i][0];
        if (t == 'd' || t == 'f' || t == '{') plain = NO;
    }
    if (!plain) return done;
    return ^(void *a, void *b, void *c) {
        PikoMenuLog([NSString stringWithFormat:@"upload render %@ -> %@ | %@ | %@", what, PVPArg(ms, 1, a), PVPArg(ms, 2, b), PVPArg(ms, 3, c)]);
        done(a, b, c);
    };
}
static void (*PVPTransformOrig)(id, SEL, id, long long, id);
static void PVPTransform(id self, SEL _cmd, id image, long long maxDim, PVPDone done) {
    PikoMenuLog([NSString stringWithFormat:@"upload render: transformImage %@ maxDimension %lld", PVPDescribe(image), maxDim]);
    PVPTransformOrig(self, _cmd, image, maxDim, PVPWrap(@"transformImage", done));
}
static void (*PVPTransformAssetOrig)(id, SEL, id, long long, id, id);
static void PVPTransformAsset(id self, SEL _cmd, id asset, long long maxDim, id progress, PVPDone done) {
    PikoMenuLog([NSString stringWithFormat:@"upload render: transformAsset maxDimension %lld", maxDim]);
    PVPTransformAssetOrig(self, _cmd, asset, maxDim, progress, PVPWrap(@"transformAsset", done));
}
static void (*PVPLoadOrig)(id, SEL, id, long long, id);
static void PVPLoad(id self, SEL _cmd, id options, long long maxDim, PVPDone done) {
    PikoMenuLog([NSString stringWithFormat:@"upload render: loadAndTransform maxDimension %lld", maxDim]);
    PVPLoadOrig(self, _cmd, options, maxDim, PVPWrap(@"loadAndTransform", done));
}
static void (*PVPLastOrig)(id, SEL, long long);
static void PVPLast(id self, SEL _cmd, long long v) {
    PikoMenuLog([NSString stringWithFormat:@"upload render: lastRenderedMaxDimension %lld", v]);
    PVPLastOrig(self, _cmd, v);
}
__attribute__((constructor)) static void PVPUploadHooks(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        Class c = objc_getClass("TTMAssetImage");
        if (!c) { PikoMenuLog(@"upload render: no TTMAssetImage"); return; }
        Method m;
        if ((m = class_getInstanceMethod(c, NSSelectorFromString(@"_transformImage:maxDimension:completion:"))))
            PVPTransformOrig = (void *)method_setImplementation(m, (IMP)PVPTransform);
        if ((m = class_getInstanceMethod(c, NSSelectorFromString(@"_transformAsset:maxDimension:progressHandler:completion:"))))
            PVPTransformAssetOrig = (void *)method_setImplementation(m, (IMP)PVPTransformAsset);
        if ((m = class_getInstanceMethod(c, NSSelectorFromString(@"_loadAndTransformSourceWithRenderingOptions:maxDimension:completion:"))))
            PVPLoadOrig = (void *)method_setImplementation(m, (IMP)PVPLoad);
        if ((m = class_getInstanceMethod(c, NSSelectorFromString(@"setLastRenderedMaxDimension:"))))
            PVPLastOrig = (void *)method_setImplementation(m, (IMP)PVPLast);
        PikoMenuLog(@"upload render: hooks on");
    });
}
// Documents/make-big-photo: saves one 6000x4500 test photo to Photos (for the upload size check), then the flag goes.
__attribute__((constructor)) static void PVPBigPhoto(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *flag = [docs stringByAppendingPathComponent:@"make-big-photo"];
        if (![NSFileManager.defaultManager fileExistsAtPath:flag]) return;
        [NSFileManager.defaultManager removeItemAtPath:flag error:nil];
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
        f.scale = 1;
        UIImage *im = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(6000, 4500) format:f] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            for (int y = 0; y < 45; y++) for (int x = 0; x < 60; x++) {
                [[UIColor colorWithHue:(x * 7 + y * 13) % 100 / 100.0 saturation:0.7 brightness:0.9 alpha:1] setFill];
                UIRectFill(CGRectMake(x * 100, y * 100, 100, 100));
            }
            [@"PIKO 6000x4500" drawAtPoint:CGPointMake(400, 1800) withAttributes:@{ NSFontAttributeName: [UIFont boldSystemFontOfSize:600] }];
        }];
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"piko-6000x4500.jpg"];
        [UIImageJPEGRepresentation(im, 0.9) writeToFile:path atomically:YES];
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
            [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:[NSURL fileURLWithPath:path]];
        } completionHandler:^(BOOL ok, NSError *err) {
            PikoMenuLog([NSString stringWithFormat:@"big photo saved ok=%d %@", ok, err.localizedDescription ?: @""]);
        }];
    });
}
// Documents/render-test: X's own photo render for upload, run on the photo attached in the composer with the size
// X's live upload configuration gives (no network, no post). Logs the configuration's sizes and the result.
static __weak id gPVPAsset;
static __weak id gPVPConfig;
static id (*PVPImgInitOrig)(id, SEL, id, id);
static id PVPImgInit(id self, SEL _cmd, id image, id ident) {
    id r = PVPImgInitOrig(self, _cmd, image, ident);
    gPVPAsset = r;
    PikoMenuLog([NSString stringWithFormat:@"render test: asset made %@", PVPDescribe(image)]);
    return r;
}
static id (*PVPDataInitOrig)(id, SEL, id);
static id PVPDataInit(id self, SEL _cmd, id data) {
    id r = PVPDataInitOrig(self, _cmd, data);
    gPVPAsset = r;
    PikoMenuLog([NSString stringWithFormat:@"render test: asset made from %@", PVPDescribe(data)]);
    return r;
}
static id (*PVPImgOnlyInitOrig)(id, SEL, id);
static id PVPImgOnlyInit(id self, SEL _cmd, id image) {
    id r = PVPImgOnlyInitOrig(self, _cmd, image);
    gPVPAsset = r;
    PikoMenuLog([NSString stringWithFormat:@"render test: asset made %@", PVPDescribe(image)]);
    return r;
}
static id (*PVPCfgInitOrig)(id, SEL, id, id);
static id PVPCfgInit(id self, SEL _cmd, id ds, id settings) {
    id r = PVPCfgInitOrig(self, _cmd, ds, settings);
    gPVPConfig = r;
    return r;
}
static long long PVPMsgLL(id o, NSString *sel) {
    SEL s = NSSelectorFromString(sel);
    return [o respondsToSelector:s] ? ((long long (*)(id, SEL))objc_msgSend)(o, s) : -1;
}
static __strong id gPVPDataSource;
static id (*PVPCfgForDSOrig)(id, SEL, id);
static id PVPCfgForDS(id self, SEL _cmd, id ds) {
    id r = PVPCfgForDSOrig(self, _cmd, ds);
    gPVPDataSource = ds;
    gPVPConfig = r;
    PikoMenuLog([NSString stringWithFormat:@"render test: X made its upload configuration (%s) from %@", class_getName(object_getClass(self)), ds ? NSStringFromClass([ds class]) : @"nil"]);
    return r;
}
static id (*PVPProvCfgOrig)(id, SEL, id);
static id PVPProvCfg(id self, SEL _cmd, id ds) {
    id r = PVPProvCfgOrig(self, _cmd, ds);
    gPVPDataSource = ds;
    gPVPConfig = r;
    PikoMenuLog([NSString stringWithFormat:@"render test: provider made the upload configuration from %@", ds ? NSStringFromClass([ds class]) : @"nil"]);
    return r;
}
static __weak id gPVPAccount;
static id (*PVPBarOrig)(id, SEL, id, unsigned long long, long long, id);
static id PVPBar(id self, SEL _cmd, id vm, unsigned long long options, long long type, id account) {
    if (account && !gPVPAccount) {
        gPVPAccount = account;
        PikoMenuLog([NSString stringWithFormat:@"render test: account %@", NSStringFromClass([account class])]);
    }
    return PVPBarOrig(self, _cmd, vm, options, type, account);
}
static void PVPDumpClass(Class k, NSMutableString *out) {
    [out appendFormat:@"== %s\n", class_getName(k)];
    unsigned n = 0;
    Ivar *iv = class_copyIvarList(k, &n);
    for (unsigned i = 0; i < n; i++) [out appendFormat:@"  ivar %s %s\n", ivar_getName(iv[i]), ivar_getTypeEncoding(iv[i])];
    free(iv);
    for (int meta = 0; meta < 2; meta++) {
        Method *ms = class_copyMethodList(meta ? object_getClass(k) : k, &n);
        for (unsigned i = 0; i < n; i++)
            [out appendFormat:@"  %c%@ %s\n", meta ? '+' : '-', NSStringFromSelector(method_getName(ms[i])), method_getTypeEncoding(ms[i])];
        free(ms);
    }
}
static void PVPFindConfig(void) {
    NSMutableString *out = [NSMutableString string];
    NSString *app = NSBundle.mainBundle.bundlePath;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *img = _dyld_get_image_name(i);
        if (!strstr(img, app.fileSystemRepresentation)) continue;
        unsigned n = 0;
        const char **names = objc_copyClassNamesForImage(img, &n);
        for (unsigned j = 0; j < n; j++)
            if (strstr(names[j], "UploadConfiguration") || strstr(names[j], "TTMUploadManager") || strstr(names[j], "DataUsage"))
                PVPDumpClass(objc_getClass(names[j]), out);
        free(names);
    }
    unsigned pc = 0;
    Protocol * __unsafe_unretained *protos = objc_copyProtocolList(&pc);
    NSMutableArray *ups = [NSMutableArray array];
    for (unsigned i = 0; i < pc; i++) {
        const char *pn = protocol_getName(protos[i]);
        if (strstr(pn, "UploadConfiguration") || strstr(pn, "TTMUpload")) { [ups addObject:protos[i]]; [out appendFormat:@"protocol %s\n", pn]; }
    }
    free(protos);
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *img = _dyld_get_image_name(i);
        if (!strstr(img, app.fileSystemRepresentation)) continue;
        unsigned n = 0;
        const char **names = objc_copyClassNamesForImage(img, &n);
        for (unsigned j = 0; j < n; j++) {
            const char *nm = names[j];
            if (!strstr(nm, "Account") && !strstr(nm, "FeatureSwitch") && !strstr(nm, "Upload") && !strstr(nm, "Settings")
                && !strstr(nm, "Media") && !strstr(nm, "Session")) continue;
            Class k = objc_getClass(nm);
            for (Protocol *pr in ups)
                if (class_conformsToProtocol(k, pr)) [out appendFormat:@"  %s conforms to %s\n", names[j], protocol_getName(pr)];
        }
        free(names);
    }
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [out writeToFile:[docs stringByAppendingPathComponent:@"upload-config.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    PikoMenuLog(@"render test: upload-config.txt written");
}
static void PVPRenderTest(void) {
    id asset = gPVPAsset, cfg = gPVPConfig;
    if (!gPVPDataSource) gPVPDataSource = gPVPAccount;
    if (!cfg && gPVPDataSource) cfg = ((id (*)(id, SEL, id))objc_msgSend)(objc_getClass("TTMUploadConfiguration"), @selector(configurationForDataSource:), gPVPDataSource);
    PikoMenuLog([NSString stringWithFormat:@"render test: start, asset %@, live configuration %@", asset ? @"yes" : @"no", cfg ? @"yes" : @"no"]);
    long long low = PVPMsgLL(cfg, @"photoLowBandwidthUploadDimension"), med = PVPMsgLL(cfg, @"photoMediumBandwidthUploadDimension"),
              high = PVPMsgLL(cfg, @"photoHighBandwidthUploadDimension"), hq = PVPMsgLL(cfg, @"photoUploadHighQualityImagesUploadDefaultResolution");
    PikoMenuLog([NSString stringWithFormat:@"render test: X's upload configuration (%@) photo sizes low %lld, medium %lld, high %lld, hq %lld",
                 cfg ? @"live" : @"none", low, med, high, hq]);
    if (!asset) { PikoMenuLog(@"render test: no attached photo"); return; }
    long long dim = cfg ? MAX(MAX(low, med), MAX(high, hq)) : 4096;
    id opts = [[objc_getClass("TTMAssetRenderingOptions") alloc] init];
    PikoMenuLog([NSString stringWithFormat:@"render test: rendering %@ at maxDimension %lld", NSStringFromClass([asset class]), dim]);
    @try {
        ((void (*)(id, SEL, id, long long, id))objc_msgSend)(asset, NSSelectorFromString(@"_loadAndTransformSourceWithRenderingOptions:maxDimension:completion:"),
            opts, dim, ^(void *a, void *b, void *c) {
                PikoMenuLog([NSString stringWithFormat:@"render test: done (lastRenderedMaxDimension %lld)", PVPMsgLL(asset, @"lastRenderedMaxDimension")]);
            });
    } @catch (id e) {
        PikoMenuLog([NSString stringWithFormat:@"render test: threw %@", e]);
    }
}
__attribute__((constructor)) static void PVPRenderHooks(void) {
    {
        Class c = objc_getClass("TTMAssetImage"), k = objc_getClass("TTMUploadConfiguration");
        Method m;
        if (c && (m = class_getInstanceMethod(c, @selector(initWithImage:localIdentifier:)))) PVPImgInitOrig = (void *)method_setImplementation(m, (IMP)PVPImgInit);
        if (c && (m = class_getInstanceMethod(c, @selector(initWithData:)))) PVPDataInitOrig = (void *)method_setImplementation(m, (IMP)PVPDataInit);
        if (c && (m = class_getInstanceMethod(c, @selector(initWithImage:)))) PVPImgOnlyInitOrig = (void *)method_setImplementation(m, (IMP)PVPImgOnlyInit);
        if (k && (m = class_getInstanceMethod(k, @selector(initWithDataSource:settings:)))) PVPCfgInitOrig = (void *)method_setImplementation(m, (IMP)PVPCfgInit);
        if (k && (m = class_getClassMethod(k, @selector(configurationForDataSource:)))) PVPCfgForDSOrig = (void *)method_setImplementation(m, (IMP)PVPCfgForDS);
        Class bar = objc_getClass("TTAStatusInlineActionsView");
        if (bar && (m = class_getClassMethod(bar, @selector(_t1_inlineActionViewClassesForViewModel:options:displayType:account:))))
            PVPBarOrig = (void *)method_setImplementation(m, (IMP)PVPBar);
        Class prov = objc_getClass("T1MediaUploadConfigurationProvider");
        if (prov && (m = class_getInstanceMethod(prov, @selector(configurationForDataSource:)))) PVPProvCfgOrig = (void *)method_setImplementation(m, (IMP)PVPProvCfg);
        PikoMenuLog([NSString stringWithFormat:@"render test: hooks on (TTMAssetImage %d, TTMUploadConfiguration %d)", c != nil, k != nil]);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSString *flag = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"render-test"];
        [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(__unused NSTimer *t) {
            // Documents/clear-voice-cache: the cut (and denoised) voice notes go, so the next ✂ runs again.
            NSString *docs = flag.stringByDeletingLastPathComponent;
            NSString *vc = [docs stringByAppendingPathComponent:@"clear-voice-cache"];
            if ([NSFileManager.defaultManager fileExistsAtPath:vc]) {
                [NSFileManager.defaultManager removeItemAtPath:vc error:nil];
                NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
                BOOL ok = [NSFileManager.defaultManager removeItemAtURL:[caches URLByAppendingPathComponent:@"piko_voicecut"] error:nil];
                PikoMenuLog([NSString stringWithFormat:@"voice cache cleared %d", ok]);
            }
            if (![NSFileManager.defaultManager fileExistsAtPath:flag]) return;
            [NSFileManager.defaultManager removeItemAtPath:flag error:nil];
            PVPRenderTest();
        }];
    });
}

// Settings page probe: when X's settings list appears, its class chain, the navigation stack and its view tree go to
// Documents/settingsprobe.txt (for placing the NeoFreeBird/Piko entry on X 12.50's XSettings page).
static void (*PVPOrigDidAppear)(UIViewController *, SEL, BOOL);
static void PVPDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    PVPOrigDidAppear(self, _cmd, animated);
    NSString *name = NSStringFromClass(self.class);
    if (![name containsString:@"Settings"]) return;
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"== %@ (", name];
    for (Class c = class_getSuperclass(self.class); c; c = class_getSuperclass(c)) [out appendFormat:@"%@ < ", NSStringFromClass(c)];
    [out appendString:@")\nstack:"];
    for (UIViewController *vc in self.navigationController.viewControllers) [out appendFormat:@" %@", NSStringFromClass(vc.class)];
    [out appendFormat:@"\nparent: %@ children: %@\n", NSStringFromClass(self.parentViewController.class), [self.childViewControllers valueForKey:@"class"]];
    PVPDump(self.view, 0, out);
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [docs stringByAppendingPathComponent:@"settingsprobe.txt"];
    NSString *old = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
    if (old.length > 2000000) old = @"";
    [[old stringByAppendingString:out] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
__attribute__((constructor)) static void PVPSettingsProbeInit(void) {
    Method m = class_getInstanceMethod(UIViewController.class, @selector(viewDidAppear:));
    PVPOrigDidAppear = (void *)method_getImplementation(m);
    method_setImplementation(m, (IMP)PVPDidAppear);
}
#endif
