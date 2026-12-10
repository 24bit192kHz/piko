// Dev builds only: the view tree of the first posts on Home (classes, frames, texts), written to
// Documents/viewprobe.txt 25 s after launch, for finding the views a feature has to hook.
#ifdef PIKO_DEV
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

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
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        [out writeToFile:[docs stringByAppendingPathComponent:@"viewprobe.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}
#endif
