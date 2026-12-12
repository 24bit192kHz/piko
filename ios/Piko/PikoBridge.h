// The iOS side of the shared Rust core (core/include/piko_core.h): settings
// sync, the per-request response rewrite and the side effects it reports.
#pragma once
#import <Foundation/Foundation.h>

/// Piko's settings (keys and defaults as in the Android app's Settings.java).
FOUNDATION_EXPORT NSUserDefaults *PikoDefaults(void);

/// Opens the core's database, registers defaults, sends the settings. Once, at launch.
FOUNDATION_EXPORT void PikoStart(void);

/// Sends the current settings to the core (called on every settings change).
FOUNDATION_EXPORT void PikoSyncConfig(void);

/// The response body without what Piko hides (and with country flags), or nil
/// when nothing changes. Called for every finished request; cheap for non-GraphQL.
FOUNDATION_EXPORT NSData *PikoRewrite(NSURLRequest *request, NSData *data);

/// A Piko string in the app's language (the Android app's strings, all languages).
FOUNDATION_EXPORT NSString *PikoString(NSString *key);
/// X for iOS's own text: <key> in its <bundle>.bundle ("<Name>.framework/<bundle>" for a framework's), in the
/// app's language, else English; nil when X has none.
FOUNDATION_EXPORT NSString *PikoXText(NSString *where, NSString *key);

/// Piko.bundle (strings, the Silero VAD weights).
FOUNDATION_EXPORT NSBundle *PikoBundle(void);
/// The address of a symbol in NeoFreeBird's BHTwitter.dylib (the few names Piko looks up), or NULL.
FOUNDATION_EXPORT void *PikoNFBSymbol(const char *name);
/// Called when X has the first page of the Home timeline (PikoRewrite).
FOUNDATION_EXPORT void PikoSpeedHomeLoaded(void);
/// The server response log (LOG_RES), shared from the Logging section.
FOUNDATION_EXPORT NSURL *PikoResponseLogURL(void);
