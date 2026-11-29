//
//  控制中心上滑修复 — Tweak.x   (v1.0.16)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心
//   · 竖屏、下面真有按钮要露出（哪怕多一个）→ 上滑 = 整板滑行露出下面按钮
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  v1.0.13 — 修复「把下面那排按钮删掉后，上滑还是整板滑行」：
//  根因不是判定阈值，而是状态污染。v1.0.8~1.0.12 在真溢出时把 host /
//  overlay 的 contentSize 撑大，用来让上滑真的能滚出下面那排按钮；但撑大之后
//  从不还原。用户删掉多余按钮后，虽然判定已经变回「铺满」，滚动容器却仍然是
//  被撑大的高度，系统自己的 _scrollViewIsScrollable / 速度闸门依旧认为面板可滚，
//  scroll pan 抢在收起手势前面接管，于是「去掉按钮了还能滑」。
//  本版：
//   1. 每次判定为铺满时，把所有被撑过的滚动容器 contentSize 还原到原始值；
//   2. 铺满时把 scroll pan 的速度闸门也强制拦掉（上一版漏了这一路）；
//   3. 铺满时把残留的 contentOffset 归零，避免面板停在滑上去的位置；
//   4. 遍历视图时跳过隐藏/透明子树，避免编辑态缓存视图被当成「下面多出的按钮」；
//   5. 溢出改成「双条件」：最靠下那行按钮的底边确实超出可视区(>12pt)，
//      且它的上边缘已接近屏幕底部(> visBottom-45pt)。铺满时最后一行的上边缘
//      离屏幕底部还有一整行(≈84pt)，不会误判；下面哪怕只多一个按钮也会命中。
//  保留 v1.0.12 的位移 clamp（底部空白最大 40pt），只在真溢出时生效。
//
//  v1.0.14 — 修复「真溢出上滑后，下滑回顶部不跟手、瞬间弹回且顶部模糊层消失」：
//  根因一：一次手势里，上滑/下滑途中系统会反复问 _scrollViewIsScrollable / 各个
//    pan 闸门。面板一旦位移，按钮相对 root 的坐标就变了，CCSFDecide 会被重新算成
//    「铺满」，于是立刻还原 contentSize、把 contentOffset 归零 —— 面板瞬间弹回顶部，
//    交互式转场被强行结束，状态栏那层模糊也随动画一次性切掉。
//    → 一次真溢出的手势会话内锁定判定为「真溢出」，不重新遍历、不还原；
//      等面板回到顶部静止、或下一次新手势开始时才解锁重判。
//  根因二：v1.0.12 的位移 clamp 用 fabs+copysign 不分方向，下滑时被钳成固定值，
//    转场方向突变 → 系统判定交互结束、瞬间回顶 + 模糊层丢失。
//    → clamp 只在「上滑方向、位移递增」时生效；下滑（位移递减/符号相反）完全放行。
//  另外去掉铺满时的 contentOffset 强制归零，避免任何阶段出现瞬间跳动。
//
//  v1.0.15 — v1.0.14 仍不奏效，逐帧录屏锁定了真正原因：
//  用户上滑后会把面板停在上方约 1.7s（帧16~26），而 v1.0.14 的锁只有 0.5s 就过期了。
//  下滑手势一开始，系统重新问判定，锁早已失效 → 面板位移后的按钮坐标被重算成「铺满」
//  → 还原 contentSize / _scrollViewIsScrollable 变 NO → 一帧之内弹回顶部（帧26→27），
//  顶部保护状态栏的那层模糊也随转场被一次性切掉。
//  本版：
//   1. 锁不再按时间过期。只要面板还没回到顶部（presentation 位移或滚动偏移 >2pt）
//      就一直锁定「真溢出」；只有面板真的回到顶部 / 控制中心重新出现才解锁重判。
//   2. 还原 contentSize 加硬前置条件：面板不在顶部时，即使算出「铺满」也不还原，
//      并继续按真溢出放行，保证下滑全程跟手。
//   3. 下滑的新手势不再解锁重判（面板还在上方），避免下滑一开始就弹回。
//   4. 移除 SlideUp provider 的 _pullUpTranslation clamp：它给的是「目标位移」，
//      在下滑开始时最容易让系统把交互式转场改成一次性动画 → 模糊层瞬间消失。
//
//  v1.0.16 — 修复 v1.0.15 的回归「铺满状态上滑收不起控制中心」：
//  逐帧录屏：连续上滑数次，面板只轻微上移一点点，控制中心始终不消失。
//  根因：v1.0.15 把 updatePresentation 的「跟手位移 translation」当成
//  「面板是否还在上方」的信号。但收起控制中心时手指上滑同样会产生非零
//  translation —— 于是收起手势刚一开始，CCSFPanelAtTop() 就变成 NO，
//  CCSFSafeRestore 随即把 state=0(铺满) 强行改写成 1(真溢出)，
//  _scrollViewIsScrollable 返回 YES、scroll pan 放行、dismissal 被拦；
//  紧接着 _scrollPanGestureRecognizerShouldBegin 置起 ccsfGestureLocked，
//  之后 CCSFDecide 因 !atTop 永远 return 1，形成死锁 → 再也收不起来。
//  本版：
//   1. 「面板在上方」只认 UIScrollView 的真实滚动偏移，彻底删除跟手位移信号；
//   2. 删除 CCSFSafeRestore 把 0 改写成 1 的逻辑（面板在上方时 CCSFDecide
//      开头已直接 return 1，根本走不到还原，改写纯属多余且致命）；
//   3. 滚动偏移只在「真溢出滑行会话」内记录，铺满/收起会话恒为 0，
//      两个会话彻底隔离，锁永远不会粘住铺满状态；
//   4. 状态更新不再受日志 1200 行上限影响（原来超限后状态会永久粘滞）。
//  下滑跟手、40pt 空白上限、双条件判定全部保持不变。
//
//  类/方法签名来自 iOS 15.5 class-dump（lechium/iPhone_OS_15.5，与 15.4.1 差一小版本）。
//

#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>
#include <stdint.h>
#include <string.h>
#include <math.h>

static NSString *const kDomain = @"com.roxy.controlcenterscrollfix";
static BOOL ccsfEnabled = YES;

// v1.0.12 的成果：底部空白来自「整块面板跟手上移的位移」，不是 contentSize。
// 给跟手位移、转场位移、SlideUp 目标位移三处同时设上限，只在真溢出时生效。
static const CGFloat kCCSFMaxShift = 40.0;   // 上滑最大位移(pt)，即底部空白的最大高度
static int ccsfLastState = 0;                 // CCSFDecide 最近一次判定，供位移 hook 使用

// v1.0.14：一次真溢出手势会话内锁定判定，杜绝「面板位移后按钮坐标变化 → 误判铺满
// → 立刻还原容器/归零位移 → 瞬间弹回顶部 + 模糊层消失」。
static BOOL ccsfGestureLocked = NO;
static CFAbsoluteTime ccsfLockTime = 0;
static void CCSFKeepLockAlive(void) { ccsfLockTime = CFAbsoluteTimeGetCurrent(); }

// 位移趋势跟踪：区分「正在上滑离开顶部」与「正在下滑回顶部」。
typedef struct {
    CGFloat lastAbs;
    BOOL reversing;
    BOOL armed;
    int upSign;      // 本次手势里「上滑」方向的符号（-1 / +1）
} CCSFShiftTrack;
static CCSFShiftTrack ccsfTrackUpdate = {0, NO, NO, 0};
static CCSFShiftTrack ccsfTrackTrans  = {0, NO, NO, 0};
static BOOL ccsfReversingNow = NO;       // 当前是否处于下滑回顶部阶段

// v1.0.16：面板是否「已经回到顶部静止」，只认真实滚动偏移。
// 绝不能用 updatePresentation 的跟手 translation —— 收起手势也有手指位移，
// v1.0.15 正是把两者混为一谈，导致铺满收起被判成「面板还在上方」。
// 该值由 scrollViewDidScroll 事件驱动：面板停在上方时保持非零（无超时，
// 停留多久都不提前解锁），滚回顶部时最后一次回调把它归零。
static CGFloat ccsfPanelOffsetAbs = 0;
static BOOL CCSFPanelAtTop(void) {
    return ccsfPanelOffsetAbs < 2.0;
}

// 真机数据（旧日志）：可视高 frame/bounds=812，一行按钮≈84pt。
// 12pt 只用来排除贴边的像素抖动，「多一个按钮」靠下面的行位置条件识别。
static const CGFloat kCCSFViewOverflowMin = 12.0;
// 铺满时最后一行按钮上边缘距屏幕底部约一整行(84pt)；
// 多出一行时这行的上边缘几乎贴着屏幕底部，取 45pt 作为分界。
static const CGFloat kCCSFBottomRowMin = 45.0;
// 撑开行程硬上限：真实溢出只有约 51~84pt，上限 55pt 刚好露出一行。
static const CGFloat kCCSFMaxReveal = 55.0;

// v1.0.13：只记录「指针值 -> 撑大前的 contentSize.height」，绝不保存对象引用，
// 避免控制中心重建视图后留下悬空指针。还原时只操作本次遍历中确实存活的视图。
static NSMutableDictionary *ccsfOrigCS = nil;
static NSNumber *CCSFKey(id obj) {
    return [NSNumber numberWithUnsignedLongLong:(unsigned long long)(uintptr_t)(__bridge void *)obj];
}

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

// v1.0.13：隐藏 / 透明的子树里常有编辑态、复用缓存的离屏按钮，
// 它们会一直落在可视区下方，是「删掉按钮后仍判溢出」的另一来源。
static BOOL CCSFIsHiddenChain(UIView *v, UIView *root) {
    UIView *p = v;
    while (p) {
        if (p.hidden || p.alpha < 0.05) return YES;
        if (p == root) break;
        p = p.superview;
    }
    return NO;
}

static char ccsfBottomClass[128] = "nil";
static CGFloat ccsfBottomTop = 0;   // 最靠下那个按钮的上边缘（root 坐标）

// 递归遍历视图树：
//   btn        —— 找到的按钮数量
//   maxBottom  —— 按钮中最靠下的底边（相对 root 坐标）
//   hostScroll —— 该最靠下按钮所在的最近 UIScrollView 祖先
//   scrolls    —— 本次遍历遇到的所有滚动容器（仅本次调用内使用，对象必然存活）
static void CCSFWalkView(UIView *v, UIView *root, int depth,
                         int *btn, CGFloat *maxBottom, UIView **hostScroll,
                         BOOL verbose, NSMutableArray *scrolls) {
    if (!v || depth > 16) return;
    if (CCSFIsHiddenChain(v, root)) return;

    if ([v isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)v;
        [scrolls addObject:[NSValue valueWithNonretainedObject:sv]];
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
            ccsfBottomTop = r.origin.y;
            strncpy(ccsfBottomClass, object_getClassName(v), sizeof(ccsfBottomClass) - 1);
            ccsfBottomClass[sizeof(ccsfBottomClass) - 1] = '\0';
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
        CCSFWalkView(sub, root, depth + 1, btn, maxBottom, hostScroll, verbose, scrolls);
    }
}

// 铺满：把所有被我们撑过的滚动容器还原到撑大之前的高度。
// v1.0.14：不再强制归零 contentOffset —— 任何阶段瞬间清零都会让面板跳一下。
static void CCSFRestoreContentSizes(NSMutableArray *scrolls, id vc) {
    (void)vc;   // v1.0.14 起不再触碰 contentOffset
    if (!ccsfOrigCS || ccsfOrigCS.count == 0) return;
    for (NSValue *val in scrolls) {
        UIScrollView *sv = (UIScrollView *)[val nonretainedObjectValue];
        if (!sv) continue;
        NSNumber *key = CCSFKey(sv);
        NSNumber *orig = [ccsfOrigCS objectForKey:key];
        if (!orig) continue;
        CGFloat h = [orig doubleValue];
        if (sv.contentSize.height > h + 1.0) {
            CCSFLog("RESTORE %s csH=%.0f -> %.0f", object_getClassName(sv), sv.contentSize.height, h);
            [sv setContentSize:CGSizeMake(sv.contentSize.width, h)];
        }
    }
    [ccsfOrigCS removeAllObjects];
}

// v1.0.16：删除 CCSFSafeRestore。锁住且面板在上方时 CCSFDecide 开头已直接
// return 1，压根走不到还原；把 0 改写成 1 只会在「铺满收起」时误伤。

// 真溢出：撑大前先记住原始高度（只在第一次记，避免把撑大值当成原始值）。
static void CCSFExpandIfNeeded(UIScrollView *sv, CGFloat need, BOOL verbose) {
    if (!sv || ![sv isKindOfClass:[UIScrollView class]]) return;
    NSNumber *key = CCSFKey(sv);
    if (![ccsfOrigCS objectForKey:key]) {
        [ccsfOrigCS setObject:[NSNumber numberWithDouble:sv.contentSize.height] forKey:key];
    }
    if (sv.contentSize.height < need) {
        if (verbose) CCSFLog("  EXPAND %s csH=%.0f -> %.0f",
                             object_getClassName(sv), sv.contentSize.height, need);
        [sv setContentSize:CGSizeMake(sv.contentSize.width, need)];
    }
}

// 三态判定：
//   1 = 真溢出（竖屏下面有按钮超出可视区）
//   0 = 竖屏刚好铺满 / 没有按钮超出
//  -1 = 横屏 / 读不到 → 完全放行系统原逻辑，绝不误伤
static int CCSFDecide(id vc, const char *where) {
    // 真溢出的手势还在进行：面板正在位移，此时按钮坐标不代表布局，
    // 一律沿用「真溢出」，绝不重新遍历、绝不还原容器。
    if (ccsfGestureLocked) {
        // 不看时间：面板只要还在上方就一直锁定，停留多久都不会提前解锁。
        // v1.0.16：偏移只在真溢出会话内记录，铺满收起时恒为 0 → 必然解锁。
        if (!CCSFPanelAtTop()) {
            ccsfLastState = 1;
            return 1;
        }
        CCSFLog("%s UNLOCK(atTop) -> re-decide", where);
        ccsfGestureLocked = NO;
    }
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
    NSMutableArray *scrolls = [NSMutableArray array];
    ccsfBottomClass[0] = '\0';
    ccsfBottomTop = 0;
    CCSFWalkView(root, root, 0, &btn, &maxBottom, &host, verbose, scrolls);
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
        CCSFRestoreContentSizes(scrolls, vc);
        ccsfLastState = state;
        CCSFLog("%s NO_BTN fallback csOver=%.0f -> %s", where, csOver,
                state == 1 ? "OVERFLOW" : "FULL");
        return state;
    }

    // 双条件：底边真的超出可视区，且这行按钮的上边缘已经贴到屏幕底部。
    // 只满足其一（例如最后一行按钮只是略微贴边）一律按「铺满」处理 → 收起。
    BOOL bottomOut = (over > kCCSFViewOverflowMin);
    BOOL extraRow  = (btn > 0 && ccsfBottomTop > visBottom - kCCSFBottomRowMin);
    state = (bottomOut && extraRow) ? 1 : 0;

    if (state == 0) {
        // 删掉多余按钮后必须还原容器。能走到这里说明锁已解除（面板在顶部），
        // 因此不会再出现「下滑途中被强行还原 → 一帧弹回顶部」。
        CCSFRestoreContentSizes(scrolls, vc);
    } else {
        CGFloat need = maxBottom + 16.0;
        CGFloat cap = visBottom + kCCSFMaxReveal;
        if (need > cap) need = cap;
        if (host) CCSFExpandIfNeeded((UIScrollView *)host, need, verbose);
        UIScrollView *ov = nil;
        if ([vc respondsToSelector:@selector(overlayScrollView)]) {
            ov = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(overlayScrollView));
        }
        if (ov && ov != host) CCSFExpandIfNeeded(ov, need, verbose);
    }

    ccsfLastState = state;
    CCSFLog("%s btn=%d bottom=%.0f top=%.0f(%s) vis=%.0f over=%.0f out=%d row=%d host=%s -> %s",
            where, btn, maxBottom, ccsfBottomTop,
            ccsfBottomClass[0] ? ccsfBottomClass : "nil",
            visBottom, over, bottomOut, extraRow,
            host ? object_getClassName(host) : "nil",
            state == 1 ? "OVERFLOW(slide)" : "FULL(dismiss)");
    return state;
}

static void CCSFTrackReset(CCSFShiftTrack *tr) {
    tr->lastAbs = 0; tr->reversing = NO; tr->armed = NO; tr->upSign = 0;
}

// v1.0.14：clamp 只作用于「上滑方向、位移递增」。
// 下滑回顶部时（位移递减，或符号与上滑相反）一律把原始位移交回系统，
// 保证交互式转场连续跟手，状态栏模糊层不会被强制结束动画切掉。
static CGPoint CCSFClampShiftTracked(CGPoint t, const char *where, CCSFShiftTrack *tr) {
    if (!ccsfEnabled || ccsfLastState != 1) { CCSFTrackReset(tr); return t; }
    CGFloat ay = fabs(t.y);
    if (ay < 1.0) {
        CCSFTrackReset(tr);
        ccsfReversingNow = NO;
        return t;
    }
    int sign = (t.y < 0.0) ? -1 : 1;
    if (ay > tr->lastAbs + 0.5) {
        tr->reversing = NO;
        if (!tr->armed && ay > 4.0) { tr->armed = YES; tr->upSign = sign; }
    } else if (ay < tr->lastAbs - 0.5) {
        tr->reversing = YES;
    }
    tr->lastAbs = ay;

    if (tr->reversing || (tr->armed && sign != tr->upSign)) {
        ccsfReversingNow = YES;
        return t;                       // 下滑：完全不干预
    }
    ccsfReversingNow = NO;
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
    // 只有面板已回到顶部才允许重新判定；下滑的新手势面板还在上方，保持锁定。
    if (CCSFPanelAtTop()) ccsfGestureLocked = NO;
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "PAN") : -1;
    if (state == 1) {
        ccsfGestureLocked = YES;
        CCSFKeepLockAlive();
        CCSFTrackReset(&ccsfTrackUpdate);
        CCSFTrackReset(&ccsfTrackTrans);
        ccsfReversingNow = NO;
        CCSFLog("PAN LOCK(overflow slide)");
        return YES;
    }
    if (state == 0) return NO;
    return orig;
}

// v1.0.13：这一路上一版漏了，铺满时若返回 orig(YES) 仍会放行 scroll pan。
- (BOOL)_scrollPanGestureRecognizerCanBeginForGestureVelocity:(CGPoint)velocity {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "VEL") : -1;
    if (state == 1) return YES;
    if (state == 0) return NO;
    return orig;
}

// 收起 pan / flick：真溢出时拦掉，让滚动独占上滑。
- (BOOL)_dismissalPanGestureRecognizerShouldBegin:(id)gesture {
    // 面板已回顶时允许重新判定：删掉多余按钮后，收起手势要能恢复。
    if (CCSFPanelAtTop()) ccsfGestureLocked = NO;
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "DPAN") : -1;
    if (state == 1) return NO;
    return orig;
}
- (BOOL)_dismissalFlickGestureRecognizerShouldBegin:(id)gesture {
    if (CCSFPanelAtTop()) ccsfGestureLocked = NO;
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "FLK") : -1;
    if (state == 1) return NO;
    return orig;
}

- (void)scrollViewDidScroll:(id)sv {
    %orig;
    // v1.0.16：状态更新绝不能受日志行数上限影响，否则 1200 行之后偏移会永久粘滞。
    // 两个容器都读：真溢出滑行可能滚的是 host scrollView 而非 overlayScrollView。
    CGFloat off = 0.0;
    if ([sv isKindOfClass:[UIScrollView class]]) {
        off = fabs(((UIScrollView *)sv).contentOffset.y);
    }
    UIScrollView *s = nil;
    if ([self respondsToSelector:@selector(overlayScrollView)]) {
        s = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
    }
    if (s) off = fmax(off, fabs(s.contentOffset.y));

    // 只在「真溢出滑行会话」内记录偏移。铺满/收起会话恒为 0，
    // 保证 CCSFPanelAtTop() 恒 YES，锁一定能解开，收起手势不会被抢。
    ccsfPanelOffsetAbs = (ccsfGestureLocked || ccsfLastState == 1) ? off : 0.0;
    CCSFKeepLockAlive();
    if (ccsfEnabled && ccsfLines < 1200 && s) {
        CCSFLog("SCROLL offY=%.1f csH=%.0f off=%.1f locked=%d atTop=%d",
                s.contentOffset.y, s.contentSize.height, off, ccsfGestureLocked, CCSFPanelAtTop());
    }
}

- (id)_beginDismissalAnimated:(BOOL)animated interactive:(BOOL)interactive {
    CCSFLog(">>> DISMISS animated=%d interactive=%d", animated, interactive);
    ccsfGestureLocked = NO;   // 真正开始收起，手势会话结束
    ccsfPanelOffsetAbs = 0;
    return %orig;
}

// 控制中心重新出现时状态归零，删掉多余按钮后能重新判成「铺满」。
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    ccsfGestureLocked = NO;
    ccsfPanelOffsetAbs = 0;
    CCSFLog("VIEW DID APPEAR -> reset panel state");
}

// 只在上滑方向限制最大位移；下滑回顶部完全交还原生交互。
- (void)updatePresentationWithLocation:(CGPoint)location
                            translation:(CGPoint)translation
                               velocity:(CGPoint)velocity {
    // v1.0.16：绝不在这里写「面板位置」——收起手势的 translation 也是手指位移。
    CCSFKeepLockAlive();
    CGPoint t = CCSFClampShiftTracked(translation, "UPDATE", &ccsfTrackUpdate);
    %orig(location, t, velocity);
}

- (void)_updatePresentationForTransitionType:(unsigned long long)type
                                 translation:(CGPoint)translation
                                  interactive:(BOOL)interactive {
    CGPoint t = CCSFClampShiftTracked(translation, "TRANS", &ccsfTrackTrans);
    %orig(type, t, interactive);
}

%end

// ============================================================
// v1.0.15：不再 hook CCUIOverlaySlideUpPresentationProvider._pullUpTranslation。
// 它返回的是「松手后的目标位移」，在下滑开始那一刻钳这个值，会让系统把交互式
// 转场改成一次性动画 —— 面板瞬间回顶、顶部状态栏模糊层被直接切掉。
// 底部空白仍由 updatePresentation / _updatePresentationForTransitionType
// 两处「只在上滑方向」的 clamp 控制。
// ============================================================

// ============================================================
// 初始化 + 偏好实时刷新
// ============================================================
%ctor {
    CCSFRelaunchPrefs();
    ccsfOrigCS = [[NSMutableDictionary alloc] init];
    ccsfLog = fopen("/var/jb/tmp/ccsf_diag.txt", "w");
    if (ccsfLog) {
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.16 === enabled=%d maxShift=%.1f overflowMin=%.1f\n",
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
