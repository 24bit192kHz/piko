// Voice posts, as Android's VoicePost/VoiceCard: X for iOS 12.50 plays voice posts but can't make them. The
// microphone after GIF in the composer starts recording at once, in a bar over the composer's buttons (up to 10
// minutes). When done, the take is cleaned like an X Chat note (pauses cut, background noise removed, a quiet voice
// raised), made into a video like X's voice posts (the profile picture with circles that move with the voice) and
// attached to the post as a video, so it is uploaded and posted the normal way. X takes videos up to 2:20 without
// Premium: a longer result asks first whether to keep its first 2:20 (ending at a pause) or go to X's own trimmer.
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"
#import "PikoVoicePost.h"

#ifdef PIKO_DEV
#define VPLog(...) PikoMenuLog([@"voicepost: " stringByAppendingString:[NSString stringWithFormat:__VA_ARGS__]])
#else
#define VPLog(...) do { if (0) (void)[NSString stringWithFormat:__VA_ARGS__]; } while (0)
#endif

static const NSTimeInterval kVPMax = 10 * 60;
/// X's video limit without Premium.
static const double kVPLimit = 140.0;
static const NSTimeInterval kVPKeep = 3 * 24 * 60 * 60;
static const int kVPW = 1280, kVPH = 720, kVPFPS = 30;
/// The picture's radius (X's own voice posts).
static const CGFloat kVPR = 185;
static const void *kVPMicKey = &kVPMicKey;
/// When Piko's settings asked for a composer that records at once.
static CFAbsoluteTime gVPAutoStart;

static UIColor *VPBlue(void) { return [UIColor colorWithRed:29 / 255.0 green:155 / 255.0 blue:240 / 255.0 alpha:1]; }
static UIColor *VPRed(void) { return [UIColor colorWithRed:244 / 255.0 green:33 / 255.0 blue:46 / 255.0 alpha:1]; }

/// A Piko string with Android's %1$s / %2$s filled in.
static NSString *VPText(NSString *key, NSArray<NSString *> *args) {
    NSString *s = PikoString(key);
    for (NSUInteger i = 0; i < args.count; i++)
        s = [s stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%%%lu$s", (unsigned long)i + 1] withString:args[i]];
    return s;
}

/// m:ss, whole seconds down, as X's player shows a video's length.
static NSString *VPLength(double seconds) {
    long s = (long)MAX(0, seconds);
    return [NSString stringWithFormat:@"%ld:%02ld", s / 60, s % 60];
}

/// Finished clips live in the app's caches (not Photos); X copies what it attaches. Old ones go after 3 days.
static NSURL *VPDir(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [caches URLByAppendingPathComponent:@"piko_voicepost" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static void VPCleanup(void) {
    NSDate *old = [NSDate dateWithTimeIntervalSinceNow:-kVPKeep];
    for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:VPDir() includingPropertiesForKeys:@[ NSURLContentModificationDateKey ] options:0 error:nil]) {
        NSDate *d = nil;
        [u getResourceValue:&d forKey:NSURLContentModificationDateKey error:nil];
        if (d && [d compare:old] == NSOrderedAscending) [NSFileManager.defaultManager removeItemAtURL:u error:nil];
    }
}

#pragma mark - Loudness (Android's VoiceLevel: BS.1770 integrated loudness, one gain towards -18 LUFS)

typedef struct {
    double b0, b1, b2, a1, a2, x1, x2, y1, y2;
} VPBiquad;

static double VPRun(VPBiquad *f, double v) {
    double y = f->b0 * v + f->b1 * f->x1 + f->b2 * f->x2 - f->a1 * f->y1 - f->a2 * f->y2;
    f->x2 = f->x1, f->x1 = v, f->y2 = f->y1, f->y1 = y;
    return y;
}

static double VPLufs(double ms) { return -0.691 + 10 * log10(MAX(ms, 1e-30)); }

static double VPLoudness(const float *x, size_t n, double sr) {
    size_t block = (size_t)(sr * 0.4), hop = (size_t)(sr * 0.1);
    if (n < block || hop == 0) return NAN;
    double f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196;
    double k = tan(M_PI * f0 / sr), vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416), a0 = 1 + k / q + k * k;
    VPBiquad shelf = {(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0, 0, 0, 0, 0};
    f0 = 38.13547087602444, q = 0.5003270373238773, k = tan(M_PI * f0 / sr), a0 = 1 + k / q + k * k;
    VPBiquad hp = {1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0, 0, 0, 0, 0};
    size_t hops = n / hop;
    double *e = calloc(hops, sizeof(double));
    if (!e) return NAN;
    for (size_t i = 0; i < hops * hop; i++) {
        double y = VPRun(&hp, VPRun(&shelf, x[i]));
        e[i / hop] += y * y;
    }
    size_t blocks = hops > 3 ? hops - 3 : 0, gated = 0, kept = 0;
    double sum = 0;
    for (size_t i = 0; i < blocks; i++) {
        double ms = (e[i] + e[i + 1] + e[i + 2] + e[i + 3]) / block;
        if (VPLufs(ms) > -70) gated++, sum += ms;
    }
    double result = NAN;
    if (gated) {
        double rel = VPLufs(sum / gated) - 10;
        sum = 0;
        for (size_t i = 0; i < blocks; i++) {
            double ms = (e[i] + e[i + 1] + e[i + 2] + e[i + 3]) / block;
            if (VPLufs(ms) > -70 && VPLufs(ms) > rel) kept++, sum += ms;
        }
        if (kept) result = VPLufs(sum / kept);
    }
    free(e);
    return result;
}

/// Raises a quiet take in place (never above -1 dBFS peaks, at most +20 dB); returns the gain in dB.
static double VPLevel(float *x, size_t n, double sr) {
    double l = VPLoudness(x, n, sr);
    float peak = 0;
    for (size_t i = 0; i < n; i++) peak = MAX(peak, fabsf(x[i]));
    if (isnan(l) || peak <= 0) return 0;
    double g = MIN(MIN(pow(10, (-18.0 - l) / 20), 10.0), 0.891 / peak);
    if (g < 1.06) return 0;
    for (size_t i = 0; i < n; i++) x[i] *= (float)g;
    return 20 * log10(g);
}

#pragma mark - The card (Android's VoiceCard)

/// The card's colour: the picture's main hue, toned so white text reads on it.
static UIColor *VPBackground(UIImage *avatar) {
    if (!avatar.CGImage) return VPBlue();
    uint8_t px[32 * 32 * 4] = {0};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(px, 32, 32, 8, 128, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!c) return VPBlue();
    CGContextDrawImage(c, CGRectMake(0, 0, 32, 32), avatar.CGImage);
    CGContextRelease(c);
    double weight[24] = {0}, hue[24] = {0}, sat[24] = {0}, val[24] = {0};
    for (int i = 0; i < 32 * 32; i++) {
        uint8_t *p = px + i * 4;
        if (p[3] < 128) continue;
        CGFloat h, s, v, a;
        [[UIColor colorWithRed:p[0] / 255.0 green:p[1] / 255.0 blue:p[2] / 255.0 alpha:1] getHue:&h saturation:&s brightness:&v alpha:&a];
        if (s < 0.15 || v < 0.2) continue;
        int bin = MIN(23, (int)(h * 360 / 15));
        double w = s * v;
        weight[bin] += w, hue[bin] += h * w, sat[bin] += s * w, val[bin] += v * w;
    }
    int best = 0;
    for (int i = 1; i < 24; i++) if (weight[i] > weight[best]) best = i;
    if (weight[best] < 4) return [UIColor colorWithRed:83 / 255.0 green:100 / 255.0 blue:113 / 255.0 alpha:1];  // a grey picture
    double w = weight[best];
    return [UIColor colorWithHue:hue[best] / w saturation:MAX(0.35, MIN(0.55, sat[best] / w)) brightness:MAX(0.5, MIN(0.7, val[best] / w)) alpha:1];
}

/// The picture in its circle with the light ring around it (2R + 10 square); without a picture, a microphone on blue.
static CGImageRef VPFace(UIImage *avatar) {
    CGFloat side = 2 * kVPR + 10;
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = 1;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:f] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGContextSetFillColorWithColor(c, [UIColor colorWithWhite:1 alpha:0.42].CGColor);
        CGContextFillEllipseInRect(c, CGRectMake(0, 0, side, side));
        CGRect disc = CGRectMake(5, 5, 2 * kVPR, 2 * kVPR);
        CGContextAddEllipseInRect(c, disc);
        CGContextClip(c);
        if (avatar) {
            CGFloat s = MIN(avatar.size.width, avatar.size.height);
            CGFloat k = disc.size.width / s;
            [avatar drawInRect:CGRectMake(disc.origin.x - (avatar.size.width - s) / 2 * k, disc.origin.y - (avatar.size.height - s) / 2 * k,
                                          avatar.size.width * k, avatar.size.height * k)];
            return;
        }
        CGContextSetFillColorWithColor(c, VPBlue().CGColor);
        CGContextFillRect(c, disc);
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:150 weight:UIImageSymbolWeightMedium];
        UIImage *mic = [[UIImage systemImageNamed:@"mic.fill" withConfiguration:cfg] imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        [mic drawInRect:CGRectMake(5 + kVPR - mic.size.width / 2, 5 + kVPR - mic.size.height / 2, mic.size.width, mic.size.height)];
    }];
    return CGImageRetain(img.CGImage);
}

/// What stays still: the length and a speaker bottom left, "Voice" bottom right (on a clear frame).
static CGImageRef VPOverlay(double seconds) {
    UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat];
    f.scale = 1;
    f.opaque = NO;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(kVPW, kVPH) format:f] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        UIColor *ink = [UIColor colorWithWhite:1 alpha:150 / 255.0];
        UIFont *font = [UIFont systemFontOfSize:40];
        NSString *length = VPLength(seconds);
        CGFloat base = kVPH - 52;
        NSDictionary *a = @{NSFontAttributeName : font, NSForegroundColorAttributeName : ink};
        CGSize ls = [length sizeWithAttributes:a];
        [length drawAtPoint:CGPointMake(40, base - font.ascender) withAttributes:a];
        CGFloat x = 40 + ls.width + 26, y = base - 14;
        CGContextRef c = ctx.CGContext;
        CGContextSetStrokeColorWithColor(c, ink.CGColor);
        CGContextSetLineWidth(c, 3);
        CGContextSetLineJoin(c, kCGLineJoinRound);
        CGContextMoveToPoint(c, x, y - 7);
        CGContextAddLineToPoint(c, x + 9, y - 7);
        CGContextAddLineToPoint(c, x + 20, y - 17);
        CGContextAddLineToPoint(c, x + 20, y + 17);
        CGContextAddLineToPoint(c, x + 9, y + 7);
        CGContextAddLineToPoint(c, x, y + 7);
        CGContextClosePath(c);
        CGContextStrokePath(c);
        CGContextAddArc(c, x + 22, y, 10, -50 * M_PI / 180, 50 * M_PI / 180, 0);
        CGContextStrokePath(c);
        CGContextAddArc(c, x + 24, y, 18, -50 * M_PI / 180, 50 * M_PI / 180, 0);
        CGContextStrokePath(c);
        NSDictionary *b = @{NSFontAttributeName : [UIFont boldSystemFontOfSize:40], NSForegroundColorAttributeName : ink};
        CGSize vs = [@"Voice" sizeWithAttributes:b];
        [@"Voice" drawAtPoint:CGPointMake(kVPW - 40 - vs.width, base - [UIFont boldSystemFontOfSize:40].ascender) withAttributes:b];
    }];
    return CGImageRetain(img.CGImage);
}

/// How loud each frame is (0 under -48 dBFS, 1 from -12 dBFS), then three envelopes, one per circle: each rises
/// fast and falls slowly, at its own pace, so they move apart.
static float *VPRings(const float *pcm, size_t n, double rate, int frames) {
    float *e = calloc((size_t)frames * 3, sizeof(float));
    if (!e) return NULL;
    const float attack[3] = {0.55f, 0.35f, 0.22f}, release[3] = {0.16f, 0.10f, 0.06f};
    float env[3] = {0};
    for (int f = 0; f < frames; f++) {
        size_t a = (size_t)((double)f * rate / kVPFPS), b = MIN(n, (size_t)((double)(f + 1) * rate / kVPFPS));
        double sum = 0;
        for (size_t i = a; i < b; i++) sum += (double)pcm[i] * pcm[i];
        double rms = b > a ? sqrt(sum / (b - a)) : 0, db = 20 * log10(rms + 1e-9);
        float x = (float)MAX(0, MIN(1, (db + 48) / 36));
        for (int k = 0; k < 3; k++) {
            env[k] += (x - env[k]) * (x > env[k] ? attack[k] : release[k]);
            e[f * 3 + k] = env[k];
        }
    }
    return e;
}

/// Frame f: the colour, the three circles, the picture with its ring, the text.
static void VPDrawFrame(CGContextRef c, UIColor *bg, CGImageRef face, CGImageRef text, const float *env, int f) {
    CGFloat side = 2 * kVPR + 10, cx = kVPW / 2.0, cy = kVPH / 2.0;
    CGContextSetFillColorWithColor(c, bg.CGColor);
    CGContextFillRect(c, CGRectMake(0, 0, kVPW, kVPH));
    CGContextSetFillColorWithColor(c, [UIColor colorWithWhite:1 alpha:0.16].CGColor);
    double t = (double)f / kVPFPS;
    for (int k = 0; k < 3; k++) {
        float e = env[f * 3 + k];
        double angle = t * (0.6 + 0.25 * k) + k * 2.094;
        CGFloat r = kVPR + 4 + 34 * e;  // hidden under the light ring when quiet
        CGFloat x = cx + cos(angle) * 24 * e, y = cy + sin(angle) * 24 * e;
        CGContextFillEllipseInRect(c, CGRectMake(x - r, y - r, 2 * r, 2 * r));
    }
    CGContextDrawImage(c, CGRectMake(cx - side / 2, cy - side / 2, side, side), face);
    CGContextDrawImage(c, CGRectMake(0, 0, kVPW, kVPH), text);
}

/// The video (no sound), 1280x720 at 30 frames a second, H.264, a key frame every 2 s.
static BOOL VPRender(UIImage *avatar, const float *pcm, size_t n, double rate, NSURL *out, BOOL (^cancelled)(void), void (^progress)(float)) {
    double seconds = n / rate;
    int frames = MAX(1, (int)ceil(seconds * kVPFPS));
    float *env = VPRings(pcm, n, rate, frames);
    if (!env) return NO;
    UIColor *bg = VPBackground(avatar);
    CGImageRef face = VPFace(avatar), text = VPOverlay(seconds);
    BOOL ok = NO;
    [NSFileManager.defaultManager removeItemAtURL:out error:nil];
    NSError *error = nil;
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:out fileType:AVFileTypeMPEG4 error:&error];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey : AVVideoCodecTypeH264,
        AVVideoWidthKey : @(kVPW),
        AVVideoHeightKey : @(kVPH),
        AVVideoCompressionPropertiesKey : @{
            AVVideoAverageBitRateKey : @1500000,
            AVVideoMaxKeyFrameIntervalKey : @(2 * kVPFPS),
            AVVideoExpectedSourceFrameRateKey : @(kVPFPS),
            AVVideoProfileLevelKey : AVVideoProfileLevelH264HighAutoLevel,
        },
    }];
    input.expectsMediaDataInRealTime = NO;
    AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor
        assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
                                   sourcePixelBufferAttributes:@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
                                                                 (id)kCVPixelBufferWidthKey : @(kVPW),
                                                                 (id)kCVPixelBufferHeightKey : @(kVPH)}];
    if (writer && [writer canAddInput:input]) {
        [writer addInput:input];
        if ([writer startWriting]) {
            [writer startSessionAtSourceTime:kCMTimeZero];
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            ok = YES;
            for (int f = 0; f < frames && ok; f++) {
                if (cancelled()) {
                    ok = NO;
                    break;
                }
                for (int wait = 0; !input.readyForMoreMediaData; wait++) {
                    if (wait > 5000 || writer.status != AVAssetWriterStatusWriting) {
                        ok = NO;
                        break;
                    }
                    usleep(2000);
                }
                if (!ok) break;
                CVPixelBufferRef pb = NULL;
                if (!adaptor.pixelBufferPool || CVPixelBufferPoolCreatePixelBuffer(NULL, adaptor.pixelBufferPool, &pb) != kCVReturnSuccess || !pb) {
                    ok = NO;
                    break;
                }
                CVPixelBufferLockBaseAddress(pb, 0);
                CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pb), kVPW, kVPH, 8, CVPixelBufferGetBytesPerRow(pb), cs,
                                                       kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
                if (c) {
                    VPDrawFrame(c, bg, face, text, env, f);
                    CGContextRelease(c);
                }
                CVPixelBufferUnlockBaseAddress(pb, 0);
                if (!c || ![adaptor appendPixelBuffer:pb withPresentationTime:CMTimeMake(f, kVPFPS)]) ok = NO;
                CVPixelBufferRelease(pb);
                if (progress && f % kVPFPS == 0) progress((float)f / frames);
            }
            CGColorSpaceRelease(cs);
            [input markAsFinished];
            if (ok) {
                dispatch_semaphore_t done = dispatch_semaphore_create(0);
                [writer endSessionAtSourceTime:CMTimeMake(frames, kVPFPS)];
                [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
                dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
                ok = writer.status == AVAssetWriterStatusCompleted;
            } else {
                [writer cancelWriting];
            }
        }
    }
    if (!ok) VPLog(@"render failed: status %ld %@ %@", (long)writer.status, writer.error ?: error, input ? @"" : @"no input");
#ifdef PIKO_DEV
    // Emulators have no H.264 encoder: a dev build saves one frame as Documents/piko-card-frame.png and carries on
    // with Documents/piko-card-test.bin when it is there.
    {
        NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        int f = MIN(frames - 1, kVPFPS * 2);
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef c = CGBitmapContextCreate(NULL, kVPW, kVPH, 8, 0, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGColorSpaceRelease(cs);
        if (c) {
            VPDrawFrame(c, bg, face, text, env, f);
            CGImageRef img = CGBitmapContextCreateImage(c);
            [UIImagePNGRepresentation([UIImage imageWithCGImage:img]) writeToURL:[docs URLByAppendingPathComponent:@"piko-card-frame.png"] atomically:YES];
            CGImageRelease(img);
            CGContextRelease(c);
        }
        NSURL *test = [docs URLByAppendingPathComponent:@"piko-card-test.bin"];
        if (!ok && [NSFileManager.defaultManager fileExistsAtPath:test.path]) {
            [NSFileManager.defaultManager removeItemAtURL:out error:nil];
            ok = [NSFileManager.defaultManager copyItemAtURL:test toURL:out error:nil];
            VPLog(@"dev: card replaced by piko-card-test.bin (%d)", ok);
        }
    }
#endif
    CGImageRelease(face);
    CGImageRelease(text);
    free(env);
    return ok;
}

/// The picture video and the audio in one .mp4, nothing re-encoded.
static BOOL VPMux(NSURL *video, NSURL *audio, NSURL *out) {
    AVURLAsset *v = [AVURLAsset URLAssetWithURL:video options:nil], *a = [AVURLAsset URLAssetWithURL:audio options:nil];
    AVAssetTrack *vt = [v tracksWithMediaType:AVMediaTypeVideo].firstObject, *at = [a tracksWithMediaType:AVMediaTypeAudio].firstObject;
    if (!vt || !at) return NO;
    AVMutableComposition *comp = [AVMutableComposition composition];
    CMTimeRange range = CMTimeRangeMake(kCMTimeZero, CMTimeMinimum(v.duration, a.duration));
    NSError *e = nil;
    if (![[comp addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid] insertTimeRange:range ofTrack:vt atTime:kCMTimeZero error:&e] ||
        ![[comp addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid] insertTimeRange:range ofTrack:at atTime:kCMTimeZero error:&e])
        return NO;
    AVAssetExportSession *ex = [AVAssetExportSession exportSessionWithAsset:comp presetName:AVAssetExportPresetPassthrough];
    [NSFileManager.defaultManager removeItemAtURL:out error:nil];
    ex.outputURL = out;
    ex.outputFileType = AVFileTypeMPEG4;
    ex.shouldOptimizeForNetworkUse = YES;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [ex exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (ex.status != AVAssetExportSessionStatusCompleted) VPLog(@"mux failed: %@", ex.error);
    return ex.status == AVAssetExportSessionStatusCompleted;
}

#pragma mark - The composer

static UIViewController *VPComposer(UIView *view) {
    Class cls = NSClassFromString(@"T1TweetComposeViewController");
    for (UIResponder *r = view; r; r = r.nextResponder)
        if (cls && [r isKindOfClass:cls]) return (UIViewController *)r;
    return nil;
}

static id VPAccount(UIViewController *composer) {
    Ivar iv = composer ? class_getInstanceVariable(composer.class, "_account") : NULL;
    return iv ? object_getIvar(composer, iv) : nil;
}

static id VPCall(id obj, NSString *sel) {
    SEL s = NSSelectorFromString(sel);
    return [obj respondsToSelector:s] ? ((id (*)(id, SEL))objc_msgSend)(obj, s) : nil;
}

static UIImage *VPImageOf(UIView *v) {
    if ([v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image) return ((UIImageView *)v).image;
    id c = v.layer.contents;
    if (c && CFGetTypeID((__bridge CFTypeRef)c) == CGImageGetTypeID()) return [UIImage imageWithCGImage:(__bridge CGImageRef)c];
    return nil;
}

/// The picture the composer shows next to the text (its avatar view), or nil.
static UIImage *VPShownAvatar(UIViewController *composer) {
    UIView *root = VPCall(composer, @"morphAvatarView");
    if (![root isKindOfClass:UIView.class]) return nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        UIView *v = queue.firstObject;
        [queue removeObjectAtIndex:0];
        UIImage *img = VPImageOf(v);
        if (img && img.size.width >= 16) return img;
        [queue addObjectsFromArray:v.subviews];
    }
    return nil;
}

static NSString *VPURLString(id v) {
    return [v isKindOfClass:NSURL.class] ? [(NSURL *)v absoluteString] : [v isKindOfClass:NSString.class] && [v hasPrefix:@"http"] ? v : nil;
}

#ifdef PIKO_DEV
static void VPDumpGetters(id obj, NSString *tag) {
    for (Class k = [obj class]; k && k != NSObject.class; k = class_getSuperclass(k)) {
        unsigned n = 0;
        Method *m = class_copyMethodList(k, &n);
        for (unsigned i = 0; i < n; i++) {
            NSString *sel = NSStringFromSelector(method_getName(m[i])), *l = sel.lowercaseString;
            if (([l containsString:@"image"] || [l containsString:@"avatar"] || [l containsString:@"url"]) && ![sel containsString:@":"])
                VPLog(@"%@ %s %@ %s", tag, class_getName(k), sel, method_getTypeEncoding(m[i]));
        }
        free(m);
    }
}
#endif

/// The address of the signed-in account's picture, in X's 400x400 size, or nil (main thread).
static NSURL *VPAvatarURL(UIViewController *composer) {
    id user = VPCall(VPAccount(composer), @"user");
    id entity = VPCall(user, @"profileImageMediaEntity");
    NSString *s = nil;
    for (id obj in @[ entity ?: NSNull.null, user ?: NSNull.null ]) {
        for (NSString *sel in @[ @"mediaURLString", @"mediaURL", @"mediaURLHTTPS", @"profileImageURLString", @"profileImageURL", @"imageURLString", @"imageURL", @"URLString", @"url" ]) {
            s = VPURLString(VPCall(obj, sel));
            if (s && (obj == entity || [s containsString:@"profile_images"])) break;
            s = nil;
        }
        if (s) break;
    }
    if (!s) {
#ifdef PIKO_DEV
        VPDumpGetters(entity, @"entity");
#endif
        return nil;
    }
    for (NSString *size in @[ @"_normal.", @"_bigger.", @"_mini.", @"_x96.", @"_200x200." ])
        s = [s stringByReplacingOccurrencesOfString:size withString:@"_400x400."];
    return [NSURL URLWithString:s];
}

/// The picture for the card: X's 400x400 copy when it comes within 5 s, else the one the composer shows (any thread).
static UIImage *VPAvatar(NSURL *url, UIImage *shown) {
    if (url) {
        __block UIImage *img = nil;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        cfg.timeoutIntervalForRequest = 5;
        [[[NSURLSession sessionWithConfiguration:cfg] dataTaskWithURL:url completionHandler:^(NSData *data, __unused NSURLResponse *r, __unused NSError *e) {
            img = data ? [UIImage imageWithData:data] : nil;
            dispatch_semaphore_signal(done);
        }] resume];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC));
        VPLog(@"avatar: %@ from X's image server", img ? NSStringFromCGSize(img.size) : @"none");
        if (img) return img;
    }
    VPLog(@"avatar: shown %@", shown ? NSStringFromCGSize(shown.size) : @"none");
    return shown;
}

/// Premium (blue check) accounts can post videos longer than 2:20.
static BOOL VPPremium(UIViewController *composer) {
#ifdef PIKO_DEV
    // Documents/piko-vp-nopremium: a dev build treats the account as one without Premium (the 2:20 choice).
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    if ([NSFileManager.defaultManager fileExistsAtPath:[docs URLByAppendingPathComponent:@"piko-vp-nopremium"].path]) return NO;
#endif
    id account = VPAccount(composer);
    for (NSString *sel in @[ @"isBlueVerified", @"isPremiumTierUser", @"isVerifiedPremiumTierUser" ]) {
        SEL s = NSSelectorFromString(sel);
        if ([account respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(account, s)) return YES;
    }
    return NO;
}

/// X's own quality setting for a video that is already encoded: keep it as it is (TTMVideoExportQuality passthrough).
static NSInteger VPPassthrough(void) {
    Class cls = NSClassFromString(@"TTMAssetVideoFile");
    SEL q = NSSelectorFromString(@"passthroughVideoExportQuality");
    Method m = cls ? class_getClassMethod(cls, q) : NULL;
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    return t && strchr("qQlL", t[0]) ? ((NSInteger (*)(id, SEL))objc_msgSend)(cls, q) : 0;
}

/// The clip as X's video attachment (TTMAssetVideoFile), made the way X makes one for a picked video.
static id VPVideoAsset(UIViewController *composer, NSURL *url) {
    id account = VPAccount(composer);
    SEL f = NSSelectorFromString(@"twitterMediaAssetVideoFileWithPath:stripAudioTrack:videoExportQuality:localIdentifier:sourceType:");
    Method m = account ? class_getInstanceMethod([account class], f) : NULL;
    if (m) {
        // only with the arguments this code passes: a path, a BOOL, a number, an object, a number
        const char want[] = {'@', 'B', 'q', '@', 'q'};
        BOOL fits = method_getNumberOfArguments(m) == 7;
        for (unsigned i = 0; fits && i < 5; i++) {
            char t[8] = {0};
            method_getArgumentType(m, i + 2, t, sizeof t);
            fits = t[0] == want[i] || (want[i] == 'q' && strchr("qQlL", t[0]));
        }
        VPLog(@"factory %s fits %d", method_getTypeEncoding(m), fits);
        if (!fits) m = NULL;
    }
    id asset = nil;
    if (m) {
        NSInteger quality = VPPassthrough();
        asset = ((id (*)(id, SEL, NSString *, BOOL, NSInteger, NSString *, NSUInteger))objc_msgSend)(account, f, url.path, NO, quality, nil, 0);
        VPLog(@"asset from account (quality %ld): %@", (long)quality, NSStringFromClass([asset class]));
    }
    Class cls = NSClassFromString(@"TTMAssetVideoFile");
    if (!asset && [cls instancesRespondToSelector:NSSelectorFromString(@"initWithPermanentFile:")]) {
        asset = ((id (*)(id, SEL, NSString *))objc_msgSend)([cls alloc], NSSelectorFromString(@"initWithPermanentFile:"), url.path);
        VPLog(@"asset from initWithPermanentFile: %@", NSStringFromClass([asset class]));
    }
    return asset;
}

static BOOL VPAttach(UIViewController *composer, NSURL *url) {
    SEL drop = NSSelectorFromString(@"composeDropManager:didDropVideoFile:");
    if (!composer || ![composer respondsToSelector:drop]) return NO;
    Ivar iv = class_getInstanceVariable(composer.class, "_dropManager");
    id manager = iv ? object_getIvar(composer, iv) : nil;
    @try {
        id asset = VPVideoAsset(composer, url);
        if (!asset) return NO;
        VPLog(@"asset filePath %@", [VPCall(asset, @"filePath") lastPathComponent]);
        ((void (*)(id, SEL, id, id))objc_msgSend)(composer, drop, manager, asset);
        VPLog(@"attached %@ (manager %@)", url.lastPathComponent, NSStringFromClass([manager class]));
        return YES;
    } @catch (NSException *e) {
        VPLog(@"attach threw %@", e);
        return NO;
    }
}

#pragma mark - The recording bar

/// The microphone's level, scrolling right to left like X Chat's recorder.
@interface PikoVPMeter : UIView
- (void)push:(float)level;
@end

@implementation PikoVPMeter {
    float _levels[200];
    int _count;
}
- (void)push:(float)level {
    if (_count == 200) {
        memmove(_levels, _levels + 1, sizeof(float) * 199);
        _count--;
    }
    _levels[_count++] = level;
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGFloat bar = 3, gap = 2, h = self.bounds.size.height, x = self.bounds.size.width - bar;
    CGContextSetFillColorWithColor(c, VPBlue().CGColor);
    for (int i = _count - 1; i >= 0 && x >= 0; i--, x -= bar + gap) {
        CGFloat bh = MAX(bar, _levels[i] * h);
        CGContextAddPath(c, [UIBezierPath bezierPathWithRoundedRect:CGRectMake(x, (h - bh) / 2, bar, bh) cornerRadius:bar / 2].CGPath);
    }
    CGContextFillPath(c);
}
@end

@class PikoVPSession;
static PikoVPSession *gVPCurrent;

@interface PikoVPBar : UIView
@property (nonatomic, weak) PikoVPSession *session;
@end

@interface PikoVPSession : NSObject <AVAudioRecorderDelegate>
- (instancetype)initWithFooter:(UIView *)footer composer:(UIViewController *)composer;
- (void)begin;
- (void)cancel;
@end

@implementation PikoVPSession {
    __weak UIView *_footer;
    __weak UIViewController *_composer;
    PikoVPBar *_bar;
    UIView *_dot;
    UILabel *_timer, *_status;
    PikoVPMeter *_meter;
    UIActivityIndicatorView *_spinner;
    UIButton *_done;
    AVAudioRecorder *_recorder;
    NSURL *_take;
    NSTimer *_tick;
    CFAbsoluteTime _started;
    BOOL _running, _stopping, _fake, _idleWas;
    volatile BOOL _cancelled;
    NSString *_category, *_mode;
    AVAudioSessionCategoryOptions _options;
}

- (instancetype)initWithFooter:(UIView *)footer composer:(UIViewController *)composer {
    if ((self = [super init])) {
        _footer = footer;
        _composer = composer;
    }
    return self;
}

- (UIButton *)icon:(NSString *)symbol color:(UIColor *)color label:(NSString *)label action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setImage:[UIImage systemImageNamed:symbol withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold]]
       forState:UIControlStateNormal];
    b.tintColor = color;
    b.accessibilityLabel = label;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    return b;
}

/// The bar, over the composer's buttons, in the colour behind them.
- (void)buildBar {
    UIView *footer = _footer;
    _bar = [[PikoVPBar alloc] initWithFrame:footer.bounds];
    _bar.session = self;
    _bar.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UIColor *bg = nil;
    for (UIView *v = footer; v && !bg; v = v.superview)
        if (v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor) > 0.9) bg = v.backgroundColor;
    _bar.backgroundColor = bg ?: UIColor.systemBackgroundColor;
    UIButton *cancel = [self icon:@"xmark" color:UIColor.secondaryLabelColor label:PikoString(@"piko_voice_post_cancel") action:@selector(cancel)];
    _done = [self icon:@"checkmark.circle.fill" color:VPBlue() label:PikoString(@"piko_voice_post_done") action:@selector(stop)];
    _dot = [UIView new];
    _dot.backgroundColor = VPRed();
    _dot.layer.cornerRadius = 5;
    _dot.translatesAutoresizingMaskIntoConstraints = NO;
    _timer = [UILabel new];
    _timer.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightMedium];
    _timer.textColor = UIColor.labelColor;
    _timer.text = VPLength(0);
    _timer.translatesAutoresizingMaskIntoConstraints = NO;
    [_timer setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _meter = [PikoVPMeter new];
    _meter.backgroundColor = UIColor.clearColor;
    _meter.translatesAutoresizingMaskIntoConstraints = NO;
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.hidesWhenStopped = YES;
    _spinner.translatesAutoresizingMaskIntoConstraints = NO;
    _status = [UILabel new];
    _status.font = [UIFont systemFontOfSize:14];
    _status.textColor = UIColor.secondaryLabelColor;
    _status.hidden = YES;
    _status.adjustsFontSizeToFitWidth = YES;
    _status.minimumScaleFactor = 0.7;
    _status.translatesAutoresizingMaskIntoConstraints = NO;
    for (UIView *v in @[ cancel, _dot, _timer, _meter, _spinner, _status, _done ]) [_bar addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [cancel.leadingAnchor constraintEqualToAnchor:_bar.leadingAnchor constant:12],
        [cancel.centerYAnchor constraintEqualToAnchor:_bar.centerYAnchor],
        [cancel.widthAnchor constraintEqualToConstant:36],
        [_dot.leadingAnchor constraintEqualToAnchor:cancel.trailingAnchor constant:8],
        [_dot.centerYAnchor constraintEqualToAnchor:_bar.centerYAnchor],
        [_dot.widthAnchor constraintEqualToConstant:10],
        [_dot.heightAnchor constraintEqualToConstant:10],
        [_timer.leadingAnchor constraintEqualToAnchor:_dot.trailingAnchor constant:8],
        [_timer.centerYAnchor constraintEqualToAnchor:_bar.centerYAnchor],
        [_meter.leadingAnchor constraintEqualToAnchor:_timer.trailingAnchor constant:12],
        [_meter.trailingAnchor constraintEqualToAnchor:_done.leadingAnchor constant:-12],
        [_meter.centerYAnchor constraintEqualToAnchor:_bar.centerYAnchor],
        [_meter.heightAnchor constraintEqualToConstant:28],
        [_spinner.leadingAnchor constraintEqualToAnchor:_timer.trailingAnchor constant:12],
        [_spinner.centerYAnchor constraintEqualToAnchor:_bar.centerYAnchor],
        [_status.leadingAnchor constraintEqualToAnchor:_spinner.trailingAnchor constant:8],
        [_status.trailingAnchor constraintEqualToAnchor:_bar.trailingAnchor constant:-12],
        [_status.centerYAnchor constraintEqualToAnchor:_bar.centerYAnchor],
        [_done.trailingAnchor constraintEqualToAnchor:_bar.trailingAnchor constant:-12],
        [_done.centerYAnchor constraintEqualToAnchor:_bar.centerYAnchor],
        [_done.widthAnchor constraintEqualToConstant:40],
    ]];
    [footer addSubview:_bar];
}

- (void)begin {
    gVPCurrent = self;
    VPCleanup();
    [self buildBar];
    _take = [VPDir() URLByAppendingPathComponent:[NSString stringWithFormat:@"take-%lld.caf", (long long)(NSDate.date.timeIntervalSince1970 * 1000)]];
    AVAudioSession *s = AVAudioSession.sharedInstance;
    _category = s.category, _mode = s.mode, _options = s.categoryOptions;
    NSError *e = nil;
    [s setCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeDefault
           options:AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetooth error:&e];
    [s setActive:YES error:&e];
    _recorder = [[AVAudioRecorder alloc] initWithURL:_take settings:@{
        AVFormatIDKey : @(kAudioFormatLinearPCM),
        AVSampleRateKey : @48000,
        AVNumberOfChannelsKey : @1,
        AVLinearPCMBitDepthKey : @16,
        AVLinearPCMIsFloatKey : @NO,
        AVLinearPCMIsBigEndianKey : @NO,
    } error:&e];
    _recorder.delegate = self;
    _recorder.meteringEnabled = YES;
    BOOL ok = _recorder && [_recorder recordForDuration:kVPMax];
#ifdef PIKO_DEV
    // Emulators have no microphone: a dev build carries on with Documents/piko-voice-test.m4a as the take.
    if (!ok && [NSFileManager.defaultManager fileExistsAtPath:[self devTake].path]) ok = _fake = YES;
#endif
    VPLog(@"record: %d (fake %d) %@", ok, _fake, e);
    if (!ok) {
        PikoToast(PikoString(@"piko_voice_post_error_record"));
        [self close];
        return;
    }
    _running = YES;
    _started = CFAbsoluteTimeGetCurrent();
    _idleWas = UIApplication.sharedApplication.idleTimerDisabled;
    UIApplication.sharedApplication.idleTimerDisabled = YES;
    __weak typeof(self) weakSelf = self;
    _tick = [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(__unused NSTimer *t) { [weakSelf onTick]; }];
}

#ifdef PIKO_DEV
- (NSURL *)devTake {
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    return [docs URLByAppendingPathComponent:@"piko-voice-test.m4a"];
}
#endif

- (NSTimeInterval)elapsed {
    return _fake ? CFAbsoluteTimeGetCurrent() - _started : _recorder.currentTime;
}

- (void)onTick {
    if (!_running) return;
    _timer.text = VPLength(self.elapsed);
    float level = 0;
    if (!_fake) {
        [_recorder updateMeters];
        level = MAX(0, MIN(1, ([_recorder peakPowerForChannel:0] + 50) / 50));
    }
    [_meter push:level];
    _dot.alpha = fmod(CFAbsoluteTimeGetCurrent() - _started, 1.0) < 0.5 ? 1 : 0.3;
    if (_fake && self.elapsed >= kVPMax) [self stop];
}

- (void)audioRecorderDidFinishRecording:(AVAudioRecorder *)recorder successfully:(BOOL)flag {
    if (_stopping || !_running) return;
    // reached 10:00
    PikoToast(PikoString(@"piko_voice_post_max"));
    [self stop];
}

/// X's audio setup back (deactivating can block for a moment: not on the main thread).
- (void)restoreAudio {
    if (!_category) return;
    NSString *category = _category, *mode = _mode ?: AVAudioSessionModeDefault;
    AVAudioSessionCategoryOptions options = _options;
    _category = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        AVAudioSession *s = AVAudioSession.sharedInstance;
        [s setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
        [s setCategory:category mode:mode options:options error:nil];
    });
}

- (void)endRecording {
    _running = NO;
    _stopping = YES;
    [_tick invalidate];
    _tick = nil;
    if (_recorder.isRecording) [_recorder stop];
    [self restoreAudio];
}

- (void)cancel {
    _cancelled = YES;
    [self endRecording];
    [NSFileManager.defaultManager removeItemAtURL:_take error:nil];
    [self close];
}

/// The bar goes, the composer's buttons come back.
- (void)close {
    [_tick invalidate];
    _tick = nil;
    PikoVPBar *bar = _bar;
    _bar = nil;
    bar.session = nil;
    [bar removeFromSuperview];
    if (_idleWas == NO) UIApplication.sharedApplication.idleTimerDisabled = NO;
    if (gVPCurrent == self) gVPCurrent = nil;
}

- (void)say:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_cancelled) self->_status.text = text;
    });
}

- (void)stop {
    if (!_running || _cancelled) return;
    NSTimeInterval seconds = self.elapsed;
    [self endRecording];
    NSURL *take = _take;
#ifdef PIKO_DEV
    if ([NSFileManager.defaultManager fileExistsAtPath:[self devTake].path]) {
        take = [self devTake];
        VPLog(@"dev: the take is piko-voice-test.m4a");
    } else
#endif
    if (seconds < 1) {
        PikoToast(PikoString(@"piko_voice_post_too_short"));
        [self cancel];
        return;
    }
    _dot.hidden = YES;
    _meter.hidden = YES;
    _done.hidden = YES;
    [_spinner startAnimating];
    _status.hidden = NO;
    _status.text = PikoString(@"piko_voice_post_cleaning");
    NSURL *avatarURL = VPAvatarURL(_composer);
    UIImage *shown = VPShownAvatar(_composer);
    BOOL premium = VPPremium(_composer);
    VPLog(@"premium %d, avatar url %d", premium, avatarURL != nil);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self makeFrom:take avatar:VPAvatar(avatarURL, shown) premium:premium];
    });
}

/// Clean-up, then (asking first when over 2:20) audio, video, and into the post.
- (void)makeFrom:(NSURL *)take avatar:(UIImage *)avatar premium:(BOOL)premium {
    size_t n = 0;
    double rate = 0, before = 0;
    BOOL cut = NO, denoised = NO;
    NSArray<NSNumber *> *joins = nil;
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    float *pcm = PikoVoicePostClean(take, &n, &rate, &before, &cut, &denoised, &joins);
    if (take == _take) [NSFileManager.defaultManager removeItemAtURL:_take error:nil];
    if (!pcm || _cancelled) {
        free(pcm);
        if (!_cancelled) [self fail:@"piko_voice_post_error_prepare"];
        return;
    }
    double gain = VPLevel(pcm, n, rate), after = n / rate;
    VPLog(@"clean: %.2f -> %.2f s, cut %d, denoised %d, gain %+.1f dB, %.0f ms", before, after, cut, denoised, gain,
          (CFAbsoluteTimeGetCurrent() - t0) * 1000);
    if (after > kVPLimit && !premium) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self askTooLong:pcm count:n rate:rate before:before cut:cut joins:joins avatar:avatar]; });
        return;
    }
    [self finish:pcm count:n rate:rate before:before cut:cut avatar:avatar kept:NO];
}

/// Over 2:20 without Premium: the first 2:20 (ending at a pause, nothing re-encoded by X) or X's own trimmer.
- (void)askTooLong:(float *)pcm count:(size_t)n rate:(double)rate before:(double)before cut:(BOOL)cut joins:(NSArray<NSNumber *> *)joins avatar:(UIImage *)avatar {
    UIViewController *composer = _composer;
    if (_cancelled || !composer.view.window) {
        free(pcm);
        [self close];
        return;
    }
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:VPText(@"piko_voice_post_too_long", @[ VPLength(n / rate) ])
                                                        preferredStyle:UIAlertControllerStyleAlert];
    void (^go)(BOOL) = ^(BOOL first) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            size_t m = n;
            if (first) m = [PikoVPSession firstOf:pcm count:n rate:rate joins:joins];
            [self finish:pcm count:m rate:rate before:before cut:cut avatar:avatar kept:first];
        });
    };
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_voice_post_keep_first") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) { go(YES); }]];
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_voice_post_trim") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *x) { go(NO); }]];
    [a addAction:[UIAlertAction actionWithTitle:PikoString(@"piko_voice_post_cancel") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *x) {
        free(pcm);
        [self close];
    }]];
    [composer presentViewController:a animated:YES completion:nil];
}

/// The first 2:20, ending at the last join (a cut pause) in its final 30 s, else at 2:20; the last 30 ms faded out.
+ (size_t)firstOf:(float *)pcm count:(size_t)n rate:(double)rate joins:(NSArray<NSNumber *> *)joins {
    size_t max = (size_t)((kVPLimit - 0.1) * rate), end = max;
    for (NSNumber *j in joins) {
        size_t at = (size_t)llround(j.doubleValue * rate);
        if (at > 0 && at <= max && at + (size_t)(30 * rate) >= max) end = at;
    }
    end = MIN(end, n);
    size_t fade = MIN(end, (size_t)(rate * 0.03));
    for (size_t i = 0; i < fade; i++) pcm[end - fade + i] *= 1.0f - (i + 1.0f) / fade;
    return end;
}

- (void)finish:(float *)pcm count:(size_t)n rate:(double)rate before:(double)before cut:(BOOL)cut avatar:(UIImage *)avatar kept:(BOOL)kept {
    long long stamp = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    NSURL *dir = VPDir();
    NSURL *audio = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"voice-%lld.m4a", stamp]];
    NSURL *video = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"card-%lld.mp4", stamp]];
    NSURL *out = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"voice-post-%lld.mp4", stamp]];
    double after = n / rate;
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    BOOL ok = PikoVoicePostEncode(pcm, n, rate, audio);
    if (ok && !_cancelled) {
        NSString *making = PikoString(@"piko_voice_post_video");
        [self say:making];
        __weak typeof(self) weakSelf = self;
        ok = VPRender(avatar, pcm, n, rate, video, ^BOOL { PikoVPSession *me = weakSelf; return !me || me->_cancelled; },
                      ^(float f) { [weakSelf say:[NSString stringWithFormat:@"%@ %d%%", making, (int)lroundf(f * 100)]]; });
    }
    free(pcm);
    ok = ok && !_cancelled && VPMux(video, audio, out);
    [NSFileManager.defaultManager removeItemAtURL:audio error:nil];
    [NSFileManager.defaultManager removeItemAtURL:video error:nil];
    VPLog(@"clip: ok %d, %.2f s, %lld bytes, %.0f ms", ok, after,
          [[NSFileManager.defaultManager attributesOfItemAtPath:out.path error:nil] fileSize], (CFAbsoluteTimeGetCurrent() - t0) * 1000);
    if (_cancelled) {
        [NSFileManager.defaultManager removeItemAtURL:out error:nil];
        return;
    }
    if (!ok) {
        [NSFileManager.defaultManager removeItemAtURL:out error:nil];
        [self fail:@"piko_voice_post_error_prepare"];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_cancelled) return;
        UIViewController *composer = self->_composer;
        [self close];
        VPLog(@"attaching %@ to %@", out.lastPathComponent, NSStringFromClass(composer.class));
        if (!VPAttach(composer, out)) {
            PikoToast(PikoString(@"piko_voice_post_error_attach"));
            return;
        }
        if (kept) PikoToast(VPText(@"piko_voice_post_kept", @[ VPLength(after) ]));
        else if (cut) PikoToast(VPText(@"piko_voice_post_ready", @[ VPLength(before), VPLength(after) ]));
    });
}

- (void)fail:(NSString *)key {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_cancelled) return;
        PikoToast(PikoString(key));
        [self close];
    });
}

@end

@implementation PikoVPBar
- (void)willMoveToWindow:(UIWindow *)window {
    [super willMoveToWindow:window];
    // The composer closed: drop everything.
    if (!window && self.window) [self.session cancel];
}
@end

#pragma mark - The microphone button

/// The microphone: recording starts at once (after the permission, the first time).
static void VPRecord(UIView *footer) {
    UIViewController *composer = VPComposer(footer);
    if (!composer || gVPCurrent) return;
    void (^start)(void) = ^{
        if (gVPCurrent || !footer.window) return;
        [[[PikoVPSession alloc] initWithFooter:footer composer:composer] begin];
    };
    AVAudioSession *s = AVAudioSession.sharedInstance;
    switch (s.recordPermission) {
        case AVAudioSessionRecordPermissionGranted:
            start();
            break;
        case AVAudioSessionRecordPermissionUndetermined: {
            [s requestRecordPermission:^(BOOL granted) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (granted) start();
                    else PikoToast(PikoString(@"piko_voice_post_permission"));
                });
            }];
            break;
        }
        default:
#ifdef PIKO_DEV
            start();
#else
            PikoToast(PikoString(@"piko_voice_post_permission"));
#endif
            break;
    }
}

/// The same size as its neighbours, whatever the bar asks.
@interface PikoVPMicButton : UIButton
@property (nonatomic) CGSize size;
@property (nonatomic, weak) UIView *footer;
@end

@implementation PikoVPMicButton
- (CGSize)intrinsicContentSize {
    return CGSizeEqualToSize(self.size, CGSizeZero) ? [super intrinsicContentSize] : self.size;
}
- (CGSize)sizeThatFits:(CGSize)size {
    return CGSizeEqualToSize(self.size, CGSizeZero) ? [super sizeThatFits:size] : self.size;
}
- (void)tapped {
    VPRecord(self.footer);
}
@end

static BOOL VPIsGIF(UIView *v) {
    NSString *s = [NSString stringWithFormat:@"%@ %@", v.accessibilityIdentifier ?: @"", v.accessibilityLabel ?: @""].lowercaseString;
    return [s containsString:@"gif"];
}

static void (*VPOrigSetLeading)(UIView *, SEL, NSArray *);
static void VPSetLeading(UIView *self, SEL _cmd, NSArray *views) {
    @try {
        NSUInteger gif = NSNotFound;
        BOOL has = NO;
        for (NSUInteger i = 0; i < views.count; i++) {
            if ([views[i] isKindOfClass:PikoVPMicButton.class]) has = YES;
            else if (gif == NSNotFound && [views[i] isKindOfClass:UIView.class] && VPIsGIF(views[i])) gif = i;
        }
        if (!has && gif != NSNotFound && [PikoDefaults() boolForKey:@"voice_post_composer_button"]) {
            UIView *g = views[gif];
            PikoVPMicButton *mic = objc_getAssociatedObject(self, kVPMicKey);
            if (!mic) {
                mic = [PikoVPMicButton buttonWithType:UIButtonTypeSystem];
                mic.footer = self;
                [mic addTarget:mic action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
                mic.accessibilityLabel = PikoString(@"piko_voice_post_title");
                objc_setAssociatedObject(self, kVPMicKey, mic, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CGSize size = g.bounds.size;
            if (size.width < 1) size = g.intrinsicContentSize;
            if (size.width < 1 || size.height < 1) size = CGSizeMake(44, 44);
            mic.size = size;
            mic.frame = (CGRect){CGPointZero, size};
            mic.tintColor = g.tintColor;
            CGFloat pt = 20;
            if ([g isKindOfClass:UIButton.class]) {
                UIImage *gi = [(UIButton *)g imageForState:UIControlStateNormal];
                if (gi.size.height > 8) pt = gi.size.height * 0.72;
            }
            [mic setImage:[UIImage systemImageNamed:@"mic" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightRegular]]
                 forState:UIControlStateNormal];
            NSMutableArray *a = [views mutableCopy];
            [a insertObject:mic atIndex:gif + 1];
            views = a;
            VPLog(@"mic after %@ (%lu views, size %@)", g.accessibilityLabel ?: g.accessibilityIdentifier, (unsigned long)a.count, NSStringFromCGSize(size));
            // Opened from Piko settings: start right away.
            if (gVPAutoStart && CFAbsoluteTimeGetCurrent() - gVPAutoStart < 20) {
                gVPAutoStart = 0;
                __weak UIView *weakBar = self;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (weakBar) VPRecord(weakBar);
                });
            }
        }
    } @catch (__unused NSException *e) {
    }
    VPOrigSetLeading(self, _cmd, views);
}

void PikoVoicePostOpen(void) {
    gVPAutoStart = CFAbsoluteTimeGetCurrent();
    UIWindow *key = nil;
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)sc).windows)
                if (w.isKeyWindow) key = w;
    void (^open)(void) = ^{
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"twitter://post"] options:@{} completionHandler:^(BOOL ok) {
            VPLog(@"open composer: %d", ok);
            if (!ok) PikoToast(PikoString(@"piko_voice_post_error_record"));
        }];
    };
    UIViewController *root = key.rootViewController;
    if (root.presentedViewController) [root dismissViewControllerAnimated:YES completion:open];
    else open();
}

__attribute__((constructor)) static void VPInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        Class bar = NSClassFromString(@"TFNButtonBarView");
        Method m = bar ? class_getInstanceMethod(bar, NSSelectorFromString(@"setLeadingViews:")) : NULL;
        if (!m) return;
        VPOrigSetLeading = (void *)method_getImplementation(m);
        if (!class_addMethod(bar, method_getName(m), (IMP)VPSetLeading, method_getTypeEncoding(m)))
            method_setImplementation(m, (IMP)VPSetLeading);
    });
}
