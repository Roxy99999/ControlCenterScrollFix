//
//  控制中心上滑修复 — Tweak.x   (v1.0.7)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心
//   · 竖屏、下面真有按钮要露出            → 上滑 = 整板滑行露出下面按钮
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  v1.0.6 — 前五版改手势闸门无效（视频证明面板全程未动、直接收起）。
//  本版三路并进：
//   1) 真溢出但可滚距离不足一整行时，手势开始时把 contentSize 撑到
//      "多两行"的可滚量，复用系统已验证的滑行逻辑（多两行时能滑）。
//   2) hook presentation provider 的 finalTransitionTypeForState:，真溢出+上滑时
//      放大 translation 喂给 %orig，让系统自己算出"展开滑行"类型，不猜枚举数值。
//   3) 补齐之前漏掉的 scrollView:gestureRecognizerShouldBegin: 闸门。
//   全链路日志兜底：contentSize / contentOffset / transition type / translation。
//
//  类/方法签名来自 iOS 15.5 class-dump（lechium/iPhone_OS_15.5，与 15.4.1 差一小版本）。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.controlcenterscrollfix";
static BOOL ccsfEnabled = YES;

// 真机数据：铺满 overflow=-33，多一行 +51（不滑），多两行 +135（能滑），一行 = 84pt。
static const CGFloat kCCSFRealOverflowMin = 10.0;
// 撑大可滚量：必须超过系统实测能滑的 135pt。v1.0.6 用 90pt 不够，v1.0.7 提到 160pt 留足余量。
static const CGFloat kCCSFSlideMinOverflow = 160.0;

// ---------- 校准日志（确认无误后会移除）----------
static FILE *ccsfLog = NULL;
static int ccsfLines = 0;
static void CCSFLog(const char *fmt, ...) {
    if (!ccsfLog || ccsfLines > 800) return;
    fprintf(ccsfLog, "%3d ", ccsfLines++);
    va_list args;
    va_start(args, fmt);
    vfprintf(ccsfLog, fmt, args);
    va_end(args);
    fputc('\n', ccsfLog);
    fflush(ccsfLog);
}

// 缓存系统原生返回值供日志用（避免在 CCSFDecide 里再次调用方法造成递归 hook）。
static int ccsfSysScrollable = -1;
static int ccsfPanOrig = -1;
static int ccsfPanVelOrig = -1;
static int ccsfDismissPanOrig = -1;
static int ccsfDismissFlickOrig = -1;

// overlayVC 弱引用：presentation provider 里没有 self，靠它拿 scrollView 判定。
static __weak id ccsfOverlayVC = nil;

static void CCSFRelaunchPrefs() {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    CFPropertyListRef raw = CFPreferencesCopyAppValue(
        CFSTR("enabled"), (__bridge CFStringRef)kDomain);
    if (raw && CFGetTypeID(raw) == CFBooleanGetTypeID()) {
        ccsfEnabled = CFBooleanGetValue((CFBooleanRef)raw);
    } else {
        ccsfEnabled = YES;
    }
    if (raw) CFRelease(raw);
}

// 三态判定：
//   1 = 真溢出（竖屏下面还有按钮）
//   0 = 竖屏刚好铺满
//  -1 = 横屏 / 读不到 / 布局未就绪 → 完全放行系统原逻辑，绝不误伤
static int CCSFDecide(id self, const char *where) {
    if (!self || ![self respondsToSelector:@selector(overlayScrollView)]) {
        CCSFLog("%s NO_OVERLAY_SCROLLVIEW -> PASS", where);
        return -1;
    }
    UIScrollView *sv = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
    if (!sv) {
        CCSFLog("%s NIL_SCROLLVIEW -> PASS", where);
        return -1;
    }

    CGSize cs = sv.contentSize;
    CGSize bs = sv.bounds.size;
    CGSize fs = sv.frame.size;

    BOOL landscape = (bs.width > bs.height) || (fs.width > fs.height) || (cs.width > bs.width + 8.0);
    if (landscape) {
        CCSFLog("%s LANDSCAPE cs=%.0fx%.0f bs=%.0fx%.0f -> PASS",
                where, cs.width, cs.height, bs.width, bs.height);
        return -1;
    }

    if (bs.height < 1 || fs.height < 1) {
        CCSFLog("%s INVALID cs=%.0fx%.0f bs=%.0fx%.0f -> PASS",
                where, cs.width, cs.height, bs.width, bs.height);
        return -1;
    }

    CGFloat visibleH = (fs.height > 1.0) ? fs.height : bs.height;
    CGFloat overflow = cs.height - visibleH;
    int state = (overflow > kCCSFRealOverflowMin) ? 1 : 0;
    CCSFLog("%s PORTRAIT csH=%.0f visH=%.0f overflow=%.1f offY=%.1f sys=%d pan=%d vel=%d dPan=%d dFlick=%d -> %s",
            where, cs.height, visibleH, overflow, sv.contentOffset.y,
            ccsfSysScrollable, ccsfPanOrig, ccsfPanVelOrig, ccsfDismissPanOrig, ccsfDismissFlickOrig,
            state == 1 ? "OVERFLOW(slide)" : (state == 0 ? "FULL(dismiss)" : "NATIVE"));
    return state;
}

// 真溢出且可滚距离不足时，把 contentSize 撑到 kCCSFSlideMinOverflow，
// 让系统按"多两行"的已验证逻辑产生整板滑行。只在手势开始时改一次，避免影响静态布局。
static void CCSFEnsureSlideRoom(id self) {
    if (!self || ![self respondsToSelector:@selector(overlayScrollView)]) return;
    UIScrollView *sv = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
    if (!sv) return;
    CGSize cs = sv.contentSize;
    CGFloat visH = sv.frame.size.height > 1.0 ? sv.frame.size.height : sv.bounds.size.height;
    if (cs.height - visH > kCCSFRealOverflowMin && cs.height - visH < kCCSFSlideMinOverflow) {
        CGSize newSize = CGSizeMake(cs.width, visH + kCCSFSlideMinOverflow);
        [sv setContentSize:newSize];
        CCSFLog("EXPAND contentSize.height %.0f -> %.0f (visH=%.0f)", cs.height, newSize.height, visH);
    }
}

// ============================================================
// presentation provider — 最终转场类型判定（整板滑行 vs 收起）
// 真溢出 + 上滑：放大上滑位移喂给 %orig，让系统自己算出展开类型，不猜枚举数值。
// ============================================================
%hook CCUIOverlayStatusBarPresentationProvider
- (unsigned long long)finalTransitionTypeForState:(id)state gestureTranslation:(CGPoint)trans gestureVelocity:(CGPoint)vel {
    int s = ccsfEnabled ? CCSFDecide(ccsfOverlayVC, "FTYPE") : -1;
    if (s == 1 && trans.y < -0.5) {
        CGPoint bigTrans = CGPointMake(trans.x, -240.0);
        CGPoint softVel  = CGPointMake(vel.x, -60.0);
        unsigned long long t = %orig(state, bigTrans, softVel);
        CCSFLog("FTYPE StatusBar FORCED trans.y %.0f->%.0f vel.y %.0f->%.0f type=%llu",
                trans.y, bigTrans.y, vel.y, softVel.y, t);
        return t;
    }
    unsigned long long t = %orig;
    CCSFLog("FTYPE StatusBar NATIVE trans=(%.0f,%.0f) vel=(%.0f,%.0f) type=%llu",
            trans.x, trans.y, vel.x, vel.y, t);
    return t;
}
- (id)transitionStateForType:(unsigned long long)type interactive:(BOOL)interactive translation:(CGPoint)trans {
    id st = %orig;
    const char *desc = [[st description] UTF8String];
    CCSFLog("TSTATE StatusBar type=%llu interactive=%d => %s", type, interactive, desc ? desc : "(nil)");
    return st;
}
%end

%hook CCUIOverlaySlideUpPresentationProvider
- (unsigned long long)finalTransitionTypeForState:(id)state gestureTranslation:(CGPoint)trans gestureVelocity:(CGPoint)vel {
    int s = ccsfEnabled ? CCSFDecide(ccsfOverlayVC, "FTYPE") : -1;
    if (s == 1 && trans.y < -0.5) {
        CGPoint bigTrans = CGPointMake(trans.x, -240.0);
        CGPoint softVel  = CGPointMake(vel.x, -60.0);
        unsigned long long t = %orig(state, bigTrans, softVel);
        CCSFLog("FTYPE SlideUp FORCED trans.y %.0f->%.0f vel.y %.0f->%.0f type=%llu",
                trans.y, bigTrans.y, vel.y, softVel.y, t);
        return t;
    }
    unsigned long long t = %orig;
    CCSFLog("FTYPE SlideUp NATIVE trans=(%.0f,%.0f) vel=(%.0f,%.0f) type=%llu",
            trans.x, trans.y, vel.x, vel.y, t);
    return t;
}
- (id)transitionStateForType:(unsigned long long)type interactive:(BOOL)interactive translation:(CGPoint)trans {
    id st = %orig;
    const char *desc = [[st description] UTF8String];
    CCSFLog("TSTATE SlideUp type=%llu interactive=%d => %s", type, interactive, desc ? desc : "(nil)");
    return st;
}
%end

%hook CCUIOverlayScaleFadePresentationProvider
- (unsigned long long)finalTransitionTypeForState:(id)state gestureTranslation:(CGPoint)trans gestureVelocity:(CGPoint)vel {
    int s = ccsfEnabled ? CCSFDecide(ccsfOverlayVC, "FTYPE") : -1;
    if (s == 1 && trans.y < -0.5) {
        CGPoint bigTrans = CGPointMake(trans.x, -240.0);
        CGPoint softVel  = CGPointMake(vel.x, -60.0);
        unsigned long long t = %orig(state, bigTrans, softVel);
        CCSFLog("FTYPE ScaleFade FORCED trans.y %.0f->%.0f vel.y %.0f->%.0f type=%llu",
                trans.y, bigTrans.y, vel.y, softVel.y, t);
        return t;
    }
    unsigned long long t = %orig;
    CCSFLog("FTYPE ScaleFade NATIVE trans=(%.0f,%.0f) vel=(%.0f,%.0f) type=%llu",
            trans.x, trans.y, vel.x, vel.y, t);
    return t;
}
- (id)transitionStateForType:(unsigned long long)type interactive:(BOOL)interactive translation:(CGPoint)trans {
    id st = %orig;
    const char *desc = [[st description] UTF8String];
    CCSFLog("TSTATE ScaleFade type=%llu interactive=%d => %s", type, interactive, desc ? desc : "(nil)");
    return st;
}
%end

// ============================================================
// overlayVC — 手势闸门 + 缓存引用 + 撑开可滚距离
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

- (void)viewDidLoad {
    %orig;
    ccsfOverlayVC = self;
}

// 补齐之前漏掉的闸门：scrollView 的 delegate 判定。
- (BOOL)scrollView:(id)sv gestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "SVGB") : -1;
    if (state == 1) return YES;
    return orig;
}

// 滚动 pan 闸门：真溢出时先撑开可滚距离，再强制放行。
- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfPanOrig = orig ? 1 : 0;
    ccsfOverlayVC = self;
    int state = ccsfEnabled ? CCSFDecide(self, "PAN") : -1;
    if (state == 1) {
        CCSFEnsureSlideRoom(self);
        return YES;
    }
    if (state == 0) return NO;
    return orig;
}

- (BOOL)_scrollPanGestureRecognizerCanBeginForGestureVelocity:(CGPoint)velocity {
    BOOL orig = %orig;
    ccsfPanVelOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "VEL") : -1;
    if (state == 1) return YES;
    return orig;
}

- (BOOL)_scrollViewIsScrollable {
    BOOL orig = %orig;
    ccsfSysScrollable = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "SCL") : -1;
    if (state == 0) return NO;
    if (state == 1) return YES;
    return orig;
}

// 收起 pan / flick：真溢出时拦掉，让滚动独占上滑。
- (BOOL)_dismissalPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfDismissPanOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "DPAN") : -1;
    if (state == 1) return NO;
    return orig;
}
- (BOOL)_dismissalFlickGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfDismissFlickOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "FLK") : -1;
    if (state == 1) return NO;
    return orig;
}

- (void)scrollViewDidScroll:(id)sv {
    %orig;
    if (ccsfEnabled && ccsfOverlayVC == self) {
        UIScrollView *s = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
        if (s) CCSFLog("SCROLL offY=%.1f csH=%.0f", s.contentOffset.y, s.contentSize.height);
    }
}

- (id)_beginDismissalAnimated:(BOOL)animated interactive:(BOOL)interactive {
    CCSFLog(">>> DISMISS animated=%d interactive=%d", animated, interactive);
    return %orig;
}

%end

// ============================================================
// 初始化 + 偏好实时刷新
// ============================================================
%ctor {
    CCSFRelaunchPrefs();
    ccsfLog = fopen("/var/jb/tmp/ccsf_diag.txt", "w");
    if (ccsfLog) {
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.7 === enabled=%d min=%.1f slideMin=%.1f\n",
                ccsfEnabled, kCCSFRealOverflowMin, kCCSFSlideMinOverflow);
        fflush(ccsfLog);
    }
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)CCSFRelaunchPrefs,
        CFSTR("com.roxy.controlcenterscrollfix/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
