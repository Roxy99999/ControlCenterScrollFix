//
//  控制中心上滑修复 — Tweak.x   (v1.0.11)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满（系统 contentSize 未溢出）→ 上滑 = 收起控制中心
//   · 竖屏、下面真有按钮（系统 contentSize 溢出） → 上滑 = 整板滑行（系统原生）
//   · 横屏（左右排布）                            → 完全放行系统原生左右滑动，不干预
//
//  v1.0.11 — 修复方向性错误：
//  v1.0.8~v1.0.10 强行 setContentSize 撑开滚动容器，造出"虚假滚动空间"——
//  上滑时整块面板被推上去，把顶部飞行/WiFi 模块和播放模块顶出屏幕，
//  底部露出的却是一片空白（那下面没有真按钮）。这是"反着搞了"的根源。
//  本版彻底移除撑开，不改任何布局，只按系统原生 contentSize 判定 + 手势闸门。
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

// 真机实测（v1.0.3 日志）：可视高 frame/bounds=812，一行按钮≈84pt。
//   铺满   contentSize=779 → over=-33
//   多一行 contentSize=863 → over=+51
//   多两行 contentSize=947 → over=+135
// 10pt 阈值可干净区分"铺满"与"真溢出"。
static const CGFloat kCCSFRealOverflowMin = 10.0;

// ---------- 极简日志（确认无误后会移除）----------
static FILE *ccsfLog = NULL;
static int ccsfLines = 0;
static void CCSFLog(const char *fmt, ...) {
    if (!ccsfLog || ccsfLines > 1200) return;
    fprintf(ccsfLog, "%4d ", ccsfLines++);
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

// 三态判定（只读系统状态，绝不修改布局）：
//   1 = 真溢出（系统 contentSize 超出可视区，下面确有按钮）
//   0 = 竖屏刚好铺满 / 没有溢出 → 让上滑落到收起手势
//  -1 = 横屏 / 读不到 → 完全放行系统原逻辑，绝不误伤
static int CCSFDecide(id vc, const char *where) {
    if (!vc || ![vc respondsToSelector:@selector(view)]) return -1;
    UIView *root = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(view));
    if (!root) return -1;

    // 横屏：内容左右排布，上滑本就该收起、左右滑是系统原生，完全不干预。
    if (root.bounds.size.width > root.bounds.size.height + 8.0) {
        CCSFLog("%s LANDSCAPE(%.0fx%.0f) -> PASS", where,
                root.bounds.size.width, root.bounds.size.height);
        return -1;
    }

    UIScrollView *ov = nil;
    if ([vc respondsToSelector:@selector(overlayScrollView)]) {
        ov = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(overlayScrollView));
    }
    if (!ov) {
        CCSFLog("%s NO_OVERLAY -> PASS", where);
        return -1;
    }

    CGFloat csH = ov.contentSize.height;
    CGFloat visH = ov.frame.size.height;
    CGFloat over = csH - visH;
    int state = (over > kCCSFRealOverflowMin) ? 1 : 0;

    CCSFLog("%s cs=%.0f vis=%.0f over=%.0f -> %s",
            where, csH, visH, over,
            state == 1 ? "OVERFLOW(slide)" : "FULL(dismiss)");
    return state;
}

// ============================================================
// overlayVC — 手势闸门（铺满拦滑行让收起；真溢出放行系统原生滑行）
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

- (BOOL)_scrollViewIsScrollable {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "SCL") : -1;
    if (state == 0) return NO;
    if (state == 1) return YES;
    return orig;
}

- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "PAN") : -1;
    if (state == 1) return YES;
    if (state == 0) return NO;
    return orig;
}

- (BOOL)_scrollPanGestureRecognizerCanBeginForGestureVelocity:(CGPoint)velocity {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "VEL") : -1;
    if (state == 1) return YES;
    return orig;
}

- (BOOL)_dismissalPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "DPAN") : -1;
    if (state == 1) return NO;
    return orig;
}

- (BOOL)_dismissalFlickGestureRecognizerShouldBegin:(id)gesture {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "FLK") : -1;
    if (state == 1) return NO;
    return orig;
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
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.11 === enabled=%d overflowMin=%.1f\n",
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
