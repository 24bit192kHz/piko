// "Piko" and "NeoFreeBird" at the top of X's own settings, as Piko for Android puts its entry there. X 12.50's
// settings root is the Swift XSettings.SettingsListViewController (a UITableView of XDesignSystem.ListRow cells with a
// Swift data source), which NeoFreeBird's hooks on T1SettingsViewController no longer reach. The two rows are the
// table's header view, drawn like X's rows (font, colour and chevron taken from one of them).
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "PikoSettingsViewController.h"

void MSHookMessageEx(Class cls, SEL sel, IMP imp, IMP *result);

static const CGFloat kRowHeight = 56;
static const void *kHeaderKey = &kHeaderKey;

@interface PikoSettingsEntryRow : UIControl
@property(nonatomic, copy) void (^action)(void);
@end

@implementation PikoSettingsEntryRow
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.backgroundColor = highlighted ? [UIColor.labelColor colorWithAlphaComponent:0.08] : UIColor.clearColor;
}
- (void)tapped {
    if (self.action) self.action();
}
@end

static UIView *PSEFind(UIView *v, BOOL (^match)(UIView *)) {
    if (match(v)) return v;
    for (UIView *s in v.subviews) {
        UIView *f = PSEFind(s, match);
        if (f) return f;
    }
    return nil;
}

static Class PSEListClass(void) {
    return objc_getClass("XSettings.SettingsListViewController") ?: objc_getClass("_TtC9XSettings26SettingsListViewController");
}

static BOOL PSEIsRoot(UIViewController *vc) {
    Class list = PSEListClass();
    for (UIViewController *c in vc.navigationController.viewControllers) {
        if ([c isKindOfClass:list]) return c == vc;
    }
    return NO;
}

static UIImage *PSEIcon(NSString *name, UIColor *color) {
    SEL sel = NSSelectorFromString(@"tfn_vectorImageNamed:fitsSize:fillColor:");
    if (![UIImage respondsToSelector:sel]) return nil;
    return ((UIImage * (*)(id, SEL, NSString *, CGSize, UIColor *)) objc_msgSend)(UIImage.class, sel, name, CGSizeMake(24, 24), color);
}

static id PSEAccount(void) {
    Class host = objc_getClass("T1HostViewController");
    if (![host respondsToSelector:NSSelectorFromString(@"sharedHostViewController")]) return nil;
    id h = ((id (*)(id, SEL))objc_msgSend)(host, NSSelectorFromString(@"sharedHostViewController"));
    return [h respondsToSelector:NSSelectorFromString(@"currentAccount")]
        ? ((id (*)(id, SEL))objc_msgSend)(h, NSSelectorFromString(@"currentAccount")) : nil;
}

static void PSEPush(UIViewController *from, UIViewController *vc) {
    if (!vc) return;
    if (from.navigationController) [from.navigationController pushViewController:vc animated:YES];
    else [from presentViewController:[[UINavigationController alloc] initWithRootViewController:vc] animated:YES completion:nil];
}

static PikoSettingsEntryRow *PSERow(NSString *title, UIImage *icon, UILabel *model, UIImage *chevron, UIColor *chevronTint) {
    PikoSettingsEntryRow *row = [PikoSettingsEntryRow new];
    row.accessibilityLabel = title;
    row.accessibilityTraits = UIAccessibilityTraitButton;
    row.isAccessibilityElement = YES;
    [row addTarget:row action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    UIImageView *iv = [[UIImageView alloc] initWithImage:icon];
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.tintColor = model.textColor;
    UILabel *label = [UILabel new];
    label.text = title;
    label.font = model.font;
    label.textColor = model.textColor;
    label.adjustsFontForContentSizeCategory = YES;
    UIImageView *chev = [[UIImageView alloc] initWithImage:chevron];
    chev.tintColor = chevronTint;
    chev.contentMode = UIViewContentModeScaleAspectFit;
    for (UIView *v in @[ iv, label, chev ]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:v];
    }
    [NSLayoutConstraint activateConstraints:@[
        [iv.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:24],
        [iv.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [iv.widthAnchor constraintEqualToConstant:24], [iv.heightAnchor constraintEqualToConstant:24],
        [label.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:64],
        [label.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:chev.leadingAnchor constant:-8],
        [chev.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-26],
        [chev.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [chev.widthAnchor constraintEqualToConstant:20], [chev.heightAnchor constraintEqualToConstant:20],
    ]];
    return row;
}

static void PSEInstall(UIViewController *vc) {
    if (!PSEIsRoot(vc)) return;
    UITableView *table = (UITableView *)PSEFind(vc.view, ^BOOL(UIView *v) { return [v isKindOfClass:UITableView.class]; });
    if (!table) return;
    UIView *existing = objc_getAssociatedObject(table, kHeaderKey);
    if (existing && table.tableHeaderView == existing) {
        if (fabs(existing.frame.size.width - table.bounds.size.width) > 0.5) {
            existing.frame = CGRectMake(0, 0, table.bounds.size.width, existing.frame.size.height);
            table.tableHeaderView = existing;
        }
        return;
    }
    if (table.tableHeaderView && !existing) return;  // X put its own header there: leave it
    // X's rows arrive after the first layout: wait for one to copy its look from.
    Class rowClass = objc_getClass("XDesignSystem.ListRow");
    UIView *xrow = nil;
    for (UITableViewCell *c in table.visibleCells) {
        if (!rowClass || [c isKindOfClass:rowClass]) { xrow = c; break; }
    }
    if (!xrow) return;
    UILabel *model = (UILabel *)PSEFind(xrow, ^BOOL(UIView *v) {
        return [v isKindOfClass:UILabel.class] && !v.hidden && ((UILabel *)v).text.length;
    });
    if (!model) return;
    UIView *glyph = PSEFind(xrow, ^BOOL(UIView *v) { return [NSStringFromClass(v.class) containsString:@"ListAccessoryGlyphView"]; });
    UIImageView *chevView = (UIImageView *)PSEFind(glyph ?: xrow, ^BOOL(UIView *v) {
        return glyph && [v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image;
    });
    UIImage *chevron = chevView.image ?: [UIImage systemImageNamed:@"chevron.right"];
    UIColor *chevronTint = chevView.tintColor ?: UIColor.secondaryLabelColor;

    __weak UIViewController *weakVC = vc;
    PikoSettingsEntryRow *piko = PSERow(@"Piko", PSEIcon(@"settings_stroke", model.textColor) ?: [UIImage systemImageNamed:@"gearshape"],
                                        model, chevron, chevronTint);
    piko.action = ^{ PSEPush(weakVC, [PikoSettingsViewController new]); };
    NSMutableArray<PikoSettingsEntryRow *> *rows = [NSMutableArray arrayWithObject:piko];
    Class bht = objc_getClass("BHTManager");
    SEL make = NSSelectorFromString(@"BHTSettingsWithAccount:");
    if ([bht respondsToSelector:make]) {
        PikoSettingsEntryRow *nfb = PSERow(@"NeoFreeBird", PSEIcon(@"twitter", model.textColor) ?: [UIImage systemImageNamed:@"bird"],
                                           model, chevron, chevronTint);
        nfb.action = ^{ PSEPush(weakVC, ((UIViewController * (*)(id, SEL, id)) objc_msgSend)(bht, make, PSEAccount())); };
        [rows addObject:nfb];
    }
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, table.bounds.size.width, kRowHeight * rows.count)];
    [rows enumerateObjectsUsingBlock:^(PikoSettingsEntryRow *row, NSUInteger i, BOOL *stop) {
        row.frame = CGRectMake(0, kRowHeight * i, header.bounds.size.width, kRowHeight);
        row.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [header addSubview:row];
    }];
    objc_setAssociatedObject(table, kHeaderKey, header, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    table.tableHeaderView = header;
}

static void (*PSEOrigLayout)(UIViewController *, SEL);
static void PSELayout(UIViewController *self, SEL _cmd) {
    PSEOrigLayout(self, _cmd);
    PSEInstall(self);
}

__attribute__((constructor)) static void PikoSettingsEntryInit(void) {
    Class list = PSEListClass();
    if (list) MSHookMessageEx(list, @selector(viewDidLayoutSubviews), (IMP)PSELayout, (IMP *)&PSEOrigLayout);
}
