// The countries and regions the blocked-countries picker offers, and the setting it edits: the same
// comma-separated string Android and the core read (core/src/countries.rs, Countries::parse_list).
#pragma once
#import <Foundation/Foundation.h>

@interface PikoCountry : NSObject
/// The English name, as stored in the setting.
@property (nonatomic, readonly) NSString *name;
/// The flag emoji; nil for a region.
@property (nonatomic, readonly) NSString *flag;
/// The name in the device's language, when it differs from the English one.
@property (nonatomic, readonly) NSString *localName;
@end

/// The regions X shows for accounts that hide their country.
FOUNDATION_EXPORT NSArray<PikoCountry *> *PikoRegions(void);
/// Every country the core knows a flag for, sorted by name.
FOUNDATION_EXPORT NSArray<PikoCountry *> *PikoCountries(void);
/// The entries of `list` matching a name (English or the device's language), ISO code or flag,
/// best matches first. An empty query gives the whole list.
FOUNDATION_EXPORT NSArray<PikoCountry *> *PikoCountrySearch(NSArray<PikoCountry *> *list, NSString *query);

/// What a setting holds, in its order: a PikoCountry for a country or region (once, however many of its
/// spellings are there), the text itself (NSString) for anything else.
FOUNDATION_EXPORT NSArray *PikoCountrySelection(NSString *setting);
/// The setting with an item of the selection (PikoCountry or NSString) added or removed. All other
/// entries stay as they are, in their order.
FOUNDATION_EXPORT NSString *PikoCountrySettingWith(NSString *setting, id item, BOOL on);
