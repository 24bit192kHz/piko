#import "PikoSettingsViewController.h"
#import "PikoBridge.h"
#import "PikoHiddenLog.h"
#import "PikoSettings.gen.h"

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
    } else if ([key isEqualToString:@"ads_show_hidden_posts_log"]) {
        [self showHiddenPostsLog];
    }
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
