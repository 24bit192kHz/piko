// COUNTRY_SHOW_FLAGS (country_show_flags), as on Android (CountryFilter.decorate + CountryBadge): the author's
// country as a framed flag on the side of the name next to the profile picture. The flag emoji is cut to its
// visible pixels and drawn in a rounded frame of the handle's colour (1 pt line, padding 0.14 and corner
// radius 0.22 of the text size), as tall as the name's line; a region (no single country) gets the Android
// app's region tag (Piko.bundle/regions). The same flag in the name itself goes, so it is not there twice.
// An author whose country is not known yet is looked up (the shared cache, as on Android), and the flag is
// added when the answer arrives, not only after scrolling.
//
// X for iOS lays a post's header out in TTAStatusAuthorView, which sets the name with
// -applyLabel:withText:font:color: on its fullNameLabel. The frame goes in front of the name as a text
// attachment: the name's own writing direction then puts it beside the picture for a name written like the
// app's language, and after the name otherwise, as Android's badge list does.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoBridge.h"
#import "PikoLookup.h"
#import "PikoCore.h"

@interface TTAStatusAuthorView : UIView
@property (nonatomic, readonly) UILabel *fullNameLabel;
- (id)viewModel;
- (UIColor *)usernameColor;
- (void)_updateContent;
@end

static NSHashTable<UIView *> *gPFWaiting;  // author views whose country is being looked up

static NSString *PFTake(char *s) {
    if (!s) return nil;
    NSString *r = [NSString stringWithUTF8String:s];
    piko_free_string(s);
    return r.length ? r : nil;
}

static NSString *PFHandleOf(id vm) {
    @try {
        id user = [vm respondsToSelector:@selector(fromUser)] ? [vm performSelector:@selector(fromUser)] : nil;
        id name = [user respondsToSelector:@selector(username)] ? [user performSelector:@selector(username)] : nil;
        return [name isKindOfClass:NSString.class] && [name length] ? name : nil;
    } @catch (__unused id e) {
        return nil;
    }
}

static NSString *PFHandle(TTAStatusAuthorView *v) { return PFHandleOf([v viewModel]); }

#pragma mark - The framed flag

/// The flag drawn once in Apple's emoji font at 96 pt and cut to its visible pixels; the visible box in units of
/// the text size, relative to the pen (x) and the baseline (y, down).
@interface PFGlyph : NSObject
@property (nonatomic) UIImage *image;
@property (nonatomic) CGFloat top, width, height;
@end
@implementation PFGlyph
@end

static PFGlyph *PFGlyphOf(NSString *flag) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    id hit = [cache objectForKey:flag];
    if (hit) return hit == NSNull.null ? nil : hit;
    const CGFloat size = 96, m = 8;
    UIFont *font = [UIFont fontWithName:@"AppleColorEmoji" size:size] ?: [UIFont systemFontOfSize:size];
    NSDictionary *attrs = @{NSFontAttributeName: font};
    CGSize text = [flag sizeWithAttributes:attrs];
    size_t w = (size_t)ceil(text.width + 2 * m), h = (size_t)ceil(font.lineHeight + 2 * m);
    CGFloat base = m + font.ascender;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    PFGlyph *g = nil;
    if (ctx) {
        // UIKit drawing, top-left origin.
        CGContextTranslateCTM(ctx, 0, h);
        CGContextScaleCTM(ctx, 1, -1);
        UIGraphicsPushContext(ctx);
        [flag drawAtPoint:CGPointMake(m, m) withAttributes:attrs];
        UIGraphicsPopContext();
        const uint8_t *px = CGBitmapContextGetData(ctx);
        // The buffer's first row is the top of the drawing.
        long minX = w, minY = h, maxX = -1, maxY = -1;
        for (size_t y = 0; y < h; y++)
            for (size_t x = 0; x < w; x++)
                if (px[(y * w + x) * 4 + 3] > 10) {
                    minX = MIN(minX, (long)x); maxX = MAX(maxX, (long)x);
                    minY = MIN(minY, (long)y); maxY = MAX(maxY, (long)y);
                }
        if (maxX >= minX) {
            CGImageRef all = CGBitmapContextCreateImage(ctx);
            CGImageRef cut = CGImageCreateWithImageInRect(all, CGRectMake(minX, minY, maxX - minX + 1, maxY - minY + 1));
            g = [PFGlyph new];
            g.image = [UIImage imageWithCGImage:cut];
            g.top = (minY - base) / size;
            g.width = (maxX - minX + 1) / size;
            g.height = (maxY - minY + 1) / size;
            CGImageRelease(cut);
            CGImageRelease(all);
        }
        CGContextRelease(ctx);
    }
    [cache setObject:g ?: (id)NSNull.null forKey:flag];
    return g;
}

static UIImage *PFRegionIcon(NSString *kind) {
    NSString *path = [PikoBundle() pathForResource:[@"regions/" stringByAppendingString:kind] ofType:@"png"];
    UIImage *img = path ? [UIImage imageWithContentsOfFile:path] : nil;
    if (!img) img = [UIImage imageNamed:[@"regions/" stringByAppendingString:kind] inBundle:PikoBundle() compatibleWithTraitCollection:nil];
    return img;
}

/// The framed flag (or region tag) for this font and colour, with the attachment bounds that put it on the line.
static NSTextAttachment *PFFrame(NSString *flag, NSString *kind, UIFont *font, UIColor *color) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 256; });
    CGFloat r = 0, g = 0, b = 0, a = 0;
    [color getRed:&r green:&g blue:&b alpha:&a];
    NSString *key = [NSString stringWithFormat:@"%@|%@|%.2f|%.3f,%.3f,%.3f,%.3f", flag ?: @"", kind ?: @"", font.pointSize, r, g, b, a];
    NSTextAttachment *hit = [cache objectForKey:key];
    if (hit) return hit;

    CGFloat ts = font.pointSize, lineH = floor(font.ascender - font.descender);
    CGFloat stroke = 1, pad = ts * 0.14, radius = ts * 0.22;
    PFGlyph *glyph = flag ? PFGlyphOf(flag) : nil;
    UIImage *region = !flag && kind ? PFRegionIcon(kind) : nil;
    CGFloat w, h = lineH;
    if (glyph) w = round(glyph.width * ts + 2 * (pad + stroke));
    else if (region) w = round(round(ts * 0.78) * 1.5 + 2 * (pad + stroke));
    else return nil;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    UIImage *img = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(w, h) format:fmt]
        imageWithActions:^(__unused UIGraphicsImageRendererContext *c) {
        CGRect box;
        if (glyph) {
            // The flag where it would sit in the line of text (the image's top is the font's ascender).
            CGFloat gw = glyph.width * ts, gh = glyph.height * ts;
            CGFloat cy = font.ascender + (glyph.top + glyph.height / 2) * ts;
            [glyph.image drawInRect:CGRectMake(pad + stroke, cy - gh / 2, gw, gh)];
            box = CGRectMake(stroke / 2, cy - gh / 2 - pad, w - stroke, gh + 2 * pad);
        } else {
            CGFloat rh = round(ts * 0.78), rw = round(rh * 1.5);
            CGFloat frameH = MIN(lineH, rh + 2 * (pad + stroke));
            CGFloat t = round(frameH / 2 - rh / 2);
            [region drawInRect:CGRectMake(round(pad + stroke), t, rw, rh)];
            box = CGRectMake(stroke / 2, t - pad, w - stroke, rh + 2 * pad);
        }
        UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:box cornerRadius:radius];
        p.lineWidth = stroke;
        [color setStroke];
        [p stroke];
    }];
    NSTextAttachment *att = [NSTextAttachment new];
    att.image = img;
    att.bounds = CGRectMake(0, font.descender, w, h);
    [cache setObject:att forKey:key];
    return att;
}

#pragma mark - The name

static BOOL PFRegional(UTF32Char c) { return c >= 0x1F1E6 && c <= 0x1F1FF; }

static UTF32Char PFCodePoint(NSString *s, NSUInteger i) {
    unichar hi = [s characterAtIndex:i];
    if (CFStringIsSurrogateHighCharacter(hi) && i + 1 < s.length) {
        unichar lo = [s characterAtIndex:i + 1];
        if (CFStringIsSurrogateLowCharacter(lo)) return CFStringGetLongCharacterForSurrogatePair(hi, lo);
    }
    return hi;
}

/// The name without the flag the frame already shows (Android's withoutFlag): every copy of exactly that flag
/// goes, with one space next to it. Flags are pairs of regional letters counted from the start of a run. A name
/// that is only the flag keeps it.
static NSAttributedString *PFWithoutFlag(NSAttributedString *name, NSString *flag) {
    NSString *text = name.string;
    if (flag.length != 4 || text.length < 4 || ![text containsString:flag]) return name;
    NSMutableArray<NSValue *> *cut = [NSMutableArray array];
    NSUInteger i = 0, n = text.length;
    while (i < n) {
        UTF32Char cp = PFCodePoint(text, i);
        if (!PFRegional(cp)) { i += cp > 0xFFFF ? 2 : 1; continue; }
        // A pair of regional letters (an unpaired last letter is left alone).
        if (!PFRegional(i + 2 < n ? PFCodePoint(text, i + 2) : 0)) { i += 2; continue; }
        if ([[text substringWithRange:NSMakeRange(i, 4)] isEqualToString:flag]) {
            NSUInteger start = i, end = i + 4;
            // The space before may already be in the previous cut: ranges must not overlap.
            NSUInteger prevEnd = cut.count ? NSMaxRange(cut.lastObject.rangeValue) : 0;
            if (end < n && [text characterAtIndex:end] == ' ') end++;
            else if (start > prevEnd && [text characterAtIndex:start - 1] == ' ') start--;
            [cut addObject:[NSValue valueWithRange:NSMakeRange(start, end - start)]];
        }
        i += 4;
    }
    if (!cut.count) return name;
    NSMutableAttributedString *s = name.mutableCopy;
    for (NSValue *v in cut.reverseObjectEnumerator) [s deleteCharactersInRange:v.rangeValue];
    NSCharacterSet *ws = NSCharacterSet.whitespaceCharacterSet;
    while (s.length && [ws characterIsMember:[s.string characterAtIndex:0]]) [s deleteCharactersInRange:NSMakeRange(0, 1)];
    while (s.length && [ws characterIsMember:[s.string characterAtIndex:s.length - 1]]) [s deleteCharactersInRange:NSMakeRange(s.length - 1, 1)];
    return s.length ? s : name;
}

// X measures and truncates the name (a plain string) in its layout state, before any label is set. The name it
// measures starts with a placeholder as wide as the frame and a space: hair spaces between two invisible
// separators. The label then gets the frame in its place.
static NSString *const kPFMarkStart = @"⁣", *const kPFHair = @" ";

static NSLock *gPFLock;
#ifdef PIKO_DEV
static volatile int gPFn[8];  // performLayout, placed, label marked, label plain, stale yes, isValid calls, reloads
#define PFCOUNT(i) __sync_fetch_and_add(&gPFn[i], 1)
#else
#define PFCOUNT(i)
#endif
static UIFont *gPFNameFont;  // the name's font, as X last applied it

static UIFont *PFNameFont(UIFont *metricsFont) {
    [gPFLock lock];
    UIFont *f = gPFNameFont;
    [gPFLock unlock];
    if (f) return f;
    return [UIFont systemFontOfSize:metricsFont.pointSize ?: 15 weight:UIFontWeightBold];
}

/// The author's flag or region (out), or NO with a lookup queued when the country is not known yet.
static BOOL PFMarkFor(NSString *handle, NSString **flag, NSString **kind) {
    NSString *country = PFTake(piko_country_of(handle.UTF8String));
    if (!country) {
        PikoLookupRequest(handle);
        return NO;
    }
    *flag = PFTake(piko_flag_for(country.UTF8String));
    *kind = *flag ? nil : PFTake(piko_region_kind(country.UTF8String));
    return *flag || *kind;
}

static CGFloat PFFrameWidth(NSString *flag, NSString *kind, CGFloat ts) {
    CGFloat stroke = 1, pad = ts * 0.14;
    if (flag) {
        PFGlyph *g = PFGlyphOf(flag);
        return g ? round(g.width * ts + 2 * (pad + stroke)) : 0;
    }
    return kind ? round(round(ts * 0.78) * 1.5 + 2 * (pad + stroke)) : 0;
}

static BOOL PFHasMark(NSString *s) { return [s hasPrefix:kPFMarkStart]; }

/// The name with the placeholder in front, or nil when there is no flag (yet).
static NSString *PFPlaceholderName(NSString *name, NSString *handle, UIFont *metricsFont) {
    if (!name.length || PFHasMark(name)) return nil;
    NSString *flag = nil, *kind = nil;
    if (!PFMarkFor(handle, &flag, &kind)) return nil;
    UIFont *font = PFNameFont(metricsFont);
    CGFloat want = PFFrameWidth(flag, kind, font.pointSize) + [@" " sizeWithAttributes:@{NSFontAttributeName: font}].width;
    CGFloat hair = [kPFHair sizeWithAttributes:@{NSFontAttributeName: font}].width;
    if (want <= 0 || hair <= 0.05) return nil;
    NSUInteger n = (NSUInteger)ceil(want / hair);
    NSString *rest = PFWithoutFlag([[NSAttributedString alloc] initWithString:name], flag).string;
    return [NSString stringWithFormat:@"%@%@%@%@", kPFMarkStart, [@"" stringByPaddingToLength:n withString:kPFHair startingAtIndex:0], kPFMarkStart, rest];
}

/// Puts the frame where the placeholder is in the label X just set, or marks the view as waiting for a country.
static void PFDecorate(TTAStatusAuthorView *view, UILabel *label) {
    if (![PikoDefaults() boolForKey:@"country_show_flags"]) return;
    NSAttributedString *name = label.attributedText;
    if (!name.length) return;
    UIFont *font = [name attribute:NSFontAttributeName atIndex:name.length - 1 effectiveRange:NULL] ?: label.font;
    if (font) {
        [gPFLock lock];
        gPFNameFont = font;
        [gPFLock unlock];
    }
    NSString *handle = PFHandle(view);
    if (!handle) return;
    if (PFHasMark(name.string)) PFCOUNT(2); else PFCOUNT(3);
    if (!PFHasMark(name.string)) {
        // Laid out before the country was known: X lays it out again when it arrives.
        if (!gPFWaiting) gPFWaiting = [NSHashTable weakObjectsHashTable];
        [gPFWaiting addObject:view];
        PikoLookupRequest(handle);
        return;
    }
    [gPFWaiting removeObject:view];
    NSRange end = [name.string rangeOfString:kPFMarkStart options:0 range:NSMakeRange(1, name.length - 1)];
    if (end.location == NSNotFound) return;
    NSString *flag = nil, *kind = nil;
    if (!PFMarkFor(handle, &flag, &kind)) return;
    UIColor *color = [view respondsToSelector:@selector(usernameColor)] ? [view usernameColor] : nil;
    NSTextAttachment *att = PFFrame(flag, kind, font, color ?: [UIColor colorWithRed:0x71 / 255.0 green:0x76 / 255.0 blue:0x7B / 255.0 alpha:1]);
    if (!att) return;
    NSDictionary *attrs = [name attributesAtIndex:NSMaxRange(end) < name.length ? NSMaxRange(end) : 0 effectiveRange:NULL];
    NSMutableAttributedString *frame = [[NSAttributedString attributedStringWithAttachment:att] mutableCopy];
    [frame addAttributes:attrs range:NSMakeRange(0, frame.length)];
    [frame appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:attrs]];
    NSMutableAttributedString *out = name.mutableCopy;
    [out replaceCharactersInRange:NSMakeRange(0, NSMaxRange(end)) withAttributedString:frame];
    // No layout request here: X lays the header out after applying its labels (and its layout applies them).
    label.attributedText = out;
}

@interface TTAStatusAuthorViewLayoutState : NSObject
@property (nonatomic) NSString *fullName;
@property (nonatomic) id viewModel;
@property (nonatomic) id layoutMetrics;
@end

/// A state laid out before its author's country was known, which now is: X lays it out again.
static BOOL PFStale(TTAStatusAuthorViewLayoutState *state) {
    PFCOUNT(5);
    if (![state isKindOfClass:%c(TTAStatusAuthorViewLayoutState)] || ![PikoDefaults() boolForKey:@"country_show_flags"]) return NO;
    NSString *name = state.fullName;
    if (!name.length || PFHasMark(name)) return NO;
    NSString *handle = PFHandleOf(state.viewModel);
    if (!handle) return NO;
    NSString *country = PFTake(piko_country_of(handle.UTF8String));
    if (!country) return NO;
    BOOL stale = PFTake(piko_flag_for(country.UTF8String)) || PFTake(piko_region_kind(country.UTF8String));
    if (stale) PFCOUNT(4);
    return stale;
}

%hook TTAStatusAuthorViewLayoutDelegate

- (void)_performLayout:(TTAStatusAuthorViewLayoutState *)state hasSocialText:(BOOL)social timestamp:(id)timestamp width:(double)width cardAttachmentDecider:(id)decider {
    PFCOUNT(0);
    %orig;
}

- (BOOL)layoutState:(id)s isValidForViewModel:(id)vm options:(unsigned long long)o account:(id)a width:(double)w layoutMetrics:(id)m cardAttachmentDecider:(id)d {
    return %orig && !PFStale(s);
}
- (BOOL)layoutState:(id)s isValidForViewModel:(id)vm options:(unsigned long long)o account:(id)a displayType:(long long)t width:(double)w layoutMetrics:(id)m cardAttachmentDecider:(id)d hidesAdLabel:(BOOL)h {
    return %orig && !PFStale(s);
}
- (BOOL)layoutState:(id)s isValidForViewModel:(id)vm options:(unsigned long long)o account:(id)a displayType:(long long)t width:(double)w layoutMetrics:(id)m cardAttachmentDecider:(id)d hidesAdLabel:(BOOL)h hidesFullName:(BOOL)f {
    return %orig && !PFStale(s);
}
- (BOOL)layoutState:(id)s isValidForViewModel:(id)vm options:(unsigned long long)o account:(id)a displayType:(long long)t width:(double)w layoutMetrics:(id)m cardAttachmentDecider:(id)d hidesAdLabel:(BOOL)h hidesFullName:(BOOL)f hidesFollowControl:(BOOL)c {
    return %orig && !PFStale(s);
}

%end

%hook TTAStatusAuthorViewLayoutState

// X sets the name it is about to measure (in _performLayout:…, after the view model).
- (void)setFullName:(NSString *)name {
    if ([name isKindOfClass:NSString.class] && [PikoDefaults() boolForKey:@"country_show_flags"]) {
        NSString *handle = PFHandleOf(self.viewModel);
        id metrics = self.layoutMetrics;
        UIFont *mf = [metrics respondsToSelector:@selector(metricsFont)] ? [metrics performSelector:@selector(metricsFont)] : nil;
        NSString *placed = handle ? PFPlaceholderName(name, handle, mf) : nil;
        if (placed) {
            name = placed;
            PFCOUNT(1);
        }
    }
    %orig(name);
}

%end

%hook TTAStatusAuthorView

- (void)applyLabel:(UILabel *)label withText:(id)text font:(UIFont *)font color:(UIColor *)color {
    %orig;
    if (label == self.fullNameLabel) PFDecorate(self, label);
}

%end

static UITableView *PFTableOf(UIView *v) {
    for (UIView *p = v.superview; p; p = p.superview)
        if ([p isKindOfClass:UITableView.class]) return (UITableView *)p;
    return nil;
}

static UITableViewCell *PFCellOf(UIView *v) {
    for (UIView *p = v.superview; p; p = p.superview)
        if ([p isKindOfClass:UITableViewCell.class]) return (UITableViewCell *)p;
    return nil;
}

%ctor {
    gPFLock = [NSLock new];
#ifdef PIKO_DEV
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{
        NSString *line = [NSString stringWithFormat:@"performLayout %d placed %d labelMarked %d labelPlain %d stale %d isValid %d reloads %d waiting %lu\n",
                          gPFn[0], gPFn[1], gPFn[2], gPFn[3], gPFn[4], gPFn[5], gPFn[6], (unsigned long)gPFWaiting.count];
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        [line writeToFile:[docs stringByAppendingPathComponent:@"pikoflags.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
    dispatch_resume(timer);
    static dispatch_source_t gTimer;
    gTimer = timer;
    (void)gTimer;
#endif
    // Countries that arrived for headers on screen: their rows are bound again, and X lays the header out anew
    // (its state is no longer valid), now with the frame.
    [NSNotificationCenter.defaultCenter addObserverForName:PikoCountriesChangedNotification object:nil
                                                     queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *n) {
        if (!gPFWaiting.count || ![PikoDefaults() boolForKey:@"country_show_flags"]) return;
        NSMapTable<UITableView *, NSMutableSet<NSIndexPath *> *> *rows = [NSMapTable weakToStrongObjectsMapTable];
        for (TTAStatusAuthorView *v in gPFWaiting.allObjects) {
            if (!v.window) continue;
            NSString *h = PFHandle(v);
            NSString *c = h ? PFTake(piko_country_of(h.UTF8String)) : nil;
            if (!c) continue;
            [gPFWaiting removeObject:v];
            UITableView *t = PFTableOf(v);
            NSIndexPath *ip = t ? [t indexPathForCell:PFCellOf(v)] : nil;
            if (!ip) continue;
            NSMutableSet *set = [rows objectForKey:t] ?: [NSMutableSet set];
            [set addObject:ip];
            [rows setObject:set forKey:t];
        }
        for (UITableView *t in rows.keyEnumerator) {
            PFCOUNT(6);
            [UIView performWithoutAnimation:^{
                [t reloadRowsAtIndexPaths:[rows objectForKey:t].allObjects withRowAnimation:UITableViewRowAnimationNone];
            }];
        }
    }];
}
