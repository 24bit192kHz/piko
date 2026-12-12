// Piko's settings on iOS: the Android settings screens' categories, sections, rows, order
// and strings (generated: PikoSettingsRoot, PikoSettingsLayout), limited to what iOS does.
#pragma once
#import <UIKit/UIKit.h>

/// Android's settings root: one row per category, a search over every row. NeoFreeBird's settings (the engine
/// under Piko on iOS) are part of it: at the Android row that does the same, else in the category they belong to.
@interface PikoSettingsViewController : UITableViewController
- (instancetype)init;
/// One category's screen (an entry of PikoSettingsRoot()).
- (instancetype)initWithCategory:(NSDictionary *)category;
@end
