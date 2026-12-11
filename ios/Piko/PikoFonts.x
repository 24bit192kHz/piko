// Android's default (MISC_FONT off: X's af_ui_chirp_enabled flag false) draws X with the system font instead of
// Chirp. X for iOS loads Chirp by face name (Chirp-Regular, Chirp-Bold…); each is handed back as the system font
// of the same weight and size. NeoFreeBird's custom fonts, when picked, still replace whatever comes out here.
#import <UIKit/UIKit.h>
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

%hook UIFont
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
