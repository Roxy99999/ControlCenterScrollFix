//
//  控制中心上滑修复 — Tweak.x   (v1.0.0  诊断版)
//  目标：iOS 15.4.1 / Dopamine (rootless)
//
//  本版不改变任何行为，仅记录控制中心上滑时各手势/动画的调用，
//  用于确定「堆满时整板滑行」到底由哪条链触发。
//  类名/方法签名来自 iOS 15.5 class-dump（lechium/iPhone_OS_15.5，与 15.4.1 差一个小版本）。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.controlcenterscrollfix";
static BOOL ccsfEnabled = YES;

// ---------- 诊断日志 ----------
static FILE *ccsfLog = NULL;
static CFAbsoluteTime ccsfT0 = 0;

static void CCSFLog(const char *fmt, ...) {
    if (!ccsfLog) return;
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent() - ccsfT0;
    fprintf(ccsfLog, "[%7.3f] ", t);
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

static NSString *CCSFScrollViewInfo(id vc) {
    // 通过 overlayScrollView 读 contentSize / bounds，判断是否真溢出。
    if (!vc || ![vc respondsToSelector:@selector(overlayScrollView)]) return @"sv=nil";
    UIScrollView *sv = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(overlayScrollView));
    if (!sv) return @"sv=nil";
    return [NSString stringWithFormat:@"sv contentH=%.1f boundsH=%.1f insetT=%.1f insetB=%.1f offsetY=%.1f scrollable=%@",
            sv.contentSize.height, sv.bounds.size.height,
            sv.contentInset.top, sv.contentInset.bottom, sv.contentOffset.y,
            ([vc respondsToSelector:@selector(_scrollViewIsScrollable)] &&
             ((BOOL (*)(id, SEL))objc_msgSend)(vc, @selector(_scrollViewIsScrollable))) ? @"YES" : @"NO"];
}

// ============================================================
// CCUIModularControlCenterOverlayViewController — 手势仲裁中心
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

- (void)viewDidLoad {
    %orig;
    CCSFLog("=== v1.0.0 DIAG === enabled=%d", ccsfEnabled);
    CCSFLog("OVERLAY viewDidLoad");
}

// 滚动 pan 是否能开始 —— 怀疑的「滑行」闸门
- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL r = %orig;
    CCSFLog("SCROLLPAN shouldBegin -> %d | %s", r, [CCSFScrollViewInfo(self) UTF8String]);
    return r;
}

// 按速度判断滚动 pan —— 返回方向符号，确认上滑是正是负
- (BOOL)_scrollPanGestureRecognizerCanBeginForGestureVelocity:(CGPoint)velocity {
    BOOL r = %orig;
    CCSFLog("SCROLLPAN canBeginVel v=(%.1f,%.1f) -> %d | %s", velocity.x, velocity.y, r, [CCSFScrollViewInfo(self) UTF8String]);
    return r;
}

- (BOOL)_scrollViewIsScrollable {
    BOOL r = %orig;
    CCSFLog("SCROLLVIEW isScrollable -> %d", r);
    return r;
}

- (BOOL)_scrollViewCanAcceptDownwardsPan {
    BOOL r = %orig;
    CCSFLog("SCROLLVIEW canAcceptDownPan -> %d", r);
    return r;
}

// dismiss pan 是否能开始
- (BOOL)_dismissalPanGestureRecognizerShouldBegin:(id)gesture {
    BOOL r = %orig;
    CCSFLog("DISMISSPAN shouldBegin -> %d", r);
    return r;
}

- (void)_dismissalPanGestureRecognizerBegan:(id)gesture {
    CCSFLog("DISMISSPAN BEGAN");
    %orig;
}

// dismiss flick 是否能开始
- (BOOL)_dismissalFlickGestureRecognizerShouldBegin:(id)gesture {
    BOOL r = %orig;
    CCSFLog("DISMISSFLICK shouldBegin -> %d", r);
    return r;
}

- (BOOL)_dismissalTapGestureRecognizerShouldBegin:(id)gesture {
    BOOL r = %orig;
    CCSFLog("DISMISSTAP shouldBegin -> %d", r);
    return r;
}

// UIScrollViewDelegate 手势闸门
- (BOOL)scrollView:(id)sv gestureRecognizerShouldBegin:(id)gesture {
    BOOL r = %orig;
    CCSFLog("SCROLLVIEW delegate shouldBegin -> %d | %s", r, [CCSFScrollViewInfo(self) UTF8String]);
    return r;
}

- (BOOL)gestureRecognizerShouldBegin:(id)gesture {
    BOOL r = %orig;
    CCSFLog("GESTURE shouldBegin cls=%s -> %d", [NSStringFromClass([gesture class]) UTF8String], r);
    return r;
}

// dismiss 动画开始 —— 记录是否真的在关闭
- (id)_beginDismissalAnimated:(BOOL)animated interactive:(BOOL)interactive {
    CCSFLog(">>> BEGIN DISMISSAL animated=%d interactive=%d | %s", animated, interactive, [CCSFScrollViewInfo(self) UTF8String]);
    return %orig;
}

- (void)dismissAnimated:(BOOL)animated withCompletionHandler:(id)completion {
    CCSFLog(">>> DISMISS ANIMATED=%d | %s", animated, [CCSFScrollViewInfo(self) UTF8String]);
    %orig;
}

- (BOOL)gestureRecognizer:(id)g shouldBeRequiredToFailByGestureRecognizer:(id)other {
    BOOL r = %orig;
    CCSFLog("GESTURE failReq cls=%s by=%s -> %d", [NSStringFromClass([g class]) UTF8String], [NSStringFromClass([other class]) UTF8String], r);
    return r;
}

%end

// ============================================================
// CCUIOverlayStatusBarPresentationProvider — dismiss 动画形态
// ============================================================
%hook CCUIOverlayStatusBarPresentationProvider

// 决定最终 transition type（滑行 vs 原地收起）
- (unsigned long long)finalTransitionTypeForState:(id)state gestureTranslation:(CGPoint)translation gestureVelocity:(CGPoint)velocity {
    unsigned long long r = %orig;
    CCSFLog("PROVIDER finalTransitionType -> %llu trans=(%.1f,%.1f) vel=(%.1f,%.1f)", r, translation.x, translation.y, velocity.x, velocity.y);
    return r;
}

- (BOOL)isPanDismissalAvailable {
    BOOL r = %orig;
    CCSFLog("PROVIDER panDismissalAvailable -> %d", r);
    return r;
}

%end

// ============================================================
// 初始化
// ============================================================
%ctor {
    CCSFRelaunchPrefs();
    ccsfT0 = CFAbsoluteTimeGetCurrent();

    const char *path = "/var/jb/tmp/ccsf_diag.txt";
    ccsfLog = fopen(path, "w");
    if (ccsfLog) {
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.0 DIAG ===\n");
        fprintf(ccsfLog, "device: iOS 15.4.1 / Dopamine rootless\n");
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
