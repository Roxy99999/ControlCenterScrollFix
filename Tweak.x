//
//  控制中心上滑修复 — Tweak.x   (v1.0.3)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心（等同“没堆满”）
//   · 竖屏、下面真有按钮要露出            → 保留系统原生整板滑行
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  v1.0.3 修复两处回归：
//   1) v1.0.2 去掉了 _scrollViewIsScrollable 的改写，系统仍认为“可滚动”，
//      dismissal pan 被手势失败依赖挡住 → 既不滑行也不收起（卡死）。本版恢复双 hook，
//      铺满时两处同时返回 NO，上滑才能落到 dismissal 收起。
//   2) v1.0.1/v1.0.2 用 contentSize.height - bounds.height 判溢出。bounds 很可能被
//      Auto Layout 撑到内容大小，导致差值恒为 0，把“真溢出”全判成“铺满”。
//      本版改用 frame（实际可视高度）作为基准来算溢出量。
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

// 一行控制按钮 >= 80pt；30pt 能吃掉浮点/contentInset 误差，又远小于一整行。
static const CGFloat kCCSFRealOverflowMin = 30.0;

// ---------- 校准日志（确认无误后会移除）----------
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

// 缓存系统原生的返回值，供日志使用（避免在 CCSFDecide 里再次调用方法造成递归 hook）。
static int ccsfSysScrollable = -1;   // _scrollViewIsScrollable 的 %orig
static int ccsfPanOrig = -1;         // _scrollPanGestureRecognizerShouldBegin: 的 %orig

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
//   0 = 拦掉滑行（竖屏刚好铺满）→ 两处 hook 都返回 NO，上滑落到 dismiss 收起
static int CCSFDecide(id self, const char *where) {
    if (![self respondsToSelector:@selector(overlayScrollView)]) {
        CCSFLog("%s NO_OVERLAY_SCROLLVIEW -> PASS", where);
        return 1;
    }
    UIScrollView *sv = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
    if (!sv) {
        CCSFLog("%s NIL_SCROLLVIEW -> PASS", where);
        return 1;
    }

    CGSize cs = sv.contentSize;
    CGSize bs = sv.bounds.size;
    CGSize fs = sv.frame.size;

    // 横屏判定沿用 v1.0.2（真机已验证有效）：bounds 更宽，或内容宽度超出可视宽度。
    BOOL landscape = (bs.width > bs.height) || (fs.width > fs.height) || (cs.width > bs.width + 8.0);
    if (landscape) {
        CCSFLog("%s LANDSCAPE cs=%.0fx%.0f bs=%.0fx%.0f fs=%.0fx%.0f panOrig=%d -> PASS",
                where, cs.width, cs.height, bs.width, bs.height, fs.width, fs.height, ccsfPanOrig);
        return 1; // 横屏永远放行原生左右滑动
    }

    if (bs.height < 1 || fs.height < 1) {
        CCSFLog("%s INVALID cs=%.0fx%.0f bs=%.0fx%.0f fs=%.0fx%.0f -> PASS",
                where, cs.width, cs.height, bs.width, bs.height, fs.width, fs.height);
        return 1; // 布局没就绪，不干预
    }

    // 关键修正：可视高度优先用 frame（视图实际占位），bounds 可能被 Auto Layout 撑到内容大小。
    CGFloat visibleH = (fs.height > 1.0) ? fs.height : bs.height;
    CGFloat overflow = cs.height - visibleH;
    int decision = (overflow > kCCSFRealOverflowMin) ? 1 : 0;
    CCSFLog("%s PORTRAIT csH=%.0f bsH=%.0f fsH=%.0f visH=%.0f overflow=%.1f sysScroll=%d panOrig=%d -> %s",
            where, cs.height, bs.height, fs.height, visibleH, overflow,
            ccsfSysScrollable, ccsfPanOrig, decision ? "PASS(slide)" : "BLOCK(dismiss)");
    return decision;
}

// ============================================================
// CCUIModularControlCenterOverlayViewController — 手势仲裁中心
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

// 滚动 pan 的闸门：铺满且没溢出时不让它启动。
- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfPanOrig = orig ? 1 : 0;
    if (ccsfEnabled && CCSFDecide(self, "PAN") == 0) {
        CCSFLog("PAN -> forced NO (orig=%d)", ccsfPanOrig);
        return NO;
    }
    return orig;
}

// 双保险（v1.0.2 误删导致收起卡死）：让系统内部同步认为此刻“不可滚动”，
// 这样 dismissal pan 才会接管上滑 → 收起控制中心。
- (BOOL)_scrollViewIsScrollable {
    BOOL orig = %orig;
    ccsfSysScrollable = orig ? 1 : 0;
    if (ccsfEnabled && CCSFDecide(self, "SCL") == 0) {
        CCSFLog("SCL -> forced NO (orig=%d)", ccsfSysScrollable);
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
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.3 === enabled=%d min=%.1f\n",
                ccsfEnabled, kCCSFRealOverflowMin);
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
