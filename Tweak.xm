//
//  Tweak.xm
//  LiquidTabFix v2
//
//  Features:
//  1. 透明穿透底栏 (LiquidTabFix.clearTabBarBackground, default: YES)
//  2. 移除底部边缘模糊带 (LiquidTabFix.hideBottomEdgeEffect, default: YES)
//  3. 自适应深色模式（实验性）(LiquidTabFix.adaptiveDarkMode, default: NO)
//  4. 三指长按呼出原生 App 内设置面板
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
static const void *kLTFOrigHiddenKey = &kLTFOrigHiddenKey;
static const void *kLTFOrigAlphaKey = &kLTFOrigAlphaKey;
static const void *kLTFOrigBgColorKey = &kLTFOrigBgColorKey;
static const void *kLTFOrigTextColorKey = &kLTFOrigTextColorKey;
static const void *kLTFOrigUserInterfaceStyleKey = &kLTFOrigUserInterfaceStyleKey;
static const void *kLTFWebScriptInstalledKey = &kLTFWebScriptInstalledKey;
static const void *kLTFInsideSettingsKey = &kLTFInsideSettingsKey;

// Thread-local re-entrancy guard for dark-mode setters
static NSString * const kLTFApplyingDarkKey = @"kLTFApplyingDarkKey";

// MARK: - Forward Declarations

static void LTFRegisterDefaultsIfNeeded(void);
static BOOL LTFIsClearTabBarEnabled(void);
static BOOL LTFIsHideBottomEdgeEnabled(void);
static BOOL LTFIsAdaptiveDarkEnabled(void);

static BOOL LTFIsInsideSettingsView(UIView *view);
static BOOL LTFIsGlassOrPlatterView(UIView *view);
static BOOL LTFIsDarkModeForView(UIView *view);

static void LTFApplyClearTabBar(UITabBar *tabBar);
static void LTFApplyBottomEdgeEffectForScrollView(UIScrollView *scrollView);
static void LTFApplyBottomEdgeEffectForView(UIView *view);
static void LTFApplyAdaptiveDarkToView(UIView *view);
static void LTFRestoreAdaptiveDarkOnView(UIView *view);
static void LTFApplyDarkCSSToWebView(WKWebView *webView);
static void LTFRefreshViewTree(UIView *view, NSInteger depth);
static void LTFRefreshAllWindows(void);

// MARK: - Preferences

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

    // A raised button typically extends above the tabBar's top boundary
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

// MARK: - Feature 1: Clear Tab Bar Background

@interface LTFTabBarSavedState : NSObject
@property (nonatomic, assign) BOOL translucent;
@property (nonatomic, strong) UIColor *backgroundColor;
@property (nonatomic, strong) UIImage *backgroundImage;
@property (nonatomic, strong) UIImage *shadowImage;
@property (nonatomic, strong) UITabBarAppearance *standardAppearance;
@property (nonatomic, strong) UITabBarAppearance *scrollEdgeAppearance;
@end

@implementation LTFTabBarSavedState
@end

static void LTFHideFlatBarBackgroundSubviews(UIView *container, UITabBar *tabBar, BOOL shouldClear) {
    if (!container) return;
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
                UIImageView *iv = (UIImageView *)sub;
                // Only hide wide flat background/shadow strips spanning across the tab bar
                if (iv.bounds.size.width >= tabBar.bounds.size.width * 0.6) {
                    iv.alpha = 0.0;
                }
            } else if (sub.bounds.size.width >= tabBar.bounds.size.width * 0.6) {
                sub.backgroundColor = [UIColor clearColor];
                // Recurse into flat container views (e.g. _UIBarBackgroundShadowContentImageView)
                LTFHideFlatBarBackgroundSubviews(sub, tabBar, YES);
            }
        } else {
            NSNumber *origAlpha = objc_getAssociatedObject(sub, kLTFOrigAlphaKey);
            if (origAlpha) {
                sub.alpha = [origAlpha doubleValue];
            }
            LTFHideFlatBarBackgroundSubviews(sub, tabBar, NO);
        }
    }
}

static void LTFApplyClearTabBar(UITabBar *tabBar) {
    if (!tabBar) return;

    LTFTabBarSavedState *saved = objc_getAssociatedObject(tabBar, kLTFTabBarSavedStateKey);
    if (!saved) {
        saved = [[LTFTabBarSavedState alloc] init];
        saved.translucent = tabBar.translucent;
        saved.backgroundColor = tabBar.backgroundColor;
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

    if (enabled) {
        tabBar.translucent = YES;
        tabBar.backgroundColor = [UIColor clearColor];
        tabBar.backgroundImage = [[UIImage alloc] init];
        tabBar.shadowImage = [[UIImage alloc] init];

        if (@available(iOS 13.0, *)) {
            UITabBarAppearance *appearance = tabBar.standardAppearance ? [tabBar.standardAppearance copy] : [[UITabBarAppearance alloc] init];
            [appearance configureWithTransparentBackground];
            appearance.backgroundColor = [UIColor clearColor];
            appearance.shadowColor = [UIColor clearColor];
            appearance.backgroundEffect = nil;
            appearance.backgroundImage = [[UIImage alloc] init];
            appearance.shadowImage = [[UIImage alloc] init];
            tabBar.standardAppearance = appearance;
            if (@available(iOS 15.0, *)) {
                tabBar.scrollEdgeAppearance = [appearance copy];
            }
        }

        // Only strip flat _UIBarBackground containers; leave Liquid Glass capsules, badges & raised buttons untouched.
        for (UIView *sub in tabBar.subviews) {
            if (LTFClassNameContains(sub, @[@"_UIBarBackground", @"UIBarBackground"]) &&
                !LTFIsGlassOrPlatterView(sub)) {
                sub.backgroundColor = [UIColor clearColor];
                LTFHideFlatBarBackgroundSubviews(sub, tabBar, YES);
            }
        }
    } else if (saved) {
        tabBar.translucent = saved.translucent;
        tabBar.backgroundColor = saved.backgroundColor;
        tabBar.backgroundImage = saved.backgroundImage;
        tabBar.shadowImage = saved.shadowImage;
        if (@available(iOS 13.0, *)) {
            if (saved.standardAppearance) {
                tabBar.standardAppearance = saved.standardAppearance;
            }
        }
        if (@available(iOS 15.0, *)) {
            if (saved.scrollEdgeAppearance) {
                tabBar.scrollEdgeAppearance = saved.scrollEdgeAppearance;
            }
        }
        for (UIView *sub in tabBar.subviews) {
            if (LTFClassNameContains(sub, @[@"_UIBarBackground", @"UIBarBackground"])) {
                LTFHideFlatBarBackgroundSubviews(sub, tabBar, NO);
            }
        }
    }
}

// MARK: - Feature 2: Hide Bottom Edge Effect (iOS 26/27 UIScrollEdgeEffect / _UIScrollPocket)

static void LTFSetObjectHiddenSafely(id obj, BOOL hide) {
    if (!obj) return;
    SEL setHiddenSel = NSSelectorFromString(@"setHidden:");
    if ([obj respondsToSelector:setHiddenSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, setHiddenSel, hide);
    }
}

static void LTFApplyBottomEdgeEffectForScrollView(UIScrollView *scrollView) {
    if (!scrollView) return;
    BOOL hide = LTFIsHideBottomEdgeEnabled();

    // Safely query iOS 26/27 UIScrollEdgeEffect API via selector (compiles cleanly on any SDK).
    // NEVER touch topEdgeEffect!
    SEL bottomEdgeSel = NSSelectorFromString(@"bottomEdgeEffect");
    if ([scrollView respondsToSelector:bottomEdgeSel]) {
        id bottomEffect = ((id (*)(id, SEL))objc_msgSend)(scrollView, bottomEdgeSel);
        if (bottomEffect) {
            LTFSetObjectHiddenSafely(bottomEffect, hide);
        }
    }

    // Also hide bottom-positioned _UIScrollPocket / ScrollEdgeEffect blur strips without touching top pockets or glass capsules.
    CGFloat height = scrollView.bounds.size.height;
    for (UIView *sub in scrollView.subviews) {
        if (!LTFClassNameContains(sub, @[@"UIScrollPocket", @"ScrollPocket", @"ScrollEdgeEffect"])) {
            continue;
        }
        // Strictly skip anything explicitly named Top
        if (LTFClassNameContains(sub, @[@"Top", @"Upper"])) {
            continue;
        }
        // Strictly ensure this pocket sits in the bottom region of the scroll view
        if (height > 100.0 && sub.frame.origin.y < height * 0.55) {
            continue;
        }

        if (hide) {
            if (objc_getAssociatedObject(sub, kLTFOrigHiddenKey) == nil) {
                objc_setAssociatedObject(sub, kLTFOrigHiddenKey, @(sub.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            sub.hidden = YES;
        } else {
            NSNumber *origHidden = objc_getAssociatedObject(sub, kLTFOrigHiddenKey);
            if (origHidden) {
                sub.hidden = [origHidden boolValue];
            }
        }
    }
}

static void LTFApplyBottomEdgeEffectForView(UIView *view) {
    if (!view || LTFIsInsideSettingsView(view)) return;
    BOOL hide = LTFIsHideBottomEdgeEnabled();

    // Only apply to containers that might host bottom edge effects
    SEL bottomEdgeSel = NSSelectorFromString(@"bottomEdgeEffect");
    if ([view respondsToSelector:bottomEdgeSel]) {
        id bottomEffect = ((id (*)(id, SEL))objc_msgSend)(view, bottomEdgeSel);
        if (bottomEffect) {
            LTFSetObjectHiddenSafely(bottomEffect, hide);
        }
    }

    // Skip glass capsules themselves (e.g. inside UITabBar platter)
    if (LTFClassNameContains(view, @[@"UIScrollPocket", @"ScrollPocket"])) {
        if (LTFClassNameContains(view, @[@"Top", @"Upper"])) {
            return;
        }
        UIView *refView = view.superview ?: view.window;
        if (refView && refView.bounds.size.height > 100.0) {
            CGRect frameInRef = [refView convertRect:view.bounds fromView:view];
            // Only hide bottom-aligned pockets (avoid touching top navigation bar pocket)
            if (frameInRef.origin.y >= refView.bounds.size.height * 0.55) {
                if (hide) {
                    if (objc_getAssociatedObject(view, kLTFOrigHiddenKey) == nil) {
                        objc_setAssociatedObject(view, kLTFOrigHiddenKey, @(view.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    view.hidden = YES;
                } else {
                    NSNumber *origHidden = objc_getAssociatedObject(view, kLTFOrigHiddenKey);
                    if (origHidden) {
                        view.hidden = [origHidden boolValue];
                    }
                }
            }
        }
    }
}

// MARK: - Feature 3: Adaptive Dark Mode (Experimental)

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
    if (LTFIsApplyingDark()) return;
    LTFSetApplyingDark(YES);

    UIColor *origBg = objc_getAssociatedObject(view, kLTFOrigBgColorKey);
    if (origBg) {
        view.backgroundColor = origBg;
        objc_setAssociatedObject(view, kLTFOrigBgColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UIColor *origText = objc_getAssociatedObject(view, kLTFOrigTextColorKey);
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

    if ([view isKindOfClass:[UIWindow class]]) {
        if (@available(iOS 13.0, *)) {
            NSNumber *origStyle = objc_getAssociatedObject(view, kLTFOrigUserInterfaceStyleKey);
            if (origStyle) {
                view.overrideUserInterfaceStyle = (UIUserInterfaceStyle)[origStyle integerValue];
                objc_setAssociatedObject(view, kLTFOrigUserInterfaceStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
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

    // Follow system appearance: keep Light mode 100% original untouched!
    if (!LTFIsDarkModeForView(view)) {
        LTFRestoreAdaptiveDarkOnView(view);
        return;
    }

    if (LTFShouldSkipDarkView(view)) return;
    if (LTFIsApplyingDark()) return;
    LTFSetApplyingDark(YES);

    // Override forced UIUserInterfaceStyleLight lock on UIWindow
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

    // Background color softening (skip UIButton backgrounds)
    if (![view isKindOfClass:[UIButton class]]) {
        UIColor *bg = view.backgroundColor;
        if (bg && LTFIsNearWhiteOpaque(bg)) {
            if (objc_getAssociatedObject(view, kLTFOrigBgColorKey) == nil) {
                objc_setAssociatedObject(view, kLTFOrigBgColorKey, bg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            view.backgroundColor = LTFDarkBackgroundForView(view);
        }
    }

    // Text color inversion for near-black opaque labels/fields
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

static void LTFApplyDarkCSSToWebView(WKWebView *webView) {
    if (!webView) return;
    BOOL shouldDark = LTFIsAdaptiveDarkEnabled() && LTFIsDarkModeForView(webView);
    NSString *js = LTFDarkWebViewJS(shouldDark);
    [webView evaluateJavaScript:js completionHandler:nil];
}

// MARK: - Tree Refresh

static void LTFRefreshViewTree(UIView *view, NSInteger depth) {
    if (!view || depth > 28) return;
    if (LTFIsInsideSettingsView(view)) return;

    if ([view isKindOfClass:[UITabBar class]]) {
        LTFApplyClearTabBar((UITabBar *)view);
    }
    if ([view isKindOfClass:[UIScrollView class]]) {
        LTFApplyBottomEdgeEffectForScrollView((UIScrollView *)view);
    }
    LTFApplyBottomEdgeEffectForView(view);

    if ([view isKindOfClass:[WKWebView class]]) {
        LTFApplyDarkCSSToWebView((WKWebView *)view);
    }

    LTFApplyAdaptiveDarkToView(view);

    for (UIView *sub in [view.subviews copy]) {
        LTFRefreshViewTree(sub, depth + 1);
    }
}

static void LTFRefreshAllWindows(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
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
    return @"偏好设置按 App 独立保存（LiquidTabFix v2.0.0）";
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
    LTFRefreshAllWindows();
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
        LTFRefreshAllWindows();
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

    // Avoid presenting a second copy if already visible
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
    LTFApplyAdaptiveDarkToView(self);
}

- (void)didMoveToWindow {
    %orig;
    LTFInstallGestureOnWindow(self);
    LTFApplyAdaptiveDarkToView(self);
}

- (void)setOverrideUserInterfaceStyle:(UIUserInterfaceStyle)style {
    if (LTFIsAdaptiveDarkEnabled() && LTFIsDarkModeForView(self) && style == UIUserInterfaceStyleLight && !LTFIsApplyingDark()) {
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
    if (@available(iOS 13.0, *)) {
        if (!previousTraitCollection ||
            [self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previousTraitCollection]) {
            LTFRefreshAllWindows();
        }
    }
}

%end

%hook UITabBar

- (void)didMoveToWindow {
    %orig;
    LTFApplyClearTabBar(self);
}

- (void)layoutSubviews {
    %orig;
    LTFApplyClearTabBar(self);
}

- (void)setTranslucent:(BOOL)translucent {
    if (LTFIsClearTabBarEnabled()) {
        %orig(YES);
        return;
    }
    %orig;
}

- (void)setBackgroundColor:(UIColor *)color {
    if (LTFIsClearTabBarEnabled()) {
        %orig([UIColor clearColor]);
        return;
    }
    %orig;
}

- (void)setBarTintColor:(UIColor *)color {
    if (LTFIsClearTabBarEnabled()) {
        %orig([UIColor clearColor]);
        return;
    }
    %orig;
}

- (void)setStandardAppearance:(UITabBarAppearance *)appearance {
    if (LTFIsClearTabBarEnabled() && appearance) {
        UITabBarAppearance *copy = [appearance copy];
        [copy configureWithTransparentBackground];
        copy.backgroundColor = [UIColor clearColor];
        copy.shadowColor = [UIColor clearColor];
        copy.backgroundEffect = nil;
        %orig(copy);
        return;
    }
    %orig;
}

- (void)setScrollEdgeAppearance:(UITabBarAppearance *)appearance {
    if (LTFIsClearTabBarEnabled() && appearance) {
        UITabBarAppearance *copy = [appearance copy];
        [copy configureWithTransparentBackground];
        copy.backgroundColor = [UIColor clearColor];
        copy.shadowColor = [UIColor clearColor];
        copy.backgroundEffect = nil;
        %orig(copy);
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
    if (LTFIsClearTabBarEnabled()) {
        if (self.tabBarController.tabBar) {
            LTFApplyClearTabBar(self.tabBarController.tabBar);
        }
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
    LTFApplyBottomEdgeEffectForView(self);
    LTFApplyAdaptiveDarkToView(self);
}

- (void)setBackgroundColor:(UIColor *)backgroundColor {
    if (LTFIsAdaptiveDarkEnabled() &&
        !LTFIsApplyingDark() &&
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
    if (LTFIsAdaptiveDarkEnabled() &&
        !LTFIsApplyingDark() &&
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
    if (LTFIsAdaptiveDarkEnabled() &&
        !LTFIsApplyingDark() &&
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
    if (LTFIsAdaptiveDarkEnabled() &&
        !LTFIsApplyingDark() &&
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
    if (wv && configuration.userContentController &&
        ![objc_getAssociatedObject(wv, kLTFWebScriptInstalledKey) boolValue]) {
        NSString *scriptSource = LTFDarkWebViewJS(LTFIsAdaptiveDarkEnabled() && LTFIsDarkModeForView(wv));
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
    LTFApplyDarkCSSToWebView(self);
}

- (WKNavigation *)loadRequest:(NSURLRequest *)request {
    WKNavigation *nav = %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LTFApplyDarkCSSToWebView(self);
    });
    return nav;
}

- (WKNavigation *)loadHTMLString:(NSString *)string baseURL:(NSURL *)baseURL {
    WKNavigation *nav = %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LTFApplyDarkCSSToWebView(self);
    });
    return nav;
}

%end

// MARK: - Constructor

%ctor {
    LTFRegisterDefaultsIfNeeded();
}
