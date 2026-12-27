//
//  Tweak.xm
//  LiquidTabFix v2.0.1
//
//  Fixes in v2.0.1:
//  1. Eliminated UITabBar -layoutSubviews infinite loop (static transparent UIImage + strict idempotency + re-entrancy guard)
//  2. Added isHidden check before setHidden: on bottomEdgeEffect / _UIScrollPocket; scoped strictly to UIScrollView & UITabBar
//  3. Removed UIWindow -didMoveToWindow; narrowed & throttled UIWindow -traitCollectionDidChange:
//  4. True zero-overhead bypass when adaptiveDarkMode == NO across UIView/UILabel/UITextView/UITextField/WKWebView
//  5. Removed early NSUserDefaults call from %ctor (pure lazy loading)
//

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// MARK: - Constants & Preference Keys

static NSString * const kLTFKeyClearTabBar = @"LiquidTabFix.clearTabBarBackground";
static NSString * const kLTFKeyHideBottomEdge = @"LiquidTabFix.hideBottomEdgeEffect";
static NSString * const kLTFKeyAdaptiveDark = @"LiquidTabFix.adaptiveDarkMode";
static NSString * const kLTFPreferencesChangedNotification = @"LiquidTabFixPreferencesChangedNotification";

// Associated Object Keys
static const void *kLTFGestureInstalledKey = &kLTFGestureInstalledKey;
static const void *kLTFTabBarSavedStateKey = &kLTFTabBarSavedStateKey;
static const void *kLTFTabBarApplyingKey = &kLTFTabBarApplyingKey;
static const void *kLTFOrigHiddenKey = &kLTFOrigHiddenKey;
static const void *kLTFOrigAlphaKey = &kLTFOrigAlphaKey;
static const void *kLTFOrigBgColorKey = &kLTFOrigBgColorKey;
static const void *kLTFOrigTextColorKey = &kLTFOrigTextColorKey;
static const void *kLTFOrigUserInterfaceStyleKey = &kLTFOrigUserInterfaceStyleKey;
static const void *kLTFWebScriptInstalledKey = &kLTFWebScriptInstalledKey;
static const void *kLTFInsideSettingsKey = &kLTFInsideSettingsKey;

// Thread-local re-entrancy guard for dark-mode setters
static NSString * const kLTFApplyingDarkKey = @"kLTFApplyingDarkKey";
static BOOL gLTFRefreshScheduled = NO;

// MARK: - Forward Declarations

static void LTFRegisterDefaultsIfNeeded(void);
static BOOL LTFIsClearTabBarEnabled(void);
static BOOL LTFIsHideBottomEdgeEnabled(void);
static BOOL LTFIsAdaptiveDarkEnabled(void);

static UIImage *LTFSharedEmptyImage(void);
static BOOL LTFIsInsideSettingsView(UIView *view);
static BOOL LTFIsGlassOrPlatterView(UIView *view);
static BOOL LTFIsDarkModeForView(UIView *view);

static void LTFApplyClearTabBar(UITabBar *tabBar);
static void LTFApplyBottomEdgeEffectForScrollView(UIScrollView *scrollView);
static void LTFApplyBottomEdgeEffectForTabBar(UITabBar *tabBar);
static void LTFApplyAdaptiveDarkToView(UIView *view);
static void LTFRestoreAdaptiveDarkOnView(UIView *view);
static void LTFApplyDarkCSSToWebView(WKWebView *webView);
static void LTFRefreshViewTree(UIView *view, NSInteger depth);
static void LTFScheduleRefreshAllWindows(void);

// MARK: - Preferences (Pure Lazy Loading)

static void LTFRegisterDefaultsIfNeeded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *defaults = @{
            kLTFKeyClearTabBar: @YES,
            kLTFKeyHideBottomEdge: @YES,
            kLTFKeyAdaptiveDark: @NO
        };
        [[NSUserDefaults standardUserDefaults] registerDefaults:defaults];
    });
}

static BOOL LTFIsClearTabBarEnabled(void) {
    LTFRegisterDefaultsIfNeeded();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kLTFKeyClearTabBar];
}

static BOOL LTFIsHideBottomEdgeEnabled(void) {
    LTFRegisterDefaultsIfNeeded();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kLTFKeyHideBottomEdge];
}

static BOOL LTFIsAdaptiveDarkEnabled(void) {
    LTFRegisterDefaultsIfNeeded();
    return [[NSUserDefaults standardUserDefaults] boolForKey:kLTFKeyAdaptiveDark];
}

static UIImage *LTFSharedEmptyImage(void) {
    static UIImage *emptyImg = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        emptyImg = [[UIImage alloc] init];
    });
    return emptyImg;
}

// MARK: - Utility Guards

static BOOL LTFClassNameContains(id obj, NSArray<NSString *> *keywords) {
    if (!obj) return NO;
    NSString *clsName = NSStringFromClass([obj class]);
    if (!clsName) return NO;
    for (NSString *kw in keywords) {
        if ([clsName rangeOfString:kw options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static BOOL LTFIsInsideSettingsView(UIView *view) {
    UIView *cur = view;
    NSInteger guard = 0;
    while (cur && guard < 40) {
        if ([objc_getAssociatedObject(cur, kLTFInsideSettingsKey) boolValue]) {
            return YES;
        }
        cur = cur.superview;
        guard++;
    }
    return NO;
}

static BOOL LTFIsGlassOrPlatterView(UIView *view) {
    if (!view) return NO;
    if ([view isKindOfClass:[UIVisualEffectView class]]) return YES;
    static NSArray<NSString *> *glassKeywords = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        glassKeywords = @[
            @"Glass",
            @"Platter",
            @"Capsule",
            @"Liquid",
            @"Backdrop",
            @"Morph",
            @"Floating",
            @"UIScrollPocket",
            @"ScrollPocket",
            @"ScrollEdgeEffect",
            @"Blur"
        ];
    });
    return LTFClassNameContains(view, glassKeywords);
}

static BOOL LTFIsBadgeView(UIView *view) {
    if (!view) return NO;
    if (LTFClassNameContains(view, @[@"Badge"])) return YES;
    CGRect bounds = view.bounds;
    if (bounds.size.width > 0 && bounds.size.height > 0 &&
        bounds.size.width <= 22.0 && bounds.size.height <= 22.0) {
        return YES;
    }
    return NO;
}

static BOOL LTFIsRaisedCenterButton(UIView *subview, UITabBar *tabBar) {
    if (!subview || !tabBar) return NO;
    if (LTFIsGlassOrPlatterView(subview)) return YES;
    if (LTFIsBadgeView(subview)) return YES;

    CGRect frameInTabBar = [tabBar convertRect:subview.bounds fromView:subview];
    if (frameInTabBar.origin.y < -2.0) {
        return YES;
    }
    if ([subview isKindOfClass:[UIButton class]]) {
        return YES;
    }
    return NO;
}

static BOOL LTFIsDarkModeForView(UIView *view) {
    if (view) {
        UIUserInterfaceStyle style = view.traitCollection.userInterfaceStyle;
        if (style == UIUserInterfaceStyleDark) return YES;
        if (style == UIUserInterfaceStyleLight) return NO;
    }
    UIWindow *win = view.window;
    if (win) {
        UIUserInterfaceStyle style = win.traitCollection.userInterfaceStyle;
        if (style == UIUserInterfaceStyleDark) return YES;
        if (style == UIUserInterfaceStyleLight) return NO;
    }
    if (@available(iOS 13.0, *)) {
        UIUserInterfaceStyle screenStyle = [UITraitCollection currentTraitCollection].userInterfaceStyle;
        if (screenStyle == UIUserInterfaceStyleDark) return YES;
    }
    return NO;
}

static BOOL LTFIsApplyingDark(void) {
    return [[NSThread currentThread].threadDictionary[kLTFApplyingDarkKey] boolValue];
}

static void LTFSetApplyingDark(BOOL flag) {
    [NSThread currentThread].threadDictionary[kLTFApplyingDarkKey] = @(flag);
}

// MARK: - Feature 1: Clear Tab Bar Background (Idempotent & Re-entrancy Guarded)

@interface LTFTabBarSavedState : NSObject
@property (nonatomic, assign) BOOL translucent;
@property (nonatomic, strong) UIColor *backgroundColor;
@property (nonatomic, strong) UIColor *barTintColor;
@property (nonatomic, strong) UIImage *backgroundImage;
@property (nonatomic, strong) UIImage *shadowImage;
@property (nonatomic, strong) UITabBarAppearance *standardAppearance;
@property (nonatomic, strong) UITabBarAppearance *scrollEdgeAppearance;
@property (nonatomic, strong) UITabBarAppearance *cachedClearAppearance;
@property (nonatomic, strong) UITabBarAppearance *cachedClearScrollEdgeAppearance;
@end

@implementation LTFTabBarSavedState
@end

static UITabBarAppearance *LTFBuildTransparentTabBarAppearance(UITabBarAppearance *base) {
    UITabBarAppearance *appearance = base ? [base copy] : [[UITabBarAppearance alloc] init];
    [appearance configureWithTransparentBackground];
    appearance.backgroundColor = [UIColor clearColor];
    appearance.shadowColor = [UIColor clearColor];
    appearance.backgroundEffect = nil;
    UIImage *empty = LTFSharedEmptyImage();
    appearance.backgroundImage = empty;
    appearance.shadowImage = empty;
    return appearance;
}

static void LTFHideFlatBarBackgroundSubviews(UIView *container, UITabBar *tabBar, BOOL shouldClear) {
    if (!container) return;
    CGFloat minWidth = tabBar.bounds.size.width * 0.6;
    if (minWidth <= 0) return;

    for (UIView *sub in container.subviews) {
        if (LTFIsRaisedCenterButton(sub, tabBar)) {
            continue;
        }
        if (LTFIsGlassOrPlatterView(sub)) {
            continue;
        }

        if (shouldClear) {
            if (objc_getAssociatedObject(sub, kLTFOrigAlphaKey) == nil) {
                objc_setAssociatedObject(sub, kLTFOrigAlphaKey, @(sub.alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if ([sub isKindOfClass:[UIImageView class]]) {
                if (sub.bounds.size.width >= minWidth && sub.alpha != 0.0) {
                    sub.alpha = 0.0;
                }
            } else if (sub.bounds.size.width >= minWidth) {
                if (sub.backgroundColor != [UIColor clearColor]) {
                    sub.backgroundColor = [UIColor clearColor];
                }
                LTFHideFlatBarBackgroundSubviews(sub, tabBar, YES);
            }
        } else {
            NSNumber *origAlpha = objc_getAssociatedObject(sub, kLTFOrigAlphaKey);
            if (origAlpha) {
                CGFloat targetAlpha = [origAlpha doubleValue];
                if (sub.alpha != targetAlpha) {
                    sub.alpha = targetAlpha;
                }
            }
            LTFHideFlatBarBackgroundSubviews(sub, tabBar, NO);
        }
    }
}

static void LTFApplyClearTabBar(UITabBar *tabBar) {
    if (!tabBar) return;
    if ([objc_getAssociatedObject(tabBar, kLTFTabBarApplyingKey) boolValue]) {
        return;
    }
    objc_setAssociatedObject(tabBar, kLTFTabBarApplyingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    LTFTabBarSavedState *saved = objc_getAssociatedObject(tabBar, kLTFTabBarSavedStateKey);
    if (!saved) {
        saved = [[LTFTabBarSavedState alloc] init];
        saved.translucent = tabBar.translucent;
        saved.backgroundColor = tabBar.backgroundColor;
        saved.barTintColor = tabBar.barTintColor;
        saved.backgroundImage = tabBar.backgroundImage;
        saved.shadowImage = tabBar.shadowImage;
        if (@available(iOS 13.0, *)) {
            saved.standardAppearance = tabBar.standardAppearance ? [tabBar.standardAppearance copy] : nil;
        }
        if (@available(iOS 15.0, *)) {
            saved.scrollEdgeAppearance = tabBar.scrollEdgeAppearance ? [tabBar.scrollEdgeAppearance copy] : nil;
        }
        objc_setAssociatedObject(tabBar, kLTFTabBarSavedStateKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    BOOL enabled = LTFIsClearTabBarEnabled();
    UIImage *clearImg = LTFSharedEmptyImage();
    UIColor *clearColor = [UIColor clearColor];

    if (enabled) {
        if (!tabBar.isTranslucent) {
            tabBar.translucent = YES;
        }
        if (tabBar.backgroundColor != clearColor) {
            tabBar.backgroundColor = clearColor;
        }
        if (tabBar.barTintColor != nil) {
            tabBar.barTintColor = nil;
        }
        if (tabBar.backgroundImage != clearImg) {
            tabBar.backgroundImage = clearImg;
        }
        if (tabBar.shadowImage != clearImg) {
            tabBar.shadowImage = clearImg;
        }

        if (@available(iOS 13.0, *)) {
            if (!saved.cachedClearAppearance) {
                saved.cachedClearAppearance = LTFBuildTransparentTabBarAppearance(saved.standardAppearance);
            }
            if (tabBar.standardAppearance != saved.cachedClearAppearance) {
                tabBar.standardAppearance = saved.cachedClearAppearance;
            }
            if (@available(iOS 15.0, *)) {
                if (!saved.cachedClearScrollEdgeAppearance) {
                    saved.cachedClearScrollEdgeAppearance = [saved.cachedClearAppearance copy];
                }
                if (tabBar.scrollEdgeAppearance != saved.cachedClearScrollEdgeAppearance) {
                    tabBar.scrollEdgeAppearance = saved.cachedClearScrollEdgeAppearance;
                }
            }
        }

        for (UIView *sub in tabBar.subviews) {
            if (LTFClassNameContains(sub, @[@"_UIBarBackground", @"UIBarBackground"]) &&
                !LTFIsGlassOrPlatterView(sub)) {
                if (sub.backgroundColor != clearColor) {
                    sub.backgroundColor = clearColor;
                }
                LTFHideFlatBarBackgroundSubviews(sub, tabBar, YES);
            }
        }
    } else if (saved) {
        if (tabBar.isTranslucent != saved.translucent) {
            tabBar.translucent = saved.translucent;
        }
        if (tabBar.backgroundColor != saved.backgroundColor) {
            tabBar.backgroundColor = saved.backgroundColor;
        }
        if (tabBar.barTintColor != saved.barTintColor) {
            tabBar.barTintColor = saved.barTintColor;
        }
        if (tabBar.backgroundImage != saved.backgroundImage) {
            tabBar.backgroundImage = saved.backgroundImage;
        }
        if (tabBar.shadowImage != saved.shadowImage) {
            tabBar.shadowImage = saved.shadowImage;
        }
        if (@available(iOS 13.0, *)) {
            if (saved.standardAppearance && tabBar.standardAppearance != saved.standardAppearance) {
                tabBar.standardAppearance = saved.standardAppearance;
            }
        }
        if (@available(iOS 15.0, *)) {
            if (saved.scrollEdgeAppearance && tabBar.scrollEdgeAppearance != saved.scrollEdgeAppearance) {
                tabBar.scrollEdgeAppearance = saved.scrollEdgeAppearance;
            }
        }
        for (UIView *sub in tabBar.subviews) {
            if (LTFClassNameContains(sub, @[@"_UIBarBackground", @"UIBarBackground"])) {
                LTFHideFlatBarBackgroundSubviews(sub, tabBar, NO);
            }
        }
    }

    objc_setAssociatedObject(tabBar, kLTFTabBarApplyingKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// MARK: - Feature 2: Hide Bottom Edge Effect (Idempotent, Scoped to UIScrollView & UITabBar)

static void LTFSetObjectHiddenSafely(id obj, BOOL hide) {
    if (!obj) return;
    SEL isHiddenSel = NSSelectorFromString(@"isHidden");
    SEL setHiddenSel = NSSelectorFromString(@"setHidden:");
    if (![obj respondsToSelector:setHiddenSel]) return;

    if ([obj respondsToSelector:isHiddenSel]) {
        BOOL currentHidden = ((BOOL (*)(id, SEL))objc_msgSend)(obj, isHiddenSel);
        if (currentHidden == hide) {
            return;
        }
    }
    ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, setHiddenSel, hide);
}

static void LTFApplyBottomEdgeEffectForScrollView(UIScrollView *scrollView) {
    if (!scrollView || LTFIsInsideSettingsView(scrollView)) return;
    BOOL hide = LTFIsHideBottomEdgeEnabled();

    SEL bottomEdgeSel = NSSelectorFromString(@"bottomEdgeEffect");
    if ([scrollView respondsToSelector:bottomEdgeSel]) {
        id bottomEffect = ((id (*)(id, SEL))objc_msgSend)(scrollView, bottomEdgeSel);
        if (bottomEffect) {
            LTFSetObjectHiddenSafely(bottomEffect, hide);
        }
    }

    CGFloat height = scrollView.bounds.size.height;
    for (UIView *sub in scrollView.subviews) {
        if (!LTFClassNameContains(sub, @[@"UIScrollPocket", @"ScrollPocket", @"ScrollEdgeEffect"])) {
            continue;
        }
        if (LTFClassNameContains(sub, @[@"Top", @"Upper"])) {
            continue;
        }
        if (height > 100.0 && sub.frame.origin.y < height * 0.55) {
            continue;
        }

        if (hide) {
            if (objc_getAssociatedObject(sub, kLTFOrigHiddenKey) == nil) {
                objc_setAssociatedObject(sub, kLTFOrigHiddenKey, @(sub.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            if (!sub.hidden) {
                sub.hidden = YES;
            }
        } else {
            NSNumber *origHidden = objc_getAssociatedObject(sub, kLTFOrigHiddenKey);
            if (origHidden) {
                BOOL target = [origHidden boolValue];
                if (sub.hidden != target) {
                    sub.hidden = target;
                }
            }
        }
    }
}

static void LTFApplyBottomEdgeEffectForTabBar(UITabBar *tabBar) {
    if (!tabBar) return;
    BOOL hide = LTFIsHideBottomEdgeEnabled();

    SEL bottomEdgeSel = NSSelectorFromString(@"bottomEdgeEffect");
    if ([tabBar respondsToSelector:bottomEdgeSel]) {
        id bottomEffect = ((id (*)(id, SEL))objc_msgSend)(tabBar, bottomEdgeSel);
        if (bottomEffect) {
            LTFSetObjectHiddenSafely(bottomEffect, hide);
        }
    }
}

// MARK: - Feature 3: Adaptive Dark Mode (Experimental, Zero Overhead When OFF)

static BOOL LTFExtractRGBA(UIColor *color, CGFloat *r, CGFloat *g, CGFloat *b, CGFloat *a) {
    if (!color) return NO;
    if ([color getRed:r green:g blue:b alpha:a]) {
        return YES;
    }
    CGFloat w = 0.0;
    if ([color getWhite:&w alpha:a]) {
        if (r) *r = w;
        if (g) *g = w;
        if (b) *b = w;
        return YES;
    }
    return NO;
}

static CGFloat LTFLuminance(CGFloat r, CGFloat g, CGFloat b) {
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

static CGFloat LTFSaturation(CGFloat r, CGFloat g, CGFloat b) {
    CGFloat maxV = MAX(r, MAX(g, b));
    CGFloat minV = MIN(r, MIN(g, b));
    if (maxV <= 0.0001) return 0.0;
    return (maxV - minV) / maxV;
}

static BOOL LTFIsNearWhiteOpaque(UIColor *color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!LTFExtractRGBA(color, &r, &g, &b, &a)) return NO;
    if (a < 0.85) return NO;
    return (LTFLuminance(r, g, b) >= 0.88 && LTFSaturation(r, g, b) <= 0.12);
}

static BOOL LTFIsNearBlackOpaque(UIColor *color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!LTFExtractRGBA(color, &r, &g, &b, &a)) return NO;
    if (a < 0.85) return NO;
    return (LTFLuminance(r, g, b) <= 0.22 && LTFSaturation(r, g, b) <= 0.18);
}

static UIColor *LTFDarkBackgroundForView(UIView *view) {
    if ([view isKindOfClass:[UITableView class]] ||
        [view isKindOfClass:[UICollectionView class]] ||
        [view isKindOfClass:[UIScrollView class]] ||
        [view isKindOfClass:[UIWindow class]]) {
        return [UIColor colorWithRed:0x12/255.0 green:0x12/255.0 blue:0x12/255.0 alpha:1.0];
    }
    return [UIColor colorWithRed:0x1C/255.0 green:0x1C/255.0 blue:0x1E/255.0 alpha:1.0];
}

static UIColor *LTFDarkTextColor(void) {
    return [UIColor colorWithRed:0xF2/255.0 green:0xF2/255.0 blue:0xF7/255.0 alpha:1.0];
}

static BOOL LTFShouldSkipDarkView(UIView *view) {
    if (!view) return YES;
    if (LTFIsInsideSettingsView(view)) return YES;
    if (view.alpha < 0.8) return YES;
    if ([view isKindOfClass:[UIImageView class]]) return YES;
    if ([view isKindOfClass:[UITabBar class]]) return YES;
    if (LTFIsGlassOrPlatterView(view)) return YES;
    if (LTFIsBadgeView(view)) return YES;
    return NO;
}

static void LTFRestoreAdaptiveDarkOnView(UIView *view) {
    if (!view || LTFIsInsideSettingsView(view)) return;

    UIColor *origBg = objc_getAssociatedObject(view, kLTFOrigBgColorKey);
    UIColor *origText = objc_getAssociatedObject(view, kLTFOrigTextColorKey);
    NSNumber *origStyle = [view isKindOfClass:[UIWindow class]] ? objc_getAssociatedObject(view, kLTFOrigUserInterfaceStyleKey) : nil;

    if (!origBg && !origText && !origStyle) {
        return;
    }

    if (LTFIsApplyingDark()) return;
    LTFSetApplyingDark(YES);

    if (origBg) {
        view.backgroundColor = origBg;
        objc_setAssociatedObject(view, kLTFOrigBgColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (origText) {
        if ([view isKindOfClass:[UILabel class]]) {
            ((UILabel *)view).textColor = origText;
        } else if ([view isKindOfClass:[UITextView class]]) {
            ((UITextView *)view).textColor = origText;
        } else if ([view isKindOfClass:[UITextField class]]) {
            ((UITextField *)view).textColor = origText;
        }
        objc_setAssociatedObject(view, kLTFOrigTextColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (origStyle) {
        if (@available(iOS 13.0, *)) {
            view.overrideUserInterfaceStyle = (UIUserInterfaceStyle)[origStyle integerValue];
            objc_setAssociatedObject(view, kLTFOrigUserInterfaceStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    LTFSetApplyingDark(NO);
}

static void LTFApplyAdaptiveDarkToView(UIView *view) {
    if (!view) return;
    if (!LTFIsAdaptiveDarkEnabled()) {
        LTFRestoreAdaptiveDarkOnView(view);
        return;
    }

    if (!LTFIsDarkModeForView(view)) {
        LTFRestoreAdaptiveDarkOnView(view);
        return;
    }

    if (LTFShouldSkipDarkView(view)) return;
    if (LTFIsApplyingDark()) return;
    LTFSetApplyingDark(YES);

    if ([view isKindOfClass:[UIWindow class]]) {
        if (@available(iOS 13.0, *)) {
            if (view.overrideUserInterfaceStyle == UIUserInterfaceStyleLight) {
                if (objc_getAssociatedObject(view, kLTFOrigUserInterfaceStyleKey) == nil) {
                    objc_setAssociatedObject(view, kLTFOrigUserInterfaceStyleKey, @(view.overrideUserInterfaceStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                view.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
            }
        }
    }

    if (![view isKindOfClass:[UIButton class]]) {
        UIColor *bg = view.backgroundColor;
        if (bg && LTFIsNearWhiteOpaque(bg)) {
            if (objc_getAssociatedObject(view, kLTFOrigBgColorKey) == nil) {
                objc_setAssociatedObject(view, kLTFOrigBgColorKey, bg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            view.backgroundColor = LTFDarkBackgroundForView(view);
        }
    }

    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        UIColor *tc = label.textColor;
        if (tc && LTFIsNearBlackOpaque(tc)) {
            if (objc_getAssociatedObject(label, kLTFOrigTextColorKey) == nil) {
                objc_setAssociatedObject(label, kLTFOrigTextColorKey, tc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            label.textColor = LTFDarkTextColor();
        }
    } else if ([view isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)view;
        UIColor *tc = tv.textColor;
        if (tc && LTFIsNearBlackOpaque(tc)) {
            if (objc_getAssociatedObject(tv, kLTFOrigTextColorKey) == nil) {
                objc_setAssociatedObject(tv, kLTFOrigTextColorKey, tc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            tv.textColor = LTFDarkTextColor();
        }
    } else if ([view isKindOfClass:[UITextField class]]) {
        UITextField *tf = (UITextField *)view;
        UIColor *tc = tf.textColor;
        if (tc && LTFIsNearBlackOpaque(tc)) {
            if (objc_getAssociatedObject(tf, kLTFOrigTextColorKey) == nil) {
                objc_setAssociatedObject(tf, kLTFOrigTextColorKey, tc, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            tf.textColor = LTFDarkTextColor();
        }
    }

    LTFSetApplyingDark(NO);
}

// MARK: - WKWebView Dark CSS Toggle

static NSString *LTFDarkWebViewJS(BOOL enable) {
    if (enable) {
        return @"(function(){"
               "var id='__ltf_dark_style__';"
               "var el=document.getElementById(id);"
               "if(!el){"
               "  el=document.createElement('style');"
               "  el.id=id;"
               "  el.type='text/css';"
               "  el.textContent='html,body{background-color:#121212 !important;color:#F2F2F7 !important;} "
               "  div,section,article,main,header,footer,nav,ul,li,table,tr,td,th,p,span,h1,h2,h3,h4,h5,h6{"
               "    border-color:#2C2C2E !important;} "
               "  body{filter:invert(0.92) hue-rotate(180deg);} "
               "  img,video,picture,canvas,svg{filter:invert(1) hue-rotate(180deg) !important;}';"
               "  (document.head||document.documentElement).appendChild(el);"
               "}"
               "})();";
    } else {
        return @"(function(){"
               "var el=document.getElementById('__ltf_dark_style__');"
               "if(el&&el.parentNode){el.parentNode.removeChild(el);}"
               "})();";
    }
}

static void LTFApplyDarkCSSToWebView(WKWebView *webView, BOOL allowRemoveWhenOff) {
    if (!webView) return;
    BOOL enabled = LTFIsAdaptiveDarkEnabled();
    if (!enabled && !allowRemoveWhenOff) return;
    BOOL shouldDark = enabled && LTFIsDarkModeForView(webView);
    NSString *js = LTFDarkWebViewJS(shouldDark);
    [webView evaluateJavaScript:js completionHandler:nil];
}

// MARK: - Throttled Tree Refresh

static void LTFRefreshViewTree(UIView *view, NSInteger depth) {
    if (!view || depth > 28) return;
    if (LTFIsInsideSettingsView(view)) return;

    if ([view isKindOfClass:[UITabBar class]]) {
        LTFApplyClearTabBar((UITabBar *)view);
        LTFApplyBottomEdgeEffectForTabBar((UITabBar *)view);
    }
    if ([view isKindOfClass:[UIScrollView class]]) {
        LTFApplyBottomEdgeEffectForScrollView((UIScrollView *)view);
    }
    if ([view isKindOfClass:[WKWebView class]]) {
        LTFApplyDarkCSSToWebView((WKWebView *)view, YES);
    }

    LTFApplyAdaptiveDarkToView(view);

    for (UIView *sub in [view.subviews copy]) {
        LTFRefreshViewTree(sub, depth + 1);
    }
}

static void LTFScheduleRefreshAllWindows(void) {
    if (gLTFRefreshScheduled) return;
    gLTFRefreshScheduled = YES;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gLTFRefreshScheduled = NO;

        NSArray<UIWindow *> *windows = nil;
        if (@available(iOS 13.0, *)) {
            NSMutableArray<UIWindow *> *collected = [NSMutableArray array];
            for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
                if ([scene isKindOfClass:[UIWindowScene class]]) {
                    UIWindowScene *ws = (UIWindowScene *)scene;
                    [collected addObjectsFromArray:ws.windows];
                }
            }
            windows = collected;
        } else {
            windows = [UIApplication sharedApplication].windows;
        }

        for (UIWindow *win in windows) {
            if (win.rootViewController) {
                if (@available(iOS 13.0, *)) {
                    if (LTFIsAdaptiveDarkEnabled() && LTFIsDarkModeForView(win)) {
                        if (win.rootViewController.overrideUserInterfaceStyle == UIUserInterfaceStyleLight) {
                            win.rootViewController.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
                        }
                    }
                }
                [win.rootViewController setNeedsStatusBarAppearanceUpdate];
            }
            LTFRefreshViewTree(win, 0);
        }
    });
}

// MARK: - Feature 4: In-App Settings Panel (3-Finger Long Press)

@interface LTFLongPressGestureRecognizer : UILongPressGestureRecognizer
@end

@implementation LTFLongPressGestureRecognizer
@end

@interface LTFSettingsViewController : UITableViewController
@end

@implementation LTFSettingsViewController

- (instancetype)init {
    if (@available(iOS 13.0, *)) {
        self = [super initWithStyle:UITableViewStyleInsetGrouped];
    } else {
        self = [super initWithStyle:UITableViewStyleGrouped];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"LiquidTabFix";
    objc_setAssociatedObject(self.view, kLTFInsideSettingsKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (self.navigationController) {
        objc_setAssociatedObject(self.navigationController.view, kLTFInsideSettingsKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                             target:self
                             action:@selector(ltf_dismiss)];
}

- (void)ltf_dismiss {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (section == 0) ? 3 : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return (section == 0) ? @"显示与外观" : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return @"部分改动切换后重开 App 效果最完整。三指长按屏幕 0.7 秒可随时呼出此面板。";
    }
    return @"偏好设置按 App 独立保存（LiquidTabFix v2.0.1）";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];

    if (indexPath.section == 0) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.tag = indexPath.row;
        [toggle addTarget:self action:@selector(ltf_switchChanged:) forControlEvents:UIControlEventValueChanged];

        if (indexPath.row == 0) {
            cell.textLabel.text = @"透明穿透底栏";
            cell.detailTextLabel.text = @"移除底栏白底条，保留悬浮胶囊与凸起按钮";
            toggle.on = LTFIsClearTabBarEnabled();
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"移除底部边缘模糊带";
            cell.detailTextLabel.text = @"隐藏 iOS 26/27 底部 Scroll Edge 模糊，不动顶部";
            toggle.on = LTFIsHideBottomEdgeEnabled();
        } else {
            cell.textLabel.text = @"自适应深色模式（实验性）";
            cell.detailTextLabel.text = @"跟随系统深浅色，深色下柔化纯白背景与黑字";
            toggle.on = LTFIsAdaptiveDarkEnabled();
        }

        cell.detailTextLabel.numberOfLines = 0;
        if (@available(iOS 13.0, *)) {
            cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        }
        cell.accessoryView = toggle;
    } else {
        cell.textLabel.text = @"恢复默认设置";
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        if (@available(iOS 13.0, *)) {
            cell.textLabel.textColor = [UIColor systemRedColor];
        } else {
            cell.textLabel.textColor = [UIColor redColor];
        }
    }

    return cell;
}

- (void)ltf_switchChanged:(UISwitch *)sender {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (sender.tag == 0) {
        [defaults setBool:sender.isOn forKey:kLTFKeyClearTabBar];
    } else if (sender.tag == 1) {
        [defaults setBool:sender.isOn forKey:kLTFKeyHideBottomEdge];
    } else if (sender.tag == 2) {
        [defaults setBool:sender.isOn forKey:kLTFKeyAdaptiveDark];
    }
    [defaults synchronize];

    [[NSNotificationCenter defaultCenter] postNotificationName:kLTFPreferencesChangedNotification object:nil];
    LTFScheduleRefreshAllWindows();
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1 && indexPath.row == 0) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setBool:YES forKey:kLTFKeyClearTabBar];
        [defaults setBool:YES forKey:kLTFKeyHideBottomEdge];
        [defaults setBool:NO forKey:kLTFKeyAdaptiveDark];
        [defaults synchronize];

        [tableView reloadData];
        [[NSNotificationCenter defaultCenter] postNotificationName:kLTFPreferencesChangedNotification object:nil];
        LTFScheduleRefreshAllWindows();
    }
}

@end

static UIViewController *LTFTopMostViewController(UIWindow *window) {
    UIViewController *top = window.rootViewController;
    while (top) {
        if (top.presentedViewController && !top.presentedViewController.isBeingDismissed) {
            top = top.presentedViewController;
        } else if ([top isKindOfClass:[UINavigationController class]]) {
            UIViewController *visible = ((UINavigationController *)top).visibleViewController;
            if (visible && visible != top) {
                top = visible;
            } else {
                break;
            }
        } else if ([top isKindOfClass:[UITabBarController class]]) {
            UIViewController *selected = ((UITabBarController *)top).selectedViewController;
            if (selected && selected != top) {
                top = selected;
            } else {
                break;
            }
        } else {
            break;
        }
    }
    return top;
}

@interface LTFGestureTarget : NSObject
+ (instancetype)shared;
- (void)handleThreeFingerLongPress:(UILongPressGestureRecognizer *)gesture;
@end

@implementation LTFGestureTarget

+ (instancetype)shared {
    static LTFGestureTarget *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[LTFGestureTarget alloc] init];
    });
    return instance;
}

- (void)handleThreeFingerLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;

    UIWindow *window = [gesture.view isKindOfClass:[UIWindow class]] ? (UIWindow *)gesture.view : gesture.view.window;
    if (!window) return;

    UIViewController *top = LTFTopMostViewController(window);
    if (!top) return;

    if ([top isKindOfClass:[LTFSettingsViewController class]] ||
        ([top isKindOfClass:[UINavigationController class]] &&
         [((UINavigationController *)top).viewControllers.firstObject isKindOfClass:[LTFSettingsViewController class]])) {
        return;
    }

    LTFSettingsViewController *settingsVC = [[LTFSettingsViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settingsVC];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [top presentViewController:nav animated:YES completion:nil];
}

@end

static void LTFInstallGestureOnWindow(UIWindow *window) {
    if (!window) return;
    if ([objc_getAssociatedObject(window, kLTFGestureInstalledKey) boolValue]) {
        return;
    }
    for (UIGestureRecognizer *gr in window.gestureRecognizers) {
        if ([gr isKindOfClass:[LTFLongPressGestureRecognizer class]]) {
            objc_setAssociatedObject(window, kLTFGestureInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
    }

    LTFLongPressGestureRecognizer *longPress = [[LTFLongPressGestureRecognizer alloc]
        initWithTarget:[LTFGestureTarget shared]
                action:@selector(handleThreeFingerLongPress:)];
    longPress.numberOfTouchesRequired = 3;
    longPress.minimumPressDuration = 0.7;
    longPress.cancelsTouchesInView = NO;
    longPress.delaysTouchesBegan = NO;
    longPress.delaysTouchesEnded = NO;

    [window addGestureRecognizer:longPress];
    objc_setAssociatedObject(window, kLTFGestureInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// MARK: - Logos Hooks

%hook UIWindow

- (void)makeKeyAndVisible {
    %orig;
    LTFInstallGestureOnWindow(self);
    if (LTFIsAdaptiveDarkEnabled()) {
        LTFApplyAdaptiveDarkToView(self);
    }
}

- (void)setOverrideUserInterfaceStyle:(UIUserInterfaceStyle)style {
    if (LTFIsAdaptiveDarkEnabled() &&
        !LTFIsApplyingDark() &&
        style == UIUserInterfaceStyleLight &&
        LTFIsDarkModeForView(self)) {
        if (objc_getAssociatedObject(self, kLTFOrigUserInterfaceStyleKey) == nil) {
            objc_setAssociatedObject(self, kLTFOrigUserInterfaceStyleKey, @(style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        %orig(UIUserInterfaceStyleUnspecified);
        return;
    }
    %orig;
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    %orig;
    if (!LTFIsAdaptiveDarkEnabled()) return;
    if (!previousTraitCollection) return;
    if (@available(iOS 13.0, *)) {
        if ([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
            LTFScheduleRefreshAllWindows();
        }
    }
}

%end

%hook UITabBar

- (void)didMoveToWindow {
    %orig;
    LTFApplyClearTabBar(self);
    LTFApplyBottomEdgeEffectForTabBar(self);
}

- (void)layoutSubviews {
    %orig;
    LTFApplyClearTabBar(self);
    LTFApplyBottomEdgeEffectForTabBar(self);
}

- (void)setTranslucent:(BOOL)translucent {
    if (LTFIsClearTabBarEnabled() && !translucent) {
        %orig(YES);
        return;
    }
    %orig;
}

- (void)setBackgroundColor:(UIColor *)color {
    if (LTFIsClearTabBarEnabled() && color != [UIColor clearColor]) {
        %orig([UIColor clearColor]);
        return;
    }
    %orig;
}

- (void)setBarTintColor:(UIColor *)color {
    if (LTFIsClearTabBarEnabled() && color != nil) {
        %orig(nil);
        return;
    }
    %orig;
}

- (void)setStandardAppearance:(UITabBarAppearance *)appearance {
    if (LTFIsClearTabBarEnabled() && appearance &&
        ![objc_getAssociatedObject(self, kLTFTabBarApplyingKey) boolValue]) {
        LTFTabBarSavedState *saved = objc_getAssociatedObject(self, kLTFTabBarSavedStateKey);
        if (saved && saved.cachedClearAppearance && appearance == saved.cachedClearAppearance) {
            %orig;
            return;
        }
        UITabBarAppearance *clearApp = LTFBuildTransparentTabBarAppearance(appearance);
        if (saved) {
            saved.cachedClearAppearance = clearApp;
        }
        %orig(clearApp);
        return;
    }
    %orig;
}

- (void)setScrollEdgeAppearance:(UITabBarAppearance *)appearance {
    if (LTFIsClearTabBarEnabled() && appearance &&
        ![objc_getAssociatedObject(self, kLTFTabBarApplyingKey) boolValue]) {
        LTFTabBarSavedState *saved = objc_getAssociatedObject(self, kLTFTabBarSavedStateKey);
        if (saved && saved.cachedClearScrollEdgeAppearance && appearance == saved.cachedClearScrollEdgeAppearance) {
            %orig;
            return;
        }
        UITabBarAppearance *clearApp = LTFBuildTransparentTabBarAppearance(appearance);
        if (saved) {
            saved.cachedClearScrollEdgeAppearance = clearApp;
        }
        %orig(clearApp);
        return;
    }
    %orig;
}

%end

%hook UIViewController

- (UIRectEdge)edgesForExtendedLayout {
    UIRectEdge orig = %orig;
    if (LTFIsClearTabBarEnabled()) {
        return orig | UIRectEdgeBottom;
    }
    return orig;
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (LTFIsClearTabBarEnabled() && self.tabBarController.tabBar) {
        LTFApplyClearTabBar(self.tabBarController.tabBar);
    }
    if (LTFIsAdaptiveDarkEnabled() && LTFIsDarkModeForView(self.view)) {
        if (@available(iOS 13.0, *)) {
            if (self.overrideUserInterfaceStyle == UIUserInterfaceStyleLight &&
                !LTFIsInsideSettingsView(self.view)) {
                self.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
            }
        }
        LTFApplyAdaptiveDarkToView(self.view);
    }
}

- (void)setOverrideUserInterfaceStyle:(UIUserInterfaceStyle)style {
    if (LTFIsAdaptiveDarkEnabled() &&
        !LTFIsInsideSettingsView(self.viewIfLoaded) &&
        style == UIUserInterfaceStyleLight) {
        %orig(UIUserInterfaceStyleUnspecified);
        return;
    }
    %orig;
}

%end

%hook UIScrollView

- (void)didMoveToWindow {
    %orig;
    LTFApplyBottomEdgeEffectForScrollView(self);
}

- (void)layoutSubviews {
    %orig;
    LTFApplyBottomEdgeEffectForScrollView(self);
}

%end

%hook UIView

- (void)didMoveToWindow {
    %orig;
    if (!LTFIsAdaptiveDarkEnabled()) return;
    LTFApplyAdaptiveDarkToView(self);
}

- (void)setBackgroundColor:(UIColor *)backgroundColor {
    if (!LTFIsAdaptiveDarkEnabled()) {
        %orig;
        return;
    }
    if (!LTFIsApplyingDark() &&
        ![self isKindOfClass:[UIButton class]] &&
        !LTFShouldSkipDarkView(self) &&
        LTFIsDarkModeForView(self) &&
        LTFIsNearWhiteOpaque(backgroundColor)) {
        objc_setAssociatedObject(self, kLTFOrigBgColorKey, backgroundColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        %orig(LTFDarkBackgroundForView(self));
        return;
    }
    %orig;
}

%end

%hook UILabel

- (void)setTextColor:(UIColor *)textColor {
    if (!LTFIsAdaptiveDarkEnabled()) {
        %orig;
        return;
    }
    if (!LTFIsApplyingDark() &&
        !LTFShouldSkipDarkView(self) &&
        LTFIsDarkModeForView(self) &&
        LTFIsNearBlackOpaque(textColor)) {
        objc_setAssociatedObject(self, kLTFOrigTextColorKey, textColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        %orig(LTFDarkTextColor());
        return;
    }
    %orig;
}

%end

%hook UITextView

- (void)setTextColor:(UIColor *)textColor {
    if (!LTFIsAdaptiveDarkEnabled()) {
        %orig;
        return;
    }
    if (!LTFIsApplyingDark() &&
        !LTFShouldSkipDarkView(self) &&
        LTFIsDarkModeForView(self) &&
        LTFIsNearBlackOpaque(textColor)) {
        objc_setAssociatedObject(self, kLTFOrigTextColorKey, textColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        %orig(LTFDarkTextColor());
        return;
    }
    %orig;
}

%end

%hook UITextField

- (void)setTextColor:(UIColor *)textColor {
    if (!LTFIsAdaptiveDarkEnabled()) {
        %orig;
        return;
    }
    if (!LTFIsApplyingDark() &&
        !LTFShouldSkipDarkView(self) &&
        LTFIsDarkModeForView(self) &&
        LTFIsNearBlackOpaque(textColor)) {
        objc_setAssociatedObject(self, kLTFOrigTextColorKey, textColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        %orig(LTFDarkTextColor());
        return;
    }
    %orig;
}

%end

%hook WKWebView

- (instancetype)initWithFrame:(CGRect)frame configuration:(WKWebViewConfiguration *)configuration {
    WKWebView *wv = %orig;
    if (!LTFIsAdaptiveDarkEnabled()) {
        return wv;
    }
    if (wv && configuration.userContentController &&
        ![objc_getAssociatedObject(wv, kLTFWebScriptInstalledKey) boolValue]) {
        NSString *scriptSource = LTFDarkWebViewJS(LTFIsDarkModeForView(wv));
        WKUserScript *script = [[WKUserScript alloc] initWithSource:scriptSource
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
                                                   forMainFrameOnly:YES];
        [configuration.userContentController addUserScript:script];
        objc_setAssociatedObject(wv, kLTFWebScriptInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return wv;
}

- (void)didMoveToWindow {
    %orig;
    if (!LTFIsAdaptiveDarkEnabled()) return;
    LTFApplyDarkCSSToWebView(self, NO);
}

- (WKNavigation *)loadRequest:(NSURLRequest *)request {
    WKNavigation *nav = %orig;
    if (!LTFIsAdaptiveDarkEnabled()) {
        return nav;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LTFApplyDarkCSSToWebView(self, NO);
    });
    return nav;
}

- (WKNavigation *)loadHTMLString:(NSString *)string baseURL:(NSURL *)baseURL {
    WKNavigation *nav = %orig;
    if (!LTFIsAdaptiveDarkEnabled()) {
        return nav;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LTFApplyDarkCSSToWebView(self, NO);
    });
    return nav;
}

%end

// MARK: - Constructor (No early NSUserDefaults access; lazy-loaded on first read)

%ctor {
}
