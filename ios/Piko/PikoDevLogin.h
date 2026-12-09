// Dev builds only (make PIKO_DEV=1).
#import <Foundation/Foundation.h>

/// Sign in from Piko.bundle/devlogin.json (emulators whose web views cannot load x.com/login).
void PikoDevLoginInstall(void);
/// Copy the country store as it is at launch into Documents/piko-capture/store-at-launch,
/// before the core opens it, so a replay starts from the same store.
void PikoDevSnapshotStore(NSURL *db);
/// Every country the phone learns from the lookup service, with the time, for the replay.
void PikoDevStorePut(NSString *handle, NSString *country, BOOL accurate);
