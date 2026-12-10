#import "PikoSettingsViewController.h"
#import "PikoBridge.h"
#import "PikoHiddenLog.h"
#import "PikoBackup.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/message.h>
#import "PikoSettings.gen.h"

@interface PikoSettingsViewController () <UIDocumentPickerDelegate>
@end

/// A choice's label: a Piko string; "x:<bundle>/<KEY>" (or "x:<Name>.framework/<bundle>/<KEY>"),
/// X for iOS's own text for the same thing; "panel:<id>", X for iOS's name of a side menu entry;
/// or "=Text" where X for iOS has none.
static NSString *PikoOptionLabel(NSString *label) {
    if ([label hasPrefix:@"="]) return [label substringFromIndex:1];
    if ([label hasPrefix:@"panel:"]) {
        // X for iOS's own name for a side menu panel (T1PanelIdentity), in the app's language.
        Class c = NSClassFromString(@"T1PanelIdentity");
        SEL sel = NSSelectorFromString(@"localizedNameForPanelID:");
        id name = [c respondsToSelector:sel] ? ((id (*)(id, SEL, long long))objc_msgSend)(c, sel, [label substringFromIndex:6].longLongValue) : nil;
        return [name isKindOfClass:NSString.class] && [name length] ? name : label;
    }
    if (![label hasPrefix:@"x:"]) return PikoString(label);
    NSArray *p = [[label substringFromIndex:2] componentsSeparatedByString:@"/"];
    NSBundle *in = NSBundle.mainBundle;
    if (p.count == 3)
        in = [NSBundle bundleWithPath:[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:p.firstObject]];
    NSBundle *b = [NSBundle bundleWithPath:[in pathForResource:p[p.count - 2] ofType:@"bundle"]];
    NSString *text = [b localizedStringForKey:p.lastObject value:nil table:nil];
    return text.length && ![text isEqualToString:p.lastObject] ? text : p.lastObject;
}

/// A multi-select setting's value: the chosen values (an array, as Android's string set).
static NSArray<NSString *> *PikoChosen(NSString *key) {
    id v = [PikoDefaults() objectForKey:key];
    if ([v isKindOfClass:NSArray.class]) return v;
    if ([v isKindOfClass:NSString.class] && [v length]) return [v componentsSeparatedByString:@","];
    return @[];
}

/// Android's MultiSelectListPref: every choice with a checkmark.
@interface PikoMultiSelectViewController : UITableViewController
@end

@implementation PikoMultiSelectViewController {
    NSString *_key;
    NSArray<NSArray<NSString *> *> *_options;
}

- (instancetype)initWithRow:(NSDictionary *)row {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _key = row[@"key"];
        _options = row[@"options"];
        self.title = PikoString(row[@"title"]);
    }
    return self;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _options.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.textLabel.text = PikoOptionLabel(_options[ip.row][1]);
    cell.textLabel.numberOfLines = 0;
    cell.accessoryType = [PikoChosen(_key) containsObject:_options[ip.row][0]] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    NSMutableArray *chosen = [PikoChosen(_key) mutableCopy];
    NSString *v = _options[ip.row][0];
    if ([chosen containsObject:v]) [chosen removeObject:v];
    else [chosen addObject:v];
    [PikoDefaults() setObject:chosen forKey:_key];
    [tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
}

@end

@implementation PikoSettingsViewController {
    NSArray<NSDictionary *> *_sections;
}

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _sections = PikoSettingsLayout();
        self.title = @"Piko";
    }
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];  // back from a multi-select screen
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _sections.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return PikoString(_sections[section][@"title"]);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [_sections[section][@"rows"] count];
}

- (NSDictionary *)rowAt:(NSIndexPath *)ip {
    return _sections[ip.section][@"rows"][ip.row];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *row = [self rowAt:ip];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = PikoString(row[@"title"]);
    cell.textLabel.numberOfLines = 0;
    NSString *desc = [row[@"desc"] length] ? PikoString(row[@"desc"]) : nil;
    NSString *key = row[@"key"];
    switch ([row[@"kind"] integerValue]) {
        case PikoRowSwitch: {
            UISwitch *sw = [UISwitch new];
            sw.on = [PikoDefaults() boolForKey:key];
            sw.accessibilityIdentifier = key;
            [sw addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            break;
        }
        case PikoRowText: {
            NSString *v = [PikoDefaults() stringForKey:key];
            if (v.length) desc = desc.length ? [NSString stringWithFormat:@"%@\n\n%@", desc, v] : v;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        case PikoRowMulti: {
            NSMutableArray *names = [NSMutableArray array];
            NSArray *chosen = PikoChosen(key);
            for (NSArray *o in row[@"options"])
                if ([chosen containsObject:o[0]]) [names addObject:PikoOptionLabel(o[1])];
            if (names.count) {
                NSString *v = [names componentsJoinedByString:@", "];
                desc = desc.length ? [NSString stringWithFormat:@"%@\n\n%@", desc, v] : v;
            }
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            break;
        }
        default:
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.detailTextLabel.text = desc;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    return cell;
}

- (void)toggled:(UISwitch *)sw {
    [PikoDefaults() setBool:sw.on forKey:sw.accessibilityIdentifier];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *row = [self rowAt:ip];
    NSString *key = row[@"key"];
    NSInteger kind = [row[@"kind"] integerValue];
    if (kind == PikoRowText) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:PikoString(row[@"title"])
                                                                   message:[row[@"desc"] length] ? PikoString(row[@"desc"]) : nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *f) {
            f.text = [PikoDefaults() stringForKey:key];
            f.clearButtonMode = UITextFieldViewModeWhileEditing;
        }];
        [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
        __weak UIAlertController *wa = a;
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
            [PikoDefaults() setObject:wa.textFields.firstObject.text ?: @"" forKey:key];
            [tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
        }]];
        [self presentViewController:a animated:YES completion:nil];
    } else if (kind == PikoRowMulti) {
        [self.navigationController pushViewController:[[PikoMultiSelectViewController alloc] initWithRow:row] animated:YES];
    } else if ([key isEqualToString:@"ads_show_hidden_posts_log"]) {
        [self showHiddenPostsLog];
    } else if ([key isEqualToString:@"export_pref"]) {
        [self exportSettingsFrom:[tableView cellForRowAtIndexPath:ip]];
    } else if ([key isEqualToString:@"import_pref"]) {
        UIDocumentPickerViewController *picker =
            [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeJSON, UTTypeText ] asCopy:YES];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    } else if ([key isEqualToString:@"reset_pref"]) {
        [self confirmReset];
    }
}

#pragma mark - Backup (Android's file: BackupPrefFragment / RestorePrefFragment)

- (void)say:(NSString *)message {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:message message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)exportSettingsFrom:(UIView *)source {
    NSData *json = PikoBackupExport([NSUserDefaults.standardUserDefaults persistentDomainForName:@"piko"] ?: @{});
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy_MM_dd_HH_mm_ss";
    NSURL *file = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
        URLByAppendingPathComponent:[NSString stringWithFormat:@"backup_%@.json", [f stringFromDate:NSDate.date]]];
    if (![json writeToURL:file atomically:YES]) {
        [self say:[NSString stringWithFormat:PikoString(@"piko_pref_export_failed"), @"Piko"]];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ file ] applicationActivities:nil];
    share.popoverPresentationController.sourceView = source ?: self.view;
    __weak typeof(self) weakSelf = self;
    share.completionWithItemsHandler = ^(__unused UIActivityType type, BOOL completed, __unused NSArray *items, NSError *error) {
        [NSFileManager.defaultManager removeItemAtURL:file error:nil];
        if (completed) [weakSelf say:PikoString(@"piko_pref_export_success")];
        else if (error) [weakSelf say:[NSString stringWithFormat:PikoString(@"piko_pref_export_failed"), @"Piko"]];
    };
    [self presentViewController:share animated:YES completion:nil];
}

- (void)documentPicker:(__unused UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) {
        [self say:PikoString(@"piko_pref_import_no_uri")];
        return;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSDictionary *values = PikoBackupParse([NSData dataWithContentsOfURL:url]);
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!values) {
        [self say:[NSString stringWithFormat:PikoString(@"piko_pref_import_failed"), @"Piko"]];
        return;
    }
    NSUserDefaults *d = PikoDefaults();
    [values enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, __unused BOOL *stop) { [d setObject:v forKey:k]; }];
    [self.tableView reloadData];
    [self say:PikoString(@"piko_pref_import_success")];
}

- (void)confirmReset {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:PikoString(@"piko_pref_reset_settings")
                                                               message:nil
                                                        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_dialog_delete_title")
                                          style:UIAlertActionStyleDestructive
                                        handler:^(__unused UIAlertAction *x) {
        // Back to the defaults (registered separately, so they stay); the core gets them at once.
        NSUserDefaults *d = PikoDefaults();
        for (NSString *k in [[NSUserDefaults.standardUserDefaults persistentDomainForName:@"piko"] allKeys]) [d removeObjectForKey:k];
        [weakSelf.tableView reloadData];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

/// HiddenPostsLog.showDialog: time, reason, @user, then the text.
- (void)showHiddenPostsLog {
    NSMutableArray *lines = [NSMutableArray array];
    for (NSArray<NSString *> *f in PikoHiddenLogEntries()) {
        NSString *head = [NSString stringWithFormat:@"%@  %@  @%@", f[0], f[1], f[2]];
        [lines addObject:f[3].length ? [NSString stringWithFormat:@"%@\n%@", head, f[3]] : head];
    }
    NSString *msg = lines.count ? [lines componentsJoinedByString:@"\n\n"] : PikoString(@"piko_pref_hidden_posts_log_empty");
    UIAlertController *a = [UIAlertController alertControllerWithTitle:PikoString(@"piko_pref_hidden_posts_log")
                                                               message:msg
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_pref_hidden_posts_log_clear")
                                          style:UIAlertActionStyleDestructive
                                        handler:^(__unused UIAlertAction *x) { PikoHiddenLogClear(); }]];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

@end
