//
//  控制中心上滑修复 — Tweak.x   (v1.0.2)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心
//   · 竖屏、下面真有按钮要露出            → 保留系统原生整板滑行
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  v1.0.2 相对 1.0.1 的两处修正：
//   1) 横屏不再被误判：横屏内容是左右排布，垂直高度差≈0，1.0.1 会当成“没溢出”禁掉滑行。
//      现在识别横屏（系统方向 或 横向 contentSize 超出）后直接放行。
//   2) 去掉 _scrollViewIsScrollable 的改写（只记录不改写）。它可能在布局完成前被调用并
//      被系统缓存，导致后来加了一行按钮仍被判成“不可滚动”。判定只放在手势触发的那一刻。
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

// 一行控制按钮 >= 80pt；“刚好铺满”时 contentSize 与 bounds 几乎相等。
// 取 12pt：能吃到小误差，又远小于一整行。
static const CGFloat kCCSFRealOverflowMin = 12.0;

// ---------- 校准日志（下个版本确认无误后会移除）----------
static FILE *ccsfLog = NULL;
static int ccsfLines = 0;
static void CCSFLog(const char *fmt, ...) {
    if (!ccsfLog || ccsfLines > 400) return;
    fprintf(ccsfLog, "%3d ", ccsfLines++);
    va_list args;
    va_start(args, fmt);
    vfprintf(ccsfLog, fmt, args);
    va_end(args);
    fputc('\n', ccsfLog);
    fflush(ccsfLog);
}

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

// 手势触发那一刻的判定：
//   1 = 放行（真溢出 / 横屏 / 数据不可信）→ 走 %orig，原生滑行
//   0 = 拦掉滑行（竖屏刚好铺满）→ 上滑落到 dismiss 收起
static int CCSFDecide(id self) {
    if (![self respondsToSelector:@selector(overlayScrollView)]) return 1;
    UIScrollView *sv = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
    if (!sv) return 1;

    CGSize cs = sv.contentSize;
    CGSize bs = sv.bounds.size;
    // 横屏判定完全用尺寸，避开 statusBarOrientation（iOS 13+ deprecated，云端 -Werror 报错）。
    // 横屏时内容左右排布：scrollView 更宽（bounds 宽>高），或 contentSize 宽度超出可视宽度。
    BOOL landscape = (bs.width > bs.height) || (cs.width > bs.width + 8.0);
    CGFloat diffY = cs.height - bs.height;
    int sysScrollable = -1;
    if ([self respondsToSelector:@selector(_scrollViewIsScrollable)]) {
        sysScrollable = ((BOOL (*)(id, SEL))objc_msgSend)(self, @selector(_scrollViewIsScrollable)) ? 1 : 0;
    }

    if (bs.width < 1 || bs.height < 1) {
        CCSFLog("SKIP invalid bounds cs=%.0fx%.0f bs=%.0fx%.0f", cs.width, cs.height, bs.width, bs.height);
        return 1; // 布局还没就绪，不干预
    }
    if (landscape) {
        CCSFLog("LANDSCAPE pass cs=%.0fx%.0f bs=%.0fx%.0f sysScroll=%d", cs.width, cs.height, bs.width, bs.height, sysScrollable);
        return 1; // 横屏永远放行原生左右滑动
    }
    int decision = (diffY > kCCSFRealOverflowMin) ? 1 : 0;
    CCSFLog("PORTRAIT cs=%.0fx%.0f bs=%.0fx%.0f diffY=%.1f sysScroll=%d -> %s",
            cs.width, cs.height, bs.width, bs.height, diffY, sysScrollable,
            decision ? "PASS" : "BLOCK");
    return decision;
}

// ============================================================
// CCUIModularControlCenterOverlayViewController — 手势仲裁中心
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

// 唯一的闸门：只在手势真正要开始时判定，避免早阶段性缓存问题。
- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    if (ccsfEnabled && CCSFDecide(self) == 0) {
        return NO;
    }
    return orig;
}

// 确认是否真的走到收起，用于校准。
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
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.2 === enabled=%d min=%.1f\n", ccsfEnabled, kCCSFRealOverflowMin);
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
