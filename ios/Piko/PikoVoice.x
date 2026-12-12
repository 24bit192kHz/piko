// X Chat voice notes without the pauses, as the Android app does it (VoiceNotes.java), with the cut
// itself in the shared core (core/src/voice.rs, the same code Android runs):
// - Sent (VOICE_NOTE_CUT_SENT): when X's recorder stops, the pauses are cut from its file before X
//   reads it for the preview and the upload.
// - Heard (VOICE_NOTE_CUT_BUTTON): a scissors button next to a note's time plays a copy without its
//   pauses through X's own player; when idle the time reads "0:42 → 0:31". Tap again for the original.
// - Both without their background noise too (VOICE_NOTE_DENOISE, DeepFilterNet3 in the core).
#import <AVFoundation/AVFoundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import "PikoBridge.h"
#import "PikoVoicePost.h"
#import "PikoCore.h"

#ifdef PIKO_DEV
/// Dev builds: what the voice hooks did, in Documents/piko-voice.log.
static void PVLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void PVLog(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *path = [docs URLByAppendingPathComponent:@"piko-voice.log"].path;
    @synchronized (NSFileManager.class) {
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) [NSData.data writeToFile:path atomically:NO];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        [h seekToEndOfFile];
        [h writeData:[[NSString stringWithFormat:@"%@ %@\n", NSDate.date, line] dataUsingEncoding:NSUTF8StringEncoding]];
        [h closeFile];
    }
}
#else
#define PVLog(...) do { } while (0)
#endif

#pragma mark - Audio in and out

typedef struct {
    float *samples;
    size_t count;
    double rate;
} PVPcm;

static void PVPcmFree(PVPcm *p) {
    free(p->samples);
    p->samples = NULL;
    p->count = 0;
}

/// The file as mono float samples at its own rate (channels averaged).
static BOOL PVDecode(NSURL *url, PVPcm *out) {
    NSError *error = nil;
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:url commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&error];
    if (!file || file.length <= 0) return NO;
    AVAudioFormat *format = file.processingFormat;
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:(AVAudioFrameCount)file.length];
    if (!buffer || ![file readIntoBuffer:buffer error:&error]) return NO;
    AVAudioFrameCount n = buffer.frameLength;
    NSUInteger channels = format.channelCount;
    float *mono = malloc(sizeof(float) * MAX(n, 1));
    if (!mono) return NO;
    for (AVAudioFrameCount i = 0; i < n; i++) {
        float s = 0;
        for (NSUInteger c = 0; c < channels; c++) s += buffer.floatChannelData[c][i];
        mono[i] = channels > 1 ? s / channels : s;
    }
    out->samples = mono;
    out->count = n;
    out->rate = format.sampleRate;
    return YES;
}

/// Mono samples to an AAC file (the container from the extension), as X's recorder writes them.
static BOOL PVEncode(const float *samples, size_t count, double rate, NSDictionary *recorderSettings, NSURL *url) {
    NSMutableDictionary *settings = [NSMutableDictionary dictionary];
    settings[AVFormatIDKey] = recorderSettings[AVFormatIDKey] ?: @(kAudioFormatMPEG4AAC);
    settings[AVSampleRateKey] = @(rate);
    settings[AVNumberOfChannelsKey] = @1;
    if (recorderSettings[AVEncoderBitRateKey]) settings[AVEncoderBitRateKey] = recorderSettings[AVEncoderBitRateKey];
    if (recorderSettings[AVEncoderAudioQualityKey]) settings[AVEncoderAudioQualityKey] = recorderSettings[AVEncoderAudioQualityKey];
    NSError *error = nil;
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    AVAudioFile *file = [[AVAudioFile alloc] initForWriting:url settings:settings commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:&error];
    if (!file) return NO;
    AVAudioFormat *format = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:rate channels:1 interleaved:NO];
    const size_t chunk = 1 << 15;
    for (size_t at = 0; at < count; at += chunk) {
        AVAudioFrameCount n = (AVAudioFrameCount)MIN(chunk, count - at);
        AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:n];
        buffer.frameLength = n;
        memcpy(buffer.floatChannelData[0], samples + at, sizeof(float) * n);
        if (![file writeFromBuffer:buffer error:&error]) return NO;
    }
    return YES;
}

#pragma mark - The cut (core/src/voice.rs)

static BOOL PVModel(void) {
    static BOOL ready;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [PikoBundle() pathForResource:@"silero_vad_v6" ofType:@"bin"];
        NSData *weights = path ? [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil] : nil;
        ready = weights && piko_voice_load(weights.bytes, weights.length);
    });
    return ready;
}

typedef NS_ENUM(NSInteger, PVOutcome) { PVFailed, PVNoPauses, PVCut, PVCleaned };

/// Android's budget for a note being sent (VoiceNotes.onRecorded): X waits for it, so noise removal gets
/// what is left of 8 s after the cut, less 1.5 s kept for the encoder.
static const double kPVMaxTotal = 8.0, kPVEncodeReserve = 1.5;

/// VOICE_NOTE_DENOISE: the note without its background noise (DeepFilterNet3 in the shared core, the
/// network Android runs), or NULL (off, failed, or past `budgetMs`; 0 = no limit). Free with piko_free_floats.
typedef bool (*PVDenoiseFn)(const float *, size_t, uint32_t, uint32_t, float **, size_t *, char **);

/// The denoiser (DeepFilterNet3 on tract, ~25 MB) lives in Frameworks/PikoDenoise.dylib, which no load command
/// names: it is loaded the first time a note is cleaned, so launches never pay for it.
static PVDenoiseFn PVDenoiser(void) {
    static PVDenoiseFn fn;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
        NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"PikoDenoise.dylib"];
        void *h = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        fn = h ? (PVDenoiseFn)dlsym(h, "piko_voice_denoise") : NULL;
        PVLog(@"denoise: loaded %@ in %.0f ms%s", path.lastPathComponent, (CFAbsoluteTimeGetCurrent() - t) * 1000,
              fn ? "" : [NSString stringWithFormat:@" (failed: %s)", dlerror() ?: "no symbol"].UTF8String);
        (void)t;
    });
    return fn;
}

static float *PVDenoise(const PVPcm *pcm, uint32_t budgetMs, size_t *outLen) {
    if (![PikoDefaults() boolForKey:@"voice_note_denoise"]) return NULL;
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    PVDenoiseFn denoise = PVDenoiser();
    if (!denoise) return NULL;
    if (budgetMs) {
        double spent = (CFAbsoluteTimeGetCurrent() - start) * 1000;
        if (spent >= budgetMs) return NULL;
        budgetMs -= (uint32_t)spent;
    }
    float *out = NULL;
    char *info = NULL;
    // Both copies of the core free with the system allocator: Piko's piko_free_* release what this one made.
    BOOL ok = denoise(pcm->samples, pcm->count, (uint32_t)pcm->rate, budgetMs, &out, outLen, &info);
    PVLog(@"denoise: %s", info ?: (ok ? "done" : "failed"));
    if (info) piko_free_string(info);
    return ok ? out : NULL;
}

/// The note at `src` without its pauses (and its background noise), written to `dst`, as Android's
/// VoiceNotes does it: the cut is planned on the original, then made from the denoised audio.
/// - Heard: a note that would lose less than 0.3 s, or keep less than 0.6 s, is left as it is (PVNoPauses).
/// - Sent: one that would keep under 0.6 s or 15% is music or noise and stays as recorded (PVNoPauses);
///   one without pauses is still sent without its noise (PVCleaned).
static PVOutcome PVCutFile(NSURL *src, NSURL *dst, NSDictionary *settings, BOOL sent, double *beforeOut, double *afterOut,
                           NSArray<NSArray<NSNumber *> *> **segmentsOut) {
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    if (!PVModel()) return PVFailed;
    PVPcm pcm = {0};
    if (!PVDecode(src, &pcm)) return PVFailed;
    double *kept = NULL;
    size_t keptLen = 0;
    PVOutcome outcome = PVFailed;
    if (piko_voice_plan(pcm.samples, pcm.count, (uint32_t)pcm.rate, &kept, &keptLen)) {
        float *cut = NULL;
        double *segs = NULL;
        size_t cutLen = 0, segsLen = 0;
        if (piko_voice_splice(pcm.samples, pcm.count, (uint32_t)pcm.rate, kept, keptLen, &cut, &cutLen, &segs, &segsLen)) {
            double before = pcm.count / pcm.rate, after = cutLen / pcm.rate;
            if (beforeOut) *beforeOut = before;
            if (afterOut) *afterOut = after;
            BOOL pauses = before - after >= 0.3;
            BOOL skip = sent ? (after < 0.6 || after < before * 0.15) : (!pauses || after < 0.6);
            float *clean = NULL;
            size_t cleanLen = 0;
            if (!skip) {
                if (sent) {
                    double budget = (kPVMaxTotal - kPVEncodeReserve - (CFAbsoluteTimeGetCurrent() - start)) * 1000;
                    if (budget > 200) clean = PVDenoise(&pcm, (uint32_t)budget, &cleanLen);
                } else if (after >= before * 0.15) {
                    clean = PVDenoise(&pcm, 0, &cleanLen);
                }
            }
            if (skip || (sent && !pauses && !clean)) {
                outcome = PVNoPauses;
            } else {
                if (clean) {
                    // the same cut (or the whole note) made from the denoised audio
                    double whole[2] = {0, cleanLen / pcm.rate};
                    float *c2 = NULL;
                    double *s2 = NULL;
                    size_t c2Len = 0, s2Len = 0;
                    if (piko_voice_splice(clean, cleanLen, (uint32_t)pcm.rate, pauses ? kept : whole, pauses ? keptLen : 2, &c2, &c2Len, &s2, &s2Len)) {
                        piko_free_floats(cut, cutLen);
                        piko_free_doubles(segs, segsLen);
                        cut = c2, cutLen = c2Len, segs = s2, segsLen = s2Len;
                    }
                    piko_free_floats(clean, cleanLen);
                }
                if (PVEncode(cut, cutLen, pcm.rate, settings, dst)) {
                    outcome = pauses ? PVCut : PVCleaned;
                    if (segmentsOut) {
                        NSMutableArray *a = [NSMutableArray array];
                        for (size_t i = 0; i + 2 < segsLen; i += 3) [a addObject:@[@(segs[i]), @(segs[i + 1]), @(segs[i + 2])]];
                        *segmentsOut = a;
                    }
                }
            }
            piko_free_floats(cut, cutLen);
            piko_free_doubles(segs, segsLen);
        }
        piko_free_doubles(kept, keptLen);
    }
    PVLog(@"%@ %@: outcome %ld in %.0f ms", sent ? @"sent" : @"heard", src.lastPathComponent, (long)outcome,
          (CFAbsoluteTimeGetCurrent() - start) * 1000);
    PVPcmFree(&pcm);
    return outcome;
}

/// A note's signature: SHA-1 of its first 32 KB (Android's VoiceNotes.signature).
static NSString *PVSignature(NSURL *url) {
    NSFileHandle *h = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    NSData *head = [h readDataOfLength:32 * 1024];
    [h closeFile];
    if (head.length == 0) return nil;
    unsigned char d[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(head.bytes, (CC_LONG)head.length, d);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", d[i]];
    return s;
}

#pragma mark - Time labels

/// X's own "0:42": whole seconds, rounded.
static NSString *PVClock(double seconds) {
    long s = lround(MAX(0, seconds));
    return [NSString stringWithFormat:@"%ld:%02ld", s / 60, s % 60];
}

/// "0:42 → 0:31", or right to left (Arabic) "٠:٣١ ← ٠:٤٢" read from the right.
static NSString *PVBeforeAfter(double before, double after) {
    BOOL rtl = [NSLocale characterDirectionForLanguage:NSLocale.preferredLanguages.firstObject ?: @"en"] == NSLocaleLanguageDirectionRightToLeft;
    return rtl ? [NSString stringWithFormat:@"‏%@‏ ← ‏%@", PVClock(before), PVClock(after)]
               : [NSString stringWithFormat:@"‎%@ → %@", PVClock(before), PVClock(after)];
}

#pragma mark - Notes heard without pauses

typedef NS_ENUM(NSInteger, PVState) { PVIdle, PVProcessing, PVReady, PVNone, PVError, PVSent };  // PVIdle = no entry (nil reads 0)

@interface PVEntry : NSObject
@property (nonatomic) PVState state;
@property (nonatomic) BOOL on;
@property (nonatomic) double before, after;
@property (nonatomic, strong) NSURL *cut;
@property (nonatomic, copy) NSArray<NSArray<NSNumber *> *> *segments;
@end

@implementation PVEntry
@end

static NSMutableDictionary<NSString *, PVEntry *> *PVEntries(void) {
    static NSMutableDictionary *d;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ d = [NSMutableDictionary dictionary]; });
    return d;
}

/// The pause-free copy to play instead of a note (X's player asks for the note's file).
static NSURL *PVSubstitute(NSURL *url) {
    if (!url.isFileURL) return url;
    PVEntry *e;
    @synchronized (PVEntries()) {
        e = PVEntries()[url.path];
    }
    if (e) PVLog(@"player opens %@ (pause-free %d)", url.lastPathComponent, e.on && e.state == PVReady);
    return e && e.on && e.state == PVReady && e.cut ? e.cut : url;
}

static NSURL *PVCacheDir(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [caches URLByAppendingPathComponent:@"piko_voicecut" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static void *PVIvar(id obj, const char *name) {
    Ivar iv = obj ? class_getInstanceVariable(object_getClass(obj), name) : NULL;
    return iv ? (char *)(__bridge void *)obj + ivar_getOffset(iv) : NULL;
}

static id PVObjectIvar(id obj, const char *name) {
    void **p = PVIvar(obj, name);
    return p && *p ? (__bridge id)*p : nil;
}

/// The bubble's local file (Swift `URL?`: one NSURL reference on iOS 15–16).
static NSURL *PVBubbleURL(UIView *view) {
    id url = PVObjectIvar(view, "currentFileURL");
    return [url isKindOfClass:NSURL.class] && [url isFileURL] ? url : nil;
}

static BOOL PVBubblePlaying(UIView *view) {
    BOOL *p = PVIvar(view, "isPlaying");
    return p ? *p : NO;
}

static const void *kPVButton = &kPVButton, *kPVLabelOf = &kPVLabelOf;

// The bubble a duration label belongs to, held weakly (a reused label may outlive its bubble).
@interface PVWeakBox : NSObject
@property (nonatomic, weak) UIView *view;
@end
@implementation PVWeakBox
@end

static void PVDecorate(UIView *bubble);

@interface UIView (PikoVoiceActions)
- (void)piko_voiceToggle;
- (void)piko_voiceSpeed;
@end

/// Plays or pauses the note as a tap does. X's play button only gives haptics: a tap recognizer on the
/// attachment view (ChatConversation.MessageAttachmentStackView -handleTap:) starts playback, so its
/// target and action are called with that recognizer.
static void PVPressPlay(UIView *bubble) {
    UIView *v = bubble.superview;
    for (int depth = 0; v && depth < 2; v = v.superview, depth++) {
        for (UIGestureRecognizer *g in v.gestureRecognizers) {
            if (![g isKindOfClass:UITapGestureRecognizer.class]) continue;
            NSArray *targets = nil;
            @try { targets = [g valueForKey:@"_targets"]; } @catch (__unused NSException *e) {}
            for (id t in targets) {
                Ivar ti = class_getInstanceVariable(object_getClass(t), "_target");
                Ivar ai = class_getInstanceVariable(object_getClass(t), "_action");
                if (!ti || !ai) continue;
                id target = object_getIvar(t, ti);
                SEL action = *(SEL *)((char *)(__bridge void *)t + ivar_getOffset(ai));
                if (!target || !action || ![NSStringFromSelector(action) isEqualToString:@"handleTap:"]) continue;
                PVLog(@"press play: %@ -%@", NSStringFromClass([target class]), NSStringFromSelector(action));
                ((void (*)(id, SEL, id))objc_msgSend)(target, action, g);
                return;
            }
        }
    }
    PVLog(@"press play: no tap handler found");
}

static void PVToggle(UIView *bubble) {
    NSURL *url = PVBubbleURL(bubble);
    if (!url) return;
    PVEntry *e;
    @synchronized (PVEntries()) {
        e = PVEntries()[url.path];
    }
    if (e.state == PVProcessing) return;
    if (e.state == PVReady) {
        BOOL playing = PVBubblePlaying(bubble);
        if (playing) PVPressPlay(bubble);  // stop the one playing; the next press opens the other file
        e.on = !e.on;
        PVDecorate(bubble);
        [bubble setNeedsLayout];
        PVPressPlay(bubble);
        return;
    }
    PVEntry *p = [PVEntry new];
    p.state = PVProcessing;
    @synchronized (PVEntries()) {
        PVEntries()[url.path] = p;
    }
    PVDecorate(bubble);
    [bubble setNeedsLayout];
    __weak UIView *weakBubble = bubble;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // a denoised copy is cached apart from a plain one (Android's "#dfn3")
        NSString *name = [PVSignature(url) ?: NSUUID.UUID.UUIDString stringByAppendingString:[PikoDefaults() boolForKey:@"voice_note_denoise"] ? @"-dfn3" : @""];
        NSURL *dst = [[PVCacheDir() URLByAppendingPathComponent:name] URLByAppendingPathExtension:@"m4a"];
        double before = 0, after = 0;
        NSArray *segments = nil;
        PVOutcome o = PVCutFile(url, dst, nil, NO, &before, &after, &segments);
        PVLog(@"heard cut: %@ outcome %ld %.2fs -> %.2fs", url.lastPathComponent, (long)o, before, after);
        dispatch_async(dispatch_get_main_queue(), ^{
            p.before = before;
            p.after = after;
            if (o == PVCut) {
                p.cut = dst;
                p.segments = segments;
                p.on = YES;
                p.state = PVReady;
            } else {
                p.state = o == PVNoPauses ? PVNone : PVError;
            }
            UIView *b = weakBubble;
            if (!b) return;
            PVDecorate(b);
            [b setNeedsLayout];
            if (p.state == PVReady) {
                if (PVBubblePlaying(b)) PVPressPlay(b);
                PVPressPlay(b);
            }
        });
    });
}

/// The time label as Android shows it: "before → after" while a pause-free copy (or a note you sent
/// without pauses) is idle, X's own countdown while it plays.
/// Files already looked up with no record of a sent cut: their label updates skip the file read and hash.
static NSMutableSet<NSString *> *gPVNotSent;

static NSString *PVLabelText(UIView *bubble, NSString *original) {
    NSURL *url = PVBubbleURL(bubble);
    if (!url || !original) return original;
    PVEntry *e;
    @synchronized (PVEntries()) {
        e = PVEntries()[url.path];
    }
    BOOL known;
    @synchronized (PVEntries()) {
        known = [gPVNotSent containsObject:url.path];
    }
    if (!e && !known) {
        NSString *sig = PVSignature(url);
        NSString *v = sig ? [PikoDefaults() stringForKey:[@"voice_sent:" stringByAppendingString:sig]] : nil;
        NSArray *parts = [v componentsSeparatedByString:@"|"];
        if (parts.count == 2) {
            e = [PVEntry new];
            e.state = PVSent;
            e.before = [parts[0] doubleValue];
            e.after = [parts[1] doubleValue];
            @synchronized (PVEntries()) {
                PVEntries()[url.path] = e;
            }
        } else {
            @synchronized (PVEntries()) {
                if (!gPVNotSent || gPVNotSent.count > 2000) gPVNotSent = [NSMutableSet set];
                [gPVNotSent addObject:url.path];
            }
        }
    }
    if (!e || PVBubblePlaying(bubble)) return original;
    if ((e.state == PVReady && e.on) || e.state == PVSent) return PVBeforeAfter(e.before, e.after);
    return original;
}

@interface UILabel (PikoVoice)
- (void)piko_voiceSetText:(NSString *)text;
@end

#pragma mark - Speed

static const float kPVSpeeds[] = {1.0f, 1.25f, 1.5f, 1.75f, 2.0f};

/// The speed voice notes play at, as on Android: one choice for all notes, saved.
static float PVSpeed(void) {
    float s = [PikoDefaults() floatForKey:@"voice_note_speed"];
    return s >= 1.0f && s <= 2.0f ? s : 1.0f;
}

static NSString *PVSpeedText(float speed) {
    NSString *n = [NSString stringWithFormat:@"%g", speed];
    return [n stringByAppendingString:@"×"];
}

/// Voice note files (X's and the pause-free copies), so only their players change speed.
static NSMutableSet<NSString *> *PVVoicePaths(void) {
    static NSMutableSet *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSMutableSet new]; });
    return s;
}

static __weak AVPlayer *gPVPlayer;
static __weak AVAudioPlayer *gPVAudioPlayer;

static BOOL PVIsVoiceURL(NSURL *url) {
    if (!url.isFileURL) return NO;
    if ([url.path hasPrefix:PVCacheDir().path]) return YES;
    @synchronized (PVVoicePaths()) {
        return [PVVoicePaths() containsObject:url.path];
    }
}

static BOOL PVIsVoiceItem(AVPlayerItem *item) {
    AVAsset *asset = item.asset;
    if (![asset isKindOfClass:AVURLAsset.class]) return NO;
    return PVIsVoiceURL(((AVURLAsset *)asset).URL);
}

static void PVCycleSpeed(void) {
    float now = PVSpeed(), next = kPVSpeeds[0];
    size_t n = sizeof(kPVSpeeds) / sizeof(kPVSpeeds[0]);
    for (size_t i = 0; i < n; i++)
        if (fabsf(kPVSpeeds[i] - now) < 0.01f) next = kPVSpeeds[(i + 1) % n];
    [PikoDefaults() setFloat:next forKey:@"voice_note_speed"];
    AVPlayer *p = gPVPlayer;
    if (p && p.rate > 0 && PVIsVoiceItem(p.currentItem)) p.rate = next;
    AVAudioPlayer *a = gPVAudioPlayer;
    if (a && a.enableRate) a.rate = next;
}

#pragma mark - Controls

static const void *kPVSpeedButton = &kPVSpeedButton;

/// The speed and pauses controls of a voice note, as on Android: a small row under the time
/// ("1.5×" in a pill of the time's colour, then the scissors), so the waveform keeps its width.
static void PVDecorate(UIView *bubble) {
    UILabel *label = PVObjectIvar(bubble, "durationLabel");
    if (![label isKindOfClass:UILabel.class]) return;
    PVWeakBox *box = [PVWeakBox new];
    box.view = bubble;
    objc_setAssociatedObject(label, kPVLabelOf, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSURL *url = PVBubbleURL(bubble);
    UIButton *speed = objc_getAssociatedObject(bubble, kPVSpeedButton);
    UIButton *button = objc_getAssociatedObject(bubble, kPVButton);
    if (!url) {
        speed.hidden = YES;
        button.hidden = YES;
        return;
    }
    @synchronized (PVVoicePaths()) {
        [PVVoicePaths() addObject:url.path];
    }
    UIColor *color = label.textColor ?: UIColor.labelColor;
    if (!speed) {
        speed = [UIButton buttonWithType:UIButtonTypeCustom];
        speed.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightSemibold];
        speed.contentEdgeInsets = UIEdgeInsetsMake(0, 5, 0, 5);
        speed.layer.cornerRadius = 8;
        speed.layer.cornerCurve = kCACornerCurveContinuous;
        speed.accessibilityLabel = @"Playback speed";
        [speed addTarget:bubble action:@selector(piko_voiceSpeed) forControlEvents:UIControlEventTouchUpInside];
        [bubble addSubview:speed];
        objc_setAssociatedObject(bubble, kPVSpeedButton, speed, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    speed.hidden = NO;
    [speed setTitle:PVSpeedText(PVSpeed()) forState:UIControlStateNormal];
    [speed setTitleColor:color forState:UIControlStateNormal];
    speed.backgroundColor = [color colorWithAlphaComponent:0.2];
    speed.accessibilityValue = PVSpeedText(PVSpeed());

    BOOL enabled = [PikoDefaults() boolForKey:@"voice_note_cut_button"];
    if (!enabled) {
        button.hidden = YES;
    } else {
        if (!button) {
            button = [UIButton buttonWithType:UIButtonTypeSystem];
            UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
            [button setImage:[UIImage systemImageNamed:@"scissors" withConfiguration:cfg] forState:UIControlStateNormal];
            button.accessibilityLabel = @"Play without pauses";
            [button addTarget:bubble action:@selector(piko_voiceToggle) forControlEvents:UIControlEventTouchUpInside];
            [bubble addSubview:button];
            objc_setAssociatedObject(bubble, kPVButton, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        button.hidden = NO;
        PVEntry *e;
        @synchronized (PVEntries()) {
            e = PVEntries()[url.path];
        }
        BOOL on = e.state == PVReady && e.on, busy = e.state == PVProcessing;
        button.tintColor = color;
        button.alpha = on ? 1.0 : (busy ? 0.35 : 0.6);
        button.enabled = e.state != PVNone;
        button.accessibilityValue = on ? @"On" : @"Off";
    }
    [label piko_voiceSetText:label.text];
}

static const void *kPVGeometry = &kPVGeometry;

/// Lays the time column out inside the bubble: the time on top, the controls row under it, both
/// ending where X's time ends; the waveform stops before the column. X's own layout is the
/// reference each pass (kept when its layout does not reset the frames, so nothing adds up).
static void PVLayout(UIView *bubble) {
    UIButton *speed = objc_getAssociatedObject(bubble, kPVSpeedButton);
    UIButton *button = objc_getAssociatedObject(bubble, kPVButton);
    UILabel *label = PVObjectIvar(bubble, "durationLabel");
    UIView *wave = PVObjectIvar(bubble, "waveformView");
    if (!speed || speed.hidden || ![label isKindOfClass:UILabel.class]) return;
    if (![wave isKindOfClass:UIView.class]) wave = nil;
    NSArray *g = objc_getAssociatedObject(bubble, kPVGeometry);
    CGRect origLabel = label.frame, origWave = wave ? wave.frame : CGRectNull;
    if (g.count == 3 && CGRectEqualToRect(label.frame, [g[2] CGRectValue])) {
        origLabel = [g[0] CGRectValue];
        origWave = [g[1] CGRectValue];
    }
    BOOL rtl = bubble.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat rowH = 16, gap = 2, space = 4;
    BOOL cut = button && !button.hidden;
    CGSize ls = [label sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    CGSize ss = [speed sizeThatFits:CGSizeMake(CGFLOAT_MAX, rowH)];
    CGFloat sw = MAX(ss.width, 26), bw = cut ? rowH + 4 : 0;
    CGFloat rowW = sw + (cut ? space + bw : 0), colW = MAX(ls.width, rowW);
    CGFloat colH = ls.height + gap + rowH, top = round(CGRectGetMidY(origLabel) - colH / 2);
    CGFloat trailing = rtl ? CGRectGetMinX(origLabel) : CGRectGetMaxX(origLabel);
    // x of a piece of width w whose trailing edge is t points from the column's trailing edge
    CGFloat (^x)(CGFloat, CGFloat) = ^CGFloat(CGFloat w, CGFloat t) { return rtl ? trailing + t : trailing - t - w; };
    CGRect l = CGRectMake(x(ls.width, 0), top, ls.width, ls.height);
    CGFloat rowY = top + ls.height + gap;
    CGRect b = CGRectMake(x(bw, 0), rowY, bw, rowH);
    CGRect sp = CGRectMake(x(sw, cut ? bw + space : 0), rowY, sw, rowH);
    label.frame = l;
    speed.frame = sp;
    if (cut) button.frame = b;
    if (wave && !CGRectIsNull(origWave)) {
        CGRect wf = origWave;
        CGFloat edge = rtl ? trailing + colW + 2 * space : trailing - colW - 2 * space;
        if (!rtl && CGRectGetMaxX(wf) > edge) wf.size.width = MAX(0, edge - wf.origin.x);
        if (rtl && CGRectGetMinX(wf) < edge) {
            wf.size.width = MAX(0, CGRectGetMaxX(wf) - edge);
            wf.origin.x = edge;
        }
        wave.frame = wf;
    }
    objc_setAssociatedObject(bubble, kPVGeometry, @[[NSValue valueWithCGRect:origLabel], [NSValue valueWithCGRect:origWave], [NSValue valueWithCGRect:l]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - Hooks

@interface PVBubble : UIView
@end

@interface PVComposerRecorder : NSObject
@end

%group VoiceHeard
%hook PVBubble
- (void)layoutSubviews {
    %orig;
    @try {
        PVDecorate(self);
        PVLayout(self);
    } @catch (__unused NSException *e) {
    }
}

%new
- (void)piko_voiceToggle {
    PVToggle(self);
}

%new
- (void)piko_voiceSpeed {
    PVCycleSpeed();
    PVDecorate(self);
    [self setNeedsLayout];
}
%end

// X Chat also plays short local notes with AVAudioPlayer: the pause-free copy, at the chosen speed.
%hook AVAudioPlayer
- (instancetype)initWithContentsOfURL:(NSURL *)url error:(NSError **)error {
    BOOL voice = PVIsVoiceURL(url);
    AVAudioPlayer *p = %orig(PVSubstitute(url), error);
    if (voice && p) {
        p.enableRate = YES;
        p.rate = PVSpeed();
        gPVAudioPlayer = p;
    }
    return p;
}

- (instancetype)initWithContentsOfURL:(NSURL *)url fileTypeHint:(NSString *)hint error:(NSError **)error {
    BOOL voice = PVIsVoiceURL(url);
    AVAudioPlayer *p = %orig(PVSubstitute(url), hint, error);
    if (voice && p) {
        p.enableRate = YES;
        p.rate = PVSpeed();
        gPVAudioPlayer = p;
    }
    return p;
}

- (BOOL)play {
    if (self == gPVAudioPlayer && self.enableRate) {
        self.rate = PVSpeed();
        PVLog(@"voice AVAudioPlayer plays at %.2fx", self.rate);
    }
    return %orig;
}
%end

// Voice notes play at the chosen speed (X's player starts them at 1x).
%hook AVPlayer
- (void)play {
    %orig;
    if (PVIsVoiceItem(self.currentItem)) {
        gPVPlayer = self;
        if (PVSpeed() != 1.0f) self.rate = PVSpeed();
        PVLog(@"voice AVPlayer plays at %.2fx", self.rate);
    }
}

- (void)setRate:(float)rate {
    if (rate == 1.0f && PVSpeed() != 1.0f && PVIsVoiceItem(self.currentItem)) {
        gPVPlayer = self;
        rate = PVSpeed();
    }
    %orig(rate);
}
%end

%hook UILabel
- (void)setText:(NSString *)text {
    UIView *bubble = ((PVWeakBox *)objc_getAssociatedObject(self, kPVLabelOf)).view;
    if (bubble && [PikoDefaults() boolForKey:@"voice_note_cut_button"]) {
        NSString *original = objc_getAssociatedObject(self, @selector(piko_voiceSetText:));
        if (text && ![text containsString:@"→"] && ![text containsString:@"←"]) {
            objc_setAssociatedObject(self, @selector(piko_voiceSetText:), text, OBJC_ASSOCIATION_COPY_NONATOMIC);
            original = text;
        }
        NSString *shown = PVLabelText(bubble, original ?: text), *was = self.text;
        %orig(shown);
        if (![was isEqualToString:shown]) [bubble setNeedsLayout];
        return;
    }
    %orig;
}

%new
- (void)piko_voiceSetText:(NSString *)text {
    NSString *original = objc_getAssociatedObject(self, @selector(piko_voiceSetText:)) ?: text;
    [self setText:original];
}
%end

// X's player opens the note's file: the pause-free copy instead while it is on.
%hook AVURLAsset
- (instancetype)initWithURL:(NSURL *)url options:(NSDictionary *)options {
    return %orig(PVSubstitute(url), options);
}
%end

%hook AVPlayerItem
- (instancetype)initWithURL:(NSURL *)url {
    return %orig(PVSubstitute(url));
}
%end
%end

// Sent: X's recorder (ChatMessageComposer.DeviceAudioRecorder) stops; the file is cut before X reads it.
/// The recording X is about to send, without its pauses (in place, before X reads it).
static void PVCutRecording(AVAudioRecorder *recorder) {
    NSURL *url = recorder.url;
    if (!url || ![PikoDefaults() boolForKey:@"voice_note_cut_sent"]) return;
    @try {
        NSURL *tmp = [[url URLByDeletingPathExtension] URLByAppendingPathExtension:[@"piko." stringByAppendingString:url.pathExtension ?: @"m4a"]];
        double before = 0, after = 0;
        PVOutcome o = PVCutFile(url, tmp, recorder.settings, YES, &before, &after, NULL);
        PVLog(@"sent cut: outcome %ld %.2fs -> %.2fs", (long)o, before, after);
        if (o == PVCut || o == PVCleaned) {
            NSError *error = nil;
            if ([NSFileManager.defaultManager replaceItemAtURL:url withItemAtURL:tmp backupItemName:nil options:0 resultingItemURL:nil error:&error]) {
                NSString *sig = PVSignature(url);
                if (sig && o == PVCut) [PikoDefaults() setObject:[NSString stringWithFormat:@"%f|%f", before, after] forKey:[@"voice_sent:" stringByAppendingString:sig]];
                @synchronized (PVEntries()) {
                    [gPVNotSent removeAllObjects];
                }
            }
        }
        [NSFileManager.defaultManager removeItemAtURL:tmp error:nil];
    } @catch (__unused NSException *e) {
    }
}

%group VoiceSent
// X Chat's recorder hears that the take is done here, then hands the file on: it is cut first.
%hook PVComposerRecorder
- (void)audioRecorderDidFinishRecording:(AVAudioRecorder *)recorder successfully:(BOOL)ok {
    PVLog(@"recorder finished: ok %d url %@", ok, recorder.url.lastPathComponent);
#ifdef PIKO_DEV
    // Emulators have no microphone: a dev build sends Documents/piko-voice-test.m4a when it is there.
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *test = [docs URLByAppendingPathComponent:@"piko-voice-test.m4a"];
    if (recorder.url && [NSFileManager.defaultManager fileExistsAtPath:test.path]) {
        [NSFileManager.defaultManager removeItemAtURL:recorder.url error:nil];
        [NSFileManager.defaultManager copyItemAtURL:test toURL:recorder.url error:nil];
        PVLog(@"dev: recording replaced by piko-voice-test.m4a");
        ok = YES;
    }
#endif
    if (!ok || ![PikoDefaults() boolForKey:@"voice_note_cut_sent"]) {
        %orig(recorder, ok);
        return;
    }
    // The cut (and the noise removal, seconds on a long take) runs off the main thread; X hears that
    // the take is done once its file is final.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        PVCutRecording(recorder);
        dispatch_async(dispatch_get_main_queue(), ^{
            %orig(recorder, ok);
        });
    });
}
%end

%end

#pragma mark - Voice posts (PikoVoicePost.m)

float *PikoVoicePostClean(NSURL *src, size_t *count, double *rate, double *before, BOOL *cut, BOOL *denoised, NSArray<NSNumber *> **joins) {
    PVPcm pcm = {0};
    if (!PVDecode(src, &pcm) || !pcm.count) {
        PVPcmFree(&pcm);
        return NULL;
    }
    *rate = pcm.rate;
    *before = pcm.count / pcm.rate;
    *cut = *denoised = NO;
    // 1. Pauses, planned on the take as it is; a cut that leaves almost nothing (music, noise) or saves little is dropped.
    double *kept = NULL;
    size_t keptLen = 0;
    if ([PikoDefaults() boolForKey:@"voice_note_cut_sent"] && *before > 0.6 && PVModel() &&
        piko_voice_plan(pcm.samples, pcm.count, (uint32_t)pcm.rate, &kept, &keptLen)) {
        double after = 0;
        for (size_t i = 0; i + 1 < keptLen; i += 2) after += kept[i + 1] - kept[i];
        if (after >= 0.6 && after >= *before * 0.15 && *before - after >= 0.3) *cut = YES;
    }
    // 2. Background noise (VOICE_NOTE_DENOISE), from the whole take, no time limit.
    size_t cleanLen = 0;
    float *clean = PVDenoise(&pcm, 0, &cleanLen);
    if (clean && cleanLen) *denoised = YES;
    const float *source = *denoised ? clean : pcm.samples;
    size_t sourceLen = *denoised ? cleanLen : pcm.count;
    // 3. The kept parts joined.
    float *out = NULL;
    NSMutableArray<NSNumber *> *starts = [NSMutableArray array];
    if (*cut) {
        float *spliced = NULL;
        double *segs = NULL;
        size_t splicedLen = 0, segsLen = 0;
        if (piko_voice_splice(source, sourceLen, (uint32_t)pcm.rate, kept, keptLen, &spliced, &splicedLen, &segs, &segsLen) && splicedLen) {
            out = malloc(sizeof(float) * splicedLen);
            if (out) memcpy(out, spliced, sizeof(float) * splicedLen);
            *count = splicedLen;
            for (size_t i = 3; i + 2 < segsLen; i += 3) [starts addObject:@(segs[i + 2])];
        } else {
            *cut = NO;
        }
        if (spliced) piko_free_floats(spliced, splicedLen);
        if (segs) piko_free_doubles(segs, segsLen);
    }
    if (!out) {
        out = malloc(sizeof(float) * sourceLen);
        if (out) memcpy(out, source, sizeof(float) * sourceLen);
        *count = sourceLen;
    }
    if (kept) piko_free_doubles(kept, keptLen);
    if (clean) piko_free_floats(clean, cleanLen);
    PVLog(@"voice post: %.2f s -> %.2f s, cut %d, denoised %d", *before, *count / pcm.rate, *cut, *denoised);
    PVPcmFree(&pcm);
    if (joins) *joins = starts;
    return out;
}

BOOL PikoVoicePostEncode(const float *samples, size_t count, double rate, NSURL *dst) {
    return PVEncode(samples, count, rate, @{AVFormatIDKey : @(kAudioFormatMPEG4AAC), AVEncoderBitRateKey : @192000}, dst) ||
           PVEncode(samples, count, rate, @{AVFormatIDKey : @(kAudioFormatMPEG4AAC)}, dst);
}

#ifdef PIKO_DEV
// Documents/denoise-test: the noise removal on Documents/piko-voice-test.m4a (loads PikoDenoise.dylib on first use).
static void PVDenoiseTestWatch(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *flag = [docs stringByAppendingPathComponent:@"denoise-test"];
    [NSTimer scheduledTimerWithTimeInterval:3 repeats:YES block:^(__unused NSTimer *t) {
        if (![NSFileManager.defaultManager fileExistsAtPath:flag]) return;
        [NSFileManager.defaultManager removeItemAtPath:flag error:nil];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            PVPcm pcm = {0};
            if (!PVDecode([NSURL fileURLWithPath:[docs stringByAppendingPathComponent:@"piko-voice-test.m4a"]], &pcm)) {
                PVLog(@"denoise test: no test note");
                return;
            }
            CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
            size_t n = 0;
            float *clean = PVDenoise(&pcm, 0, &n);
            PVLog(@"denoise test: %zu samples -> %s %zu samples in %.0f ms", pcm.count, clean ? "cleaned" : "FAILED", n,
                  (CFAbsoluteTimeGetCurrent() - t) * 1000);
            if (clean) piko_free_floats(clean, n);
            PVPcmFree(&pcm);
        });
    }];
}
#endif

%ctor {
#ifdef PIKO_DEV
    dispatch_async(dispatch_get_main_queue(), ^{ PVDenoiseTestWatch(); });
#endif
    Class bubble = objc_getClass("_TtC6ChatUI26MessageAttachmentAudioView");
    if (bubble) %init(VoiceHeard, PVBubble = bubble);
    Class composerRecorder = objc_getClass("_TtC19ChatMessageComposer19DeviceAudioRecorder");
    if (composerRecorder) %init(VoiceSent, PVComposerRecorder = composerRecorder);
}
