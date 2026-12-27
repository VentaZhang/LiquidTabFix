#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>

static const void *kLTFApplyingKey = &kLTFApplyingKey;

static BOOL LTFShouldEnableForCurrentProcess(void) {
    static BOOL enabled = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSBundle *mainBundle = [NSBundle mainBundle];
        NSString *bundlePath = mainBundle.bundlePath ?: @"";
        if ([bundlePath.pathExtension isEqualToString:@"appex"]) {
            enabled = NO;
            return;
        }

        NSString *bundleID = mainBundle.bundleIdentifier ?: @"";
        if (bundleID.length == 0) {
            enabled = NO;
            return;
        }

        // Skip SpringBoard, system apps, keyboards, and Apple internal UI services.
        if ([bundleID hasPrefix:@"com.apple."]) {
            enabled = NO;
            return;
        }

        enabled = YES;
    });
    return enabled;
}

static UIImage *LTFTransparentImage(void) {
    static UIImage *cachedImage = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
        format.scale = 1.0;
        format.opaque = NO;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1.0, 1.0) format:format];
        cachedImage = [renderer imageWithActions:^(UIGraphicsImageRendererContext *rendererContext) {
            [[UIColor clearColor] setFill];
            CGContextFillRect(rendererContext.CGContext, CGRectMake(0.0, 0.0, 1.0, 1.0));
        }];
    });
    return cachedImage;
}

static BOOL LTFStringContainsAny(NSString *haystack, NSArray<NSString *> *needles) {
    if (haystack.length == 0) {
        return NO;
    }
    for (NSString *needle in needles) {
        if ([haystack rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static BOOL LTFIsProtectedGlassClass(NSString *className) {
    static NSArray<NSString *> *glassTokens = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        glassTokens = @[
            @"Glass",
            @"Platter",
            @"Capsule",
            @"Portal",
            @"Liquid",
            @"Backdrop",
            @"VisualEffect",
            @"Floating"
        ];
    });
    return LTFStringContainsAny(className, glassTokens);
}

static BOOL LTFIsProtectedControlOrBadgeClass(NSString *className) {
    static NSArray<NSString *> *controlTokens = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        controlTokens = @[
            @"UITabBarButton",
            @"TabBarButton",
            @"Button",
            @"Badge",
            @"Label"
        ];
    });
    return LTFStringContainsAny(className, controlTokens);
}

static BOOL LTFIsProtectedView(UIView *view) {
    if (!view) {
        return YES;
    }
    if ([view isKindOfClass:[UIControl class]] ||
        [view isKindOfClass:[UILabel class]] ||
        [view isKindOfClass:[UIVisualEffectView class]]) {
        return YES;
    }
    NSString *className = NSStringFromClass([view class]);
    return LTFIsProtectedGlassClass(className) || LTFIsProtectedControlOrBadgeClass(className);
}

static BOOL LTFContainsProtectedDescendant(UIView *view, NSInteger depth) {
    if (!view || depth > 5) {
        return NO;
    }
    for (UIView *subview in view.subviews) {
        if (LTFIsProtectedView(subview)) {
            return YES;
        }
        if (LTFContainsProtectedDescendant(subview, depth + 1)) {
            return YES;
        }
    }
    return NO;
}

static BOOL LTFColorLooksOpaqueSolid(UIColor *color) {
    if (!color || [color isEqual:[UIColor clearColor]]) {
        return NO;
    }
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if ([color getRed:&red green:&green blue:&blue alpha:&alpha]) {
        return alpha > 0.85;
    }
    CGFloat white = 0.0;
    if ([color getWhite:&white alpha:&alpha]) {
        return alpha > 0.85;
    }
    CGColorRef cgColor = color.CGColor;
    if (cgColor != NULL) {
        return CGColorGetAlpha(cgColor) > 0.85;
    }
    return NO;
}

static BOOL LTFIsBarBackgroundView(UIView *view) {
    if (!view) {
        return NO;
    }
    NSString *className = NSStringFromClass([view class]);
    return ([className rangeOfString:@"_UIBarBackground" options:NSCaseInsensitiveSearch].location != NSNotFound);
}

static void LTFClearBarBackgroundChildren(UIView *container, NSInteger depth) {
    if (!container || depth > 4) {
        return;
    }
    for (UIView *child in container.subviews) {
        NSString *className = NSStringFromClass([child class]);
        if (LTFIsProtectedGlassClass(className) || [child isKindOfClass:[UIVisualEffectView class]]) {
            continue;
        }
        if (LTFIsBarBackgroundView(child)) {
            child.backgroundColor = [UIColor clearColor];
            LTFClearBarBackgroundChildren(child, depth + 1);
            continue;
        }
        if ([child isKindOfClass:[UIImageView class]]) {
            UIImageView *imageView = (UIImageView *)child;
            if (imageView.image != nil || LTFColorLooksOpaqueSolid(imageView.backgroundColor)) {
                imageView.backgroundColor = [UIColor clearColor];
                imageView.alpha = 0.0;
                imageView.hidden = YES;
            }
            continue;
        }
        if ([child isKindOfClass:[UIView class]]) {
            if (LTFContainsProtectedDescendant(child, 0)) {
                child.backgroundColor = [UIColor clearColor];
                LTFClearBarBackgroundChildren(child, depth + 1);
            } else if (LTFColorLooksOpaqueSolid(child.backgroundColor) ||
                       [className rangeOfString:@"Shadow" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                child.backgroundColor = [UIColor clearColor];
                child.alpha = 0.0;
                child.hidden = YES;
            } else {
                LTFClearBarBackgroundChildren(child, depth + 1);
            }
        }
    }
}

static void LTFStripOpaqueSubviews(UITabBar *tabBar) {
    CGFloat barWidth = CGRectGetWidth(tabBar.bounds);
    if (barWidth <= 1.0) {
        return;
    }

    for (UIView *subview in tabBar.subviews) {
        if (LTFIsBarBackgroundView(subview)) {
            subview.backgroundColor = [UIColor clearColor];
            LTFClearBarBackgroundChildren(subview, 0);
            continue;
        }

        if (LTFIsProtectedView(subview)) {
            continue;
        }

        CGFloat subWidth = CGRectGetWidth(subview.frame);
        CGFloat subHeight = CGRectGetHeight(subview.frame);
        BOOL isFullWidthStrip = (subWidth >= 0.9 * barWidth) && (subHeight >= 30.0);
        if (!isFullWidthStrip) {
            continue;
        }

        BOOL isOpaqueColor = LTFColorLooksOpaqueSolid(subview.backgroundColor);
        BOOL isOpaqueImage = ([subview isKindOfClass:[UIImageView class]] &&
                              ((UIImageView *)subview).image != nil);
        if (subview.alpha > 0.85 && !subview.hidden && (isOpaqueColor || isOpaqueImage)) {
            subview.backgroundColor = [UIColor clearColor];
            // Never hide a full-width wrapper that holds buttons, badges, or glass platters.
            if (!LTFContainsProtectedDescendant(subview, 0)) {
                subview.alpha = 0.0;
                subview.hidden = YES;
            }
        }
    }
}

static UITabBarAppearance *LTFMakeTransparentAppearance(UITabBarAppearance *source) {
    UITabBarAppearance *appearance = source ? [source copy] : [[UITabBarAppearance alloc] init];
    if ([appearance respondsToSelector:@selector(configureWithTransparentBackground)]) {
        [appearance configureWithTransparentBackground];
    }
    appearance.backgroundColor = [UIColor clearColor];
    appearance.shadowColor = [UIColor clearColor];
    appearance.backgroundImage = LTFTransparentImage();
    appearance.shadowImage = LTFTransparentImage();
    appearance.backgroundEffect = nil;
    return appearance;
}

static BOOL LTFAppearanceNeedsClearing(UITabBarAppearance *appearance) {
    if (!appearance) {
        return YES;
    }
    if (appearance.backgroundEffect != nil) {
        return YES;
    }
    if (LTFColorLooksOpaqueSolid(appearance.backgroundColor) ||
        LTFColorLooksOpaqueSolid(appearance.shadowColor)) {
        return YES;
    }
    return NO;
}

static void LTFApplyTransparentAppearance(UITabBar *tabBar) {
    if (!tabBar) {
        return;
    }
    if ([objc_getAssociatedObject(tabBar, kLTFApplyingKey) boolValue]) {
        return;
    }

    objc_setAssociatedObject(tabBar, kLTFApplyingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        tabBar.translucent = YES;
        tabBar.backgroundColor = [UIColor clearColor];
        tabBar.barTintColor = [UIColor clearColor];
        tabBar.backgroundImage = LTFTransparentImage();
        tabBar.shadowImage = LTFTransparentImage();

        if (@available(iOS 15.0, *)) {
            if ([tabBar respondsToSelector:@selector(standardAppearance)] &&
                [tabBar respondsToSelector:@selector(setStandardAppearance:)]) {
                UITabBarAppearance *currentStd = tabBar.standardAppearance;
                if (LTFAppearanceNeedsClearing(currentStd)) {
                    [tabBar setStandardAppearance:LTFMakeTransparentAppearance(currentStd)];
                }
            }
            if ([tabBar respondsToSelector:@selector(scrollEdgeAppearance)] &&
                [tabBar respondsToSelector:@selector(setScrollEdgeAppearance:)]) {
                UITabBarAppearance *currentEdge = tabBar.scrollEdgeAppearance;
                if (LTFAppearanceNeedsClearing(currentEdge)) {
                    [tabBar setScrollEdgeAppearance:LTFMakeTransparentAppearance(currentEdge)];
                }
            }
        }

        LTFStripOpaqueSubviews(tabBar);
    } @finally {
        objc_setAssociatedObject(tabBar, kLTFApplyingKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void LTFApplyEdgeToEdgeToController(UIViewController *vc) {
    if (!vc) {
        return;
    }
    if ([vc isKindOfClass:[UIAlertController class]]) {
        return;
    }
    if (vc.presentedViewController != nil) {
        return;
    }
    UIModalPresentationStyle style = vc.modalPresentationStyle;
    if (style == UIModalPresentationPopover || style == UIModalPresentationFormSheet) {
        return;
    }
    vc.edgesForExtendedLayout |= UIRectEdgeBottom;
    vc.extendedLayoutIncludesOpaqueBars = YES;
}

static void LTFEnableEdgeToEdgeForTabBarController(UITabBarController *tbc) {
    if (!tbc || tbc.presentedViewController != nil) {
        return;
    }
    LTFApplyEdgeToEdgeToController(tbc);
    for (UIViewController *vc in tbc.viewControllers) {
        LTFApplyEdgeToEdgeToController(vc);
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)vc;
            LTFApplyEdgeToEdgeToController(nav.topViewController);
        }
    }
}

%group LiquidTabFixHooks

%hook UITabBar

- (void)setTranslucent:(BOOL)translucent {
    %orig(YES);
}

- (void)setBackgroundImage:(UIImage *)image {
    %orig(LTFTransparentImage());
}

- (void)setShadowImage:(UIImage *)image {
    %orig(LTFTransparentImage());
}

- (void)setBarTintColor:(UIColor *)color {
    %orig([UIColor clearColor]);
}

- (void)setBackgroundColor:(UIColor *)color {
    %orig([UIColor clearColor]);
}

- (void)setStandardAppearance:(UITabBarAppearance *)appearance {
    if (@available(iOS 15.0, *)) {
        %orig(LTFMakeTransparentAppearance(appearance));
        return;
    }
    %orig(appearance);
}

- (void)setScrollEdgeAppearance:(UITabBarAppearance *)appearance {
    if (@available(iOS 15.0, *)) {
        %orig(LTFMakeTransparentAppearance(appearance));
        return;
    }
    %orig(appearance);
}

- (void)didMoveToWindow {
    %orig;
    if (self.window) {
        LTFApplyTransparentAppearance(self);
    }
}

- (void)layoutSubviews {
    %orig;
    LTFApplyTransparentAppearance(self);
}

%end

%hook UITabBarController

- (void)viewWillAppear:(BOOL)animated {
    %orig(animated);
    LTFEnableEdgeToEdgeForTabBarController(self);
}

- (void)viewDidLayoutSubviews {
    %orig;
    LTFEnableEdgeToEdgeForTabBarController(self);
}

%end

%end

%ctor {
    @autoreleasepool {
        if (LTFShouldEnableForCurrentProcess()) {
            %init(LiquidTabFixHooks);
        }
    }
}
