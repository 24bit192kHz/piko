#import "PikoHiddenLog.h"
#import "PikoBridge.h"

static const NSUInteger kMaxEntries = 10, kMaxText = 120;
static NSString *const kKey = @"ads_hidden_posts_log";
static NSString *const kFieldSep = @"\x1f", *const kEntrySep = @"\x1e";
static NSString *lastKey;

static NSMutableArray<NSString *> *Load(void) {
    NSString *raw = [PikoDefaults() stringForKey:kKey];
    return raw.length ? [[raw componentsSeparatedByString:kEntrySep] mutableCopy] : [NSMutableArray array];
}

void PikoHiddenLogRecord(NSString *reason, NSString *username, NSString *text) {
    @synchronized (kKey) {
        // The same post comes again with every refresh: not twice in a row.
        NSString *key = [NSString stringWithFormat:@"%@%@%@", reason, username, text];
        if ([key isEqualToString:lastKey]) return;
        lastKey = key;
        NSString *t = [[text ?: @"" stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (t.length > kMaxText) t = [[t substringToIndex:kMaxText] stringByAppendingString:@"…"];
        NSDateFormatter *f = [NSDateFormatter new];
        f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        f.dateFormat = @"HH:mm";
        NSString *entry = [@[[f stringFromDate:NSDate.date], reason ?: @"", username ?: @"?", t] componentsJoinedByString:kFieldSep];
        NSMutableArray *list = Load();
        [list removeObject:entry];
        [list insertObject:entry atIndex:0];
        while (list.count > kMaxEntries) [list removeLastObject];
        [PikoDefaults() setObject:[list componentsJoinedByString:kEntrySep] forKey:kKey];
    }
}

NSArray<NSArray<NSString *> *> *PikoHiddenLogEntries(void) {
    NSMutableArray *out = [NSMutableArray array];
    @synchronized (kKey) {
        for (NSString *e in Load()) {
            NSArray *f = [e componentsSeparatedByString:kFieldSep];
            if (f.count >= 4) [out addObject:f];
        }
    }
    return out;
}

void PikoHiddenLogClear(void) {
    @synchronized (kKey) {
        [PikoDefaults() setObject:@"" forKey:kKey];
    }
}
