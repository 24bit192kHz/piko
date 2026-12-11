// Speed probe (make PIKO_PROBE=1, and alone as the baseline's stand-in Piko.dylib: ios/probe/build.sh).
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
// The same code in X + NeoFreeBird with and without Piko, so the two are timed the same way:
// from the process's own start (the kernel's), when launching finishes, the first frame, the first
// moment Home shows posts, and the frames during the first scroll. Lines go to Documents/piko-probe.log.
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <sys/sysctl.h>

static double gPPStart;  // seconds, wall clock, process start
static NSMutableString *gPPLog;
static BOOL gPPWritten;

static double PPNow(void) {
    return NSDate.date.timeIntervalSince1970;
}

static double PPProcessStart(void) {
    struct kinfo_proc kp;
    size_t len = sizeof kp;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0) return PPNow();
    return kp.kp_proc.p_starttime.tv_sec + kp.kp_proc.p_starttime.tv_usec / 1e6;
}

static void PPWrite(NSString *line) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = [docs stringByAppendingPathComponent:@"piko-probe.log"];
    gPPWritten = YES;
    NSString *text = [line stringByAppendingString:@"\n"];
    NSFileHandle *f = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!f) {
        [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [f seekToEndOfFile];
    [f writeData:[text dataUsingEncoding:NSUTF8StringEncoding]];
    [f closeFile];
}

static void PPMark(NSString *what) {
    [gPPLog appendFormat:@" %@=%.0f", what, (PPNow() - gPPStart) * 1000];
}

/// Home shows posts: a visible table/collection with three or more tall cells, inside the home timeline.
static BOOL PPPostsVisible(UIView *v, int depth) {
    if (depth > 40) return NO;
    if ([v isKindOfClass:UITableView.class] || [v isKindOfClass:UICollectionView.class]) {
        NSArray *cells = [v isKindOfClass:UITableView.class] ? (NSArray *)((UITableView *)v).visibleCells : (NSArray *)((UICollectionView *)v).visibleCells;
        int tall = 0;
        for (UIView *c in cells)
            if (c.bounds.size.height > 80 && !c.hidden) tall++;
        if (tall >= 3 && v.window && !v.hidden) {
            for (UIResponder *r = v; r; r = r.nextResponder)
                if ([NSStringFromClass(r.class) containsString:@"TimelineEngineViewController"]) return YES;
        }
    }
    for (UIView *s in v.subviews)
        if (PPPostsVisible(s, depth + 1)) return YES;
    return NO;
}

// Main-thread work per run-loop pass while scrolling: independent of the display's refresh rate (the
// emulator's is slow), a pass longer than 50 ms is a dropped-frames hitch on any phone.
static double gPPBusyStart, gPPBusy, gPPBusyWorst;
static int gPPBusyLong, gPPPasses;
static BOOL gPPCounting;
static void PPRunLoop(__unused CFRunLoopObserverRef o, CFRunLoopActivity act, __unused void *info) {
    double now = CACurrentMediaTime();
    if (act == kCFRunLoopAfterWaiting) gPPBusyStart = now;
    else if (act == kCFRunLoopBeforeWaiting && gPPBusyStart > 0) {
        double ms = (now - gPPBusyStart) * 1000;
        gPPBusyStart = 0;
        if (!gPPCounting) return;
        gPPPasses++;
        gPPBusy += ms;
        if (ms > 50) gPPBusyLong++;
        if (ms > gPPBusyWorst) gPPBusyWorst = ms;
    }
}

@interface PPTicker : NSObject
@property (nonatomic) CFTimeInterval last;
@property (nonatomic) int frames, hitches, phase;
@property (nonatomic) double worst, scrollStart;
@property (nonatomic) CGFloat lastOffset;
@end

@implementation PPTicker
- (UIScrollView *)homeScroll {
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:w];
        while (stack.count) {
            UIView *v = stack.lastObject;
            [stack removeLastObject];
            if ([v isKindOfClass:UIScrollView.class] && ([v isKindOfClass:UITableView.class] || [v isKindOfClass:UICollectionView.class]) && v.window && ((UIScrollView *)v).contentSize.height > v.bounds.size.height * 2)
                for (UIResponder *r = v; r; r = r.nextResponder)
                    if ([NSStringFromClass(r.class) containsString:@"TimelineEngineViewController"]) return (UIScrollView *)v;
            [stack addObjectsFromArray:v.subviews];
        }
    }
    return nil;
}

- (void)tick:(CADisplayLink *)link {
    CFTimeInterval t = link.timestamp;
    if (self.phase == 0) {
        self.phase = 1;
        PPMark(@"first_frame");
    }
    if (self.phase == 1) {
        BOOL found = NO;
        for (UIWindow *w in UIApplication.sharedApplication.windows)
            if (PPPostsVisible(w, 0)) found = YES;
        if (found) {
            PPMark(@"posts");
            self.phase = 2;
        } else if (PPNow() - gPPStart > 120) {
            PPMark(@"timeout");
            PPWrite(gPPLog);
            [link invalidate];
        }
        return;
    }
    // Phase 2: the first scroll (the test drags Home): frames and hitches while the offset moves.
    UIScrollView *s = [self homeScroll];
    CGFloat off = s.contentOffset.y;
    BOOL moving = fabs(off - self.lastOffset) > 0.5;
    self.lastOffset = off;
    if (moving) {
        if (self.scrollStart == 0) {
            self.scrollStart = PPNow();
            gPPCounting = YES;
        }
        if (self.last > 0) {
            double dt = (t - self.last) * 1000;
            self.frames++;
            if (dt > 50) self.hitches++;
            if (dt > self.worst) self.worst = dt;
        }
        self.last = t;
    } else {
        self.last = 0;
    }
    if (self.scrollStart > 0 && PPNow() - self.scrollStart > 20) {
        gPPCounting = NO;
        [gPPLog appendFormat:@" scroll_frames=%d hitches_50ms=%d worst_frame=%.0f offset=%.0f main_busy=%.0f passes=%d long_passes_50ms=%d worst_pass=%.0f",
                             self.frames, self.hitches, self.worst, off, gPPBusy, gPPPasses, gPPBusyLong, gPPBusyWorst];
        PPWrite(gPPLog);
        [link invalidate];
    }
}
@end

__attribute__((constructor)) static void PPInit(void) {
    gPPStart = PPProcessStart();
#ifdef PIKO_PROBE_LABEL
    gPPLog = [NSMutableString stringWithFormat:@"%@ %.3f", @PIKO_PROBE_LABEL, gPPStart];
#else
    gPPLog = [NSMutableString stringWithFormat:@"baseline %.3f", gPPStart];
#endif
    PPMark(@"dylib");
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil
                                                usingBlock:^(__unused NSNotification *n) {
        PPMark(@"launched");
        static PPTicker *ticker;
        ticker = [PPTicker new];
        CADisplayLink *link = [CADisplayLink displayLinkWithTarget:ticker selector:@selector(tick:)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        CFRunLoopObserverRef obs = CFRunLoopObserverCreate(NULL, kCFRunLoopAfterWaiting | kCFRunLoopBeforeWaiting, true, 0, PPRunLoop, NULL);
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, kCFRunLoopCommonModes);
    }];
    // Short runs (bench-fast.sh) quit the app before posts or the timeout: what was measured is written then.
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                                                usingBlock:^(__unused NSNotification *n) {
        if (gPPWritten) return;
        PPMark(@"background");
        PPWrite(gPPLog);
    }];
}
