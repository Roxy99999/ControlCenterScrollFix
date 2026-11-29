//
//  控制中心上滑修复 — Tweak.x   (v1.0.12)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心
//   · 竖屏、下面真有按钮要露出            → 上滑 = 整板滑行露出下面按钮
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  v1.0.8 — 重大修正：v1.0.7 日志铁证——即使视觉上有被截断的一行按钮，
//  overlayScrollView.contentSize 全程=779(铺满值)，从来不涨到 863。
//  所以 v1.0.2~v1.0.7 所有基于 contentSize 的判定/撑大全部空转。
//  本版换信号：直接遍历视图层级，找出"实际超出可视区的按钮视图"，
//  再把承载它的滚动容器 contentSize 撑到能包住——让上滑真正能滚出来。
//  移除所有无效的 presentation provider hook（它们高频调用且从不触发）。
//
//  类/方法签名来自 iOS 15.5 class-dump（lechium/iPhone_OS_15.5，与 15.4.1 差一小版本）。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>
#include <math.h>

static NSString *const kDomain = @"com.roxy.controlcenterscrollfix";
static BOOL ccsfEnabled = YES;

// v1.0.12 — 换对杠杆：
// 用户一直要求「缩小上滑后底部空出的距离」。逐帧看录屏，上滑时是整块面板
// 跟着手指往上平移（按钮一起上移），底部露出约 45% 屏高的桌面空白，
// 这段空白不是 contentSize 决定的，而是 presentation 的跟手位移。
// 所以 v1.0.9/1.0.10 反复调 contentSize 上限(100→55)完全无效，v1.0.11
// 更误判成"布局坏了"把滑行整个撤掉，方向反了。
// 本版保留 v1.0.10 的滑行能力，直接给「上滑位移」设硬上限：
//   · updatePresentationWithLocation:translation:velocity:   跟手实时位移
//   · _updatePresentationForTransitionType:translation:interactive:  转场动画位移
//   · CCUIOverlaySlideUpPresentationProvider._pullUpTranslation   目标位移
// 三者都 clamp 到 kCCSFMaxShift，底部最多只空出这么多。
// 只在「真溢出」时生效；铺满(收起)与横屏完全不干预，避免影响收起手势。
static const CGFloat kCCSFMaxShift = 40.0;   // 上滑最大位移(pt)，即底部空白的最大高度
static int ccsfLastState = 0;                 // CCSFDecide 最近一次判定，供位移 hook 使用

// 真机数据（旧日志）：可视高 frame/bounds=812，一行按钮≈84pt。
// v1.0.8 起不再依赖 contentSize 判溢出，只用视图实际位置。
static const CGFloat kCCSFViewOverflowMin = 8.0;   // 按钮底部超出可视区超过 8pt 才算溢出
// 撑开行程硬上限。真机实测：铺满时 contentSize=779、可视812（本身就差33pt），
// 多一行按钮 contentSize=863，真实溢出只有 51pt。上限取 55pt 刚好露出一行，
// 避免把容器撑得过大导致上滑行程过长、滑过头露出大片空白。
static const CGFloat kCCSFMaxReveal = 55.0;

// ---------- 校准日志（确认无误后会移除）----------
static FILE *ccsfLog = NULL;
static int ccsfLines = 0;
static int ccsfVerboseLeft = 3;   // 前几次手势打印完整视图树，够诊断就停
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

// 近似判断一个视图是不是控制按钮：接近正方形、边长 38~140pt。
static BOOL CCSFIsModuleButton(UIView *v) {
    CGRect f = v.frame;
    if (f.size.width < 38.0 || f.size.width > 140.0) return NO;
    if (f.size.height < 38.0 || f.size.height > 140.0) return NO;
    CGFloat ratio = f.size.width / f.size.height;
    if (ratio < 0.70 || ratio > 1.43) return NO;
    return YES;
}

// 递归遍历视图树：
//   btn        —— 找到的按钮数量
//   maxBottom  —— 按钮中最靠下的底边（相对 root 坐标）
//   hostScroll —— 该最靠下按钮所在的最近 UIScrollView 祖先
static void CCSFWalkView(UIView *v, UIView *root, int depth,
                         int *btn, CGFloat *maxBottom, UIView **hostScroll, BOOL verbose) {
    if (!v || depth > 16) return;

    if ([v isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)v;
        if (verbose) {
            CCSFLog("  SCROLL %s f=%.0f,%.0f,%.0f,%.0f cs=%.0f,%.0f off=%.0f,%.0f pg=%d sub=%lu",
                    object_getClassName(v),
                    sv.frame.origin.x, sv.frame.origin.y, sv.frame.size.width, sv.frame.size.height,
                    sv.contentSize.width, sv.contentSize.height,
                    sv.contentOffset.x, sv.contentOffset.y,
                    sv.pagingEnabled, (unsigned long)sv.subviews.count);
        }
    }

    CGRect r = [v convertRect:v.bounds toView:root];
    if (CCSFIsModuleButton(v)) {
        (*btn)++;
        if (CGRectGetMaxY(r) > *maxBottom) {
            *maxBottom = CGRectGetMaxY(r);
            UIView *p = v.superview;
            while (p && p != root) {
                if ([p isKindOfClass:[UIScrollView class]]) {
                    *hostScroll = p;
                    break;
                }
                p = p.superview;
            }
        }
        if (verbose && *btn <= 24) {
            CCSFLog("  BTN %s y=%.0f..%.0f w=%.0f h=%.0f",
                    object_getClassName(v), r.origin.y, CGRectGetMaxY(r), r.size.width, r.size.height);
        }
    }

    for (UIView *sub in v.subviews) {
        CCSFWalkView(sub, root, depth + 1, btn, maxBottom, hostScroll, verbose);
    }
}

// 三态判定：
//   1 = 真溢出（竖屏下面有按钮超出可视区）
//   0 = 竖屏刚好铺满 / 没有按钮超出
//  -1 = 横屏 / 读不到 → 完全放行系统原逻辑，绝不误伤
// 副作用：真溢出时把承载按钮的滚动容器 contentSize 撑到能包住最下面的按钮。
static int CCSFDecide(id vc, const char *where) {
    ccsfLastState = -1;
    if (!vc || ![vc respondsToSelector:@selector(view)]) return -1;
    UIView *root = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(view));
    if (!root) return -1;
    if (root.bounds.size.width > root.bounds.size.height + 8.0) {
        if (ccsfVerboseLeft > 0) CCSFLog("%s LANDSCAPE(root %.0fx%.0f) -> PASS",
                                          where, root.bounds.size.width, root.bounds.size.height);
        return -1;
    }

    int btn = 0;
    CGFloat maxBottom = 0;
    UIView *host = nil;
    BOOL verbose = (ccsfVerboseLeft > 0);
    CCSFWalkView(root, root, 0, &btn, &maxBottom, &host, verbose);
    if (verbose) ccsfVerboseLeft--;

    CGFloat visBottom = root.bounds.size.height;
    CGFloat over = maxBottom - visBottom;

    int state;
    if (btn == 0) {
        // 没识别到按钮视图：退回读 contentSize，宁可放行也不误伤收起。
        UIScrollView *ov = nil;
        if ([vc respondsToSelector:@selector(overlayScrollView)]) {
            ov = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(overlayScrollView));
        }
        CGFloat csOver = ov ? (ov.contentSize.height - ov.frame.size.height) : 0;
        state = (csOver > kCCSFViewOverflowMin) ? 1 : 0;
        ccsfLastState = state;
        CCSFLog("%s NO_BTN fallback csOver=%.0f -> %s", where, csOver,
                state == 1 ? "OVERFLOW" : "FULL");
        return state;
    }

    state = (over > kCCSFViewOverflowMin) ? 1 : 0;

    // 真溢出：把承载最下面按钮的滚动容器撑到能包住它，让上滑能真正滚出来。
    // v1.0.9：撑开量加上限 = 可视高度 + 一行按钮高度，避免滑行行程过长。
    if (state == 1 && host && [host isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)host;
        CGFloat need = maxBottom + 16.0;
        CGFloat cap = visBottom + kCCSFMaxReveal;
        if (need > cap) need = cap;
        if (sv.contentSize.height < need) {
            if (verbose) CCSFLog("  EXPAND host=%s csH=%.0f -> %.0f (cap=%.0f)",
                                 object_getClassName(host), sv.contentSize.height, need, cap);
            [sv setContentSize:CGSizeMake(sv.contentSize.width, need)];
        }
        // 若 host 不是 overlayScrollView，overlay 也要放行滚动，否则手势仍可能被判为不可滚。
        UIScrollView *ov = nil;
        if ([vc respondsToSelector:@selector(overlayScrollView)]) {
            ov = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(overlayScrollView));
        }
        if (ov && ov != sv && ov.contentSize.height < need) {
            if (verbose) CCSFLog("  EXPAND overlay csH=%.0f -> %.0f (cap=%.0f)", ov.contentSize.height, need, cap);
            [ov setContentSize:CGSizeMake(ov.contentSize.width, need)];
        }
    }

    ccsfLastState = state;
    CCSFLog("%s btn=%d maxBottom=%.0f vis=%.0f over=%.0f host=%s -> %s",
            where, btn, maxBottom, visBottom, over,
            host ? object_getClassName(host) : "nil",
            state == 1 ? "OVERFLOW(slide)" : "FULL(dismiss)");
    return state;
}

// v1.0.12：把「上滑位移」clamp 到上限，只在真溢出时生效。
static CGPoint CCSFClampShift(CGPoint t, const char *where) {
    if (!ccsfEnabled || ccsfLastState != 1) return t;
    CGFloat ay = fabs(t.y);
    if (ay <= kCCSFMaxShift) return t;
    CGFloat capped = copysign(kCCSFMaxShift, t.y);
    CCSFLog("%s SHIFT y=%.0f -> %.0f (cap=%.0f)", where, t.y, capped, kCCSFMaxShift);
    return CGPointMake(t.x, capped);
}

// ============================================================
// overlayVC — 手势闸门
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

// 可滚动闸门：铺满时强制 NO 让收起手势接管；真溢出时强制 YES 放行滚动。
- (BOOL)_scrollViewIsScrollable {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "SCL") : -1;
    if (state == 0) return NO;
    if (state == 1) return YES;
    return orig;
}

// 滚动 pan 闸门：真溢出放行，铺满拦掉。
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

// 收起 pan / flick：真溢出时拦掉，让滚动独占上滑。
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

- (void)scrollViewDidScroll:(id)sv {
    %orig;
    if (ccsfEnabled && ccsfLines < 1200) {
        UIScrollView *s = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
        if (s) CCSFLog("SCROLL offY=%.1f csH=%.0f", s.contentOffset.y, s.contentSize.height);
    }
}

- (id)_beginDismissalAnimated:(BOOL)animated interactive:(BOOL)interactive {
    CCSFLog(">>> DISMISS animated=%d interactive=%d", animated, interactive);
    return %orig;
}

// 跟手实时位移 + 转场动画位移，都限制最大上滑距离。
- (void)updatePresentationWithLocation:(CGPoint)location
                            translation:(CGPoint)translation
                               velocity:(CGPoint)velocity {
    CGPoint t = CCSFClampShift(translation, "UPDATE");
    %orig(location, t, velocity);
}

- (void)_updatePresentationForTransitionType:(unsigned long long)type
                                 translation:(CGPoint)translation
                                  interactive:(BOOL)interactive {
    CGPoint t = CCSFClampShift(translation, "TRANS");
    %orig(type, t, interactive);
}

%end

// ============================================================
// SlideUp provider — 整板上滑的目标位移上限
// ============================================================
%hook CCUIOverlaySlideUpPresentationProvider
- (double)_pullUpTranslation {
    double orig = %orig;
    if (!ccsfEnabled || ccsfLastState != 1) return orig;
    double a = fabs(orig);
    if (a <= kCCSFMaxShift) return orig;
    double capped = copysign(kCCSFMaxShift, orig);
    CCSFLog("PULLUP %.1f -> %.1f (cap=%.0f)", orig, capped, kCCSFMaxShift);
    return capped;
}
%end

// ============================================================
// 初始化 + 偏好实时刷新
// ============================================================
%ctor {
    CCSFRelaunchPrefs();
    ccsfLog = fopen("/var/jb/tmp/ccsf_diag.txt", "w");
    if (ccsfLog) {
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.12 === enabled=%d maxShift=%.1f viewOverflowMin=%.1f\n",
                ccsfEnabled, kCCSFMaxShift, kCCSFViewOverflowMin);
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
