//
//  Tweak.xm
//  LiquidTabFix v2.4.0
//
//  Changes in v2.4.0:
//  1. Replaced unreliable "Follow System" mode with time-based "Schedule" mode (Off / Schedule / Force Dark)
//  2. Default schedule: Light at 06:00, Dark at 17:30 (configurable via UIDatePicker in settings panel)
//  3. Removed CFPreferencesCopyAppValue / UIScreen.traitCollection dark-mode detection entirely
//  4. Added single-shot transition timer + foreground/active observers for automatic switching on schedule boundaries
//

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

// MARK: - Constants & Preference Keys

typedef NS_ENUM(NSInteger, LTFDarkMode) {
    LTFDarkModeOff = 0,
    LTFDarkModeSchedule = 1,
    LTFDarkModeForce = 2
};

static const NSInteger kLTFDefaultLightStartMinutes = 6 * 60;       // 06:00
static const NSInteger kLTFDefaultDarkStartMinutes = 17 * 60 + 30;  // 17:30

static NSString * const kLTFKeyClearTabBar = @"LiquidTabFix.clearTabBarBackground";
static NSString * const kLTFKeyHideBottomEdge = @"LiquidTabFix.hideBottomEdgeEffect";
static NSString * const kLTFKeyDarkMode = @"LiquidTabFix.darkMode";
static NSString * const kLTFKeyLightStartMinutes = @"LiquidTabFix.lightStartMinutes";
static NSString * const kLTFKeyDarkStartMinutes = @"LiquidTabFix.darkStartMinutes";
static NSString * const kLTFKeyAdaptiveDark = @"LiquidTabFix.adaptiveDarkMode"; // legacy migration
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

// In-memory cached preferences (populated lazily, never inside %ctor)
static BOOL gLTFClearTabBar = YES;
static BOOL gLTFHideBottomEdge = YES;
static LTFDarkMode gLTFDarkMode = LTFDarkModeOff;
static NSInteger gLTFLightStartMinutes = kLTFDefaultLightStartMinutes;
static NSInteger gLTFDarkStartMinutes = kLTFDefaultDarkStartMinutes;
static BOOL gLTFRefreshScheduled = NO;
static BOOL gLTFAdaptiveDarkGroupInited = NO;
static NSTimer *gLTFScheduleTimer = nil;

// MARK: - Forward Declarations

static void LTFEnsurePrefsLoaded(void);
static BOOL LTFIsClearTabBarEnabled(void);
static BOOL LTFIsHideBottomEdgeEnabled(void);
static LTFDarkMode LTFGetDarkMode(void);
static NSInteger LTFGetLightStartMinutes(void);
static NSInteger LTFGetDarkStartMinutes(void);
static BOOL LTFIsDarkModeFeatureEnabled(void);
static BOOL LTFShouldApplyDarkNow(void);
static BOOL LTFIsScheduleDarkNow(void);
static void LTFSetPreference(NSString *key, BOOL value);
static void LTFSetDarkMode(LTFDarkMode mode);
static void LTFSetLightStartMinutes(NSInteger minutes);
static void LTFSetDarkStartMinutes(NSInteger minutes);
static void LTFResetPreferences(void);
static void LTFUpdateScheduleTimer(void);

static UIImage *LTFSharedEmptyImage(void);
static BOOL LTFIsInsideSettingsView(UIView *view);
static BOOL LTFIsGlassOrPlatterView(UIView *view);
static BOOL LTFIsMapView(UIView *view);

static void LTFApplyClearTabBar(UITabBar *tabBar);
static void LTFApplyBottomEdgeEffectForScrollView(UIScrollView *scrollView);
static void LTFApplyBottomEdgeEffectForTabBar(UITabBar *tabBar);
static void LTFApplyAdaptiveDarkToView(UIView *view);
static void LTFRestoreAdaptiveDarkOnView(UIView *view);
static void LTFApplyDarkCSSToWebView(WKWebView *webView, BOOL allowRemoveWhenOff);
static void LTFRefreshViewTree(UIView *view, NSInteger depth);
static void LTFScheduleRefreshAllWindows(void);
static void LTFInitAdaptiveDarkGroupIfNeeded(void);

// MARK: - Preferences (In-Memory Cached & Pure Lazy Loading)

static NSInteger LTFClampMinutes(NSInteger minutes) {
    if (minutes < 0 || minutes >= 24 * 60) {
        return 0;
    }
    return minutes;
}

static void LTFEnsurePrefsLoaded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @try {
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            NSDictionary *registered = @{
                kLTFKeyClearTabBar: @YES,
                kLTFKeyHideBottomEdge: @YES,
                kLTFKeyAdaptiveDark: @NO,
                kLTFKeyLightStartMinutes: @(kLTFDefaultLightStartMinutes),
                kLTFKeyDarkStartMinutes: @(kLTFDefaultDarkStartMinutes)
            };
            [defaults registerDefaults:registered];
            gLTFClearTabBar = [defaults boolForKey:kLTFKeyClearTabBar];
            gLTFHideBottomEdge = [defaults boolForKey:kLTFKeyHideBottomEdge];
            gLTFLightStartMinutes = LTFClampMinutes([defaults integerForKey:kLTFKeyLightStartMinutes]);
            gLTFDarkStartMinutes = LTFClampMinutes([defaults integerForKey:kLTFKeyDarkStartMinutes]);

            id savedMode = [defaults objectForKey:kLTFKeyDarkMode];
            if (savedMode != nil) {
                NSInteger mode = [defaults integerForKey:kLTFKeyDarkMode];
                if (mode < LTFDarkModeOff || mode > LTFDarkModeForce) {
                    mode = LTFDarkModeOff;
                }
                gLTFDarkMode = (LTFDarkMode)mode;
            } else {
                // Migrate legacy boolean preference once
                BOOL legacyDark = [defaults boolForKey:kLTFKeyAdaptiveDark];
                gLTFDarkMode = legacyDark ? LTFDarkModeSchedule : LTFDarkModeOff;
            }
        } @catch (NSException *exception) {
            gLTFClearTabBar = YES;
            gLTFHideBottomEdge = YES;
            gLTFDarkMode = LTFDarkModeOff;
            gLTFLightStartMinutes = kLTFDefaultLightStartMinutes;
            gLTFDarkStartMinutes = kLTFDefaultDarkStartMinutes;
        }
    });
}

static BOOL LTFIsClearTabBarEnabled(void) {
    LTFEnsurePrefsLoaded();
    return gLTFClearTabBar;
}

static BOOL LTFIsHideBottomEdgeEnabled(void) {
    LTFEnsurePrefsLoaded();
    return gLTFHideBottomEdge;
}

static LTFDarkMode LTFGetDarkMode(void) {
    LTFEnsurePrefsLoaded();
    return gLTFDarkMode;
}

static NSInteger LTFGetLightStartMinutes(void) {
    LTFEnsurePrefsLoaded();
    return gLTFLightStartMinutes;
}

static NSInteger LTFGetDarkStartMinutes(void) {
    LTFEnsurePrefsLoaded();
    return gLTFDarkStartMinutes;
}

static BOOL LTFIsDarkModeFeatureEnabled(void) {
    return LTFGetDarkMode() != LTFDarkModeOff;
}

static BOOL LTFIsScheduleDarkNow(void) {
    LTFEnsurePrefsLoaded();
    NSDateComponents *comps = [[NSCalendar currentCalendar] components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:[NSDate date]];
    NSInteger nowMinutes = comps.hour * 60 + comps.minute;
    NSInteger lightStart = gLTFLightStartMinutes;
    NSInteger darkStart = gLTFDarkStartMinutes;

    if (lightStart == darkStart) {
        return NO;
    }
    if (darkStart > lightStart) {
        // Normal day-light / night-dark (e.g. 06:00 light, 17:30 dark)
        return (nowMinutes >= darkStart || nowMinutes < lightStart);
    }
    // Inverted window (e.g. 02:00 dark, 10:00 light)
    return (nowMinutes >= darkStart && nowMinutes < lightStart);
}

static BOOL LTFShouldApplyDarkNow(void) {
    LTFDarkMode mode = LTFGetDarkMode();
    if (mode == LTFDarkModeForce) {
        return YES;
    }
    if (mode == LTFDarkModeSchedule) {
        return LTFIsScheduleDarkNow();
    }
    return NO;
}

static void LTFSetPreference(NSString *key, BOOL value) {
    LTFEnsurePrefsLoaded();
    if ([key isEqualToString:kLTFKeyClearTabBar]) {
        gLTFClearTabBar = value;
    } else if ([key isEqualToString:kLTFKeyHideBottomEdge]) {
        gLTFHideBottomEdge = value;
    } else if ([key isEqualToString:kLTFKeyAdaptiveDark]) {
        gLTFDarkMode = value ? LTFDarkModeSchedule : LTFDarkModeOff;
    }

    @try {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setBool:value forKey:key];
        if ([key isEqualToString:kLTFKeyAdaptiveDark]) {
            [defaults setInteger:(NSInteger)gLTFDarkMode forKey:kLTFKeyDarkMode];
        }
        [defaults synchronize];
    } @catch (NSException *exception) {
    }
}

static void LTFSetDarkMode(LTFDarkMode mode) {
    LTFEnsurePrefsLoaded();
    if (mode < LTFDarkModeOff || mode > LTFDarkModeForce) {
        mode = LTFDarkModeOff;
    }
    gLTFDarkMode = mode;

    @try {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setInteger:(NSInteger)mode forKey:kLTFKeyDarkMode];
        [defaults setBool:(mode != LTFDarkModeOff) forKey:kLTFKeyAdaptiveDark];
        [defaults synchronize];
    } @catch (NSException *exception) {
    }
    LTFUpdateScheduleTimer();
}

static void LTFSetLightStartMinutes(NSInteger minutes) {
    LTFEnsurePrefsLoaded();
    gLTFLightStartMinutes = LTFClampMinutes(minutes);
    @try {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setInteger:gLTFLightStartMinutes forKey:kLTFKeyLightStartMinutes];
        [defaults synchronize];
    } @catch (NSException *exception) {
    }
    LTFUpdateScheduleTimer();
}

static void LTFSetDarkStartMinutes(NSInteger minutes) {
    LTFEnsurePrefsLoaded();
    gLTFDarkStartMinutes = LTFClampMinutes(minutes);
    @try {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setInteger:gLTFDarkStartMinutes forKey:kLTFKeyDarkStartMinutes];
        [defaults synchronize];
    } @catch (NSException *exception) {
    }
    LTFUpdateScheduleTimer();
}

static void LTFResetPreferences(void) {
    LTFEnsurePrefsLoaded();
    gLTFClearTabBar = YES;
    gLTFHideBottomEdge = YES;
    gLTFDarkMode = LTFDarkModeOff;
    gLTFLightStartMinutes = kLTFDefaultLightStartMinutes;
    gLTFDarkStartMinutes = kLTFDefaultDarkStartMinutes;

    @try {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setBool:YES forKey:kLTFKeyClearTabBar];
        [defaults setBool:YES forKey:kLTFKeyHideBottomEdge];
        [defaults setInteger:(NSInteger)LTFDarkModeOff forKey:kLTFKeyDarkMode];
        [defaults setBool:NO forKey:kLTFKeyAdaptiveDark];
        [defaults setInteger:kLTFDefaultLightStartMinutes forKey:kLTFKeyLightStartMinutes];
        [defaults setInteger:kLTFDefaultDarkStartMinutes forKey:kLTFKeyDarkStartMinutes];
        [defaults synchronize];
    } @catch (NSException *exception) {
    }
    LTFUpdateScheduleTimer();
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

static BOOL LTFIsPrivateOrSystemWindow(UIWindow *window) {
    if (!window) return YES;
    NSString *clsName = NSStringFromClass([window class]);
    if (!clsName || clsName.length == 0) return YES;
    if ([clsName hasPrefix:@"_"]) return YES;

    static NSArray<NSString *> *skipKeywords = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        skipKeywords = @[
            @"UITextEffectsWindow",
            @"UIRemoteKeyboardWindow",
            @"UIStatusBarWindow",
            @"Keyboard",
            @"StatusBar",
            @"TextEffects",
            @"InputSet",
            @"Alert",
            @"Dimming"
        ];
    });
    return LTFClassNameContains(window, skipKeywords);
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

static BOOL LTFIsMapView(UIView *view) {
    if (!view) return NO;
    static NSArray<NSString *> *mapKeywords = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        mapKeywords = @[
            @"MKMapView",
            @"MAMapView",
            @"BMKMapView",
            @"GMSMapView",
            @"MapView",
            @"QMapView"
        ];
    });
    return LTFClassNameContains(view, mapKeywords);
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

static NSDate *LTFNextOccurrenceOfMinutes(NSInteger targetMinutes, NSDate *fromDate) {
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSInteger hour = targetMinutes / 60;
    NSInteger minute = targetMinutes % 60;
    NSDateComponents *target = [calendar components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:fromDate];
    target.hour = hour;
    target.minute = minute;
    target.second = 0;

    NSDate *candidate = [calendar dateFromComponents:target];
    if (!candidate || [candidate timeIntervalSinceDate:fromDate] <= 1.0) {
        NSDateComponents *oneDay = [[NSDateComponents alloc] init];
        oneDay.day = 1;
        candidate = [calendar dateByAddingComponents:oneDay toDate:(candidate ?: fromDate) options:0];
    }
    return candidate;
}

static void LTFUpdateScheduleTimer(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LTFUpdateScheduleTimer();
        });
        return;
    }

    if (gLTFScheduleTimer) {
        [gLTFScheduleTimer invalidate];
        gLTFScheduleTimer = nil;
    }

    if (LTFGetDarkMode() != LTFDarkModeSchedule) {
        return;
    }

    NSDate *now = [NSDate date];
    NSDate *nextLight = LTFNextOccurrenceOfMinutes(gLTFLightStartMinutes, now);
    NSDate *nextDark = LTFNextOccurrenceOfMinutes(gLTFDarkStartMinutes, now);
    NSDate *nextFire = nextLight;
    if (nextDark && (!nextFire || [nextDark timeIntervalSinceDate:nextFire] < 0)) {
        nextFire = nextDark;
    }
    if (!nextFire) return;

    NSTimeInterval interval = MAX(1.0, [nextFire timeIntervalSinceDate:now] + 0.5);
    gLTFScheduleTimer = [NSTimer scheduledTimerWithTimeInterval:interval
                                                        repeats:NO
                                                          block:^(NSTimer *timer) {
                                                              gLTFScheduleTimer = nil;
                                                              LTFScheduleRefreshAllWindows();
                                                              LTFUpdateScheduleTimer();
                                                          }];
}

static BOOL LTFIsApplyingDark(void) {
    return [[NSThread currentThread].threadDictionary[kLTFApplyingDarkKey] boolValue];
}

static void LTFSetApplyingDark(BOOL flag) {
    [NSThread currentThread].threadDictionary[kLTFApplyingDarkKey] = @(flag);
}

// MARK: - Feature 1: Clear Tab Bar Background (Idempotent, Main-Thread & @try/@catch Guarded)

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
    UITabBarAppearance *appearance = nil;
    @try {
        appearance = base ? [base copy] : [[UITabBarAppearance alloc] init];
    } @catch (NSException *exception) {
        appearance = [[UITabBarAppearance alloc] init];
    }
    if (!appearance) {
        appearance = [[UITabBarAppearance alloc] init];
    }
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
    if (!container || !tabBar) return;
    CGFloat minWidth = tabBar.bounds.size.width * 0.6;
    if (minWidth <= 0) return;

    NSArray<UIView *> *subs = [container.subviews copy];
    for (UIView *sub in subs) {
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
    if (!tabBar || ![NSThread isMainThread]) return;
    if ([objc_getAssociatedObject(tabBar, kLTFTabBarApplyingKey) boolValue]) {
        return;
    }
    objc_setAssociatedObject(tabBar, kLTFTabBarApplyingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    @try {
        LTFTabBarSavedState *saved = objc_getAssociatedObject(tabBar, kLTFTabBarSavedStateKey);
        if (!saved) {
            saved = [[LTFTabBarSavedState alloc] init];
            saved.translucent = tabBar.translucent;
            saved.backgroundColor = tabBar.backgroundColor;
            saved.barTintColor = tabBar.barTintColor;
            saved.backgroundImage = tabBar.backgroundImage;
            saved.shadowImage = tabBar.shadowImage;
            if (@available(iOS 13.0, *)) {
                @try {
                    saved.standardAppearance = tabBar.standardAppearance ? [tabBar.standardAppearance copy] : nil;
                } @catch (NSException *e) {
                    saved.standardAppearance = nil;
                }
            }
            if (@available(iOS 15.0, *)) {
                @try {
                    saved.scrollEdgeAppearance = tabBar.scrollEdgeAppearance ? [tabBar.scrollEdgeAppearance copy] : nil;
                } @catch (NSException *e) {
                    saved.scrollEdgeAppearance = nil;
                }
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
                        @try {
                            saved.cachedClearScrollEdgeAppearance = [saved.cachedClearAppearance copy];
                        } @catch (NSException *e) {
                            saved.cachedClearScrollEdgeAppearance = saved.cachedClearAppearance;
                        }
                    }
                    if (tabBar.scrollEdgeAppearance != saved.cachedClearScrollEdgeAppearance) {
                        tabBar.scrollEdgeAppearance = saved.cachedClearScrollEdgeAppearance;
                    }
                }
            }

            for (UIView *sub in [tabBar.subviews copy]) {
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
            for (UIView *sub in [tabBar.subviews copy]) {
                if (LTFClassNameContains(sub, @[@"_UIBarBackground", @"UIBarBackground"])) {
                    LTFHideFlatBarBackgroundSubviews(sub, tabBar, NO);
                }
            }
        }
    } @catch (NSException *exception) {
    } @finally {
        objc_setAssociatedObject(tabBar, kLTFTabBarApplyingKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// MARK: - Feature 2: Hide Bottom Edge Effect (Signature-Checked, Idempotent, Main-Thread)

static id LTFGetObjectFromSelectorSafely(id target, NSString *selectorName) {
    if (!target || !selectorName) return nil;
    @try {
        SEL sel = NSSelectorFromString(selectorName);
        if (![target respondsToSelector:sel]) return nil;
        NSMethodSignature *sig = [target methodSignatureForSelector:sel];
        if (!sig || !sig.methodReturnType || sig.methodReturnType[0] != '@') {
            return nil;
        }
        return ((id (*)(id, SEL))objc_msgSend)(target, sel);
    } @catch (NSException *exception) {
        return nil;
    }
}

static void LTFSetObjectHiddenSafely(id obj, BOOL hide) {
    if (!obj) return;
    @try {
        SEL isHiddenSel = NSSelectorFromString(@"isHidden");
        SEL setHiddenSel = NSSelectorFromString(@"setHidden:");
        if (![obj respondsToSelector:setHiddenSel]) return;

        NSMethodSignature *setSig = [obj methodSignatureForSelector:setHiddenSel];
        if (!setSig || setSig.numberOfArguments != 3) return;
        const char *argType = [setSig getArgumentTypeAtIndex:2];
        if (!argType || (argType[0] != 'B' && argType[0] != 'c')) return;

        if ([obj respondsToSelector:isHiddenSel]) {
            NSMethodSignature *getSig = [obj methodSignatureForSelector:isHiddenSel];
            if (getSig && getSig.methodReturnType &&
                (getSig.methodReturnType[0] == 'B' || getSig.methodReturnType[0] == 'c')) {
                BOOL currentHidden = ((BOOL (*)(id, SEL))objc_msgSend)(obj, isHiddenSel);
                if (currentHidden == hide) {
                    return;
                }
            }
        }
        ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, setHiddenSel, hide);
    } @catch (NSException *exception) {
    }
}

static void LTFApplyBottomEdgeEffectForScrollView(UIScrollView *scrollView) {
    if (!scrollView || ![NSThread isMainThread] || LTFIsInsideSettingsView(scrollView)) return;
    BOOL hide = LTFIsHideBottomEdgeEnabled();

    id bottomEffect = LTFGetObjectFromSelectorSafely(scrollView, @"bottomEdgeEffect");
    if (bottomEffect) {
        LTFSetObjectHiddenSafely(bottomEffect, hide);
    }

    @try {
        CGFloat height = scrollView.bounds.size.height;
        NSArray<UIView *> *subs = [scrollView.subviews copy];
        for (UIView *sub in subs) {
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
    } @catch (NSException *exception) {
    }
}

static void LTFApplyBottomEdgeEffectForTabBar(UITabBar *tabBar) {
    if (!tabBar || ![NSThread isMainThread]) return;
    BOOL hide = LTFIsHideBottomEdgeEnabled();

    id bottomEffect = LTFGetObjectFromSelectorSafely(tabBar, @"bottomEdgeEffect");
    if (bottomEffect) {
        LTFSetObjectHiddenSafely(bottomEffect, hide);
    }
}

// MARK: - Feature 3: Adaptive Dark Mode (System-Aware, Isolated in AdaptiveDarkGroup)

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

// Slightly relaxed threshold to cover pure white and common light-gray page backgrounds (#F5F6F8 / #F2F2F7)
static BOOL LTFIsNearWhiteOpaque(UIColor *color) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (!LTFExtractRGBA(color, &r, &g, &b, &a)) return NO;
    if (a < 0.85) return NO;
    return (LTFLuminance(r, g, b) >= 0.85 && LTFSaturation(r, g, b) <= 0.14);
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
    if (LTFIsMapView(view)) return YES;
    if (LTFIsBadgeView(view)) return YES;
    return NO;
}

static void LTFRestoreAdaptiveDarkOnView(UIView *view) {
    if (!view || ![NSThread isMainThread] || LTFIsInsideSettingsView(view)) return;

    UIColor *origBg = objc_getAssociatedObject(view, kLTFOrigBgColorKey);
    UIColor *origText = objc_getAssociatedObject(view, kLTFOrigTextColorKey);
    NSNumber *origStyle = [view isKindOfClass:[UIWindow class]] ? objc_getAssociatedObject(view, kLTFOrigUserInterfaceStyleKey) : nil;

    if (!origBg && !origText && !origStyle) {
        return;
    }

    if (LTFIsApplyingDark()) return;
    LTFSetApplyingDark(YES);

    @try {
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
    } @catch (NSException *exception) {
    } @finally {
        LTFSetApplyingDark(NO);
    }
}

static void LTFApplyAdaptiveDarkToView(UIView *view) {
    if (!view || ![NSThread isMainThread]) return;
    if (!LTFShouldApplyDarkNow()) {
        LTFRestoreAdaptiveDarkOnView(view);
        return;
    }

    if (LTFShouldSkipDarkView(view)) return;
    if (LTFIsApplyingDark()) return;
    LTFSetApplyingDark(YES);

    @try {
        // Force UIWindow into Dark so Info.plist UIUserInterfaceStyle=Light apps switch status bar,
        // system dynamic colors, and iOS 26/27 Liquid Glass tab bar capsules natively to dark material.
        if ([view isKindOfClass:[UIWindow class]]) {
            if (@available(iOS 13.0, *)) {
                if (view.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) {
                    if (objc_getAssociatedObject(view, kLTFOrigUserInterfaceStyleKey) == nil) {
                        objc_setAssociatedObject(view, kLTFOrigUserInterfaceStyleKey, @(view.overrideUserInterfaceStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    view.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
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
    } @catch (NSException *exception) {
    } @finally {
        LTFSetApplyingDark(NO);
    }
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
    if (!webView || ![NSThread isMainThread]) return;
    BOOL enabled = LTFIsDarkModeFeatureEnabled();
    if (!enabled && !allowRemoveWhenOff) return;
    BOOL shouldDark = LTFShouldApplyDarkNow();
    NSString *js = LTFDarkWebViewJS(shouldDark);
    @try {
        [webView evaluateJavaScript:js completionHandler:nil];
    } @catch (NSException *exception) {
    }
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
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LTFScheduleRefreshAllWindows();
        });
        return;
    }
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

        BOOL darkActive = LTFShouldApplyDarkNow();

        for (UIWindow *win in windows) {
            if (LTFIsPrivateOrSystemWindow(win)) continue;
            if (win.rootViewController) {
                if (@available(iOS 13.0, *)) {
                    @try {
                        if (darkActive) {
                            if (objc_getAssociatedObject(win.rootViewController, kLTFOrigUserInterfaceStyleKey) == nil) {
                                objc_setAssociatedObject(win.rootViewController, kLTFOrigUserInterfaceStyleKey, @(win.rootViewController.overrideUserInterfaceStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            }
                            if (win.rootViewController.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) {
                                win.rootViewController.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
                            }
                        } else {
                            NSNumber *origVCStyle = objc_getAssociatedObject(win.rootViewController, kLTFOrigUserInterfaceStyleKey);
                            if (origVCStyle) {
                                win.rootViewController.overrideUserInterfaceStyle = (UIUserInterfaceStyle)[origVCStyle integerValue];
                                objc_setAssociatedObject(win.rootViewController, kLTFOrigUserInterfaceStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            }
                        }
                    } @catch (NSException *e) {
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
    if (section == 0) {
        return (LTFGetDarkMode() == LTFDarkModeSchedule) ? 5 : 3;
    }
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return (section == 0) ? @"显示与外观" : nil;
}

- (NSString *)ltf_formatMinutes:(NSInteger)minutes {
    NSInteger h = minutes / 60;
    NSInteger m = minutes % 60;
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)h, (long)m];
}

- (NSDate *)ltf_dateForMinutes:(NSInteger)minutes {
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDateComponents *comps = [calendar components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:[NSDate date]];
    comps.hour = minutes / 60;
    comps.minute = minutes % 60;
    comps.second = 0;
    return [calendar dateFromComponents:comps] ?: [NSDate date];
}

- (NSString *)ltf_darkModeSubtitleForMode:(LTFDarkMode)mode {
    switch (mode) {
        case LTFDarkModeSchedule:
            return [NSString stringWithFormat:@"按本地时间自动切换：%@ 浅色，%@ 深色",
                    [self ltf_formatMinutes:LTFGetLightStartMinutes()],
                    [self ltf_formatMinutes:LTFGetDarkStartMinutes()]];
        case LTFDarkModeForce:
            return @"忽略时间与 App 浅色锁，始终强制启用深色适配";
        case LTFDarkModeOff:
        default:
            return @"已关闭，对视图与 WebView 零 Hook、零开销";
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return @"切换「深色模式」后重开 App 效果最完整（关闭时零 Hook）。「按时间」直接读取本地时间，不依赖系统外观检测。三指长按屏幕 0.7 秒可随时呼出此面板。";
    }
    return @"偏好设置按 App 独立保存（LiquidTabFix v2.4.0）";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && indexPath.row == 2) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UILabel *titleLabel = [[UILabel alloc] init];
        titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        titleLabel.text = @"深色模式（实验性）";
        titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];

        UILabel *subtitleLabel = [[UILabel alloc] init];
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        subtitleLabel.tag = 9001;
        LTFDarkMode currentMode = LTFGetDarkMode();
        subtitleLabel.text = [self ltf_darkModeSubtitleForMode:currentMode];
        subtitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        subtitleLabel.numberOfLines = 0;
        if (@available(iOS 13.0, *)) {
            subtitleLabel.textColor = [UIColor secondaryLabelColor];
        } else {
            subtitleLabel.textColor = [UIColor grayColor];
        }

        UISegmentedControl *segmented = [[UISegmentedControl alloc] initWithItems:@[@"关闭", @"按时间", @"强制深色"]];
        segmented.translatesAutoresizingMaskIntoConstraints = NO;
        segmented.selectedSegmentIndex = (NSInteger)currentMode;
        [segmented addTarget:self action:@selector(ltf_darkModeChanged:) forControlEvents:UIControlEventValueChanged];

        [cell.contentView addSubview:titleLabel];
        [cell.contentView addSubview:subtitleLabel];
        [cell.contentView addSubview:segmented];

        [NSLayoutConstraint activateConstraints:@[
            [titleLabel.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12.0],
            [titleLabel.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
            [titleLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],

            [subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:4.0],
            [subtitleLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
            [subtitleLabel.trailingAnchor constraintEqualToAnchor:titleLabel.trailingAnchor],

            [segmented.topAnchor constraintEqualToAnchor:subtitleLabel.bottomAnchor constant:10.0],
            [segmented.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
            [segmented.trailingAnchor constraintEqualToAnchor:titleLabel.trailingAnchor],
            [segmented.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12.0]
        ]];
        return cell;
    }

    if (indexPath.section == 0 && (indexPath.row == 3 || indexPath.row == 4)) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        BOOL isLightRow = (indexPath.row == 3);
        cell.textLabel.text = isLightRow ? @"浅色开始时间" : @"深色开始时间";

        UIDatePicker *picker = [[UIDatePicker alloc] init];
        picker.datePickerMode = UIDatePickerModeTime;
        if (@available(iOS 14.0, *)) {
            picker.preferredDatePickerStyle = UIDatePickerStyleCompact;
        }
        picker.locale = [NSLocale localeWithLocaleIdentifier:@"en_GB"]; // 24-hour HH:mm display
        picker.date = [self ltf_dateForMinutes:(isLightRow ? LTFGetLightStartMinutes() : LTFGetDarkStartMinutes())];
        picker.tag = isLightRow ? 9101 : 9102;
        [picker addTarget:self action:@selector(ltf_timePickerChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = picker;
        return cell;
    }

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
        } else {
            cell.textLabel.text = @"移除底部边缘模糊带";
            cell.detailTextLabel.text = @"隐藏 iOS 26/27 底部 Scroll Edge 模糊，不动顶部";
            toggle.on = LTFIsHideBottomEdgeEnabled();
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
    if (sender.tag == 0) {
        LTFSetPreference(kLTFKeyClearTabBar, sender.isOn);
    } else if (sender.tag == 1) {
        LTFSetPreference(kLTFKeyHideBottomEdge, sender.isOn);
    }

    [[NSNotificationCenter defaultCenter] postNotificationName:kLTFPreferencesChangedNotification object:nil];
    LTFScheduleRefreshAllWindows();
}

- (void)ltf_darkModeChanged:(UISegmentedControl *)sender {
    LTFDarkMode mode = (LTFDarkMode)sender.selectedSegmentIndex;
    LTFSetDarkMode(mode);
    if (mode != LTFDarkModeOff) {
        LTFInitAdaptiveDarkGroupIfNeeded();
    }

    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationAutomatic];
    [[NSNotificationCenter defaultCenter] postNotificationName:kLTFPreferencesChangedNotification object:nil];
    LTFScheduleRefreshAllWindows();
}

- (void)ltf_timePickerChanged:(UIDatePicker *)sender {
    NSDateComponents *comps = [[NSCalendar currentCalendar] components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:sender.date];
    NSInteger minutes = comps.hour * 60 + comps.minute;
    if (sender.tag == 9101) {
        LTFSetLightStartMinutes(minutes);
    } else if (sender.tag == 9102) {
        LTFSetDarkStartMinutes(minutes);
    }

    NSIndexPath *darkIndexPath = [NSIndexPath indexPathForRow:2 inSection:0];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:darkIndexPath];
    UILabel *subtitleLabel = (UILabel *)[cell.contentView viewWithTag:9001];
    if ([subtitleLabel isKindOfClass:[UILabel class]]) {
        subtitleLabel.text = [self ltf_darkModeSubtitleForMode:LTFGetDarkMode()];
    }

    [[NSNotificationCenter defaultCenter] postNotificationName:kLTFPreferencesChangedNotification object:nil];
    LTFScheduleRefreshAllWindows();
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1 && indexPath.row == 0) {
        LTFResetPreferences();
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
    if (![NSThread isMainThread]) return;

    UIWindow *window = [gesture.view isKindOfClass:[UIWindow class]] ? (UIWindow *)gesture.view : gesture.view.window;
    if (!window || LTFIsPrivateOrSystemWindow(window)) return;

    UIViewController *top = LTFTopMostViewController(window);
    if (!top) return;

    if ([top isKindOfClass:[LTFSettingsViewController class]] ||
        ([top isKindOfClass:[UINavigationController class]] &&
         [((UINavigationController *)top).viewControllers.firstObject isKindOfClass:[LTFSettingsViewController class]])) {
        return;
    }

    @try {
        LTFSettingsViewController *settingsVC = [[LTFSettingsViewController alloc] init];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settingsVC];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [top presentViewController:nav animated:YES completion:nil];
    } @catch (NSException *exception) {
    }
}

@end

static void LTFInstallGestureOnWindow(UIWindow *window) {
    if (!window || ![NSThread isMainThread]) return;
    if (LTFIsPrivateOrSystemWindow(window)) return;
    if ([objc_getAssociatedObject(window, kLTFGestureInstalledKey) boolValue]) {
        return;
    }

    @try {
        NSArray<UIGestureRecognizer *> *existing = window.gestureRecognizers;
        if (existing) {
            for (UIGestureRecognizer *gr in existing) {
                if ([gr isKindOfClass:[LTFLongPressGestureRecognizer class]]) {
                    objc_setAssociatedObject(window, kLTFGestureInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    return;
                }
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
    } @catch (NSException *exception) {
    }
}

// MARK: - CoreGroup Hooks (Always Active, Minimal & Crash-Hardened)

%group CoreGroup

%hook UIWindow

- (void)makeKeyAndVisible {
    %orig;
    LTFInstallGestureOnWindow(self);
    if (LTFIsDarkModeFeatureEnabled() && !LTFIsPrivateOrSystemWindow(self)) {
        LTFApplyAdaptiveDarkToView(self);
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
    if (![NSThread isMainThread]) return;
    @try {
        if (LTFIsClearTabBarEnabled() && self.tabBarController && self.tabBarController.tabBar) {
            LTFApplyClearTabBar(self.tabBarController.tabBar);
        }
    } @catch (NSException *exception) {
    }
    if (LTFShouldApplyDarkNow()) {
        @try {
            if (@available(iOS 13.0, *)) {
                if (!LTFIsInsideSettingsView(self.viewIfLoaded)) {
                    if (objc_getAssociatedObject(self, kLTFOrigUserInterfaceStyleKey) == nil) {
                        objc_setAssociatedObject(self, kLTFOrigUserInterfaceStyleKey, @(self.overrideUserInterfaceStyle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    if (self.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) {
                        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
                    }
                }
            }
            if (self.viewIfLoaded) {
                LTFApplyAdaptiveDarkToView(self.viewIfLoaded);
            }
        } @catch (NSException *exception) {
        }
    }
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

%end

// MARK: - AdaptiveDarkGroup Hooks (Only Initialized When adaptiveDarkMode == YES)

%group AdaptiveDarkGroup

%hook UIWindow

- (void)setOverrideUserInterfaceStyle:(UIUserInterfaceStyle)style {
    if (LTFShouldApplyDarkNow() &&
        !LTFIsApplyingDark() &&
        !LTFIsPrivateOrSystemWindow(self) &&
        style != UIUserInterfaceStyleDark) {
        if (objc_getAssociatedObject(self, kLTFOrigUserInterfaceStyleKey) == nil) {
            objc_setAssociatedObject(self, kLTFOrigUserInterfaceStyleKey, @(style), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        %orig(UIUserInterfaceStyleDark);
        return;
    }
    %orig;
}

%end

%hook UIViewController

- (void)setOverrideUserInterfaceStyle:(UIUserInterfaceStyle)style {
    if (LTFShouldApplyDarkNow() &&
        !LTFIsInsideSettingsView(self.viewIfLoaded) &&
        style != UIUserInterfaceStyleDark) {
        %orig(UIUserInterfaceStyleDark);
        return;
    }
    %orig;
}

%end

%hook UIView

- (void)didMoveToWindow {
    %orig;
    if (!LTFIsDarkModeFeatureEnabled()) return;
    LTFApplyAdaptiveDarkToView(self);
}

- (void)setBackgroundColor:(UIColor *)backgroundColor {
    if (!LTFIsDarkModeFeatureEnabled()) {
        %orig;
        return;
    }
    if ([NSThread isMainThread] &&
        !LTFIsApplyingDark() &&
        ![self isKindOfClass:[UIButton class]] &&
        !LTFShouldSkipDarkView(self) &&
        LTFShouldApplyDarkNow() &&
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
    if (!LTFIsDarkModeFeatureEnabled()) {
        %orig;
        return;
    }
    if ([NSThread isMainThread] &&
        !LTFIsApplyingDark() &&
        !LTFShouldSkipDarkView(self) &&
        LTFShouldApplyDarkNow() &&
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
    if (!LTFIsDarkModeFeatureEnabled()) {
        %orig;
        return;
    }
    if ([NSThread isMainThread] &&
        !LTFIsApplyingDark() &&
        !LTFShouldSkipDarkView(self) &&
        LTFShouldApplyDarkNow() &&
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
    if (!LTFIsDarkModeFeatureEnabled()) {
        %orig;
        return;
    }
    if ([NSThread isMainThread] &&
        !LTFIsApplyingDark() &&
        !LTFShouldSkipDarkView(self) &&
        LTFShouldApplyDarkNow() &&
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
    if (!LTFIsDarkModeFeatureEnabled()) {
        return wv;
    }
    @try {
        if (wv && configuration.userContentController &&
            ![objc_getAssociatedObject(wv, kLTFWebScriptInstalledKey) boolValue]) {
            NSString *scriptSource = LTFDarkWebViewJS(LTFShouldApplyDarkNow());
            WKUserScript *script = [[WKUserScript alloc] initWithSource:scriptSource
                                                          injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
                                                       forMainFrameOnly:YES];
            [configuration.userContentController addUserScript:script];
            objc_setAssociatedObject(wv, kLTFWebScriptInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } @catch (NSException *exception) {
    }
    return wv;
}

- (void)didMoveToWindow {
    %orig;
    if (!LTFIsDarkModeFeatureEnabled()) return;
    LTFApplyDarkCSSToWebView(self, NO);
}

- (WKNavigation *)loadRequest:(NSURLRequest *)request {
    WKNavigation *nav = %orig;
    if (!LTFIsDarkModeFeatureEnabled()) {
        return nav;
    }
    __weak WKWebView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf) {
            LTFApplyDarkCSSToWebView(weakSelf, NO);
        }
    });
    return nav;
}

- (WKNavigation *)loadHTMLString:(NSString *)string baseURL:(NSURL *)baseURL {
    WKNavigation *nav = %orig;
    if (!LTFIsDarkModeFeatureEnabled()) {
        return nav;
    }
    __weak WKWebView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf) {
            LTFApplyDarkCSSToWebView(weakSelf, NO);
        }
    });
    return nav;
}

%end

%end

// MARK: - Conditional Group Initialization

static void LTFInitAdaptiveDarkGroupIfNeeded(void) {
    if (gLTFAdaptiveDarkGroupInited) return;
    gLTFAdaptiveDarkGroupInited = YES;
    %init(AdaptiveDarkGroup);
}

%ctor {
    %init(CoreGroup);
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidFinishLaunchingNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    if (LTFIsDarkModeFeatureEnabled()) {
                        LTFInitAdaptiveDarkGroupIfNeeded();
                        LTFScheduleRefreshAllWindows();
                        LTFUpdateScheduleTimer();
                    }
                }];
    [nc addObserverForName:UIApplicationWillEnterForegroundNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    if (LTFGetDarkMode() == LTFDarkModeSchedule) {
                        LTFInitAdaptiveDarkGroupIfNeeded();
                        LTFScheduleRefreshAllWindows();
                        LTFUpdateScheduleTimer();
                    }
                }];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
                    if (LTFGetDarkMode() == LTFDarkModeSchedule) {
                        LTFScheduleRefreshAllWindows();
                        LTFUpdateScheduleTimer();
                    }
                }];
}
