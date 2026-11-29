//
//  控制中心上滑修复 — Tweak.x   (v1.0.1 正式修复版)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 控制按钮刚好铺满、下面没有额外模块 → 上滑图标区域 = 收起控制中心（等同“没堆满”）
//   · 下面真的还有控制按钮要露出（真溢出）→ 保留系统原生整板滑行
//
//  判定依据：overlayScrollView 的可滚动内容高度 - 可视高度。
//  铺满时二者几乎相等；真溢出至少多出一整行控制按钮（80pt+），用 30pt 稳稳分开。
//
//  类/方法签名来自 iOS 15.5 class-dump（lechium/iPhone_OS_15.5，与 15.4.1 差一小版本），
//  已在真机确认这些 selector 存在（诊断版 v1.0.0）。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kDomain = @"com.roxy.controlcenterscrollfix";
static BOOL ccsfEnabled = YES;

// 一行控制按钮高度 >= 80pt，铺满时 contentSize 与 bounds 几乎相等。
// 30pt 既能吃掉浮点/contentInset 的小误差，又远小于一整行，能可靠区分两种情况。
static const CGFloat kCCSFRealOverflowMin = 30.0;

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
//   1  = 真溢出（下面还有控制按钮要露出）→ 放行系统原逻辑（滑行）
//   0  = 刚好铺满、没有额外按钮           → 禁止滑行，上滑交给 dismiss 收起
//  -1  = 读不到 scrollView（不确定）       → 放行系统原逻辑，绝不误伤原生行为
static int CCSFOverflowState(id self) {
    if (![self respondsToSelector:@selector(overlayScrollView)]) return -1;
    UIScrollView *sv = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
    if (!sv) return -1;
    CGFloat overflow = sv.contentSize.height - sv.bounds.size.height;
    return (overflow > kCCSFRealOverflowMin) ? 1 : 0;
}

// ============================================================
// CCUIModularControlCenterOverlayViewController — 手势仲裁中心
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

// 滚动 pan 的闸门：铺满且没溢出时不让它启动，上滑手势自然落到 dismissal pan → 收起。
- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    if (ccsfEnabled && CCSFOverflowState(self) == 0) {
        return NO;
    }
    return %orig;
}

// 双保险：让系统内部同样认为此刻“不可滚动”。
// 真溢出 / 读不到 scrollView 时一律走 %orig，保留原生行为。
- (BOOL)_scrollViewIsScrollable {
    if (ccsfEnabled && CCSFOverflowState(self) == 0) {
        return NO;
    }
    return %orig;
}

%end

// ============================================================
// 初始化 + 偏好实时刷新（开关即时生效，无需重启用户空间）
// ============================================================
%ctor {
    CCSFRelaunchPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)CCSFRelaunchPrefs,
        CFSTR("com.roxy.controlcenterscrollfix/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
