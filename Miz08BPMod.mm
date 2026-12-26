#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <cstring>
#include <cmath>
#include <cstdint>
#include <vector>
#include <algorithm>
#include "Offsets.h"
#import <objc/runtime.h>
static BOOL MCIsProvisionPath(NSString *path) {
    return (path && [path.lastPathComponent isEqualToString:@"embedded.mobileprovision"]);
}

static void MCInstallBundleSpoof(void) {
    static NSString *const kTargetBundleID = @"com.miniclip.8ballpoolmult";
    Class bCls = [NSBundle class];

    // 1. Spoof NSBundle.bundleIdentifier
    Method m1 = class_getInstanceMethod(bCls, @selector(bundleIdentifier));
    if (m1) {
        NSString *(*orig1)(id, SEL) = (NSString *(*)(id, SEL))method_getImplementation(m1);
        method_setImplementation(m1, imp_implementationWithBlock(^NSString *(id selfObj) {
            if (selfObj == [NSBundle mainBundle]) return kTargetBundleID;
            return orig1(selfObj, @selector(bundleIdentifier));
        }));
    }

    // 2. Spoof objectForInfoDictionaryKey:@"CFBundleIdentifier"
    Method m2 = class_getInstanceMethod(bCls, @selector(objectForInfoDictionaryKey:));
    if (m2) {
        id (*orig2)(id, SEL, NSString *) = (id (*)(id, SEL, NSString *))method_getImplementation(m2);
        method_setImplementation(m2, imp_implementationWithBlock(^id(id selfObj, NSString *key) {
            if (selfObj == [NSBundle mainBundle] && [key isEqualToString:@"CFBundleIdentifier"]) {
                return kTargetBundleID;
            }
            return orig2(selfObj, @selector(objectForInfoDictionaryKey:), key);
        }));
    }

    // 3. Spoof infoDictionary[@"CFBundleIdentifier"]
    Method m3 = class_getInstanceMethod(bCls, @selector(infoDictionary));
    if (m3) {
        NSDictionary *(*orig3)(id, SEL) = (NSDictionary *(*)(id, SEL))method_getImplementation(m3);
        method_setImplementation(m3, imp_implementationWithBlock(^NSDictionary *(id selfObj) {
            NSDictionary *dict = orig3(selfObj, @selector(infoDictionary));
            if (selfObj == [NSBundle mainBundle] && dict) {
                NSMutableDictionary *mut = [dict mutableCopy];
                mut[@"CFBundleIdentifier"] = kTargetBundleID;
                return [mut copy];
            }
            return dict;
        }));
    }

    // 4. Hide embedded.mobileprovision from NSBundle pathForResource:ofType:
    Method m4 = class_getInstanceMethod(bCls, @selector(pathForResource:ofType:));
    if (m4) {
        NSString *(*orig4)(id, SEL, NSString *, NSString *) =
            (NSString *(*)(id, SEL, NSString *, NSString *))method_getImplementation(m4);
        method_setImplementation(m4, imp_implementationWithBlock(^NSString *(id selfObj, NSString *name, NSString *ext) {
            if ([name isEqualToString:@"embedded"] && [ext isEqualToString:@"mobileprovision"]) {
                return nil;
            }
            return orig4(selfObj, @selector(pathForResource:ofType:), name, ext);
        }));
    }

    // 5. Hide embedded.mobileprovision from NSFileManager
    Class fmCls = [NSFileManager class];
    Method m5 = class_getInstanceMethod(fmCls, @selector(fileExistsAtPath:));
    if (m5) {
        BOOL (*orig5)(id, SEL, NSString *) = (BOOL (*)(id, SEL, NSString *))method_getImplementation(m5);
        method_setImplementation(m5, imp_implementationWithBlock(^BOOL(id selfObj, NSString *path) {
            if (MCIsProvisionPath(path)) return NO;
            return orig5(selfObj, @selector(fileExistsAtPath:), path);
        }));
    }

    Method m6 = class_getInstanceMethod(fmCls, @selector(fileExistsAtPath:isDirectory:));
    if (m6) {
        BOOL (*orig6)(id, SEL, NSString *, BOOL *) = (BOOL (*)(id, SEL, NSString *, BOOL *))method_getImplementation(m6);
        method_setImplementation(m6, imp_implementationWithBlock(^BOOL(id selfObj, NSString *path, BOOL *isDir) {
            if (MCIsProvisionPath(path)) return NO;
            return orig6(selfObj, @selector(fileExistsAtPath:isDirectory:), path, isDir);
        }));
    }
}

// ============================================================================
// LICENSE GATE CONFIGURATION
// Keep kRequireLicenseKey = NO while testing. Flip to YES and set
// kAuthEndpointURL to your Vercel / Cloudflare Worker endpoint when selling.
// Expected JSON: {"valid":true,"expires":"2027-01-25","tier":"PRO"}
// ============================================================================
static BOOL const      kRequireLicenseKey = NO;
static NSString *const kAuthEndpointURL   = @"https://your-api.vercel.app/api/verify";
static NSString *const kBuildLabel        = @"v2.1 STEALTH";

struct Vec2 {
    float x, y;
    Vec2 operator+(const Vec2 &o) const { return {x + o.x, y + o.y}; }
    Vec2 operator-(const Vec2 &o) const { return {x - o.x, y - o.y}; }
    Vec2 operator*(float s) const       { return {x * s, y * s}; }
};

static inline float Dot2(Vec2 a, Vec2 b) { return a.x * b.x + a.y * b.y; }
static inline float Len2(Vec2 a)         { return sqrtf(a.x * a.x + a.y * a.y); }
static inline Vec2  Norm2(Vec2 a) {
    float l = Len2(a);
    return (l > 1e-6f) ? Vec2{a.x / l, a.y / l} : Vec2{1.0f, 0.0f};
}

struct PoolBall {
    Vec2 pos;
    int  number;
    bool onTable;
};

struct HitResult {
    bool  hitBall;
    bool  hitWall;
    float t;
    Vec2  hitCenter;
    Vec2  wallNormal;
    int   ballIdx;
};

// Strictly read-only memory access (never writes to game memory)
template <typename T>
static bool SafeRead(uintptr_t addr, T &out) {
    if (addr < 0x100000000ULL || addr > 0x0000FFFFFFFFFFFFULL) return false;
    vm_size_t outSize = sizeof(T);
    kern_return_t kr = vm_read_overwrite(
        mach_task_self(),
        (vm_address_t)addr,
        (vm_size_t)sizeof(T),
        (vm_address_t)&out,
        &outSize
    );
    return (kr == KERN_SUCCESS && outSize == sizeof(T));
}

static bool ReadCoord(uintptr_t addr, float &outVal) {
    if (Miz08BPOffsets::kCoordsAreDouble) {
        double d = 0.0;
        if (!SafeRead(addr, d)) return false;
        outVal = (float)d;
        return true;
    }
    return SafeRead(addr, outVal);
}

// Extracts UIKit's capture-protected canvas from a secure UITextField (Stream-Hide)
static UIView *CreateSecureContainer(CGRect frame, BOOL interactive) {
    UITextField *tf = [[UITextField alloc] initWithFrame:frame];
    tf.secureTextEntry = YES;
    tf.userInteractionEnabled = NO;
    [tf layoutIfNeeded];

    UIView *secureView = tf.subviews.firstObject;
    if (secureView) {
        for (UIView *sub in [secureView.subviews copy]) {
            [sub removeFromSuperview];
        }
        secureView.frame = frame;
        secureView.backgroundColor = UIColor.clearColor;
        secureView.userInteractionEnabled = interactive;
        return secureView;
    }

    UIView *fallback = [[UIView alloc] initWithFrame:frame];
    fallback.backgroundColor = UIColor.clearColor;
    fallback.userInteractionEnabled = interactive;
    return fallback;
}

// Swept-circle vs rails + stationary balls raycast
static HitResult CastCueRay(Vec2 origin, Vec2 dir, float r, CGRect innerTable,
                            const std::vector<PoolBall> &balls, int ignoreIdx) {
    HitResult best{};
    best.t = 1e9f;
    best.ballIdx = -1;

    float minX = (float)CGRectGetMinX(innerTable);
    float maxX = (float)CGRectGetMaxX(innerTable);
    float minY = (float)CGRectGetMinY(innerTable);
    float maxY = (float)CGRectGetMaxY(innerTable);

    if (fabsf(dir.x) > 1e-6f) {
        float tx = (dir.x > 0.0f) ? (maxX - origin.x) / dir.x : (minX - origin.x) / dir.x;
        if (tx > 0.05f && tx < best.t) {
            best.t = tx;
            best.hitWall = true;
            best.hitBall = false;
            best.hitCenter = origin + dir * tx;
            best.wallNormal = (dir.x > 0.0f) ? Vec2{-1.0f, 0.0f} : Vec2{1.0f, 0.0f};
        }
    }
    if (fabsf(dir.y) > 1e-6f) {
        float ty = (dir.y > 0.0f) ? (maxY - origin.y) / dir.y : (minY - origin.y) / dir.y;
        if (ty > 0.05f && ty < best.t) {
            best.t = ty;
            best.hitWall = true;
            best.hitBall = false;
            best.hitCenter = origin + dir * ty;
            best.wallNormal = (dir.y > 0.0f) ? Vec2{0.0f, -1.0f} : Vec2{0.0f, 1.0f};
        }
    }

    float hitDist = r * 2.0f;
    float hitDistSq = hitDist * hitDist;

    for (int i = 0; i < (int)balls.size(); i++) {
        if (i == ignoreIdx || !balls[i].onTable || balls[i].number == 0) continue;
        Vec2 toBall = balls[i].pos - origin;
        float proj = Dot2(toBall, dir);
        if (proj <= 0.0f) continue;

        float perpSq = Dot2(toBall, toBall) - proj * proj;
        if (perpSq >= hitDistSq) continue;

        float thc = sqrtf(hitDistSq - perpSq);
        float tHit = proj - thc;
        if (tHit > 0.05f && tHit < best.t) {
            best.t = tHit;
            best.hitBall = true;
            best.hitWall = false;
            best.hitCenter = origin + dir * tHit;
            best.ballIdx = i;
        }
    }

    return best;
}

@interface MCAnalyticsOverlayManager : NSObject
@property (nonatomic, weak)   UIWindow *hostWindow;
@property (nonatomic, strong) UIView *secureHostView;
@property (nonatomic, strong) UIView *normalHostView;
@property (nonatomic, strong) UIView *drawCanvas;

@property (nonatomic, strong) UIView *pillContainer;
@property (nonatomic, strong) UIButton *pillButton;
@property (nonatomic, strong) UIView *menuContainer;
@property (nonatomic, strong) UIVisualEffectView *menuCard;
@property (nonatomic, strong) UIView *authContainer;
@property (nonatomic, strong) UITextField *keyField;
@property (nonatomic, strong) UILabel *authStatusLabel;

@property (nonatomic, strong) UIView *lineTabView;
@property (nonatomic, strong) UIView *proTabView;
@property (nonatomic, strong) UIView *sysTabView;

@property (nonatomic, strong) UILabel *modeBadge;
@property (nonatomic, strong) UILabel *hudBadge;
@property (nonatomic, strong) UILabel *bounceValueLabel;
@property (nonatomic, strong) UILabel *widthValueLabel;
@property (nonatomic, strong) UILabel *opacityValueLabel;
@property (nonatomic, strong) UILabel *scaleValueLabel;
@property (nonatomic, strong) UILabel *licenseInfoLabel;

@property (nonatomic, strong) CAShapeLayer *tableFrameLayer;
@property (nonatomic, strong) CAShapeLayer *cueLineLayer;
@property (nonatomic, strong) CAShapeLayer *bankLineLayer;
@property (nonatomic, strong) CAShapeLayer *targetLineLayer;
@property (nonatomic, strong) CAShapeLayer *deflectLineLayer;
@property (nonatomic, strong) CAShapeLayer *ghostBallLayer;
@property (nonatomic, strong) CAShapeLayer *pocketGlowLayer;

@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) uintptr_t mainBase;
@property (nonatomic, assign) float demoPhase;

// Auth
@property (nonatomic, assign) BOOL isUnlocked;
@property (nonatomic, copy)   NSString *licenseExpiry;
@property (nonatomic, copy)   NSString *deviceHWID;

// LINE Settings
@property (nonatomic, assign) BOOL masterEnabled;
@property (nonatomic, assign) BOOL cushionPrediction;
@property (nonatomic, assign) BOOL showGhostBall;
@property (nonatomic, assign) BOOL showDeflection;
@property (nonatomic, assign) BOOL pocketLockGlow;
@property (nonatomic, assign) int  maxBounces;
@property (nonatomic, assign) float lineWidth;

// PRO Settings
@property (nonatomic, assign) BOOL stealthOpacity;
@property (nonatomic, assign) BOOL showTableOutline;
@property (nonatomic, assign) float lineOpacity;
@property (nonatomic, assign) float tableScale;

// SYS Settings
@property (nonatomic, assign) BOOL streamHide;
@property (nonatomic, assign) BOOL smooth60Fps;
@property (nonatomic, assign) BOOL demoPreview;
@end

@implementation MCAnalyticsOverlayManager

+ (UIWindow *)activeKeyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow) return w;
        }
        if (ws.windows.firstObject) return ws.windows.firstObject;
    }
    return nil;
}

- (UIColor *)accentCyan    { return [UIColor colorWithRed:0.22 green:0.74 blue:0.97 alpha:1.0]; }
- (UIColor *)accentEmerald { return [UIColor colorWithRed:0.13 green:0.77 blue:0.37 alpha:1.0]; }
- (UIColor *)accentGold    { return [UIColor colorWithRed:0.98 green:0.75 blue:0.14 alpha:1.0]; }

- (void)hapticTick {
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen impactOccurred];
}

- (void)loadSavedConfig {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (![ud boolForKey:@"mc_ui_pref_init_v2"]) {
        self.masterEnabled     = YES;
        self.cushionPrediction = YES;
        self.showGhostBall     = YES;
        self.showDeflection    = YES;
        self.pocketLockGlow    = YES;
        self.maxBounces        = 1;     // Safe default: 1x cushion bounce
        self.lineWidth         = 1.8f;

        self.stealthOpacity    = YES;   // Subtle opacity on by default
        self.showTableOutline  = NO;
        self.lineOpacity       = 0.85f;
        self.tableScale        = 1.00f;

        self.streamHide        = YES;
        self.smooth60Fps       = YES;
        self.demoPreview       = (Miz08BPOffsets::GameManagerPtr == 0x0);
        return;
    }

    self.masterEnabled     = [ud boolForKey:@"mc_ui_pref_master"];
    self.cushionPrediction = [ud boolForKey:@"mc_ui_pref_bank"];
    self.showGhostBall     = [ud boolForKey:@"mc_ui_pref_ghost"];
    self.showDeflection    = [ud boolForKey:@"mc_ui_pref_deflect"];
    self.pocketLockGlow    = [ud boolForKey:@"mc_ui_pref_pocket"];
    self.maxBounces        = (int)([ud integerForKey:@"mc_ui_pref_bounces"] ?: 1);
    self.lineWidth         = [ud floatForKey:@"mc_ui_pref_width"] ?: 1.8f;

    self.stealthOpacity    = [ud boolForKey:@"mc_ui_pref_stealth"];
    self.showTableOutline  = [ud boolForKey:@"mc_ui_pref_outline"];
    self.lineOpacity       = [ud floatForKey:@"mc_ui_pref_opacity"] ?: 0.85f;
    self.tableScale        = [ud floatForKey:@"mc_ui_pref_scale"] ?: 1.00f;

    self.streamHide        = [ud boolForKey:@"mc_ui_pref_stream"];
    self.smooth60Fps       = [ud boolForKey:@"mc_ui_pref_60fps"];
    self.demoPreview       = (Miz08BPOffsets::GameManagerPtr == 0x0) ? YES : [ud boolForKey:@"mc_ui_pref_demo"];
}

- (void)saveConfig {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:YES forKey:@"mc_ui_pref_init_v2"];
    [ud setBool:self.masterEnabled     forKey:@"mc_ui_pref_master"];
    [ud setBool:self.cushionPrediction forKey:@"mc_ui_pref_bank"];
    [ud setBool:self.showGhostBall     forKey:@"mc_ui_pref_ghost"];
    [ud setBool:self.showDeflection    forKey:@"mc_ui_pref_deflect"];
    [ud setBool:self.pocketLockGlow    forKey:@"mc_ui_pref_pocket"];
    [ud setInteger:self.maxBounces     forKey:@"mc_ui_pref_bounces"];
    [ud setFloat:self.lineWidth        forKey:@"mc_ui_pref_width"];

    [ud setBool:self.stealthOpacity    forKey:@"mc_ui_pref_stealth"];
    [ud setBool:self.showTableOutline  forKey:@"mc_ui_pref_outline"];
    [ud setFloat:self.lineOpacity      forKey:@"mc_ui_pref_opacity"];
    [ud setFloat:self.tableScale       forKey:@"mc_ui_pref_scale"];

    [ud setBool:self.streamHide        forKey:@"mc_ui_pref_stream"];
    [ud setBool:self.smooth60Fps       forKey:@"mc_ui_pref_60fps"];
    [ud setBool:self.demoPreview       forKey:@"mc_ui_pref_demo"];
    [ud synchronize];
}

- (CAShapeLayer *)makeLayer:(UIColor *)stroke width:(CGFloat)w dashed:(BOOL)dashed {
    CAShapeLayer *l = [CAShapeLayer layer];
    l.strokeColor = stroke.CGColor;
    l.fillColor   = UIColor.clearColor.CGColor;
    l.lineWidth   = w;
    l.lineCap     = kCALineCapRound;
    l.lineJoin    = kCALineJoinRound;
    if (dashed) l.lineDashPattern = @[@5, @4];
    return l;
}

- (void)attach {
    UIWindow *win = [MCAnalyticsOverlayManager activeKeyWindow];
    if (!win) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self attach]; });
        return;
    }

    self.hostWindow    = win;
    self.mainBase      = (uintptr_t)_dyld_get_image_header(0);
    self.deviceHWID    = [[[UIDevice currentDevice] identifierForVendor] UUIDString] ?: @"UNKNOWN-HWID";
    self.isUnlocked    = !kRequireLicenseKey;
    self.licenseExpiry = kRequireLicenseKey ? @"Not Activated" : @"DEV BUILD";

    [self loadSavedConfig];

    self.normalHostView = [[UIView alloc] initWithFrame:win.bounds];
    self.normalHostView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.normalHostView.userInteractionEnabled = NO;
    [win addSubview:self.normalHostView];

    self.secureHostView = CreateSecureContainer(win.bounds, NO);
    self.secureHostView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [win addSubview:self.secureHostView];

    self.drawCanvas = [[UIView alloc] initWithFrame:win.bounds];
    self.drawCanvas.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.drawCanvas.userInteractionEnabled = NO;
    [self.streamHide ? self.secureHostView : self.normalHostView addSubview:self.drawCanvas];

    self.tableFrameLayer  = [self makeLayer:[UIColor colorWithWhite:1.0 alpha:0.22] width:1.2 dashed:YES];
    self.cueLineLayer     = [self makeLayer:UIColor.whiteColor width:self.lineWidth dashed:NO];
    self.bankLineLayer    = [self makeLayer:[self accentCyan] width:self.lineWidth dashed:NO];
    self.targetLineLayer  = [self makeLayer:[self accentEmerald] width:self.lineWidth + 0.4f dashed:NO];
    self.deflectLineLayer = [self makeLayer:[UIColor colorWithWhite:1.0 alpha:0.55] width:1.4 dashed:YES];
    self.ghostBallLayer   = [self makeLayer:[self accentGold] width:1.8 dashed:NO];
    self.pocketGlowLayer  = [self makeLayer:[self accentEmerald] width:2.5 dashed:NO];
    self.pocketGlowLayer.fillColor = [UIColor colorWithRed:0.13 green:0.77 blue:0.37 alpha:0.25].CGColor;

    for (CALayer *l in @[self.tableFrameLayer, self.pocketGlowLayer, self.deflectLineLayer,
                         self.bankLineLayer, self.cueLineLayer, self.targetLineLayer, self.ghostBallLayer]) {
        [self.drawCanvas.layer addSublayer:l];
    }

    self.hudBadge = [[UILabel alloc] initWithFrame:CGRectMake(0, 14, 174, 24)];
    self.hudBadge.center = CGPointMake(win.bounds.size.width * 0.5f, 26.0f);
    self.hudBadge.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    self.hudBadge.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.80];
    self.hudBadge.textColor = [UIColor colorWithWhite:0.96 alpha:1.0];
    self.hudBadge.font = [UIFont monospacedDigitSystemFontOfSize:10.8 weight:UIFontWeightSemibold];
    self.hudBadge.textAlignment = NSTextAlignmentCenter;
    self.hudBadge.layer.cornerRadius = 12;
    self.hudBadge.clipsToBounds = YES;
    self.hudBadge.layer.borderWidth = 0.8;
    self.hudBadge.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    self.hudBadge.hidden = YES;
    [self.drawCanvas addSubview:self.hudBadge];

    [self buildPillAndMenuInWindow:win];

    // 3-Finger Double-Tap Stealth Toggle to hide/show the floating pill completely
    UITapGestureRecognizer *stealthTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(togglePillVisibility)];
    stealthTap.numberOfTouchesRequired = 3;
    stealthTap.numberOfTapsRequired = 2;
    stealthTap.cancelsTouchesInView = NO;
    [win addGestureRecognizer:stealthTap];

    if (kRequireLicenseKey) {
        [self buildAuthOverlayInWindow:win];
    }

    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(renderFrame)];
    self.displayLink.preferredFramesPerSecond = self.smooth60Fps ? 60 : 30;
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)togglePillVisibility {
    [self hapticTick];
    BOOL hide = !self.pillContainer.hidden;
    self.pillContainer.hidden = hide;
    if (hide) {
        self.menuContainer.hidden = YES;
    }
}

- (UIView *)makeBentoCard:(CGRect)frame inParent:(UIView *)parent {
    UIView *box = [[UIView alloc] initWithFrame:frame];
    box.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
    box.layer.cornerRadius = 11;
    box.layer.borderWidth = 0.7;
    box.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
    [parent addSubview:box];
    return box;
}

- (void)buildPillAndMenuInWindow:(UIWindow *)win {
    self.pillContainer = CreateSecureContainer(CGRectMake(16, 48, 82, 30), YES);
    self.pillButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.pillButton.frame = self.pillContainer.bounds;
    self.pillButton.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.88];
    self.pillButton.layer.cornerRadius = 15;
    self.pillButton.layer.borderWidth = 1.1;
    [self.pillButton setTitle:@"● MIZ0" forState:UIControlStateNormal];
    [self.pillButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.pillButton.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
    [self.pillButton addTarget:self action:@selector(toggleMenu) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragPill:)];
    [self.pillButton addGestureRecognizer:pan];
    [self.pillContainer addSubview:self.pillButton];
    [win addSubview:self.pillContainer];

    CGRect panelFrame = CGRectMake(16, 84, 268, 336);
    self.menuContainer = CreateSecureContainer(panelFrame, YES);
    self.menuContainer.hidden = YES;

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    self.menuCard = [[UIVisualEffectView alloc] initWithEffect:blur];
    self.menuCard.frame = self.menuContainer.bounds;
    self.menuCard.backgroundColor = [UIColor colorWithWhite:0.04 alpha:0.72];
    self.menuCard.layer.cornerRadius = 18;
    self.menuCard.clipsToBounds = YES;
    self.menuCard.layer.borderWidth = 1.0;
    [self.menuContainer addSubview:self.menuCard];

    UIView *cv = self.menuCard.contentView;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(14, 11, 145, 18)];
    title.text = @"MIZ0 8BP PRO";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightHeavy];
    [cv addSubview:title];

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(14, 28, 140, 11)];
    sub.text = [NSString stringWithFormat:@"%@ • 3F-2x HIDE", kBuildLabel];
    sub.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    sub.font = [UIFont systemFontOfSize:8.3 weight:UIFontWeightSemibold];
    [cv addSubview:sub];

    self.modeBadge = [[UILabel alloc] initWithFrame:CGRectMake(174, 14, 80, 19)];
    self.modeBadge.font = [UIFont systemFontOfSize:8.8 weight:UIFontWeightBold];
    self.modeBadge.textAlignment = NSTextAlignmentCenter;
    self.modeBadge.layer.cornerRadius = 6;
    self.modeBadge.clipsToBounds = YES;
    [cv addSubview:self.modeBadge];

    UISegmentedControl *tabs = [[UISegmentedControl alloc] initWithItems:@[@"LINE", @"PRO", @"SYS"]];
    tabs.frame = CGRectMake(14, 46, 240, 26);
    tabs.selectedSegmentIndex = 0;
    tabs.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    tabs.selectedSegmentTintColor = [self accentEmerald];
    [tabs setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:0.78 alpha:1.0],
                                   NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold]}
                        forState:UIControlStateNormal];
    [tabs setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.blackColor,
                                   NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightBold]}
                        forState:UIControlStateSelected];
    [tabs addTarget:self action:@selector(tabChanged:) forControlEvents:UIControlEventValueChanged];
    [cv addSubview:tabs];

    // --- TAB 1: LINE ---
    self.lineTabView = [[UIView alloc] initWithFrame:CGRectMake(0, 78, 268, 252)];
    UIView *lineCard = [self makeBentoCard:CGRectMake(12, 2, 244, 158) inParent:self.lineTabView];
    [self addRow:@"Extended Guideline"  y:6   tag:1 initial:self.masterEnabled     accent:[self accentEmerald] inView:lineCard];
    [self addRow:@"Cushion / Bank Shot" y:36  tag:2 initial:self.cushionPrediction accent:[self accentEmerald] inView:lineCard];
    [self addRow:@"Ghost Ball Circle"   y:66  tag:3 initial:self.showGhostBall     accent:[self accentEmerald] inView:lineCard];
    [self addRow:@"Cue Deflection"      y:96  tag:4 initial:self.showDeflection    accent:[self accentEmerald] inView:lineCard];
    [self addRow:@"Pocket Lock Glow"    y:126 tag:5 initial:self.pocketLockGlow    accent:[self accentEmerald] inView:lineCard];

    UIView *bounceCard = [self makeBentoCard:CGRectMake(12, 166, 244, 78) inParent:self.lineTabView];
    self.bounceValueLabel = [self addSlider:@"Cushion Bounces"
                                  valueText:[NSString stringWithFormat:@"%dx", self.maxBounces]
                                          y:5 min:1.0f max:3.0f val:(float)self.maxBounces
                                        tag:101 accent:[self accentCyan] inView:bounceCard];
    self.widthValueLabel = [self addSlider:@"Line Thickness"
                                 valueText:[NSString stringWithFormat:@"%.1fpx", self.lineWidth]
                                         y:40 min:1.0f max:4.0f val:self.lineWidth
                                       tag:102 accent:[self accentCyan] inView:bounceCard];
    [cv addSubview:self.lineTabView];

    // --- TAB 2: PRO ---
    self.proTabView = [[UIView alloc] initWithFrame:CGRectMake(0, 78, 268, 252)];
    self.proTabView.hidden = YES;

    UIView *proCard = [self makeBentoCard:CGRectMake(12, 2, 244, 72) inParent:self.proTabView];
    [self addRow:@"Subtle Opacity Mode" y:6  tag:9  initial:self.stealthOpacity   accent:[self accentCyan] inView:proCard];
    [self addRow:@"Show Table Bounds"   y:36 tag:10 initial:self.showTableOutline accent:[self accentCyan] inView:proCard];

    UIView *calCard = [self makeBentoCard:CGRectMake(12, 82, 244, 82) inParent:self.proTabView];
    self.opacityValueLabel = [self addSlider:@"Guideline Opacity"
                                   valueText:[NSString stringWithFormat:@"%.0f%%", self.lineOpacity * 100.0f]
                                           y:6 min:0.25f max:1.0f val:self.lineOpacity
                                         tag:103 accent:[self accentCyan] inView:calCard];
    self.scaleValueLabel = [self addSlider:@"Table Calibration"
                                 valueText:[NSString stringWithFormat:@"%.0f%%", self.tableScale * 100.0f]
                                         y:42 min:0.85f max:1.15f val:self.tableScale
                                       tag:104 accent:[self accentCyan] inView:calCard];

    UIView *tipCard = [self makeBentoCard:CGRectMake(12, 172, 244, 68) inParent:self.proTabView];
    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(10, 8, 224, 52)];
    tip.numberOfLines = 3;
    tip.text = @"3-Finger Double-Tap hides the pill.\n100% Read-Only Engine — keep bounces at 1x and take natural 3-5s aim time.";
    tip.textColor = [UIColor colorWithWhite:0.70 alpha:1.0];
    tip.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightMedium];
    [tipCard addSubview:tip];
    [cv addSubview:self.proTabView];

    // --- TAB 3: SYS ---
    self.sysTabView = [[UIView alloc] initWithFrame:CGRectMake(0, 78, 268, 252)];
    self.sysTabView.hidden = YES;

    UIView *sysCard = [self makeBentoCard:CGRectMake(12, 2, 244, 100) inParent:self.sysTabView];
    [self addRow:@"Stream-Hide"  y:6  tag:6 initial:self.streamHide  accent:[self accentCyan] inView:sysCard];
    [self addRow:@"60 FPS Mode"  y:36 tag:7 initial:self.smooth60Fps accent:[self accentCyan] inView:sysCard];
    [self addRow:@"Demo Preview" y:66 tag:8 initial:self.demoPreview accent:[self accentCyan] inView:sysCard];

    UIView *licCard = [self makeBentoCard:CGRectMake(12, 110, 244, 104) inParent:self.sysTabView];
    self.licenseInfoLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 10, 224, 34)];
    self.licenseInfoLabel.numberOfLines = 2;
    self.licenseInfoLabel.text = [NSString stringWithFormat:@"Status: %@\nHWID: %@",
                                  self.licenseExpiry, [self.deviceHWID substringToIndex:MIN(13, self.deviceHWID.length)]];
    self.licenseInfoLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    self.licenseInfoLabel.font = [UIFont monospacedSystemFontOfSize:10.0 weight:UIFontWeightMedium];
    [licCard addSubview:self.licenseInfoLabel];

    UIButton *copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    copyBtn.frame = CGRectMake(10, 54, 108, 34);
    copyBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    copyBtn.layer.cornerRadius = 8;
    [copyBtn setTitle:@"Copy HWID" forState:UIControlStateNormal];
    [copyBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    copyBtn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [copyBtn addTarget:self action:@selector(copyHWID) forControlEvents:UIControlEventTouchUpInside];
    [licCard addSubview:copyBtn];

    UIButton *resetBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    resetBtn.frame = CGRectMake(126, 54, 108, 34);
    resetBtn.backgroundColor = [UIColor colorWithRed:0.96 green:0.25 blue:0.37 alpha:0.20];
    resetBtn.layer.cornerRadius = 8;
    [resetBtn setTitle:@"Reset Config" forState:UIControlStateNormal];
    [resetBtn setTitleColor:[UIColor colorWithRed:0.96 green:0.25 blue:0.37 alpha:1.0] forState:UIControlStateNormal];
    resetBtn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [resetBtn addTarget:self action:@selector(resetConfig) forControlEvents:UIControlEventTouchUpInside];
    [licCard addSubview:resetBtn];

    [cv addSubview:self.sysTabView];
    [win addSubview:self.menuContainer];
    [self refreshTheme];
}

- (void)buildAuthOverlayInWindow:(UIWindow *)win {
    CGSize b = win.bounds.size;
    CGRect f = CGRectMake((b.width - 280) * 0.5f, (b.height - 200) * 0.5f, 280, 200);
    self.authContainer = CreateSecureContainer(f, YES);

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView *card = [[UIVisualEffectView alloc] initWithEffect:blur];
    card.frame = self.authContainer.bounds;
    card.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.84];
    card.layer.cornerRadius = 18;
    card.clipsToBounds = YES;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [self accentEmerald].CGColor;
    [self.authContainer addSubview:card];

    UIView *cv = card.contentView;
    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(16, 16, 248, 22)];
    t.text = @"MIZ0 8BP PRO — LICENSE";
    t.textColor = UIColor.whiteColor;
    t.font = [UIFont systemFontOfSize:14 weight:UIFontWeightHeavy];
    t.textAlignment = NSTextAlignmentCenter;
    [cv addSubview:t];

    self.keyField = [[UITextField alloc] initWithFrame:CGRectMake(16, 52, 248, 36)];
    self.keyField.placeholder = @"Enter MIZ0-XXXX-XXXX key";
    self.keyField.textColor = UIColor.whiteColor;
    self.keyField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.keyField.layer.cornerRadius = 9;
    self.keyField.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    self.keyField.textAlignment = NSTextAlignmentCenter;
    self.keyField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.keyField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    [cv addSubview:self.keyField];

    self.authStatusLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 94, 248, 20)];
    self.authStatusLabel.text = @"Bind to device HWID to unlock";
    self.authStatusLabel.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
    self.authStatusLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    self.authStatusLabel.textAlignment = NSTextAlignmentCenter;
    [cv addSubview:self.authStatusLabel];

    UIButton *actBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    actBtn.frame = CGRectMake(16, 126, 248, 38);
    actBtn.backgroundColor = [self accentEmerald];
    actBtn.layer.cornerRadius = 10;
    [actBtn setTitle:@"ACTIVATE KEY" forState:UIControlStateNormal];
    [actBtn setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
    actBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightBold];
    [actBtn addTarget:self action:@selector(verifyLicenseKey) forControlEvents:UIControlEventTouchUpInside];
    [cv addSubview:actBtn];

    [win addSubview:self.authContainer];
}

- (void)verifyLicenseKey {
    NSString *key = [self.keyField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (key.length < 4) {
        self.authStatusLabel.text = @"Please enter a valid license key";
        self.authStatusLabel.textColor = [UIColor colorWithRed:0.96 green:0.25 blue:0.37 alpha:1.0];
        return;
    }
    self.authStatusLabel.text = @"Verifying with server...";
    self.authStatusLabel.textColor = [self accentCyan];

    NSURL *url = [NSURL URLWithString:kAuthEndpointURL];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSDictionary *body = @{@"key": key, @"hwid": self.deviceHWID, @"game": @"8bp"};
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err || !data) {
                self.authStatusLabel.text = @"Server unreachable — check internet";
                self.authStatusLabel.textColor = [UIColor colorWithRed:0.96 green:0.25 blue:0.37 alpha:1.0];
                return;
            }
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([json[@"valid"] boolValue]) {
                self.isUnlocked = YES;
                self.licenseExpiry = json[@"expires"] ?: @"ACTIVE";
                self.licenseInfoLabel.text = [NSString stringWithFormat:@"Expires: %@\nHWID: %@",
                                              self.licenseExpiry, [self.deviceHWID substringToIndex:MIN(13, self.deviceHWID.length)]];
                self.authContainer.hidden = YES;
                [self.keyField resignFirstResponder];
                [self hapticTick];
            } else {
                self.authStatusLabel.text = json[@"message"] ?: @"Invalid or expired key";
                self.authStatusLabel.textColor = [UIColor colorWithRed:0.96 green:0.25 blue:0.37 alpha:1.0];
            }
        });
    }] resume];
}

- (void)refreshTheme {
    if (self.masterEnabled) {
        self.modeBadge.text = @"READ-ONLY";
        self.modeBadge.textColor = [self accentEmerald];
        self.modeBadge.backgroundColor = [UIColor colorWithRed:0.13 green:0.77 blue:0.37 alpha:0.16];
        self.pillButton.layer.borderColor = [self accentEmerald].CGColor;
        self.menuCard.layer.borderColor = [UIColor colorWithRed:0.13 green:0.77 blue:0.37 alpha:0.32].CGColor;
    } else {
        self.modeBadge.text = @"STANDBY";
        self.modeBadge.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
        self.modeBadge.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        self.pillButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
        self.menuCard.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    }
    float alpha = self.stealthOpacity ? (self.lineOpacity * 0.55f) : self.lineOpacity;
    self.drawCanvas.alpha = alpha;
    self.cueLineLayer.lineWidth    = self.lineWidth;
    self.bankLineLayer.lineWidth   = self.lineWidth;
    self.targetLineLayer.lineWidth = self.lineWidth + 0.4f;
}

- (void)addRow:(NSString *)title y:(CGFloat)y tag:(NSInteger)tag initial:(BOOL)val accent:(UIColor *)accent inView:(UIView *)parent {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, y + 4, 166, 18)];
    lbl.text = title;
    lbl.textColor = [UIColor colorWithWhite:0.94 alpha:1.0];
    lbl.font = [UIFont systemFontOfSize:11.6 weight:UIFontWeightMedium];
    [parent addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(184, y - 3, 0, 0)];
    sw.transform = CGAffineTransformMakeScale(0.70, 0.70);
    sw.onTintColor = accent;
    sw.on = val;
    sw.tag = tag;
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    [parent addSubview:sw];
}

- (UILabel *)addSlider:(NSString *)title valueText:(NSString *)valText
                     y:(CGFloat)y min:(float)minV max:(float)maxV val:(float)curV
                   tag:(NSInteger)tag accent:(UIColor *)accent inView:(UIView *)parent {
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(12, y, 130, 14)];
    lbl.text = title;
    lbl.textColor = [UIColor colorWithWhite:0.76 alpha:1.0];
    lbl.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    [parent addSubview:lbl];

    UILabel *valLbl = [[UILabel alloc] initWithFrame:CGRectMake(170, y, 62, 14)];
    valLbl.text = valText;
    valLbl.textColor = UIColor.whiteColor;
    valLbl.font = [UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightSemibold];
    valLbl.textAlignment = NSTextAlignmentRight;
    [parent addSubview:valLbl];

    UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(12, y + 12, 220, 20)];
    slider.minimumValue = minV;
    slider.maximumValue = maxV;
    slider.value = curV;
    slider.tag = tag;
    slider.minimumTrackTintColor = accent;
    [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [parent addSubview:slider];
    return valLbl;
}

- (void)tabChanged:(UISegmentedControl *)seg {
    [self hapticTick];
    self.lineTabView.hidden = (seg.selectedSegmentIndex != 0);
    self.proTabView.hidden  = (seg.selectedSegmentIndex != 1);
    self.sysTabView.hidden  = (seg.selectedSegmentIndex != 2);
    seg.selectedSegmentTintColor = (seg.selectedSegmentIndex == 0) ? [self accentEmerald] : [self accentCyan];
}

- (void)toggleMenu {
    [self hapticTick];
    if (!self.isUnlocked) {
        self.authContainer.hidden = NO;
        return;
    }
    BOOL show = self.menuContainer.hidden;
    if (show && self.hostWindow) {
        CGRect b = self.hostWindow.bounds;
        CGFloat x = std::max<CGFloat>(10.0, std::min<CGFloat>(b.size.width  - 278.0, CGRectGetMinX(self.pillContainer.frame)));
        CGFloat y = std::max<CGFloat>(10.0, std::min<CGFloat>(b.size.height - 346.0, CGRectGetMaxY(self.pillContainer.frame) + 6.0));
        self.menuContainer.frame = CGRectMake(x, y, 268, 336);
        self.menuContainer.alpha = 0.0;
        self.menuContainer.transform = CGAffineTransformMakeScale(0.94, 0.94);
        self.menuContainer.hidden = NO;
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.5 options:0 animations:^{
            self.menuContainer.alpha = 1.0;
            self.menuContainer.transform = CGAffineTransformIdentity;
        } completion:nil];
    } else {
        [UIView animateWithDuration:0.14 animations:^{
            self.menuContainer.alpha = 0.0;
            self.menuContainer.transform = CGAffineTransformMakeScale(0.95, 0.95);
        } completion:^(BOOL finished) {
            self.menuContainer.hidden = YES;
            self.menuContainer.transform = CGAffineTransformIdentity;
        }];
    }
}

- (void)dragPill:(UIPanGestureRecognizer *)pan {
    if (!self.hostWindow) return;
    CGPoint t = [pan translationInView:self.hostWindow];
    CGRect b = self.hostWindow.bounds;
    CGFloat nx = std::max<CGFloat>(46.0, std::min<CGFloat>(b.size.width  - 46.0, self.pillContainer.center.x + t.x));
    CGFloat ny = std::max<CGFloat>(34.0, std::min<CGFloat>(b.size.height - 30.0, self.pillContainer.center.y + t.y));
    self.pillContainer.center = CGPointMake(nx, ny);
    [pan setTranslation:CGPointZero inView:self.hostWindow];
}

- (void)copyHWID {
    [self hapticTick];
    UIPasteboard.generalPasteboard.string = self.deviceHWID;
    self.licenseInfoLabel.text = @"HWID copied to clipboard!";
}

- (void)resetConfig {
    [self hapticTick];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"mc_ui_pref_init_v2"];
    [self loadSavedConfig];
    [self refreshTheme];
}

- (void)sliderChanged:(UISlider *)slider {
    if (slider.tag == 101) {
        self.maxBounces = (int)roundf(slider.value);
        self.bounceValueLabel.text = [NSString stringWithFormat:@"%dx", self.maxBounces];
    } else if (slider.tag == 102) {
        self.lineWidth = roundf(slider.value * 2.0f) / 2.0f;
        self.widthValueLabel.text = [NSString stringWithFormat:@"%.1fpx", self.lineWidth];
    } else if (slider.tag == 103) {
        self.lineOpacity = roundf(slider.value * 20.0f) / 20.0f;
        self.opacityValueLabel.text = [NSString stringWithFormat:@"%.0f%%", self.lineOpacity * 100.0f];
    } else if (slider.tag == 104) {
        self.tableScale = roundf(slider.value * 100.0f) / 100.0f;
        self.scaleValueLabel.text = [NSString stringWithFormat:@"%.0f%%", self.tableScale * 100.0f];
    }
    [self refreshTheme];
    [self saveConfig];
}

- (void)switchChanged:(UISwitch *)sw {
    [self hapticTick];
    switch (sw.tag) {
        case 1: self.masterEnabled     = sw.isOn; break;
        case 2: self.cushionPrediction = sw.isOn; break;
        case 3: self.showGhostBall     = sw.isOn; break;
        case 4: self.showDeflection    = sw.isOn; break;
        case 5: self.pocketLockGlow    = sw.isOn; break;
        case 6: {
            self.streamHide = sw.isOn;
            UIView *targetHost = self.streamHide ? self.secureHostView : self.normalHostView;
            if (self.drawCanvas.superview != targetHost) {
                [self.drawCanvas removeFromSuperview];
                [targetHost addSubview:self.drawCanvas];
            }
            break;
        }
        case 7:
            self.smooth60Fps = sw.isOn;
            self.displayLink.preferredFramesPerSecond = sw.isOn ? 60 : 30;
            break;
        case 8:  self.demoPreview      = sw.isOn; break;
        case 9:  self.stealthOpacity   = sw.isOn; break;
        case 10: self.showTableOutline = sw.isOn; break;
        default: break;
    }
    [self refreshTheme];
    [self saveConfig];
}

- (void)renderFrame {
    if (!self.isUnlocked) return;

    CGSize sz = self.drawCanvas.bounds.size;
    UIBezierPath *tableP   = [UIBezierPath bezierPath];
    UIBezierPath *cueP     = [UIBezierPath bezierPath];
    UIBezierPath *bankP    = [UIBezierPath bezierPath];
    UIBezierPath *targetP  = [UIBezierPath bezierPath];
    UIBezierPath *deflectP = [UIBezierPath bezierPath];
    UIBezierPath *ghostP   = [UIBezierPath bezierPath];
    UIBezierPath *pocketP  = [UIBezierPath bezierPath];

    BOOL activeShot = NO;
    BOOL pocketLocked = NO;

    if (self.masterEnabled) {
        CGFloat baseW = sz.width * 0.72f * self.tableScale;
        CGFloat baseH = baseW * 0.50f;
        if (baseH > sz.height * 0.74f) {
            baseH = sz.height * 0.74f;
            baseW = baseH * 2.0f;
        }
        CGRect tableRect = CGRectMake((sz.width - baseW) * 0.5f,
                                      (sz.height - baseH) * 0.54f,
                                      baseW, baseH);
        float ballR = (float)(baseW * (Miz08BPOffsets::kBallRadius / (Miz08BPOffsets::kTableHalfWidth * 2.0)));
        CGRect innerTable = CGRectInset(tableRect, ballR, ballR);

        if (self.showTableOutline || self.demoPreview) {
            [tableP appendPath:[UIBezierPath bezierPathWithRoundedRect:tableRect cornerRadius:10.0f]];
        }

        Vec2 pockets[6] = {
            {(float)CGRectGetMinX(tableRect), (float)CGRectGetMinY(tableRect)},
            {(float)CGRectGetMidX(tableRect), (float)CGRectGetMinY(tableRect)},
            {(float)CGRectGetMaxX(tableRect), (float)CGRectGetMinY(tableRect)},
            {(float)CGRectGetMinX(tableRect), (float)CGRectGetMaxY(tableRect)},
            {(float)CGRectGetMidX(tableRect), (float)CGRectGetMaxY(tableRect)},
            {(float)CGRectGetMaxX(tableRect), (float)CGRectGetMaxY(tableRect)}
        };

        std::vector<PoolBall> balls;
        Vec2 cueOrigin{};
        Vec2 aimDir{1.0f, 0.0f};
        bool hasShot = false;

        if (self.demoPreview) {
            self.demoPhase += self.smooth60Fps ? 0.012f : 0.024f;
            cueOrigin = {
                (float)(CGRectGetMinX(tableRect) + baseW * 0.28f),
                (float)(CGRectGetMidY(tableRect) + baseH * 0.08f)
            };
            float angle = -0.35f + sinf(self.demoPhase) * 0.55f;
            aimDir = Norm2({cosf(angle), sinf(angle)});

            balls.push_back({cueOrigin, 0, true});
            balls.push_back({{(float)(CGRectGetMinX(tableRect) + baseW * 0.64f),
                              (float)(CGRectGetMinY(tableRect) + baseH * 0.36f)}, 8, true});
            balls.push_back({{(float)(CGRectGetMinX(tableRect) + baseW * 0.72f),
                              (float)(CGRectGetMinY(tableRect) + baseH * 0.70f)}, 3, true});
            hasShot = true;
        } else if (Miz08BPOffsets::GameManagerPtr != 0x0) {
            uintptr_t gm = 0, table = 0, cue = 0, arrPtr = 0;
            int32_t count = 0;
            bool aiming = true;
            float angle = 0.0f;

            if (SafeRead(self.mainBase + Miz08BPOffsets::GameManagerPtr, gm) &&
                SafeRead(gm + Miz08BPOffsets::TablePtr, table) &&
                SafeRead(gm + Miz08BPOffsets::CuePtr, cue) &&
                SafeRead(table + Miz08BPOffsets::BallsArrayPtr, arrPtr) &&
                SafeRead(table + Miz08BPOffsets::BallsCount, count) &&
                ReadCoord(cue + Miz08BPOffsets::CueAngle, angle)) {

                if (Miz08BPOffsets::IsAiming != 0x0) {
                    SafeRead(cue + Miz08BPOffsets::IsAiming, aiming);
                }

                if (aiming && count > 0 && count <= 22) {
                    float cx = (float)CGRectGetMidX(tableRect);
                    float cy = (float)CGRectGetMidY(tableRect);
                    float sx = (float)(baseW / (Miz08BPOffsets::kTableHalfWidth * 2.0));
                    float sy = (float)(baseH / (Miz08BPOffsets::kTableHalfHeight * 2.0));

                    bool foundCue = false;
                    for (int i = 0; i < count; i++) {
                        uintptr_t bPtr = 0;
                        if (!SafeRead(arrPtr + (uintptr_t)i * sizeof(uintptr_t), bPtr) || !bPtr) continue;
                        int32_t state = 1, num = i;
                        float bx = 0.0f, by = 0.0f;
                        if (Miz08BPOffsets::BallState != 0x0)  SafeRead(bPtr + Miz08BPOffsets::BallState, state);
                        if (Miz08BPOffsets::BallNumber != 0x0) SafeRead(bPtr + Miz08BPOffsets::BallNumber, num);
                        if (!ReadCoord(bPtr + Miz08BPOffsets::BallPosX, bx) ||
                            !ReadCoord(bPtr + Miz08BPOffsets::BallPosY, by)) continue;

                        Vec2 screenPos = { cx + bx * sx, cy - by * sy };
                        bool onTbl = (state == 1);
                        balls.push_back({screenPos, num, onTbl});
                        if (num == 0 && onTbl) {
                            cueOrigin = screenPos;
                            foundCue = true;
                        }
                    }

                    if (foundCue) {
                        aimDir = Norm2({cosf(angle), -sinf(angle)});
                        hasShot = true;
                    }
                }
            }
        }

        if (hasShot) {
            activeShot = YES;
            Vec2 curOrigin = cueOrigin;
            Vec2 curDir    = aimDir;
            int maxSegs    = self.cushionPrediction ? (self.maxBounces + 1) : 1;

            for (int seg = 0; seg < maxSegs; seg++) {
                HitResult hit = CastCueRay(curOrigin, curDir, ballR, innerTable, balls, 0);
                if (!hit.hitBall && !hit.hitWall) break;

                UIBezierPath *segPath = (seg == 0) ? cueP : bankP;
                [segPath moveToPoint:CGPointMake(curOrigin.x, curOrigin.y)];
                [segPath addLineToPoint:CGPointMake(hit.hitCenter.x, hit.hitCenter.y)];

                if (hit.hitBall && hit.ballIdx >= 0) {
                    Vec2 objPos = balls[hit.ballIdx].pos;
                    Vec2 objDir = Norm2(objPos - hit.hitCenter);

                    if (self.showGhostBall) {
                        CGRect gRect = CGRectMake(hit.hitCenter.x - ballR, hit.hitCenter.y - ballR,
                                                  ballR * 2.0f, ballR * 2.0f);
                        [ghostP appendPath:[UIBezierPath bezierPathWithOvalInRect:gRect]];
                    }

                    Vec2 tOrig = objPos;
                    Vec2 tDir  = objDir;
                    int objSegs = self.cushionPrediction ? 2 : 1;
                    for (int os = 0; os < objSegs; os++) {
                        HitResult tHit = CastCueRay(tOrig, tDir, ballR, innerTable, balls, hit.ballIdx);
                        if (!tHit.hitBall && !tHit.hitWall) break;

                        [targetP moveToPoint:CGPointMake(tOrig.x, tOrig.y)];
                        [targetP addLineToPoint:CGPointMake(tHit.hitCenter.x, tHit.hitCenter.y)];

                        if (self.pocketLockGlow) {
                            float pocketRad = ballR * 2.35f;
                            for (int p = 0; p < 6; p++) {
                                if (Len2(tHit.hitCenter - pockets[p]) <= pocketRad) {
                                    pocketLocked = YES;
                                    CGRect pr = CGRectMake(pockets[p].x - ballR * 1.45f,
                                                           pockets[p].y - ballR * 1.45f,
                                                           ballR * 2.9f, ballR * 2.9f);
                                    [pocketP appendPath:[UIBezierPath bezierPathWithOvalInRect:pr]];
                                    break;
                                }
                            }
                        }

                        if (!tHit.hitWall || pocketLocked) break;
                        float dDotN = Dot2(tDir, tHit.wallNormal);
                        tDir = Norm2(tDir - tHit.wallNormal * (2.0f * dDotN));
                        tOrig = tHit.hitCenter + tHit.wallNormal * 0.25f;
                    }

                    if (self.showDeflection) {
                        Vec2 tang = {-objDir.y, objDir.x};
                        if (Dot2(tang, curDir) < 0.0f) tang = tang * -1.0f;
                        float tangLen = (float)(baseW * 0.16f);
                        Vec2 tangEnd = hit.hitCenter + tang * tangLen;
                        [deflectP moveToPoint:CGPointMake(hit.hitCenter.x, hit.hitCenter.y)];
                        [deflectP addLineToPoint:CGPointMake(tangEnd.x, tangEnd.y)];
                    }
                    break;
                }

                if (hit.hitWall) {
                    float dDotN = Dot2(curDir, hit.wallNormal);
                    curDir = Norm2(curDir - hit.wallNormal * (2.0f * dDotN));
                    curOrigin = hit.hitCenter + hit.wallNormal * 0.25f;
                }
            }
        }
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.tableFrameLayer.path  = tableP.CGPath;
    self.cueLineLayer.path     = cueP.CGPath;
    self.bankLineLayer.path    = bankP.CGPath;
    self.targetLineLayer.path  = targetP.CGPath;
    self.deflectLineLayer.path = deflectP.CGPath;
    self.ghostBallLayer.path   = ghostP.CGPath;
    self.pocketGlowLayer.path  = pocketP.CGPath;

    if (activeShot) {
        self.hudBadge.text = pocketLocked ? @"MIZ0 8BP  •  POCKET LOCK" : @"MIZ0 8BP  •  PREDICTING";
        self.hudBadge.textColor = pocketLocked ? [self accentEmerald] : [UIColor colorWithWhite:0.95 alpha:1.0];
        self.hudBadge.hidden = NO;
    } else {
        self.hudBadge.hidden = YES;
    }
    [CATransaction commit];
}

@end

static MCAnalyticsOverlayManager *gMCAnalytics = nil;

// Delayed 8.0s attach so startup integrity checks finish before any overlay mounts
__attribute__((constructor))
static void MCAnalyticsInit(void) {
    MCInstallBundleSpoof();

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        gMCAnalytics = [[MCAnalyticsOverlayManager alloc] init];
        [gMCAnalytics attach];
    });
}
