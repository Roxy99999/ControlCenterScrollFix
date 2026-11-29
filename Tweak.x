//
//  控制中心上滑修复 — Tweak.x   (v1.0.4)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心（等同“没堆满”）
//   · 竖屏、下面真有按钮要露出            → 保留系统原生整板滑行
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  v1.0.4 依据真机日志（ccsf_diag.txt）修正：
//   铺满 csH=779 overflow=-33 panOrig=0；多一行 csH=863 overflow=+51 panOrig=1；
//   多两行 csH=947 overflow=+135 panOrig=1，一行按钮 = 84pt。
//   日志证明多一行时系统 panOrig 已经是 1（放行），手势闸门并非瓶颈；
//   区别在于可滚动量 51pt 不足一整行，系统不产生明显整板滑行。
//   本版在真溢出时把 scroll pan 的三个闸门全部强制放行（shouldBegin / velocity /
//   isScrollable），确保系统不会因速度门控或内部缓存打折扣；铺满时三处一起拦，
//   让 dismissal 收起；横屏三处一律 %orig 不干预。保留增强日志确认物理滚动量。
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

// 真机数据：铺满 overflow=-33，多一行 +51，多两行 +135，一行 = 84pt。
static const CGFloat kCCSFRealOverflowMin = 10.0;

// ---------- 校准日志（确认无误后会移除）----------
static FILE *ccsfLog = NULL;
static int ccsfLines = 0;
static void CCSFLog(const char *fmt, ...) {
    if (!ccsfLog || ccsfLines > 500) return;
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
static int ccsfDismissOrig = -1;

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
    if (![self respondsToSelector:@selector(overlayScrollView)]) {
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
    CCSFLog("%s PORTRAIT csH=%.0f visH=%.0f overflow=%.1f offY=%.1f paging=%d sysScroll=%d panOrig=%d panVel=%d dismissOrig=%d -> %s",
            where, cs.height, visibleH, overflow, sv.contentOffset.y, sv.pagingEnabled ? 1 : 0,
            ccsfSysScrollable, ccsfPanOrig, ccsfPanVelOrig, ccsfDismissOrig,
            state == 1 ? "OVERFLOW" : (state == 0 ? "FULL" : "NATIVE"));
    return state;
}

// ============================================================
// CCUIModularControlCenterOverlayViewController — 手势仲裁中心
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

// 滚动 pan 闸门：铺满时强制 NO；真溢出时强制 YES（不让系统因内部状态打折扣）；横屏走原逻辑。
- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfPanOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "PAN") : -1;
    if (state == 0) return NO;
    if (state == 1) return YES;
    return orig;
}

// 速度门控：真溢出时强制 YES，避免 51pt 小溢出被速度阈值砍掉；其余走原逻辑。
- (BOOL)_scrollPanGestureRecognizerCanBeginForGestureVelocity:(CGPoint)velocity {
    BOOL orig = %orig;
    ccsfPanVelOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "VEL") : -1;
    if (state == 1) return YES;
    return orig;
}

// 让系统内部同步认为此刻“可滚动/不可滚动”。
- (BOOL)_scrollViewIsScrollable {
    BOOL orig = %orig;
    ccsfSysScrollable = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "SCL") : -1;
    if (state == 0) return NO;
    if (state == 1) return YES;
    return orig;
}

// 收起手势：铺满时走原逻辑（保证收起可用），真溢出/横屏不干预。
- (BOOL)_dismissalPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfDismissOrig = orig ? 1 : 0;
    // 真溢出时也保持系统原逻辑，由系统自己仲裁；不强行禁，避免 51pt 场景既不能滑也不能收起。
    CCSFDecide(self, "DIS");
    return orig;
}

// 记录是否真的走到收起，用于校准。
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
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.4 === enabled=%d min=%.1f\n",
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
