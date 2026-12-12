// Crash reports: an uncaught exception or fatal signal writes a small text file; on the next launch, if
// "Send crash reports" is on, the report is stripped of anything personal and posted to the Piko crash Worker.
// Sent: app/Piko/iOS versions, device model, exception name, reason, stack frames. Never: account, posts,
// URLs, file paths, IDs, addresses. The Worker re-applies the same redaction before storing anything.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <execinfo.h>
#import <mach-o/loader.h>
#import <fcntl.h>
#import <signal.h>
#import <string.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import "PikoBridge.h"

#ifndef PIKO_VERSION
#define PIKO_VERSION "0"
#endif
#ifndef PIKO_CRASH_URL
#define PIKO_CRASH_URL "https://piko-crash.24bit.cfd/v1/crash"
#endif

static const int kSignals[] = {SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP};
static struct sigaction gOld[NSIG];
static char gPath[1024], gHead[512];
static size_t gHeadLen;
static volatile sig_atomic_t gWritten;
static NSUncaughtExceptionHandler *gPrevException;

static NSString *CrashDir(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:@"piko-crash"];
}

static void WriteAll(int fd, const char *s, size_t n) {
    while (n > 0) {
        ssize_t w = write(fd, s, n);
        if (w <= 0) return;
        s += w;
        n -= (size_t)w;
    }
}

static const char *SigName(int sig) {
    switch (sig) {
        case SIGABRT: return "SIGABRT";
        case SIGSEGV: return "SIGSEGV";
        case SIGBUS: return "SIGBUS";
        case SIGILL: return "SIGILL";
        case SIGFPE: return "SIGFPE";
        case SIGTRAP: return "SIGTRAP";
        default: return "SIGNAL";
    }
}

// Async-signal-safe: only open/write/backtrace.
static void OnSignal(int sig, siginfo_t *info, void *ctx) {
    if (!gWritten && gPath[0]) {
        gWritten = 1;
        int fd = open(gPath, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd >= 0) {
            WriteAll(fd, gHead, gHeadLen);
            WriteAll(fd, "signal\n", 7);
            const char *n = SigName(sig);
            WriteAll(fd, n, strlen(n));
            WriteAll(fd, "\n\n", 2);
            void *bt[64];
            int c = backtrace(bt, 64);
            backtrace_symbols_fd(bt, c, fd);
            close(fd);
        }
    }
    sigaction(sig, &gOld[sig], NULL);
    raise(sig);
}

static void OnException(NSException *e) {
    if (!gWritten && gPath[0]) {
        gWritten = 1;
        NSString *reason = [[e.reason ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
            componentsJoinedByString:@" "];
        NSString *text = [NSString stringWithFormat:@"%.*sexception\n%@\n%@\n%@\n", (int)gHeadLen, gHead, e.name ?: @"",
                                                    reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
        [text writeToFile:@(gPath) atomically:NO encoding:NSUTF8StringEncoding error:nil];
#ifdef PIKO_DEV
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *dev = [NSString stringWithFormat:@"%@\n%@: %@\n%@\n", NSDate.date, e.name, e.reason,
                                                   [e.callStackSymbols componentsJoinedByString:@"\n"]];
        [dev writeToFile:[docs stringByAppendingPathComponent:@"piko-crash.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
#endif
    }
    if (gPrevException) gPrevException(e);
}

// "<load address> <UUID>" of Piko.dylib, so its frames can be sent as offsets inside the dylib
// (identical for everyone on the same build) and symbolicated against that build's dSYM.
static NSString *ImageLine(void) {
    Dl_info info;
    if (!dladdr((const void *)&ImageLine, &info) || !info.dli_fbase) return @"0 -";
    const struct mach_header_64 *h = info.dli_fbase;
    const uint8_t *lc = (const uint8_t *)(h + 1);
    NSString *uuid = @"-";
    for (uint32_t i = 0; i < h->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)lc;
        if (c->cmd == LC_UUID) {
            const uint8_t *u = ((const struct uuid_command *)c)->uuid;
            NSMutableString *m = [NSMutableString string];
            for (int k = 0; k < 16; k++) [m appendFormat:@"%02X", u[k]];
            uuid = m;
            break;
        }
        lc += c->cmdsize;
    }
    return [NSString stringWithFormat:@"%lx %@", (unsigned long)info.dli_fbase, uuid];
}

static NSString *DeviceModel(void) {
    NSString *sim = NSProcessInfo.processInfo.environment[@"SIMULATOR_MODEL_IDENTIFIER"];
    if (sim.length) return sim;
    char buf[64] = {0};
    size_t n = sizeof(buf) - 1;
    if (sysctlbyname("hw.machine", buf, &n, NULL, 0) != 0) return @"unknown";
    return @(buf);
}

#pragma mark - Redaction (same rules as crashreport/worker/src/scrub.js)

static NSArray<NSArray *> *Rules(void) {
    static NSArray *rules;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *src = @[
            @[@"\\b[a-z][a-z0-9+.-]{1,15}://[^\\s'\"<>)\\]]+", @"<url>"],
            @[@"[^\\s@<>()'\"]+@[^\\s@<>()'\"]+\\.[a-z]{2,}", @"<email>"],
            @[@"(^|[^\\w])@\\w{1,30}", @"$1@<user>"],
            @[@"\\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\b", @"<uuid>"],
            @[@"(?:/private)?/var/mobile/[^\\s'\")]*", @"<path>"],
            @[@"/Users/[^\\s'\")]*", @"<path>"],
            @[@"/(?:data/user/\\d+|data/data|storage/emulated/\\d+|sdcard)/[^\\s'\")]*", @"<path>"],
            @[@"\\b0x[0-9a-f]{5,}\\b", @"0x?"],
            @[@"\\b(?:\\d{1,3}\\.){3}\\d{1,3}\\b", @"<ip>"],
            @[@"\\d{5,}", @"<n>"],
        ];
        NSMutableArray *out = [NSMutableArray array];
        for (NSArray *r in src) {
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:r[0]
                                                                                options:NSRegularExpressionCaseInsensitive
                                                                                  error:nil];
            if (re) [out addObject:@[re, r[1]]];
        }
        rules = out;
    });
    return rules;
}

static NSString *Scrub(NSString *s, BOOL tokens) {
    NSMutableString *m = [s mutableCopy] ?: [NSMutableString string];
    for (NSArray *r in Rules())
        [(NSRegularExpression *)r[0] replaceMatchesInString:m options:0 range:NSMakeRange(0, m.length) withTemplate:r[1]];
    if (tokens) {
        static NSRegularExpression *tok;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ tok = [NSRegularExpression regularExpressionWithPattern:@"[A-Za-z0-9_\\-+/=]{24,}" options:0 error:nil]; });
        [tok replaceMatchesInString:m options:0 range:NSMakeRange(0, m.length) withTemplate:@"<token>"];
    }
    return m;
}

static NSString *Cut(NSString *s, NSUInteger n) {
    return s.length > n ? [s substringToIndex:n] : s;
}

static NSString *Safe(NSString *s) {
    NSString *t = [[s ?: @"" componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 ._,()+-"].invertedSet]
        componentsJoinedByString:@""];
    t = Cut(t, 40);
    return t.length ? t : @"unknown";
}

// Pending file: piko, app, os, "<Piko.dylib base> <UUID>", kind, name, reason, then one frame per line.
static NSDictionary *BuildReport(NSString *text) {
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    if (lines.count < 7) return nil;
    NSArray *image = [lines[3] componentsSeparatedByString:@" "];
    unsigned long long base = strtoull([image.firstObject UTF8String], NULL, 16);
    NSString *build = image.count > 1 ? image[1] : @"-";
    NSRegularExpression *own = [NSRegularExpression regularExpressionWithPattern:@"^(\\d{1,3})\\s+Piko\\.dylib\\s+0x([0-9a-f]+)\\s" options:0 error:nil];
    NSString *kind = lines[4];
    if (![kind isEqualToString:@"exception"] && ![kind isEqualToString:@"signal"]) return nil;
    NSMutableArray *frames = [NSMutableArray array];
    NSRegularExpression *ws = [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:nil];
    for (NSUInteger i = 7; i < lines.count && frames.count < 64; i++) {
        NSTextCheckingResult *m = base ? [own firstMatchInString:lines[i] options:0 range:NSMakeRange(0, lines[i].length)] : nil;
        if (m) {
            unsigned long long addr = strtoull([[lines[i] substringWithRange:[m rangeAtIndex:2]] UTF8String], NULL, 16);
            if (addr >= base && addr - base < 0x10000000) {
                [frames addObject:[NSString stringWithFormat:@"%@ Piko.dylib +0x%llx", [lines[i] substringWithRange:[m rangeAtIndex:1]], addr - base]];
                continue;
            }
        }
        NSString *f = Scrub(Cut(lines[i], 400), NO);
        f = [[ws stringByReplacingMatchesInString:f options:0 range:NSMakeRange(0, f.length) withTemplate:@" "]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (f.length) [frames addObject:Cut(f, 200)];
    }
    NSString *name = Cut(Scrub(Cut(lines[5], 400), YES), 120);
    return @{
        @"v": @1, @"platform": @"ios", @"piko": Safe(lines[0]), @"app": Safe(lines[1]), @"os": Safe(lines[2]),
        @"device": Safe(DeviceModel()), @"kind": kind, @"name": name.length ? name : @"unknown",
        @"reason": Cut(Scrub(Cut(lines[6], 2000), YES), 300), @"frames": frames,
        @"build": [[NSPredicate predicateWithFormat:@"SELF MATCHES '[0-9A-F]{32}'"] evaluateWithObject:build] ? build : @"-",
    };
}

static BOOL Enabled(void) {
    return [PikoDefaults() boolForKey:@"logging_crash_reports"];
}

static void SendPending(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *dir = CrashDir();
    NSArray *names = [[fm contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)];
    NSString *mine = @(gPath).lastPathComponent;
    NSMutableArray *todo = [NSMutableArray array];
    for (NSString *n in names) {
        if (![n hasSuffix:@".txt"] || [n isEqualToString:mine]) continue;
        NSString *p = [dir stringByAppendingPathComponent:n];
        NSDate *m = [fm attributesOfItemAtPath:p error:nil].fileModificationDate;
        if (!Enabled() || !m || -m.timeIntervalSinceNow > 7 * 86400) [fm removeItemAtPath:p error:nil];
        else [todo addObject:p];
    }
    while (todo.count > 5) {
        [fm removeItemAtPath:todo.firstObject error:nil];
        [todo removeObjectAtIndex:0];
    }
    if (!todo.count) return;
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.HTTPCookieStorage = nil;
    cfg.HTTPShouldSetCookies = NO;
    cfg.URLCache = nil;
    cfg.timeoutIntervalForRequest = 20;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
    for (NSString *p in todo) {
        NSString *text = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
        NSDictionary *report = text ? BuildReport(text) : nil;
        NSData *body = report ? [NSJSONSerialization dataWithJSONObject:report options:0 error:nil] : nil;
        if (!body) {
            [fm removeItemAtPath:p error:nil];
            continue;
        }
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@PIKO_CRASH_URL]];
        req.HTTPMethod = @"POST";
        req.HTTPBody = body;
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [req setValue:@"1" forHTTPHeaderField:@"X-Piko-Crash"];
        [req setValue:@"Piko" forHTTPHeaderField:@"User-Agent"];
        [[session dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *err) {
            NSInteger code = [(NSHTTPURLResponse *)r statusCode];
            if (!err && ((code >= 200 && code < 300) || (code >= 400 && code < 500 && code != 429)))
                [NSFileManager.defaultManager removeItemAtPath:p error:nil];
        }] resume];
    }
    [session finishTasksAndInvalidate];
}

__attribute__((constructor)) static void PikoCrashInit(void) {
    @autoreleasepool {
        NSString *dir = CrashDir();
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *path = [dir stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%lld-%d.txt", (long long)(NSDate.date.timeIntervalSince1970 * 1000), getpid()]];
        strlcpy(gPath, path.fileSystemRepresentation, sizeof(gPath));
        NSString *app = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
        NSString *head = [NSString stringWithFormat:@"%@\n%@\n%@\n%@\n", @PIKO_VERSION, app, UIDevice.currentDevice.systemVersion, ImageLine()];
        strlcpy(gHead, head.UTF8String, sizeof(gHead));
        gHeadLen = strlen(gHead);

        gPrevException = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(OnException);
        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_sigaction = OnSignal;
        sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
        sigemptyset(&sa.sa_mask);
        for (size_t i = 0; i < sizeof(kSignals) / sizeof(kSignals[0]); i++) sigaction(kSignals[i], &sa, &gOld[kSignals[i]]);

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool { SendPending(); } });
#ifdef PIKO_DEV
        // Test builds only: PIKO_CRASH_TEST=exception|abort|trap crashes the app 20 s after launch.
        NSString *test = NSProcessInfo.processInfo.environment[@"PIKO_CRASH_TEST"];
        if (test.length)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if ([test isEqualToString:@"abort"]) abort();
                if ([test isEqualToString:@"trap"]) __builtin_trap();
                [NSException raise:NSRangeException format:@"test crash for @someone at https://x.com/i/status/1844066291625361812"];
            });
#endif
    }
}
