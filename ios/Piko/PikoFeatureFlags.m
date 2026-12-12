// MISC_FEATURE_FLAGS / FEATURE_FLAGS / IMPORT_FLAGS / EXPORT_FLAGS / RESET_FLAGS, as Android's feature flags pages:
// the overrides in a list (switch per flag, tap to rename or remove, swipe to delete), "+" to add flags from the
// names X has read (misc_feature_flags_search, filled by PikoSwitches.x) or typed by hand; a name X has not read
// yet is marked "Unverified name". Import and export use the same text file as Android.
#import "PikoFeatureFlags.h"
#import "PikoBridge.h"
#import "PikoMenu.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>

static NSString *const kFlags = @"misc_feature_flags", *const kSeen = @"misc_feature_flags_search";

/// [name, @(on)] pairs in order.
static NSMutableArray<NSMutableArray *> *PFFLoad(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *item in [[PikoDefaults() stringForKey:kFlags] ?: @"" componentsSeparatedByString:@","]) {
        NSArray *p = [item componentsSeparatedByString:@":"];
        NSString *name = [p.firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (p.count == 2 && name.length) [out addObject:[@[ name, @([p[1] isEqualToString:@"true"]) ] mutableCopy]];
    }
    return out;
}

static void PFFSave(NSArray<NSArray *> *flags) {
    NSMutableString *s = [NSMutableString string];
    for (NSArray *f in flags) [s appendFormat:@"%@:%@,", f[0], [f[1] boolValue] ? @"true" : @"false"];
    [PikoDefaults() setObject:s forKey:kFlags];
    PikoFeatureFlagsReload();
}

static NSSet<NSString *> *PFFSeen(void) {
    NSMutableSet *s = [NSMutableSet set];
    for (NSString *n in [[PikoDefaults() stringForKey:kSeen] ?: @"" componentsSeparatedByString:@","])
        if (n.length) [s addObject:n];
    return s;
}

static BOOL PFFValidName(NSString *n) {
    return n.length && [n rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@" ,:\n\t"]].location == NSNotFound;
}

#pragma mark - Adding (Android's search dialog)

@interface PikoFlagSearchViewController : UITableViewController <UISearchResultsUpdating, UISearchBarDelegate>
@property (nonatomic, copy) void (^onAdd)(NSArray<NSString *> *names);
@property (nonatomic, copy) NSSet<NSString *> *added;
@end

@implementation PikoFlagSearchViewController {
    NSArray<NSString *> *_all, *_shown;
    NSMutableOrderedSet<NSString *> *_chosen;
    UISearchController *_search;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = PikoString(@"piko_pref_add_flag_title");
    _all = [PFFSeen().allObjects sortedArrayUsingSelector:@selector(compare:)];
    _shown = _all;
    _chosen = [NSMutableOrderedSet orderedSet];
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.hidesNavigationBarDuringPresentation = NO;  // "+" stays reachable while typing
    _search.searchBar.delegate = self;
    _search.searchBar.placeholder = PikoString(@"piko_pref_flag_name");
    _search.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _search.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                                                          target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                           target:self action:@selector(add)];
    self.navigationItem.rightBarButtonItem.enabled = NO;
}

- (NSString *)typed {
    return [_search.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
}

- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
    NSString *q = self.typed.lowercaseString;
    _shown = q.length ? [_all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF CONTAINS[c] %@", q]] : _all;
    [self.tableView reloadData];
    [self refreshAdd];
}

- (void)refreshAdd {
    NSString *t = self.typed;
    self.navigationItem.rightBarButtonItem.enabled = _chosen.count || (PFFValidName(t) && ![self.added containsObject:t]);
}

/// The sheet, also while the search is active (a plain dismiss would end only the search).
- (void)close {
    _search.active = NO;
    [self.navigationController.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)cancel { [self close]; }

- (void)searchBarSearchButtonClicked:(UISearchBar *)bar {
    if (self.navigationItem.rightBarButtonItem.enabled) [self add];
}

- (void)add {
    NSMutableArray *names = [_chosen.array mutableCopy];
    NSString *t = self.typed;
    if (!names.count && PFFValidName(t) && ![self.added containsObject:t]) [names addObject:t];
    if (self.onAdd) self.onAdd(names);
    self.onAdd = nil;  // once
    [self close];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _shown.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"f"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"f"];
    NSString *n = _shown[ip.row];
    c.textLabel.text = n;
    c.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    c.textLabel.numberOfLines = 0;
    BOOL added = [self.added containsObject:n];
    c.detailTextLabel.text = added ? PikoString(@"piko_pref_flag_already_added") : nil;
    c.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    c.accessoryType = [_chosen containsObject:n] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    c.textLabel.textColor = added ? UIColor.secondaryLabelColor : UIColor.labelColor;
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSString *n = _shown[ip.row];
    if ([self.added containsObject:n]) return;
    if ([_chosen containsObject:n]) [_chosen removeObject:n];
    else [_chosen addObject:n];
    [tv reloadRowsAtIndexPaths:@[ ip ] withRowAnimation:UITableViewRowAnimationNone];
    [self refreshAdd];
}
@end

#pragma mark - The list

@interface PikoFeatureFlagsViewController : UITableViewController
@end

@implementation PikoFeatureFlagsViewController {
    NSMutableArray<NSMutableArray *> *_flags;
    NSSet<NSString *> *_seen;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = PikoString(@"piko_pref_feature_flags");
    _flags = PFFLoad();
    _seen = PFFSeen();
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                           target:self action:@selector(addFlags)];
}

- (void)changed {
    PFFSave(_flags);
    [self.tableView reloadData];
}

- (NSSet<NSString *> *)names {
    NSMutableSet *s = [NSMutableSet set];
    for (NSArray *f in _flags) [s addObject:f[0]];
    return s;
}

- (void)addFlags {
    PikoFlagSearchViewController *s = [[PikoFlagSearchViewController alloc] initWithStyle:UITableViewStylePlain];
    s.added = self.names;
    __weak typeof(self) weakSelf = self;
    s.onAdd = ^(NSArray<NSString *> *names) {
        typeof(self) me = weakSelf;
        if (!me || !names.count) return;
        // Android adds a picked flag turned on.
        for (NSString *n in names) [me->_flags addObject:[@[ n, @YES ] mutableCopy]];
        me->_seen = PFFSeen();
        [me changed];
    };
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:s] animated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _flags.count; }

- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    return _flags.count ? PikoString(@"piko_pref_app_restart_rec") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSArray *f = _flags[ip.row];
    c.textLabel.text = f[0];
    c.textLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    c.textLabel.numberOfLines = 0;
    if (![_seen containsObject:f[0]]) {
        c.detailTextLabel.text = PikoString(@"piko_pref_flag_unverified_short");
        c.detailTextLabel.textColor = UIColor.systemOrangeColor;
    }
    UISwitch *sw = [UISwitch new];
    sw.on = [f[1] boolValue];
    sw.tag = ip.row;
    sw.accessibilityIdentifier = f[0];
    [sw addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
    c.accessoryView = sw;
    return c;
}

- (void)toggled:(UISwitch *)sw {
    if (sw.tag < (NSInteger)_flags.count) _flags[sw.tag][1] = @(sw.on);
    PFFSave(_flags);
}

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
    if (style != UITableViewCellEditingStyleDelete) return;
    [_flags removeObjectAtIndex:ip.row];
    [self changed];
}

/// Android's edit dialog: rename, or remove.
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSInteger row = ip.row;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:PikoString(@"piko_pref_edit_flag_title") message:nil
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
        t.text = self->_flags[row][0];
        t.autocapitalizationType = UITextAutocapitalizationTypeNone;
        t.autocorrectionType = UITextAutocorrectionTypeNo;
        t.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIAlertController *wa = a;
    __weak typeof(self) weakSelf = self;
    [a addAction:[UIAlertAction actionWithTitle:PikoXText(@"T1Strings_T1Strings", @"REMOVE") ?: @"Remove"
                                          style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *x) {
        typeof(self) me = weakSelf;
        if (!me || row >= (NSInteger)me->_flags.count) return;
        [me->_flags removeObjectAtIndex:row];
        [me changed];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        typeof(self) me = weakSelf;
        NSString *n = [wa.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!me || row >= (NSInteger)me->_flags.count || [n isEqualToString:me->_flags[row][0]]) return;
        if (!PFFValidName(n)) { PikoToast(PikoString(@"piko_pref_flag_invalid_name")); return; }
        if ([me.names containsObject:n]) { PikoToast(PikoString(@"piko_pref_flag_already_added")); return; }
        me->_flags[row][0] = n;
        [me changed];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
@end

UIViewController *PikoFeatureFlagsEditor(void) {
    return [PikoFeatureFlagsViewController new];
}

#pragma mark - Import, export, reset

@interface PikoFlagImporter : NSObject <UIDocumentPickerDelegate>
@end

@implementation PikoFlagImporter
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *text = url ? [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil] : nil;
    if (scoped) [url stopAccessingSecurityScopedResource];
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // Android stores the file's text as it is; only a text of name:value pairs is taken here.
    BOOL ok = text != nil;
    for (NSString *item in [text ?: @"" componentsSeparatedByString:@","])
        if (item.length && [item componentsSeparatedByString:@":"].count != 2) ok = NO;
    if (ok) {
        [PikoDefaults() setObject:text forKey:kFlags];
        PikoFeatureFlagsReload();
        PikoToast(PikoString(@"piko_pref_import_success"));
    } else {
        PikoToast([NSString stringWithFormat:PikoString(@"piko_pref_import_failed"), PikoString(@"piko_title_feature_flags")]);
    }
    objc_setAssociatedObject(picker, @selector(documentPicker:didPickDocumentsAtURLs:), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@end

void PikoFeatureFlagsImport(UIViewController *from) {
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypePlainText, UTTypeText, UTTypeData ] asCopy:YES];
    PikoFlagImporter *d = [PikoFlagImporter new];
    picker.delegate = d;
    objc_setAssociatedObject(picker, @selector(documentPicker:didPickDocumentsAtURLs:), d, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [from presentViewController:picker animated:YES completion:nil];
}

void PikoFeatureFlagsExport(UIViewController *from, UIView *source) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy_MM_dd_HH_mm_ss";
    NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
        URLByAppendingPathComponent:[NSString stringWithFormat:@"feature_flags_%@.txt", [f stringFromDate:NSDate.date]]];
    NSString *text = [PikoDefaults() stringForKey:kFlags] ?: @"";
    if (![text writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil]) {
        PikoToast([NSString stringWithFormat:PikoString(@"piko_pref_export_failed"), PikoString(@"piko_title_feature_flags")]);
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ file ] applicationActivities:nil];
    share.popoverPresentationController.sourceView = source ?: from.view;
    share.completionWithItemsHandler = ^(__unused UIActivityType type, BOOL completed, __unused NSArray *items, __unused NSError *e) {
        [NSFileManager.defaultManager removeItemAtURL:file error:nil];
        if (completed) PikoToast(PikoString(@"piko_pref_export_success"));
    };
    [from presentViewController:share animated:YES completion:nil];
}

void PikoFeatureFlagsReset(UIViewController *from) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:PikoString(@"piko_pref_reset_flags") message:nil
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_dialog_delete_title") style:UIAlertActionStyleDestructive
                                        handler:^(__unused UIAlertAction *x) {
        // Android's reset: the overrides and the collected names.
        [PikoDefaults() removeObjectForKey:kFlags];
        [PikoDefaults() removeObjectForKey:kSeen];
        PikoFeatureFlagsReload();
        PikoToast(PikoString(@"piko_pref_reset_flags"));
    }]];
    [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [from presentViewController:a animated:YES completion:nil];
}
