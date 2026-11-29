//
//  控制中心上滑修复 — Tweak.x   (v1.0.5)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心（等同“没堆满”）
//   · 竖屏、下面真有按钮要露出            → 上滑 = 整板滑行露出下面按钮
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  v1.0.5 依据视频 + 真机日志修正：
//   视频：真溢出（下方明显有一排按钮被截断）时上滑，面板全程未上移，直接 blur 收起。
//   日志：多一行 overflow=51 时 scroll pan 闸门已开（PAN panOrig=1，连续十几次调用），
//         但结尾出现 >>> DISMISS interactive=0 —— interactive=0 是 flick（快速轻扫）
//         触发的系统补完收起动画，不是手指拖动。说明上滑被收起手势（flick/pan）抢走，
//         光放行 scroll pan 不够。
//   本版：真溢出时同时禁掉 _dismissalPanGestureRecognizerShouldBegin: 与
//         _dismissalFlickGestureRecognizerShouldBegin:，让 scroll pan 独占上滑；
//         铺满时收起手势一律走原逻辑（保证收起可用）；横屏一律 %orig 不干预。
//         scroll pan 三闸门在真溢出时仍强制放行，避免系统内部状态打折扣。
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
static int ccsfDismissPanOrig = -1;
static int ccsfDismissFlickOrig = -1;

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
    CCSFLog("%s PORTRAIT csH=%.0f visH=%.0f overflow=%.1f offY=%.1f paging=%d sysScroll=%d panOrig=%d panVel=%d dPan=%d dFlick=%d -> %s",
            where, cs.height, visibleH, overflow, sv.contentOffset.y, sv.pagingEnabled ? 1 : 0,
            ccsfSysScrollable, ccsfPanOrig, ccsfPanVelOrig, ccsfDismissPanOrig, ccsfDismissFlickOrig,
            state == 1 ? "OVERFLOW(slide)" : (state == 0 ? "FULL(dismiss)" : "NATIVE"));
    return state;
}

// ============================================================
// CCUIModularControlCenterOverlayViewController — 手势仲裁中心
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

// 滚动 pan 闸门：铺满时强制 NO；真溢出时强制 YES；横屏走原逻辑。
- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfPanOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "PAN") : -1;
    if (state == 0) return NO;
    if (state == 1) return YES;
    return orig;
}

// 速度门控：真溢出时强制 YES，避免小溢出被速度阈值砍掉。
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

// 收起 pan：真溢出时强制 NO，让 scroll pan 独占上滑；铺满/横屏走原逻辑。
- (BOOL)_dismissalPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfDismissPanOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "DPAN") : -1;
    if (state == 1) {
        CCSFLog("DPAN -> forced NO (orig=%d)", ccsfDismissPanOrig);
        return NO;
    }
    return orig;
}

// 收起 flick（快速轻扫，interactive=0 的元凶）：真溢出时强制 NO。
- (BOOL)_dismissalFlickGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    ccsfDismissFlickOrig = orig ? 1 : 0;
    int state = ccsfEnabled ? CCSFDecide(self, "FLK") : -1;
    if (state == 1) {
        CCSFLog("FLK -> forced NO (orig=%d)", ccsfDismissFlickOrig);
        return NO;
    }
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
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.5 === enabled=%d min=%.1f\n",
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
