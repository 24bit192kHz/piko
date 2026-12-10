// Advanced search (ADVANCED_SEARCH), as on Android (patches/AdvancedSearch.java): the search tab's
// empty Explore page (trends hidden: X's "Nothing to see here — yet.") shows X's web "Advanced
// search" as a native form under the search box. The shared core builds the same query the web
// form writes (core/src/search.rs), and X's own search results open for it.
#import <UIKit/UIKit.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import "piko_core.h"
#import <objc/runtime.h>

static NSArray<NSString *> *PASLanguages(void) {
    return @[@"", @"ar", @"en", @"fr", @"es", @"de", @"it", @"pt", @"ru", @"tr", @"fa", @"ur", @"hi",
             @"id", @"ms", @"ja", @"ko", @"zh", @"nl", @"pl", @"sv", @"uk", @"he", @"th", @"vi"];
}

static UIColor *PASAccent(void) {
    return [UIColor colorWithRed:0x1D / 255.0 green:0x9B / 255.0 blue:0xF0 / 255.0 alpha:1];
}

typedef NS_ENUM(NSInteger, PASKind) { PASText, PASNumber, PASLanguage, PASSegments, PASDate };

@interface PikoAdvancedSearchViewController : UIViewController <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>
@end

@implementation PikoAdvancedSearchViewController {
    UITableView *_table;
    NSArray<NSDictionary *> *_sections;
    NSMutableDictionary<NSString *, id> *_values;
}

- (instancetype)init {
    if ((self = [super init])) {
        _values = [NSMutableDictionary dictionary];
        NSDictionary *(^row)(NSString *, NSString *, PASKind, NSString *) = ^(NSString *key, NSString *label, PASKind kind, NSString *hint) {
            return @{@"key": key, @"label": PikoString(label), @"kind": @(kind), @"hint": hint ?: @""};
        };
        _sections = @[
            @{@"title": PikoString(@"piko_as_words"), @"rows": @[
                row(@"all", @"piko_as_all", PASText, @"what's happening"),
                row(@"exact", @"piko_as_exact", PASText, @"happy hour"),
                row(@"any", @"piko_as_any", PASText, @"cats dogs"),
                row(@"none", @"piko_as_none", PASText, @"cats dogs"),
                row(@"hashtags", @"piko_as_hashtags", PASText, @"#ThrowbackThursday"),
                row(@"lang", @"piko_as_language", PASLanguage, nil)]},
            @{@"title": PikoString(@"piko_as_accounts"), @"rows": @[
                row(@"from", @"piko_as_from", PASText, @"@username"),
                row(@"to", @"piko_as_to", PASText, @"@username"),
                row(@"mentioning", @"piko_as_mentioning", PASText, @"@one @another")]},
            @{@"title": PikoString(@"piko_as_filters"), @"rows": @[
                row(@"replies", @"piko_as_replies", PASSegments, @"piko_as_only_replies"),
                row(@"links", @"piko_as_links", PASSegments, @"piko_as_only_links")]},
            @{@"title": PikoString(@"piko_as_engagement"), @"rows": @[
                row(@"minReplies", @"piko_as_min_replies", PASNumber, @"0"),
                row(@"minLikes", @"piko_as_min_likes", PASNumber, @"0"),
                row(@"minReposts", @"piko_as_min_reposts", PASNumber, @"0")]},
            @{@"title": PikoString(@"piko_as_dates"), @"rows": @[
                row(@"since", @"piko_as_from_date", PASDate, nil),
                row(@"until", @"piko_as_to_date", PASDate, nil)]},
        ];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    // Title and Search stay at the top while the form scrolls, as on Android.
    UIView *header = [UIView new];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *title = [UILabel new];
    title.text = PikoString(@"piko_as_title");
    title.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    UIButton *search = [UIButton buttonWithType:UIButtonTypeSystem];
    [search setTitle:PikoString(@"piko_as_search") forState:UIControlStateNormal];
    search.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    [search setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    search.backgroundColor = PASAccent();
    search.layer.cornerRadius = 18;
    search.contentEdgeInsets = UIEdgeInsetsMake(0, 20, 0, 20);
    search.translatesAutoresizingMaskIntoConstraints = NO;
    search.accessibilityIdentifier = @"piko.advancedSearch.search";
    [search addTarget:self action:@selector(runSearch) forControlEvents:UIControlEventTouchUpInside];
    UIView *rule = [UIView new];
    rule.backgroundColor = UIColor.separatorColor;
    rule.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:title];
    [header addSubview:search];
    [header addSubview:rule];

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    _table.dataSource = self;
    _table.delegate = self;
    _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    // Room at the end for the compose button and the bottom tabs (the page reaches under them).
    _table.contentInset = UIEdgeInsetsMake(0, 0, 160, 0);
    [self.view addSubview:_table];
    [self.view addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [title.leadingAnchor constraintEqualToAnchor:header.layoutMarginsGuide.leadingAnchor],
        [title.centerYAnchor constraintEqualToAnchor:search.centerYAnchor],
        [search.trailingAnchor constraintEqualToAnchor:header.layoutMarginsGuide.trailingAnchor],
        [search.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [search.heightAnchor constraintEqualToConstant:36],
        [rule.topAnchor constraintEqualToAnchor:search.bottomAnchor constant:8],
        [rule.leadingAnchor constraintEqualToAnchor:header.leadingAnchor],
        [rule.trailingAnchor constraintEqualToAnchor:header.trailingAnchor],
        [rule.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],
        [rule.bottomAnchor constraintEqualToAnchor:header.bottomAnchor],
        [_table.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_table.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (NSDictionary *)rowAt:(NSIndexPath *)ip {
    return _sections[ip.section][@"rows"][ip.row];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [_sections[section][@"rows"] count];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return _sections[section][@"title"];
}

- (NSString *)languageName:(NSString *)code {
    if (!code.length) return PikoString(@"piko_as_any_language");
    return [NSLocale.currentLocale localizedStringForLanguageCode:code] ?: code;
}

- (NSString *)dateText:(NSDate *)date {
    if (!date) return PikoString(@"piko_as_any_date");
    return [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterNoStyle];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *row = [self rowAt:ip];
    NSString *key = row[@"key"];
    PASKind kind = [row[@"kind"] integerValue];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (kind == PASText || kind == PASNumber) {
        // The label stays above its input while typing, as on Android.
        UILabel *label = [UILabel new];
        label.text = row[@"label"];
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        label.textColor = UIColor.secondaryLabelColor;
        UITextField *field = [UITextField new];
        field.placeholder = row[@"hint"];
        field.text = _values[key];
        field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeySearch;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        if (kind == PASNumber) field.keyboardType = UIKeyboardTypeNumberPad;
        field.accessibilityIdentifier = key;
        field.delegate = self;
        [field addTarget:self action:@selector(edited:) forControlEvents:UIControlEventEditingChanged];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, field]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 4;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:m.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:m.bottomAnchor],
            [field.heightAnchor constraintGreaterThanOrEqualToConstant:30],
        ]];
    } else if (kind == PASSegments) {
        UILabel *label = [UILabel new];
        label.text = row[@"label"];
        label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        label.textColor = UIColor.secondaryLabelColor;
        // Include / Exclude / Only, one control (the web form's two checkboxes).
        UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[
            PikoString(@"piko_as_include"), PikoString(@"piko_as_exclude"), PikoString(row[@"hint"])]];
        seg.selectedSegmentIndex = [_values[key] integerValue];
        seg.accessibilityIdentifier = key;
        [seg addTarget:self action:@selector(segmented:) forControlEvents:UIControlEventValueChanged];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[label, seg]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:m.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:m.trailingAnchor],
            [stack.topAnchor constraintEqualToAnchor:m.topAnchor],
            [stack.bottomAnchor constraintEqualToAnchor:m.bottomAnchor],
        ]];
    } else if (kind == PASLanguage) {
        cell.textLabel.text = row[@"label"];
        UIButton *pick = [UIButton buttonWithType:UIButtonTypeSystem];
        [pick setTitle:[self languageName:_values[key] ?: @""] forState:UIControlStateNormal];
        NSMutableArray *actions = [NSMutableArray array];
        __weak typeof(self) weakSelf = self;
        for (NSString *code in PASLanguages()) {
            UIAction *a = [UIAction actionWithTitle:[self languageName:code] image:nil identifier:nil
                                            handler:^(__unused UIAction *x) {
                typeof(self) s = weakSelf;
                if (!s) return;
                s->_values[key] = code;
                [s->_table reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
            }];
            if ([code isEqualToString:_values[key] ?: @""]) a.state = UIMenuElementStateOn;
            [actions addObject:a];
        }
        pick.menu = [UIMenu menuWithChildren:actions];
        pick.showsMenuAsPrimaryAction = YES;
        pick.accessibilityIdentifier = key;
        [pick sizeToFit];
        cell.accessoryView = pick;
    } else if (kind == PASDate) {
        cell.textLabel.text = row[@"label"];
        NSDate *date = _values[key];
        if (date) {
            // A chosen date: the compact picker (never after today) and a button back to "Any date".
            UIDatePicker *picker = [UIDatePicker new];
            picker.datePickerMode = UIDatePickerModeDate;
            if (@available(iOS 14.0, *)) picker.preferredDatePickerStyle = UIDatePickerStyleCompact;
            picker.maximumDate = NSDate.date;
            picker.date = date;
            picker.accessibilityIdentifier = key;
            [picker addTarget:self action:@selector(dated:) forControlEvents:UIControlEventValueChanged];
            UIButton *clear = [UIButton buttonWithType:UIButtonTypeClose];
            clear.accessibilityIdentifier = key;
            [clear addTarget:self action:@selector(clearDate:) forControlEvents:UIControlEventTouchUpInside];
            UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[picker, clear]];
            stack.spacing = 8;
            stack.alignment = UIStackViewAlignmentCenter;
            [stack layoutIfNeeded];
            stack.frame = (CGRect){CGPointZero, [stack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize]};
            cell.accessoryView = stack;
        } else {
            cell.detailTextLabel.text = [self dateText:nil];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tableView deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *row = [self rowAt:ip];
    if ([row[@"kind"] integerValue] == PASDate && !_values[row[@"key"]]) {
        _values[row[@"key"]] = NSDate.date;
        [tableView reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

- (void)edited:(UITextField *)field {
    _values[field.accessibilityIdentifier] = field.text ?: @"";
}

- (void)segmented:(UISegmentedControl *)seg {
    _values[seg.accessibilityIdentifier] = @(seg.selectedSegmentIndex);
}

- (void)dated:(UIDatePicker *)picker {
    _values[picker.accessibilityIdentifier] = picker.date;
}

- (void)clearDate:(UIButton *)button {
    [_values removeObjectForKey:button.accessibilityIdentifier];
    [_table reloadData];
}

/// The keyboard's search key searches too, from any field (like Enter on the web form).
- (BOOL)textFieldShouldReturn:(UITextField *)field {
    [self runSearch];
    return NO;
}

- (void)runSearch {
    [self.view endEditing:YES];
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    NSDateFormatter *iso = [NSDateFormatter new];
    iso.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    iso.dateFormat = @"yyyy-MM-dd";
    [_values enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
        fields[k] = [v isKindOfClass:NSDate.class] ? [iso stringFromDate:v] : v;
    }];
    NSData *json = [NSJSONSerialization dataWithJSONObject:fields options:0 error:nil];
    char *q = piko_advanced_search_query([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
    NSString *query = q ? [NSString stringWithUTF8String:q] : @"";
    if (q) piko_free_string(q);
    PikoMenuLog([@"advanced search: " stringByAppendingString:query]);
    if (!query.length) {
        PikoToast(PikoString(@"piko_as_empty"));
        return;
    }
    NSURLComponents *url = [NSURLComponents componentsWithString:@"twitter://search"];
    url.queryItems = @[[NSURLQueryItem queryItemWithName:@"query" value:query]];
    [UIApplication.sharedApplication openURL:url.URL options:@{} completionHandler:nil];
}

@end

// MARK: - On the search tab's empty Explore page

@interface TFNEmptyStateView : UIView
@end

static const void *kPASForm = &kPASForm;

static UILabel *PASTitleLabel(UIView *v) {
    for (UIView *s in v.subviews) {
        if ([s isKindOfClass:UILabel.class]) return (UILabel *)s;
        UILabel *l = PASTitleLabel(s);
        if (l) return l;
    }
    return nil;
}

/// The page (T1URTViewController) holding the empty state, when it is a page of the search tab
/// (GuideContainerViewController), or nil.
static UIViewController *PASSearchPage(UIView *view) {
    UIViewController *page = nil;
    for (UIResponder *r = view.nextResponder; r; r = r.nextResponder) {
        if (![r isKindOfClass:UIViewController.class]) continue;
        if (!page) page = (UIViewController *)r;
        if ([NSStringFromClass(r.class) hasSuffix:@"GuideContainerViewController"]) return page;
    }
    return nil;
}

/// The table the empty state sits in (its first scroll view ancestor).
static UIScrollView *PASScroll(UIView *v) {
    for (UIView *sup = v.superview; sup; sup = sup.superview)
        if ([sup isKindOfClass:UIScrollView.class]) return (UIScrollView *)sup;
    return nil;
}

static void PASUpdate(UIView *empty) {
    UIViewController *page = PASSearchPage(empty);
    if (!page) return;
    PikoAdvancedSearchViewController *form = objc_getAssociatedObject(page, kPASForm);
    NSString *generic = PikoXText(@"XServiceLibraries.framework/TwitterSharedStrings_TwitterSharedStrings", @"NO_INTERACTIONS_GENERIC_TEXT");
    NSString *title = PASTitleLabel(empty).text;
    BOOL show = empty.window && !empty.hidden && [PikoDefaults() boolForKey:@"advanced_search"]
                && generic.length && [title isEqualToString:generic];
    if (show && !form) {
        form = [PikoAdvancedSearchViewController new];
        objc_setAssociatedObject(page, kPASForm, form, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [page addChildViewController:form];
        [page.view addSubview:form.view];
        [form didMoveToParentViewController:page];
    }
    if (form) {
        // X's search bar lies over the page (its content starts below the scroll view's top inset).
        UIScrollView *scroll = PASScroll(empty);
        UIView *host = page.view;
        CGFloat top = scroll ? [scroll convertPoint:CGPointMake(0, scroll.contentOffset.y + scroll.adjustedContentInset.top) toView:host].y
                             : CGRectGetMinY(host.bounds);
        CGRect frame = CGRectMake(CGRectGetMinX(host.bounds), top, CGRectGetWidth(host.bounds), CGRectGetMaxY(host.bounds) - top);
        if (!CGRectEqualToRect(form.view.frame, frame)) form.view.frame = frame;
        [host bringSubviewToFront:form.view];
        form.view.hidden = !show;
        objc_setAssociatedObject(empty, kPASForm, form, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%hook TFNEmptyStateView
- (void)layoutSubviews {
    %orig;
    PASUpdate(self);
}
- (void)didMoveToWindow {
    %orig;
    // Gone from the screen (the page got content): the form goes with it.
    if (!self.window) {
        UIViewController *form = objc_getAssociatedObject(self, kPASForm);
        form.view.hidden = YES;
    } else {
        PASUpdate(self);
    }
}
%end
