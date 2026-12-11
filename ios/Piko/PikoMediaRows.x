// Android's MEDIA_CAROUSEL / MEDIA_CAROUSEL_SMALL (MediaCarousel.java): every photo and video of a post at once,
// uncropped, in justified rows that fill the width (4 pt apart, each item at its own aspect ratio). The number
// of rows is picked as Android picks it: the block about as tall as X's media usually is (0.68 of the width),
// never taller than the screen leaves room for, no row thinner than 0.4 of the width when avoidable. Posts with
// more than 4 items always (media_carousel), 2 to 4 items too with media_carousel_small.
//
// X for iOS shows such posts in its own sideways carousel (TweetMediaAttachments.MultiMediaCarouselView): its
// height comes from +[MultiMediaCarouselView carouselHeightFor:…], which here returns the rows' height, and the
// carousel's own layout then puts each item (mediaViewAtIndex:) in its row with scrolling off. X's taps,
// media viewer and autoplay keep working on the items, which stay X's views. With NeoFreeBird's "disable media
// carousel" X shows its old cropped grid instead, as Android with the setting off.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoMenu.h"

static const CGFloat kSpacing = 4, kTargetRatio = 0.68, kMinRowRatio = 0.4, kReserved = 330;
enum { kMaxRows = 6, kMaxItems = 20 };

static BOOL PMRKey(NSString *key) {
    NSUserDefaults *d = PikoDefaults();
    return ![d objectForKey:key] || [d boolForKey:key];
}

static id PMRValue(id o, NSString *k) {
    if (!o || ![o respondsToSelector:NSSelectorFromString(k)]) return nil;
    @try { return [o valueForKey:k]; } @catch (__unused id e) { return nil; }
}

/// The media of the post a view model shows (the reposted post for a repost).
static NSArray *PMRMedia(id viewModel) {
    for (id o in @[ viewModel ?: NSNull.null, PMRValue(viewModel, @"status") ?: NSNull.null ]) {
        if (o == NSNull.null) continue;
        id shown = PMRValue(o, @"representedStatus") ?: PMRValue(o, @"retweetedStatus") ?: o;
        NSArray *media = PMRValue(PMRValue(shown, @"entities"), @"media");
        if ([media isKindOfClass:NSArray.class] && media.count) return media;
    }
    return nil;
}

/// Width / height of each item from its original size (kept within 1:3 and 3:1, 1 when unknown), or nil when
/// the post's media stay as X shows them.
static NSArray<NSNumber *> *PMRRatios(NSArray *media) {
    NSUInteger n = media.count;
    if (!PMRKey(@"media_carousel") || n < 2 || n > kMaxItems || (n <= 4 && !PMRKey(@"media_carousel_small"))) return nil;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"disable_media_carousel"]) return nil;
    NSMutableArray *r = [NSMutableArray array];
    for (id m in media) {
        CGSize s = CGSizeZero;
        for (NSString *k in @[ @"mediaDimensions", @"imageDimensions" ]) {
            if (![m respondsToSelector:NSSelectorFromString(k)]) continue;
            s = ((CGSize (*)(id, SEL))objc_msgSend)(m, NSSelectorFromString(k));
            if (s.width > 0 && s.height > 0) break;
        }
        CGFloat ratio = s.width > 0 && s.height > 0 ? s.width / s.height : 1;
        [r addObject:@(MAX(1.0 / 3, MIN(3.0, ratio)))];
    }
    return r;
}

/// Splits the items (in order) into `rows` rows whose ratio sums are as even as possible; starts[k] = first item.
static void PMRPartition(const CGFloat *r, int n, int rows, int *starts) {
    CGFloat prefix[kMaxItems + 1] = {0};
    for (int i = 0; i < n; i++) prefix[i + 1] = prefix[i] + r[i];
    CGFloat ideal = prefix[n] / rows;
    CGFloat cost[kMaxRows + 1][kMaxItems + 1];
    int cut[kMaxRows + 1][kMaxItems + 1];
    for (int k = 0; k <= rows; k++)
        for (int i = 0; i <= n; i++) { cost[k][i] = CGFLOAT_MAX; cut[k][i] = 0; }
    cost[0][0] = 0;
    for (int k = 1; k <= rows; k++)
        for (int i = k; i <= n; i++)
            for (int j = k - 1; j < i; j++) {
                if (cost[k - 1][j] == CGFLOAT_MAX) continue;
                CGFloat d = prefix[i] - prefix[j] - ideal, c = cost[k - 1][j] + d * d;
                if (c < cost[k][i]) { cost[k][i] = c; cut[k][i] = j; }
            }
    for (int k = rows, i = n; k >= 1; k--) { starts[k - 1] = cut[k][i]; i = cut[k][i]; }
}

static CGFloat PMRRowHeight(const CGFloat *r, int from, int to, CGFloat width) {
    CGFloat sum = 0;
    for (int i = from; i < to; i++) sum += r[i];
    return (width - kSpacing * (to - from - 1)) / sum;
}

/// The rows Android picks for these ratios at this width; returns the row count, fills starts.
static int PMRArrange(const CGFloat *r, int n, CGFloat width, int *bestStarts) {
    CGFloat screen = UIScreen.mainScreen.bounds.size.height;
    CGFloat target = kTargetRatio * width, maxHeight = MAX(kTargetRatio * width, screen - kReserved), minRow = kMinRowRatio * width;
    CGFloat bestScore = CGFLOAT_MAX;
    int best = 1;
    for (int rows = 1; rows <= MIN(n, kMaxRows); rows++) {
        int starts[kMaxRows];
        PMRPartition(r, n, rows, starts);
        CGFloat h = kSpacing * (rows - 1), thinnest = CGFLOAT_MAX;
        for (int k = 0; k < rows; k++) {
            CGFloat rh = PMRRowHeight(r, starts[k], k + 1 < rows ? starts[k + 1] : n, width);
            h += rh;
            thinnest = MIN(thinnest, rh);
        }
        CGFloat score = fabs(h - target) + (h > maxHeight ? 10 * (h - maxHeight) : 0) + (thinnest < minRow ? 5 * (minRow - thinnest) : 0);
        if (score < bestScore) {
            bestScore = score;
            best = rows;
            memcpy(bestStarts, starts, sizeof(int) * rows);
        }
    }
    return best;
}

/// The items' frames in a block of this width (and its total height).
static NSArray<NSValue *> *PMRFrames(NSArray<NSNumber *> *ratios, CGFloat width, CGFloat *height) {
    int n = (int)ratios.count;
    CGFloat r[kMaxItems];
    for (int i = 0; i < n; i++) r[i] = ratios[i].doubleValue;
    int starts[kMaxRows];
    int rows = PMRArrange(r, n, width, starts);
    NSMutableArray *frames = [NSMutableArray array];
    CGFloat y = 0;
    for (int k = 0; k < rows; k++) {
        int from = starts[k], to = k + 1 < rows ? starts[k + 1] : n;
        CGFloat h = PMRRowHeight(r, from, to, width), x = 0;
        for (int i = from; i < to; i++) {
            // The last item takes what rounding left, so the row ends exactly at the edge.
            CGFloat w = i + 1 == to ? width - x : round(r[i] * h);
            [frames addObject:[NSValue valueWithCGRect:CGRectMake(x, round(y), w, round(y + h) - round(y))]];
            x += w + kSpacing;
        }
        y += h + kSpacing;
    }
    if (height) *height = round(y - kSpacing);
    return frames;
}

static NSArray<NSNumber *> *PMRClamp(NSArray *ratios) {
    NSUInteger n = ratios.count;
    if (!PMRKey(@"media_carousel") || n < 2 || n > kMaxItems || (n <= 4 && !PMRKey(@"media_carousel_small"))) return nil;
    NSMutableArray *r = [NSMutableArray array];
    for (NSNumber *x in ratios) [r addObject:@(MAX(1.0 / 3, MIN(3.0, x.doubleValue > 0 ? x.doubleValue : 1)))];
    return r;
}

/// Width / height of an item of X's carousel (its TwitterMediaInfo).
static double PMRInfoRatio(id info) {
    for (NSString *path in @[ @"mediaEntity", @"entity", @"media" ]) {
        id m = PMRValue(info, path);
        if (!m) continue;
        for (NSString *k in @[ @"mediaDimensions", @"imageDimensions" ]) {
            if (![m respondsToSelector:NSSelectorFromString(k)]) continue;
            CGSize s = ((CGSize (*)(id, SEL))objc_msgSend)(m, NSSelectorFromString(k));
            if (s.width > 0 && s.height > 0) return s.width / s.height;
        }
    }
    for (NSString *k in @[ @"originalImageSize", @"mediaDimensions", @"imageDimensions", @"originalSize", @"size" ]) {
        if (![info respondsToSelector:NSSelectorFromString(k)]) continue;
        @try {
            id v = [info valueForKey:k];
            if ([v isKindOfClass:NSValue.class]) {
                CGSize s = [v CGSizeValue];
                if (s.width > 0 && s.height > 0) return s.width / s.height;
            }
        } @catch (__unused id e) {}
    }
    return 0;
}

%hook TweetMediaAttachments_MultiMediaCarouselView

+ (double)carouselHeightFor:(double)width heightRatio:(double)heightRatio maxItemWidthRatio:(double)maxItemWidthRatio maxHeightRatio:(double)maxHeightRatio mediaInfos:(NSArray *)infos {
    double h = %orig;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"disable_media_carousel"]) return h;
    NSMutableArray *ratios = [NSMutableArray array];
    for (id info in infos) [ratios addObject:@(PMRInfoRatio(info))];
    NSArray *r = PMRClamp(ratios);
#ifdef PIKO_DEV
    static int logged;
    if (logged++ < 4)
        PikoMenuLog([NSString stringWithFormat:@"media rows: X height %.1f for width %.1f, %lu infos (%@) ratios %@", h, width,
                     (unsigned long)infos.count, NSStringFromClass([infos.firstObject class]), [ratios componentsJoinedByString:@","]]);
#endif
    if (!r || width <= 0) return h;
    CGFloat rows = 0;
    PMRFrames(r, width, &rows);
    return rows;
}

+ (double)carouselHeightFor:(double)width heightRatio:(double)heightRatio maxItemWidthRatio:(double)maxItemWidthRatio maxHeightRatio:(double)maxHeightRatio itemAspectRatios:(NSArray *)ratios {
    double h = %orig;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"disable_media_carousel"]) return h;
    NSArray *r = PMRClamp(ratios);
#ifdef PIKO_DEV
    static int logged;
    if (logged++ < 4)
        PikoMenuLog([NSString stringWithFormat:@"media rows: X height %.1f for width %.1f, ratios %@", h, width, [ratios componentsJoinedByString:@","]]);
#endif
    if (!r || width <= 0) return h;
    CGFloat rows = 0;
    PMRFrames(r, width, &rows);
    return rows;
}

- (void)layoutSubviews {
    %orig;
    UIView *me = (UIView *)self;
    UIView *forward = me.superview;
    NSArray *ratios = PMRRatios(PMRMedia(PMRValue(forward, @"viewModel")));
    UIScrollView *scroll = nil;
    for (UIView *s in me.subviews)
        if ([s isKindOfClass:UIScrollView.class]) scroll = (UIScrollView *)s;
    if (!scroll) return;
    if (!ratios) {
        scroll.scrollEnabled = YES;
        return;
    }
    CGFloat width = me.bounds.size.width, height = 0;
    NSArray<NSValue *> *frames = PMRFrames(ratios, width, &height);
    // X's box may be a point off the rows' height: the rows stretch to it.
    CGFloat scale = height > 0 && me.bounds.size.height > 0 ? me.bounds.size.height / height : 1;
    scroll.scrollEnabled = NO;
    scroll.frame = me.bounds;
    scroll.contentInset = UIEdgeInsetsZero;
    scroll.contentSize = me.bounds.size;
    scroll.contentOffset = CGPointZero;
    for (NSUInteger i = 0; i < frames.count; i++) {
        UIView *v = ((id (*)(id, SEL, long long))objc_msgSend)(me, NSSelectorFromString(@"mediaViewAtIndex:"), (long long)i);
        if (![v isKindOfClass:UIView.class]) continue;
        CGRect f = frames[i].CGRectValue;
        f.origin.y = round(f.origin.y * scale);
        f.size.height = round(f.size.height * scale);
        if (v.superview != scroll) f = [scroll convertRect:f toView:v.superview];
        v.frame = f;
    }
#ifdef PIKO_DEV
    static NSMutableSet *seen;
    if (!seen) seen = [NSMutableSet set];
    NSString *sig = [NSString stringWithFormat:@"%lu %@", (unsigned long)frames.count, NSStringFromCGRect(me.bounds)];
    if (![seen containsObject:sig]) {
        [seen addObject:sig];
        NSMutableString *items = [NSMutableString string];
        for (NSUInteger i = 0; i < frames.count; i++) {
            UIView *v = ((id (*)(id, SEL, long long))objc_msgSend)(me, NSSelectorFromString(@"mediaViewAtIndex:"), (long long)i);
            [items appendFormat:@" [%@ %@ in %@]", NSStringFromClass([v class]), NSStringFromCGRect(v.frame), NSStringFromClass(v.superview.class)];
        }
        NSMutableString *subs = [NSMutableString string];
        for (UIView *sv in scroll.subviews) [subs appendFormat:@" %@%@", NSStringFromClass(sv.class), NSStringFromCGRect(sv.frame)];
        PikoMenuLog([NSString stringWithFormat:@"media rows: %@ (rows %.0f)%@ | scroll:%@", sig, height, items, subs]);
    }
#endif
}

%end

%ctor {
    Class carousel = objc_getClass("TweetMediaAttachments.MultiMediaCarouselView");
    if (carousel && objc_getClass("T1StatusPhotoVideoForwardView")) %init(TweetMediaAttachments_MultiMediaCarouselView = carousel);
}
