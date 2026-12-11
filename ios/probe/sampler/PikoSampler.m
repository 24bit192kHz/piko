// Launch sampler (speed work only, never shipped): loaded before the other injected dylibs, it samples the main
// thread's stack every millisecond for 9 s from when it loads (times in ms since then; a prewarmed process
// starts long before its launch) and writes Documents/piko-sample.txt:
// "T <ms>" per sample, then its frames as "<image index>:<offset>", and the image table at the end.
#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <pthread.h>
#import <sys/sysctl.h>

#define MAXS 9000
#define MAXF 64
static uintptr_t gFrames[MAXS][MAXF];
static uint8_t gDepth[MAXS];
static uint32_t gMs[MAXS];
static int gN;
static thread_t gMain;
static double gStart;

static double Now(void) { struct timeval t; gettimeofday(&t, NULL); return t.tv_sec + t.tv_usec / 1e6; }

static double ProcStart(void) {
    struct kinfo_proc kp; size_t len = sizeof kp; int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0) return Now();
    return kp.kp_proc.p_starttime.tv_sec + kp.kp_proc.p_starttime.tv_usec / 1e6;
}

static void *Loop(void *arg) {
    uintptr_t lo = (uintptr_t)arg, hi = lo + 8 * 1024 * 1024;  // the main thread's stack (below its top, 8 MB)
    lo = lo - 8 * 1024 * 1024; hi = (uintptr_t)arg;
    while (gN < MAXS && Now() - gStart < 9.0) {
        if (thread_suspend(gMain) == KERN_SUCCESS) {
            arm_thread_state64_t st; mach_msg_type_number_t c = ARM_THREAD_STATE64_COUNT;
            if (thread_get_state(gMain, ARM_THREAD_STATE64, (thread_state_t)&st, &c) == KERN_SUCCESS) {
                int d = 0;
                gFrames[gN][d++] = (uintptr_t)st.__pc;
                gFrames[gN][d++] = (uintptr_t)st.__lr;
                uintptr_t fp = (uintptr_t)st.__fp;
                while (d < MAXF && fp >= lo && fp < hi && !(fp & 7)) {
                    uintptr_t next = ((uintptr_t *)fp)[0], ret = ((uintptr_t *)fp)[1];
                    if (!ret) break;
                    gFrames[gN][d++] = ret;
                    if (next <= fp) break;
                    fp = next;
                }
                gDepth[gN] = d;
                gMs[gN] = (uint32_t)((Now() - gStart) * 1000);
                gN++;
            }
            thread_resume(gMain);
        }
        usleep(1000);
    }
    // Images, then samples.
    NSMutableString *out = [NSMutableString string];
    uint32_t ni = _dyld_image_count();
    for (int s = 0; s < gN; s++) {
        [out appendFormat:@"T %u", gMs[s]];
        for (int f = 0; f < gDepth[s]; f++) {
            Dl_info i;
            if (dladdr((void *)gFrames[s][f], &i) && i.dli_fbase) {
                uint32_t idx = 0;
                for (uint32_t k = 0; k < ni; k++) if (_dyld_get_image_header(k) == i.dli_fbase) { idx = k; break; }
                [out appendFormat:@" %u:%lx", idx, (unsigned long)(gFrames[s][f] - (uintptr_t)i.dli_fbase)];
            } else [out appendString:@" ?"];
        }
        [out appendString:@"\n"];
    }
    for (uint32_t k = 0; k < ni; k++) [out appendFormat:@"I %u %s\n", k, _dyld_get_image_name(k)];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [out writeToFile:[docs stringByAppendingPathComponent:@"piko-sample.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return NULL;
}

__attribute__((constructor)) static void Init(void) {
    gStart = Now();
    gMain = mach_thread_self();
    pthread_t t;
    pthread_create(&t, NULL, Loop, pthread_get_stackaddr_np(pthread_self()));
}
