#import "PikoBackup.h"

static BOOL IsBool(id v) {
    return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID();
}

static BOOL IsStringList(id v) {
    if (![v isKindOfClass:NSArray.class]) return NO;
    for (id s in v) {
        if (![s isKindOfClass:NSString.class]) return NO;
    }
    return YES;
}

NSData *PikoBackupExport(NSDictionary<NSString *, id> *settings) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    [settings enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, __unused BOOL *stop) {
        // Android leaves these out of a backup (Utils.getAll(true)).
        if ([k isEqualToString:@"last_changelog"] || [k hasPrefix:@"misc_feature_flags"]) return;
        if (IsBool(v) || [v isKindOfClass:NSString.class] || IsStringList(v)) out[k] = v;
    }];
    return [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingSortedKeys error:nil];
}

NSDictionary<NSString *, id> *PikoBackupParse(NSData *json) {
    if (!json.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    if (![obj isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    [(NSDictionary *)obj enumerateKeysAndObjectsUsingBlock:^(id k, id v, __unused BOOL *stop) {
        if (![k isKindOfClass:NSString.class]) return;
        if (IsBool(v) || [v isKindOfClass:NSString.class]) out[k] = v;
        else if (IsStringList(v) && [v count]) out[k] = v;
    }];
    return out;
}
