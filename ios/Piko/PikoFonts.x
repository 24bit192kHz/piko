// Android's default (MISC_FONT off: X's af_ui_chirp_enabled flag false) draws X with the system font instead of
// Chirp. X for iOS loads Chirp by face name (Chirp-Regular, Chirp-Bold…); each is handed back as the system font
// of the same weight and size. NeoFreeBird's custom fonts, when picked, still replace whatever comes out here.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "PikoMenu.h"

static UIFontWeight PFWeight(double wght) {
    if (wght >= 850) return UIFontWeightBlack;
    if (wght >= 750) return UIFontWeightHeavy;
    if (wght >= 650) return UIFontWeightBold;
    if (wght >= 550) return UIFontWeightSemibold;
    if (wght >= 450) return UIFontWeightMedium;
    if (wght >= 350) return UIFontWeightRegular;
    if (wght >= 250) return UIFontWeightLight;
    return UIFontWeightThin;
}

// wght: the weight axis X asked for (Chirp UI VF), or 0 to read it from the face name (Chirp-Bold…).
static UIFont *PFSystem(NSString *name, CGFloat size, double wght) {
    if (![name hasPrefix:@"Chirp"]) return nil;
    static NSMutableSet *seen;
    if (!seen) seen = [NSMutableSet set];
    if (![seen containsObject:name]) {
        [seen addObject:name];
        PikoMenuLog([NSString stringWithFormat:@"font: system font for %@ (wght %.0f)", name, wght]);
    }
    if (wght <= 0) {
        NSRange r = [name rangeOfString:@"_wght"];
        if (r.location != NSNotFound) {
            // ChirpUIVF202601_wght2BC0000_…: the axis value in 16.16 fixed point, hex.
            unsigned long long v = 0;
            [[NSScanner scannerWithString:[name substringFromIndex:NSMaxRange(r)]] scanHexLongLong:&v];
            wght = v / 65536.0;
        }
    }
    if (wght <= 0) {
        NSString *n = name.lowercaseString;
        wght = [n containsString:@"black"] ? 900 : [n containsString:@"heavy"] || [n containsString:@"extrabold"] ? 800
             : [n containsString:@"semibold"] ? 600 : [n containsString:@"bold"] ? 700 : [n containsString:@"medium"] ? 500
             : [n containsString:@"light"] ? 300 : [n containsString:@"thin"] ? 200 : 400;
    }
    UIFont *f = [UIFont systemFontOfSize:size > 0 ? size : UIFont.systemFontSize weight:PFWeight(wght)];
    if ([name containsString:@"Italic"]) {
        UIFontDescriptor *d = [f.fontDescriptor fontDescriptorWithSymbolicTraits:f.fontDescriptor.symbolicTraits | UIFontDescriptorTraitItalic];
        if (d) f = [UIFont fontWithDescriptor:d size:f.pointSize];
    }
    return f;
}

/// NeoFreeBird's own fonts (its "custom fonts" setting) replace X's: X's path stays then.
static BOOL PFNFBFonts(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"custom_fonts"];
}

#ifdef PIKO_DEV
static void PFTime(NSString *what, CFAbsoluteTime t, UIFont *f) {
    static NSMutableSet *seen;
    if (!seen) seen = [NSMutableSet set];
    if ([seen containsObject:what]) return;
    [seen addObject:what];
    PikoMenuLog([NSString stringWithFormat:@"font direct: %@ -> %@ %.1f (%.2f ms)", what, f.fontName, f.pointSize, (CFAbsoluteTimeGetCurrent() - t) * 1000]);
}
#endif

// X scales its Dynamic Type fonts by its own rule (TAEFontSettings: 26 pt is 27 pt at the default text size).
// It is read from X itself, off the main thread: two sizes through X's own catalog give the offset and how it
// grows; that first call also does X's one-time font registration there instead of on the main thread.
static dispatch_group_t gPFScale;
static CGFloat gPFScaleA, gPFScaleB; // X's size for 17 and for 34

static void PFMeasureScale(void);

static CGFloat PFScaled(CGFloat size) {
    if (!gPFScale) return 0;
    if (dispatch_group_wait(gPFScale, dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC)) != 0) return 0;
    if (gPFScaleA <= 0 || gPFScaleB <= 0) return 0;
    // Linear through X's two answers (a constant offset at the default text size).
    CGFloat slope = (gPFScaleB - gPFScaleA) / 17.0;
    return round(gPFScaleA + (size - 17) * slope);
}

// X's design-system fonts. X builds them from Chirp, registering its font files the first time (~150 ms on the main
// thread before the first frame, then ~4 ms a font); they become the system font here anyway, so they are made as
// such at once and X's font files are never loaded.
%hook XFontCatalog
+ (UIFont *)customFontOfSize:(CGFloat)size weight:(NSInteger)weight scalesWithDynamicType:(BOOL)scales {
    // X's weight tokens: 1 regular, 2 medium, 3 bold, 4 heavy.
    static NSString *const faces[] = { nil, @"Chirp-Regular", @"Chirp-Medium", @"Chirp-Bold", @"Chirp-Heavy" };
    if (PFNFBFonts() || weight < 1 || weight > 4 || size <= 0) return %orig;
#ifdef PIKO_DEV
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
#endif
    CGFloat pointSize = scales ? PFScaled(size) : size;
#ifdef PIKO_DEV
    if (scales) PikoMenuLog([NSString stringWithFormat:@"font: scaled %.1f -> %.1f", size, pointSize]);
#endif
    if (pointSize <= 0) return %orig;
    UIFont *f = PFSystem(faces[weight], pointSize, 0);
#ifdef PIKO_DEV
    PFTime([NSString stringWithFormat:@"catalog %.1f/%ld/%d", size, (long)weight, scales], t, f);
#endif
    return f;
}
%end


%hook UIFont
+ (UIFont *)tfn_fontWithName:(NSString *)name size:(CGFloat)size {
    if (PFNFBFonts() || ![name hasPrefix:@"Chirp"]) return %orig;
    return PFSystem(name, size, 0) ?: %orig;
}

+ (UIFont *)fontWithName:(NSString *)name size:(CGFloat)size {
    return PFSystem(name, size, 0) ?: %orig;
}
+ (UIFont *)fontWithDescriptor:(UIFontDescriptor *)descriptor size:(CGFloat)size {
    NSString *name = descriptor.fontAttributes[UIFontDescriptorNameAttribute];
    NSDictionary *attrs = descriptor.fontAttributes;
    if (![name isKindOfClass:NSString.class]) name = attrs[UIFontDescriptorFamilyAttribute];
    NSDictionary *axes = attrs[@"NSCTFontVariationAttribute"];
    double wght = [axes isKindOfClass:NSDictionary.class] ? [axes[@(0x77676874)] doubleValue] : 0; // 'wght'
    UIFont *f = [name isKindOfClass:NSString.class] ? PFSystem(name, size ?: [attrs[UIFontDescriptorSizeAttribute] doubleValue], wght) : nil;
    return f ?: %orig;
}
%end

#ifdef PIKO_DEV
static void PFLogOnce(NSString *key, NSString *line) {
    static NSMutableSet *seen;
    if (!seen) seen = [NSMutableSet set];
    if ([seen containsObject:key]) return;
    [seen addObject:key];
    PikoMenuLog(line);
}
static NSString *PFDescribe(UIFont *f) {
    NSDictionary *traits = [f.fontDescriptor objectForKey:UIFontDescriptorTraitsAttribute];
    return [NSString stringWithFormat:@"%@ %.1f w%.3f", f.fontName, f.pointSize, [traits[UIFontWeightTrait] doubleValue]];
}
static void PFCollect(UIView *v, NSCountedSet *out) {
    UIFont *f = nil;
    if ([v respondsToSelector:@selector(font)]) {
        id x = [(id)v font];
        if ([x isKindOfClass:UIFont.class]) f = x;
    }
    if ([v respondsToSelector:@selector(attributedText)]) {
        NSAttributedString *a = [(id)v attributedText];
        if ([a isKindOfClass:NSAttributedString.class] && a.length) {
            id x = [a attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
            if ([x isKindOfClass:UIFont.class]) f = x;
        }
    }
    if (f) [out addObject:[NSString stringWithFormat:@"%@ (%@)", f.familyName, NSStringFromClass(v.class)]];
    static int dumped;
    if (f && [f.familyName hasPrefix:@"Chirp"] && dumped++ < 3)
        PikoMenuLog([NSString stringWithFormat:@"font chirp: name=%@ size=%.1f attrs=%@", f.fontName, f.pointSize, f.fontDescriptor.fontAttributes]);
    for (UIView *s in v.subviews) PFCollect(s, out);
}

%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSCountedSet *set = [NSCountedSet set];
        for (UIWindow *w in UIApplication.sharedApplication.windows) PFCollect(w, set);
        for (NSString *s in set) PikoMenuLog([NSString stringWithFormat:@"font in use: %@ x%lu", s, (unsigned long)[set countForObject:s]]);
    });
}
#endif

static void PFMeasureScale(void) {
    Class catalog = objc_getClass("XFontCatalog");
    SEL sel = @selector(customFontOfSize:weight:scalesWithDynamicType:);
    if (!catalog || PFNFBFonts()) return;
    dispatch_group_t group = dispatch_group_create();
    dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        typedef UIFont *(*Orig)(id, SEL, CGFloat, NSInteger, BOOL);
        Orig orig = (Orig)_logos_meta_orig$_ungrouped$XFontCatalog$customFontOfSize$weight$scalesWithDynamicType$;
        if (!orig) return;
        CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
        gPFScaleA = orig(catalog, sel, 17, 1, YES).pointSize;
        gPFScaleB = orig(catalog, sel, 34, 1, YES).pointSize;
        PikoMenuLog([NSString stringWithFormat:@"font: X scales 17 -> %.1f, 34 -> %.1f (%.0f ms, background)", gPFScaleA, gPFScaleB, (CFAbsoluteTimeGetCurrent() - t) * 1000]);
    });
    gPFScale = group;
}

%hook TAEFontSettings
// X sets its text sizes up for its window: from then on its scaling can be read.
+ (void)initializeSettingsWithWindow:(id)window {
    %orig;
    PikoMenuLog(@"font: X's text sizes set up");
    PFMeasureScale();
}
+ (void)_fontSizeSettingsDidChange {
    %orig;
    PFMeasureScale();
}
%end
