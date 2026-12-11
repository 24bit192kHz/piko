#import "PikoCountryPickerViewController.h"
#import "PikoCountryList.h"
#import "PikoBridge.h"

@interface PikoCountryPickerViewController () <UISearchResultsUpdating>
@end

@implementation PikoCountryPickerViewController {
    NSDictionary *_row;
    NSArray<NSString *> *_titles;
    NSArray<NSArray *> *_sections;  // PikoCountry, or NSString for an entry that is neither a country nor a region
    NSSet *_chosen;
}

- (instancetype)initWithRow:(NSDictionary *)row {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _row = row;
        self.title = PikoString(row[@"title"]);
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    search.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.navigationItem.searchController = search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Edit text" style:UIBarButtonItemStylePlain
                                                                             target:self action:@selector(editText)];
    [self rebuild];
}

- (NSString *)value {
    return [PikoDefaults() stringForKey:_row[@"key"]] ?: @"";
}

/// The sections for the stored list and what is in the search bar.
- (void)rebuild {
    NSString *query = [self.navigationItem.searchController.searchBar.text
                       stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSArray *selection = PikoCountrySelection([self value]);
    NSMutableArray *titles = [NSMutableArray array], *sections = [NSMutableArray array];
    if (!query.length && selection.count) {
        [titles addObject:[NSString stringWithFormat:@"Selected (%lu)", (unsigned long)selection.count]];
        [sections addObject:selection];
    }
    NSArray *regions = PikoCountrySearch(PikoRegions(), query);
    if (regions.count) {
        [titles addObject:@"Regions"];
        [sections addObject:regions];
    }
    NSArray *countries = PikoCountrySearch(PikoCountries(), query);
    if (countries.count) {
        [titles addObject:@"Countries"];
        [sections addObject:countries];
    }
    if (!sections.count) {
        [titles addObject:@"No results"];
        [sections addObject:@[]];
    }
    _titles = titles;
    _sections = sections;
    _chosen = [NSSet setWithArray:selection];
    [self.tableView reloadData];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self rebuild];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _sections.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _titles[section];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return [_titles[section] isEqualToString:@"Regions"]
        ? @"For accounts that show only a region. A region does not include its countries." : nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _sections[section].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"country"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"country"];
    id item = _sections[ip.section][ip.row];
    if ([item isKindOfClass:PikoCountry.class]) {
        PikoCountry *c = item;
        cell.textLabel.text = c.flag ? [NSString stringWithFormat:@"%@ %@", c.flag, c.name] : c.name;
        cell.detailTextLabel.text = c.localName;
    } else {
        cell.textLabel.text = item;
        cell.detailTextLabel.text = @"Custom entry";
    }
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.accessoryType = [_chosen containsObject:item] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    id item = _sections[ip.section][ip.row];
    NSString *title = _titles[ip.section];
    BOOL inList = [title isEqualToString:@"Regions"] || [title isEqualToString:@"Countries"];
    CGFloat onScreen = [tableView rectForRowAtIndexPath:ip].origin.y - tableView.contentOffset.y;
    [PikoDefaults() setObject:PikoCountrySettingWith([self value], item, ![_chosen containsObject:item]) forKey:_row[@"key"]];
    [self rebuild];
    if (!inList) return;
    // The tapped row stays where it is while the "Selected" section above it grows or shrinks.
    NSUInteger section = [_titles indexOfObject:title];
    NSUInteger row = section == NSNotFound ? NSNotFound : [_sections[section] indexOfObjectIdenticalTo:item];
    if (row == NSNotFound) return;
    NSIndexPath *now = [NSIndexPath indexPathForRow:row inSection:section];
    // Twice: heights above are estimates until the rows around the target have been laid out.
    for (int pass = 0; pass < 2; pass++) {
        [tableView layoutIfNeeded];
        CGFloat y = [tableView rectForRowAtIndexPath:now].origin.y - onScreen;
        tableView.contentOffset = CGPointMake(tableView.contentOffset.x, MAX(y, -tableView.adjustedContentInset.top));
    }
}

/// The list as text, for pasting one.
- (void)editText {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:self.title
                                                               message:[_row[@"desc"] length] ? PikoString(_row[@"desc"]) : nil
                                                        preferredStyle:UIAlertControllerStyleAlert];
    NSString *value = [self value];
    [a addTextFieldWithConfigurationHandler:^(UITextField *f) {
        f.text = value;
        f.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *wa = a;
    __weak typeof(self) weakSelf = self;
    NSString *key = _row[@"key"];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) {
        [PikoDefaults() setObject:wa.textFields.firstObject.text ?: @"" forKey:key];
        [weakSelf rebuild];
    }]];
    // While searching, the search controller is what is on top.
    [self.presentedViewController ?: self presentViewController:a animated:YES completion:nil];
}

@end
