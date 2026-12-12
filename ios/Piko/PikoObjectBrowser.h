// Android's ObjectBrowser (the share menu's "Piko debug" item): the post's object, its fields and methods.
#pragma once
#import <UIKit/UIKit.h>

/// A browser for `object` (its class chain's ivars with values, its methods; no-argument methods run on tap).
FOUNDATION_EXPORT UIViewController *PikoObjectBrowser(id object);
