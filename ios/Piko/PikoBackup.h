#import <Foundation/Foundation.h>

/// Android's settings backup (Utils.getAll / setAll): one flat JSON object of
/// pref key → boolean, string or array of strings. The same file moves settings
/// between the two apps; keys the other app does not use are kept as they are.
FOUNDATION_EXPORT NSData *PikoBackupExport(NSDictionary<NSString *, id> *settings);
/// The values to store, or nil when the file is not such an object. Like setAll,
/// numbers and empty arrays are skipped.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *PikoBackupParse(NSData *json);
