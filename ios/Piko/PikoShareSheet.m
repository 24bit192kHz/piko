// Android's share menu (nativeFeatures/shareMenu/BottomSheetHelper): a bottom sheet with a drag handle, a bold title
// and one row per action (a 24 pt icon in the secondary text colour, 16 pt gap, the label), 56 pt high, rows
// 20 pt from the edges, X's background. A tap closes the sheet, then runs the action.
#import <UIKit/UIKit.h>
#import "PikoMenu.h"

@interface PikoShareSheetRow : UIControl
@property (nonatomic, copy) void (^action)(void);
@end

@implementation PikoShareSheetRow
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.backgroundColor = highlighted ? [UIColor.labelColor colorWithAlphaComponent:0.08] : UIColor.clearColor;
}
@end

@interface PikoShareSheetController : UIViewController
@property (nonatomic, copy) NSString *sheetTitle;
@property (nonatomic, copy) NSArray<NSDictionary *> *rows;
@property (nonatomic, strong) UIColor *background;
@property (nonatomic, copy) void (^onDismiss)(void);
@end

@implementation PikoShareSheetController {
    UIStackView *_stack;
}

static const CGFloat kRowHeight = 56, kRowPadding = 20, kIconSize = 24, kIconGap = 16, kTitlePadding = 12;

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = self.background ?: UIColor.systemBackgroundColor;
    _stack = [UIStackView new];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = NO;
    [self.view addSubview:scroll];
    [scroll addSubview:_stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:20],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [_stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [_stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor],
        [_stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor],
    ]];
    if (self.sheetTitle.length) {
        UILabel *title = [UILabel new];
        title.text = self.sheetTitle;
        title.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
        title.textColor = UIColor.labelColor;
        UIView *wrap = [UIView new];
        title.translatesAutoresizingMaskIntoConstraints = NO;
        [wrap addSubview:title];
        [NSLayoutConstraint activateConstraints:@[
            [title.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:kRowPadding],
            [title.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-kRowPadding],
            [title.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:kTitlePadding],
            [title.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-kTitlePadding],
        ]];
        [_stack addArrangedSubview:wrap];
    }
    for (NSDictionary *r in self.rows) [_stack addArrangedSubview:[self rowFor:r]];
}

- (UIView *)rowFor:(NSDictionary *)r {
    PikoShareSheetRow *row = [PikoShareSheetRow new];
    row.action = r[@"action"];
    row.accessibilityLabel = r[@"title"];
    row.isAccessibilityElement = YES;
    row.accessibilityTraits = UIAccessibilityTraitButton;
    [row.heightAnchor constraintEqualToConstant:kRowHeight].active = YES;
    UIImageView *icon = [[UIImageView alloc] initWithImage:[r[@"image"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
    icon.tintColor = UIColor.secondaryLabelColor;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [UILabel new];
    label.text = r[@"title"];
    label.font = [UIFont systemFontOfSize:17];
    label.textColor = UIColor.labelColor;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:icon];
    [row addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:kRowPadding],
        [icon.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:kIconSize],
        [icon.heightAnchor constraintEqualToConstant:kIconSize],
        [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconGap],
        [label.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-kRowPadding],
        [label.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
    ]];
    [row addTarget:self action:@selector(tapped:) forControlEvents:UIControlEventTouchUpInside];
    return row;
}

- (void)tapped:(PikoShareSheetRow *)row {
    void (^action)(void) = row.action;
    [self dismissViewControllerAnimated:YES completion:^{
        if (action) action();
    }];
}

- (CGFloat)contentHeight {
    CGFloat h = 20 + kRowHeight * self.rows.count;
    if (self.sheetTitle.length) h += 2 * kTitlePadding + 26;
    return h;
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed && self.onDismiss) self.onDismiss();
}
@end

UIViewController *PikoShareSheetMake(NSString *title, NSArray<NSDictionary *> *rows, UIColor *background, void (^onDismiss)(void)) {
    PikoShareSheetController *vc = [PikoShareSheetController new];
    vc.sheetTitle = title;
    vc.rows = rows;
    vc.background = background;
    vc.onDismiss = onDismiss;
    vc.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet = vc.sheetPresentationController;
    if (sheet) {
        sheet.prefersGrabberVisible = YES;
        sheet.preferredCornerRadius = 16;
        CGFloat h = [vc contentHeight];
        if (@available(iOS 16.0, *)) {
            UISheetPresentationControllerDetent *fit = [UISheetPresentationControllerDetent customDetentWithIdentifier:@"piko.fit"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return MIN(h, ctx.maximumDetentValue); }];
            sheet.detents = @[ fit ];
        } else {
            sheet.detents = h > 420 ? @[ UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent ]
                                    : @[ UISheetPresentationControllerDetent.mediumDetent ];
        }
    }
    return vc;
}
