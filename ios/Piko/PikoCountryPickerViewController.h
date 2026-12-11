// "Blocked countries" as a searchable list of regions and countries with checkmarks, in place of typing
// the comma-separated list ("Edit text" still does that).
#pragma once
#import <UIKit/UIKit.h>

@interface PikoCountryPickerViewController : UITableViewController
/// The settings row (PikoSettingsLayout) whose value is the comma-separated list.
- (instancetype)initWithRow:(NSDictionary *)row;
@end
