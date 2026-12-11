#import <objc/runtime.h>

// Logos hooks without CydiaSubstrate/ElleKit (one dylib less to load and initialise at launch): the one call they
// make, with substrate's semantics. A method the class only inherits is added to it, its own one is replaced; the
// original is stored before the hook goes live.
__attribute__((visibility("hidden"))) void MSHookMessageEx(Class cls, SEL sel, IMP imp, IMP* result) {
    Method method = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!method) {
        if (result) *result = NULL;
        return;
    }
    if (result) *result = method_getImplementation(method);
    if (!class_addMethod(cls, sel, imp, method_getTypeEncoding(method))) {
        IMP old = method_setImplementation(method, imp);
        if (result) *result = old;
    }
}
