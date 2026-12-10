// NeoFreeBird's FLEX inspector ("Debug mode", nfb:flex_twitter = Android's MISC_DEBUG_MENU) is a 2.8 MB
// dylib that cost every launch ~290 ms of loading (Inferno, 12-11) while it is off. The IPA ships it as
// Frameworks/libbhFLEX-lazy.dylib, which no load command names; it is loaded here only when Debug mode is
// on, or once it is switched on. NeoFreeBird asks for FLEXManager only then, by name, at launch and when
// the app resigns active (its AppLifecycle.x), so it finds the class just as before.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

static BOOL gPLFLoaded;

static void PLFLoadIfOn(void) {
    if (gPLFLoaded || ![[NSUserDefaults standardUserDefaults] boolForKey:@"flex_twitter"]) return;
    if (NSClassFromString(@"FLEXManager")) {  // an IPA that still links it at launch
        gPLFLoaded = YES;
        return;
    }
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"libbhFLEX-lazy.dylib"];
    gPLFLoaded = dlopen(path.fileSystemRepresentation, RTLD_NOW) != NULL;
    if (!gPLFLoaded) NSLog(@"[Piko] FLEX not loaded: %s", dlerror());
}

__attribute__((constructor)) static void PLFInit(void) {
    PLFLoadIfOn();
    [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil
                                                usingBlock:^(__unused NSNotification *n) {
        PLFLoadIfOn();
    }];
}
