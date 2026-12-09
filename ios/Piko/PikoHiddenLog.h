// The hidden-posts log: the Android app's format and limits (HiddenPostsLog.java),
// in the same setting ("ads_hidden_posts_log").
#pragma once
#import <Foundation/Foundation.h>

FOUNDATION_EXPORT void PikoHiddenLogRecord(NSString *reason, NSString *username, NSString *text);
/// The entries, newest first: @[@[time, reason, username, text], ...].
FOUNDATION_EXPORT NSArray<NSArray<NSString *> *> *PikoHiddenLogEntries(void);
FOUNDATION_EXPORT void PikoHiddenLogClear(void);
