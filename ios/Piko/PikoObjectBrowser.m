// Android's ObjectBrowser (shared/.../crimera/ObjectBrowser.java) for X for iOS's objects: the class, then each class
// of its chain with its fields (ivars) and their values, then its methods. A field holding an object, a list or a
// dictionary opens it; a plain value is copied on tap; a method without arguments runs on tap (Android does the
// same), except the ones that free, copy or re-initialise the object or change what the app shows.
#import "PikoObjectBrowser.h"
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

static const NSUInteger kMaxDisplay = 50;  // Android's MAX_DISPLAY_LENGTH

@interface PikoOBRow : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *detail;
@property (nonatomic, strong) UIColor *color;
@property (nonatomic, copy) void (^action)(UIViewController *from);
@end
@implementation PikoOBRow
@end

@interface PikoOBSection : NSObject
@property (nonatomic, copy) NSString *header;
@property (nonatomic, strong) NSArray<PikoOBRow *> *rows;
@end
@implementation PikoOBSection
@end

@interface PikoObjectBrowserController : UITableViewController <UISearchResultsUpdating>
@property (nonatomic, strong) id object;           // nil: a class without an object (types only)
@property (nonatomic, strong) Class cls;
@property (nonatomic, strong) NSArray *items;      // a list's or dictionary's entries instead of an object
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) NSArray<PikoOBSection *> *all;
@property (nonatomic, strong) NSArray<PikoOBSection *> *shown;
@end

static UIColor *OBColor(uint32_t argb) {
    return [UIColor colorWithRed:((argb >> 16) & 0xff) / 255.0 green:((argb >> 8) & 0xff) / 255.0 blue:(argb & 0xff) / 255.0 alpha:1];
}

static NSString *OBShort(NSString *s) {
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return s.length > kMaxDisplay ? [[s substringToIndex:kMaxDisplay] stringByAppendingString:@"…"] : s;
}

static void OBCopy(NSString *text) {
    UIPasteboard.generalPasteboard.string = text;
    PikoToast([@"Copied: " stringByAppendingString:OBShort(text)]);
}

static PikoOBRow *OBRow(NSString *title, NSString *detail, uint32_t color, void (^action)(UIViewController *)) {
    PikoOBRow *r = [PikoOBRow new];
    r.title = title;
    r.detail = detail;
    r.color = OBColor(color);
    r.action = action;
    return r;
}

static void OBPush(UIViewController *from, id object, Class cls, NSArray *items, NSString *path) {
    PikoObjectBrowserController *b = [[PikoObjectBrowserController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    b.object = object;
    b.cls = cls ?: [object class];
    b.items = items;
    b.path = path;
    [from.navigationController pushViewController:b animated:YES];
}

/// A row for a value held by a field, a list entry or a method's result.
static PikoOBRow *OBValueRow(NSString *name, id v, NSString *path) {
    if (!v || v == (id)NSNull.null) return OBRow(name, @"null", 0xFF888888, nil);
    if ([v isKindOfClass:NSString.class] || [v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSDate.class] ||
        [v isKindOfClass:NSURL.class] || [v isKindOfClass:NSUUID.class]) {
        NSString *text = [v description];
        return OBRow(name, [NSString stringWithFormat:@"%@: %@", NSStringFromClass([v class]), OBShort(text)], 0xFFCCCCCC,
                     ^(__unused UIViewController *from) { OBCopy(text); });
    }
    if ([v isKindOfClass:NSArray.class] || [v isKindOfClass:NSSet.class] || [v isKindOfClass:NSOrderedSet.class]) {
        NSArray *list = [v isKindOfClass:NSArray.class] ? v : [v isKindOfClass:NSSet.class] ? [v allObjects] : [v array];
        return OBRow(name, [NSString stringWithFormat:@"%@ (%lu) ->", NSStringFromClass([v class]), (unsigned long)list.count], 0xFF81C784,
                     ^(UIViewController *from) { OBPush(from, nil, [v class], list, path); });
    }
    if ([v isKindOfClass:NSDictionary.class]) {
        NSMutableArray *pairs = [NSMutableArray array];
        for (id k in v) [pairs addObject:@[ k, [v objectForKey:k] ]];
        return OBRow(name, [NSString stringWithFormat:@"%@ (%lu) ->", NSStringFromClass([v class]), (unsigned long)pairs.count], 0xFF81C784,
                     ^(UIViewController *from) { OBPush(from, nil, [v class], pairs, path); });
    }
    return OBRow(name, [NSString stringWithFormat:@"%@ ->", NSStringFromClass([v class])], 0xFFFFB74D,
                 ^(UIViewController *from) { OBPush(from, v, nil, nil, path); });
}

/// A plain value at `p` with ObjC type encoding `t`, or nil when it is not a plain value.
static NSString *OBScalar(const char *t, const void *p) {
    switch (t[0]) {
        case 'c': return [NSString stringWithFormat:@"%d", *(const signed char *)p];
        case 'C': return [NSString stringWithFormat:@"%u", *(const unsigned char *)p];
        case 's': return [NSString stringWithFormat:@"%d", *(const short *)p];
        case 'S': return [NSString stringWithFormat:@"%u", *(const unsigned short *)p];
        case 'i': return [NSString stringWithFormat:@"%d", *(const int *)p];
        case 'I': return [NSString stringWithFormat:@"%u", *(const unsigned int *)p];
        case 'l': return [NSString stringWithFormat:@"%ld", *(const long *)p];
        case 'L': return [NSString stringWithFormat:@"%lu", *(const unsigned long *)p];
        case 'q': return [NSString stringWithFormat:@"%lld", *(const long long *)p];
        case 'Q': return [NSString stringWithFormat:@"%llu", *(const unsigned long long *)p];
        case 'f': return [NSString stringWithFormat:@"%g", *(const float *)p];
        case 'd': return [NSString stringWithFormat:@"%g", *(const double *)p];
        case 'B': return *(const bool *)p ? @"true" : @"false";
        case ':': return *(SEL const *)p ? NSStringFromSelector(*(SEL const *)p) : @"null";
        default: return nil;
    }
}

static NSString *OBTypeName(const char *t) {
    if (!t || !t[0]) return @"(Swift)";
    switch (t[0]) {
        case '@': {
            NSString *s = @(t);
            if (s.length > 3 && [s hasPrefix:@"@\""]) return [s substringWithRange:NSMakeRange(2, s.length - 3)];
            return [s isEqualToString:@"@?"] ? @"block" : @"id";
        }
        case '#': return @"Class";
        case 'c': return @"char";
        case 'C': return @"unsigned char";
        case 's': return @"short";
        case 'S': return @"unsigned short";
        case 'i': return @"int";
        case 'I': return @"unsigned int";
        case 'l': return @"long";
        case 'L': return @"unsigned long";
        case 'q': return @"long long";
        case 'Q': return @"unsigned long long";
        case 'f': return @"float";
        case 'd': return @"double";
        case 'B': return @"BOOL";
        case ':': return @"SEL";
        case 'v': return @"void";
        case '*': return @"char *";
        case '^': return @"pointer";
        case '{': {
            NSString *s = @(t + 1);
            NSRange eq = [s rangeOfString:@"="];
            return eq.location != NSNotFound ? [s substringToIndex:eq.location] : @"struct";
        }
        default: return @(t);
    }
}

/// Methods that would free, copy or re-initialise the object, or act on the app, are listed but never run.
static BOOL OBUnsafe(NSString *name) {
    static NSArray *prefixes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        prefixes = @[ @"init", @"dealloc", @"release", @"retain", @"autorelease", @"copy", @"mutableCopy", @"new", @".cxx",
                      @"_tryRetain", @"_isDeallocating", @"allowsWeakReference", @"retainWeakReference", @"remove", @"delete",
                      @"clear", @"reset", @"cancel", @"dismiss", @"show", @"present", @"load", @"reload", @"start", @"stop",
                      @"perform", @"save", @"send", @"post", @"open", @"close", @"invalidate", @"update", @"refresh", @"play",
                      @"pause", @"become", @"resign", @"layout", @"display", @"setNeeds", @"prepare", @"fire", @"flush" ];
    });
    NSString *bare = [name hasPrefix:@"_"] ? [name substringFromIndex:1] : name;
    for (NSString *p in prefixes)
        if ([bare hasPrefix:p]) return YES;
    return NO;
}

/// Runs a method without arguments; its result as a row, or nil when it can't be run here.
static PikoOBRow *OBInvoke(id object, Method m, NSString *path) {
    SEL sel = method_getName(m);
    NSMethodSignature *sig = nil;
    @try { sig = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(m)]; } @catch (__unused id e) { return nil; }
    if (!sig || sig.numberOfArguments != 2) return nil;
    const char *rt = sig.methodReturnType;
    BOOL isObject = rt[0] == '@' || rt[0] == '#';
    if (!isObject && rt[0] != 'v' && !OBScalar(rt, &(long long){0})) return nil;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.selector = sel;
    inv.target = object;
    @try {
        [inv invoke];
    } @catch (NSException *e) {
        return OBRow(NSStringFromSelector(sel), [@"threw " stringByAppendingString:e.name], 0xFFE57373, nil);
    }
    if (rt[0] == 'v') return OBRow(NSStringFromSelector(sel), @"void", 0xFF888888, nil);
    if (isObject) {
        __unsafe_unretained id r = nil;
        [inv getReturnValue:&r];
        return OBValueRow(NSStringFromSelector(sel), r, [path stringByAppendingFormat:@".%@()", NSStringFromSelector(sel)]);
    }
    long long buf[4] = {0};
    [inv getReturnValue:buf];
    NSString *text = OBScalar(rt, buf);
    return OBRow(NSStringFromSelector(sel), [NSString stringWithFormat:@"%@: %@", OBTypeName(rt), text], 0xFFCCCCCC,
                 ^(__unused UIViewController *from) { OBCopy(text); });
}

@implementation PikoObjectBrowserController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.path.length ? self.path : NSStringFromClass(self.cls);
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    search.searchBar.placeholder = @"Search fields and methods...";
    self.navigationItem.searchController = search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    if (self.navigationController.viewControllers.firstObject == self)
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                               target:self
                                                                                               action:@selector(done)];
    self.all = self.items ? [self listSections] : [self objectSections];
    self.shown = self.all;
}

- (void)done {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSArray<PikoOBSection *> *)listSections {
    NSMutableArray *rows = [NSMutableArray array];
    [self.items enumerateObjectsUsingBlock:^(id item, NSUInteger i, __unused BOOL *stop) {
        if ([item isKindOfClass:NSArray.class] && [item count] == 2 && [self.object isKindOfClass:NSDictionary.class] == NO &&
            [self.cls isSubclassOfClass:NSDictionary.class]) {
            NSString *key = [item[0] description];
            [rows addObject:OBValueRow(OBShort(key), item[1], [self.path stringByAppendingFormat:@"[%@]", key])];
        } else {
            [rows addObject:OBValueRow([NSString stringWithFormat:@"[%lu]", (unsigned long)i], item,
                                       [self.path stringByAppendingFormat:@"[%lu]", (unsigned long)i])];
        }
    }];
    PikoOBSection *s = [PikoOBSection new];
    s.header = [NSString stringWithFormat:@"━━ %@ (%lu) ━━", NSStringFromClass(self.cls), (unsigned long)rows.count];
    s.rows = rows;
    return @[ s ];
}

- (NSArray<PikoOBSection *> *)objectSections {
    NSMutableArray *sections = [NSMutableArray array];
    id obj = self.object;
    NSString *path = self.path.length ? self.path : NSStringFromClass(self.cls);

    // The class, as Android's class info section.
    NSMutableArray *info = [NSMutableArray array];
    [info addObject:OBRow(@"Class", NSStringFromClass(self.cls), 0xFF64B5F6,
                          ^(__unused UIViewController *from) { OBCopy(NSStringFromClass(self.cls)); })];
    NSMutableArray *chain = [NSMutableArray array];
    for (Class c = class_getSuperclass(self.cls); c; c = class_getSuperclass(c)) [chain addObject:NSStringFromClass(c)];
    if (chain.count)
        [info addObject:OBRow(@"Superclasses", [chain componentsJoinedByString:@" → "], 0xFF888888,
                              ^(__unused UIViewController *from) { OBCopy([chain componentsJoinedByString:@" → "]); })];
    const char *image = class_getImageName(self.cls);
    if (image) [info addObject:OBRow(@"Image", @(image).lastPathComponent, 0xFF888888, nil)];
    if (obj) {
        NSString *desc = nil;
        @try { desc = [obj description]; } @catch (__unused id e) {}
        if (desc) [info addObject:OBRow(@"description", OBShort(desc), 0xFFCCCCCC, ^(__unused UIViewController *from) { OBCopy(desc); })];
    }
    PikoOBSection *head = [PikoOBSection new];
    head.header = @"━━ Class ━━";
    head.rows = info;
    [sections addObject:head];

    // Fields: every class of the chain (X's models keep most data in a superclass), up to NSObject.
    for (Class c = self.cls; c && c != NSObject.class; c = class_getSuperclass(c)) {
        unsigned int n = 0;
        Ivar *ivars = class_copyIvarList(c, &n);
        if (!n) {
            free(ivars);
            continue;
        }
        NSMutableArray *rows = [NSMutableArray array];
        NSMutableArray *nulls = [NSMutableArray array];  // Android sorts null fields last
        for (unsigned int i = 0; i < n; i++) {
            Ivar iv = ivars[i];
            NSString *name = @(ivar_getName(iv) ?: "?");
            const char *t = ivar_getTypeEncoding(iv);
            NSString *type = OBTypeName(t);
            if (!obj) {
                [rows addObject:OBRow(name, type, 0xFF888888, nil)];
                continue;
            }
            if (t && t[0] == '@' && strcmp(t, "@?") != 0) {
                id v = nil;
                @try { v = object_getIvar(obj, iv); } @catch (__unused id e) {}
                PikoOBRow *r = OBValueRow(name, v, [path stringByAppendingFormat:@".%@", name]);
                if (!v) r.detail = [type stringByAppendingString:@": null"];
                [(v ? rows : nulls) addObject:r];
                continue;
            }
            const void *p = (const char *)(__bridge const void *)obj + ivar_getOffset(iv);
            NSString *value = t ? OBScalar(t, p) : nil;
            if (value)
                [rows addObject:OBRow(name, [NSString stringWithFormat:@"%@: %@", type, value], 0xFFCCCCCC,
                                      ^(__unused UIViewController *from) { OBCopy(value); })];
            else
                [rows addObject:OBRow(name, type, 0xFF888888, nil)];
        }
        free(ivars);
        [rows addObjectsFromArray:nulls];
        PikoOBSection *s = [PikoOBSection new];
        s.header = [NSString stringWithFormat:@"━━ Fields: %@ ━━", NSStringFromClass(c)];
        s.rows = rows;
        [sections addObject:s];
    }

    // Methods of the class itself, those without arguments first (as Android sorts them).
    unsigned int n = 0;
    Method *methods = class_copyMethodList(self.cls, &n);
    NSMutableArray *list = [NSMutableArray array];
    for (unsigned int i = 0; i < n; i++) [list addObject:[NSValue valueWithPointer:methods[i]]];
    [list sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
        Method ma = a.pointerValue, mb = b.pointerValue;
        BOOL na = method_getNumberOfArguments(ma) == 2, nb = method_getNumberOfArguments(mb) == 2;
        if (na != nb) return na ? NSOrderedAscending : NSOrderedDescending;
        return [NSStringFromSelector(method_getName(ma)) compare:NSStringFromSelector(method_getName(mb))];
    }];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSValue *v in list) {
        Method m = v.pointerValue;
        NSString *name = NSStringFromSelector(method_getName(m));
        unsigned int args = method_getNumberOfArguments(m);
        char *rt = method_copyReturnType(m);
        NSString *ret = OBTypeName(rt);
        free(rt);
        BOOL runnable = obj && args == 2 && !OBUnsafe(name);
        NSString *title = [NSString stringWithFormat:@"%@%@", name, args == 2 ? @"()" : @""];
        PikoOBRow *r = OBRow(title, ret, runnable ? 0xFF81C784 : 0xFFCCCCCC, nil);
        if (runnable) {
            __weak id weakObj = obj;
            r.action = ^(UIViewController *from) {
                id target = weakObj;
                if (!target) return;
                PikoOBRow *result = OBInvoke(target, m, path);
                if (!result) {
                    PikoToast(@"Can't call this method here");
                    return;
                }
                UIAlertController *a = [UIAlertController alertControllerWithTitle:[name stringByAppendingString:@"()"]
                                                                           message:result.detail
                                                                    preferredStyle:UIAlertControllerStyleAlert];
                if (result.action)
                    [a addAction:[UIAlertAction actionWithTitle:[result.detail hasSuffix:@"->"] ? @"Browse" : @"Copy"
                                                          style:UIAlertActionStyleDefault
                                                        handler:^(__unused UIAlertAction *x) { result.action(from); }]];
                [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
                [from presentViewController:a animated:YES completion:nil];
            };
        }
        [rows addObject:r];
    }
    free(methods);
    PikoOBSection *ms = [PikoOBSection new];
    ms.header = @"━━ Methods ━━";
    ms.rows = rows;
    [sections addObject:ms];
    return sections;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)search {
    NSString *q = [search.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
    if (!q.length) {
        self.shown = self.all;
    } else {
        NSMutableArray *out = [NSMutableArray array];
        for (PikoOBSection *s in self.all) {
            NSIndexSet *hits = [s.rows indexesOfObjectsPassingTest:^BOOL(PikoOBRow *r, __unused NSUInteger i, __unused BOOL *stop) {
                return [r.title.lowercaseString containsString:q] || [r.detail.lowercaseString containsString:q];
            }];
            if (!hits.count) continue;
            PikoOBSection *f = [PikoOBSection new];
            f.header = s.header;
            f.rows = [s.rows objectsAtIndexes:hits];
            [out addObject:f];
        }
        self.shown = out;
    }
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(__unused UITableView *)tableView {
    return (NSInteger)self.shown.count;
}

- (NSInteger)tableView:(__unused UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.shown[(NSUInteger)section].rows.count;
}

- (NSString *)tableView:(__unused UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.shown[(NSUInteger)section].header;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ob"]
                            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ob"];
    PikoOBRow *r = self.shown[(NSUInteger)ip.section].rows[(NSUInteger)ip.row];
    cell.textLabel.text = r.title;
    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightMedium];
    cell.textLabel.textColor = r.color;
    cell.detailTextLabel.text = r.detail;
    cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.detailTextLabel.numberOfLines = 2;
    cell.selectionStyle = r.action ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    PikoOBRow *r = self.shown[(NSUInteger)ip.section].rows[(NSUInteger)ip.row];
    if (r.action) r.action(self);
}

@end

UIViewController *PikoObjectBrowser(id object) {
    if (!object) return nil;
    PikoObjectBrowserController *b = [[PikoObjectBrowserController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    b.object = object;
    b.cls = [object class];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:b];
    return nav;
}
