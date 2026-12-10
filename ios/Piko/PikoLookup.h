// Country lookups on iOS: the shared cache (x-posed-cache), with the Android
// app's batching, rate limits and backoff (CountryLookup.java). X's own answers
// arrive with the responses X already gets (the core reports them as "learned").
#pragma once
#import <Foundation/Foundation.h>

/// A handle whose country the core does not know yet.
FOUNDATION_EXPORT void PikoLookupRequest(NSString *handle);

/// Shares X's answer with the cache (once a day per account, unless it changed).
FOUNDATION_EXPORT void PikoLookupContribute(NSString *handle, NSString *country, BOOL accurate);

/// Posted on the main queue when countries arrived (the shared cache, X's answers), for what shows them.
FOUNDATION_EXPORT NSNotificationName const PikoCountriesChangedNotification;

/// Posts PikoCountriesChangedNotification (coalesced, on the main queue).
FOUNDATION_EXPORT void PikoCountriesChanged(void);
