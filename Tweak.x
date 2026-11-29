//
//  控制中心上滑修复 — Tweak.x   (v1.0.18)
//  目标：iOS 15.4.1 / Dopamine (rootless) / iPhone 12 mini (A14 arm64e)
//
//  行为：
//   · 竖屏、按钮刚好铺满、下面没有额外按钮 → 上滑 = 收起控制中心
//   · 竖屏、下面真有按钮要露出（哪怕多一个）→ 上滑 = 整板滑行露出下面按钮
//   · 横屏（左右排布）                    → 完全放行系统原生左右滑动，不干预
//
//  ═══════════════════════════════════════════════════════════════
//  v1.0.17 — 结构性优化：从根上消除「概率性失效」
//  ═══════════════════════════════════════════════════════════════
//  现象：v1.0.16 大体可用，但同样操作有时收不起、有时下滑弹回、有时删掉
//  按钮后还能滑 —— 间歇性复发，不是阈值问题。
//
//  根因：此前所有版本都用 [v convertRect:v.bounds toView:root] 取按钮坐标。
//  UIScrollView 的 bounds.origin 就是 contentOffset，面板一旦上滑，这个坐标
//  会整体减去 contentOffset；按钮看起来「变高了」，maxBottom 变小，判定就被
//  重算成「铺满」。而系统在一次手势里会反复询问 _scrollViewIsScrollable /
//  PAN / VEL / DPAN / FLK，每次都重新遍历 —— 面板位置不同，判定结果就不同，
//  于是同一套布局一阵判铺满、一阵判真溢出。v1.0.14~1.0.16 的手势锁、回顶
//  判定、会话隔离全是在给这个抖动打补丁，越补越复杂，还相继引入了
//  「0.5s 锁过期」「收不起控制中心」等死锁。
//
//  本版改为：按钮坐标 = 从 root 起逐层累加 frame.origin.y 的「布局坐标」。
//  frame 是 layout 值，不含 contentOffset，也不受 transform 影响 ——
//  面板怎么滑、停多久，判定结果恒定不变。既然判定天然稳定：
//    · 手势锁 / 会话 / atTop / SafeRestore 整套状态机全部删除；
//    · 闸门只读判定结果，不再互相抢状态，不可能死锁；
//    · contentSize 的撑大与还原做成幂等，且只在面板回顶时还原。
//
//  其它加固：
//   1. 同一次手势内各闸门共享 0.1s 判定缓存，杜绝 SCL/PAN/VEL/DPAN 各算各的；
//      每个新手势入口强制失效缓存，删/加按钮后立刻生效，不引入延迟。
//   2. 记录 contentSize 原始值时绑定 root 指针，控制中心重建视图树后自动清空，
//      避免指针地址复用导致还原到错误的高度。
//   3. 去掉前几次手势打印完整视图树的 verbose 日志，降低开销与抖动。
//   4. 保留：双条件溢出判定、40pt 底部空白上限、只在上滑方向生效的 clamp、
//      横屏放行、v1.0.15 起不再 hook SlideUp provider 的目标位移。
//
//  ═══════════════════════════════════════════════════════════════
//  v1.0.18 — 修正 v1.0.17 的回归「下面加按钮又不检测、上滑直接收起」
//  ═══════════════════════════════════════════════════════════════
//  v1.0.17 把坐标换成纯 frame 链累加，虽然抗滚动，却丢掉了控制中心容器上的
//  transform（convertRect 会算进去、frame 链不会），算出的 bottom/top 明显偏小，
//  双条件里的 out / row 都不成立 → 真溢出被判成铺满 → 永远走收起。
//  修正：恢复 v1.0.13~1.0.16 已验证过的 convertRect:toView:root 数值基准，
//  但在遍历时把「root→v 路径上所有祖先 UIScrollView 的 contentOffset.y」加回去。
//  UIScrollView 的 bounds.origin 就是 contentOffset，convertRect 会把它减掉；
//  补偿后得到的正是「面板在顶部」时的坐标：面板在顶部时补偿为 0，数值与
//  v1.0.16 逐字节一致；面板滑上去时补偿量正好抵消滚动量，判定恒定不变。
//  于是既保住已验证的判定准确性，又不需要任何手势锁/会话/回顶状态机。
//
//  类/方法签名来自 iOS 15.5 class-dump（lechium/iPhone_OS_15.5，与 15.4.1 差一小版本）。
//  注意：该类在 SDK 里只有前向声明，hook 内不能对 self 直接发消息，统一走 objc_msgSend。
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

// 底部空白来自「整块面板跟手上移的位移」，不是 contentSize；只在真溢出时限制。
static const CGFloat kCCSFMaxShift = 40.0;
static int ccsfLastState = 0;          // 最近一次判定，供位移 clamp 使用

// 真机数据（旧日志）：可视高 812pt，一行按钮 ≈84pt。
static const CGFloat kCCSFViewOverflowMin = 12.0;   // 排除贴边像素抖动
static const CGFloat kCCSFBottomRowMin   = 45.0;   // 铺满时最后一行上边缘离底部约 84pt
static const CGFloat kCCSFMaxReveal      = 55.0;   // 撑开行程上限，刚好露出一行

// ---------- contentSize 记录（只存指针值，不持有对象） ----------
static NSMutableDictionary *ccsfOrigCS = nil;
static uintptr_t ccsfTrackedRootKey = 0;   // 绑定当前视图树，防止地址复用污染
static BOOL ccsfExpanded = NO;             // 是否曾撑大过，避免无谓的系统状态改动
static NSNumber *CCSFKey(id obj) {
    return [NSNumber numberWithUnsignedLongLong:(unsigned long long)(uintptr_t)(__bridge void *)obj];
}

// ---------- 同帧判定缓存 ----------
// 一次手势里系统会把 SCL / PAN / VEL / DPAN / FLK 问好几遍，缓存保证它们结果一致。
// 每个新手势入口都调用 CCSFInvalidateCache()，所以布局变化立刻生效。
static int ccsfCachedState = -2;          // -2 = 缓存无效
static CFAbsoluteTime ccsfCacheTime = 0;
static void CCSFInvalidateCache(void) { ccsfCachedState = -2; }

// ---------- 位移趋势：区分「上滑离开顶部」与「下滑回顶部」 ----------
typedef struct {
    CGFloat lastAbs;
    BOOL reversing;
    BOOL armed;
    int upSign;
} CCSFShiftTrack;
static CCSFShiftTrack ccsfTrackUpdate = {0, NO, NO, 0};
static CCSFShiftTrack ccsfTrackTrans  = {0, NO, NO, 0};
static void CCSFTrackReset(CCSFShiftTrack *tr) {
    tr->lastAbs = 0; tr->reversing = NO; tr->armed = NO; tr->upSign = 0;
}

// ---------- 极简日志（状态不依赖它，写满即停） ----------
static FILE *ccsfLog = NULL;
static int ccsfLines = 0;
static void CCSFLog(const char *fmt, ...) {
    if (!ccsfLog || ccsfLines > 600) return;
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

// 隐藏 / 透明子树里常有编辑态复用缓存的离屏按钮，必须跳过。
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
static CGFloat ccsfBottomTop = 0;      // 最靠下按钮的上边缘（补偿后的 root 坐标）
static CGFloat ccsfBottomComp = 0;     // 该按钮用到的补偿量，仅供日志对比

// 递归遍历视图树。
// offsetSum = root→v 路径上「被我们撑大过的祖先 UIScrollView」的 contentOffset.y 之和。
// convertRect:toView:root 会沿路把这些偏移减掉，加回来即还原成面板在顶部时的坐标：
//   · 面板在顶部：offsetSum=0，与 v1.0.16 的判定数值完全一致；
//   · 面板滑上去：补偿量抵消滚动量，判定不再随位移漂移；
//   · 容器上的 transform 仍由 convertRect 正确计入（v1.0.17 正是丢了这一项）。
//   btn / maxBottom / hostScroll —— 按钮数、最靠下底边、该按钮最近的滚动容器祖先
//   scrolls —— 本次遇到的滚动容器（仅在本次调用内存活）
static void CCSFWalkView(UIView *v, UIView *root, int depth, CGFloat offsetSum,
                         int *btn, CGFloat *maxBottom, UIView **hostScroll,
                         NSMutableArray *scrolls) {
    if (!v || depth > 16) return;
    if (CCSFIsHiddenChain(v, root)) return;

    // 当前节点若自己是 scrollView，它自身的 contentOffset 只影响「子视图」的坐标，
    // 不影响它自己，所以只累加给下一层。
    // 只补偿「被我们撑大过」的容器（ccsfOrigCS 里有记录）：
    //   · 面板在顶部时这些容器 offset=0，补偿量必为 0，数值与 v1.0.16 逐字节一致；
    //   · 控制中心里那些自带常驻偏移的内部滚动视图不会被误补偿，避免铺满时
    //     坐标被推高、把「刚好铺满」误判成真溢出。
    CGFloat childOffsetSum = offsetSum;
    if ([v isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)v;
        [scrolls addObject:[NSValue valueWithNonretainedObject:sv]];
        if ([ccsfOrigCS objectForKey:CCSFKey(sv)]) {
            childOffsetSum = offsetSum + sv.contentOffset.y;
        }
    }

    CGRect r = [v convertRect:v.bounds toView:root];
    CGFloat y = r.origin.y + offsetSum;
    if (CCSFIsModuleButton(v)) {
        (*btn)++;
        CGFloat bottom = CGRectGetMaxY(r) + offsetSum;
        if (bottom > *maxBottom) {
            *maxBottom = bottom;
            ccsfBottomTop = y;
            ccsfBottomComp = offsetSum;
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
    }

    for (UIView *sub in v.subviews) {
        CCSFWalkView(sub, root, depth + 1, childOffsetSum, btn, maxBottom, hostScroll, scrolls);
    }
}

// 撑大：只记一次原始高度；之后仅保证下限，系统重布局把 contentSize 改回去也能恢复。
static void CCSFExpandIfNeeded(UIScrollView *sv, CGFloat need) {
    if (!sv || ![sv isKindOfClass:[UIScrollView class]]) return;
    NSNumber *key = CCSFKey(sv);
    if (![ccsfOrigCS objectForKey:key]) {
        [ccsfOrigCS setObject:[NSNumber numberWithDouble:sv.contentSize.height] forKey:key];
    }
    if (sv.contentSize.height < need) {
        CCSFLog("EXPAND %s csH=%.0f -> %.0f",
                object_getClassName(sv), sv.contentSize.height, need);
        [sv setContentSize:CGSizeMake(sv.contentSize.width, need)];
    }
}

// 还原：只在面板确实回到顶部时做。下滑途中改 contentSize 会让系统把面板弹回顶部。
static void CCSFRestoreContentSizes(NSMutableArray *scrolls) {
    if (!ccsfOrigCS || ccsfOrigCS.count == 0) return;
    for (NSValue *val in scrolls) {
        UIScrollView *sv = (UIScrollView *)[val nonretainedObjectValue];
        if (!sv) continue;
        NSNumber *orig = [ccsfOrigCS objectForKey:CCSFKey(sv)];
        if (!orig) continue;
        CGFloat h = [orig doubleValue];
        if (sv.contentSize.height > h + 1.0) {
            CCSFLog("RESTORE %s csH=%.0f -> %.0f",
                    object_getClassName(sv), sv.contentSize.height, h);
            [sv setContentSize:CGSizeMake(sv.contentSize.width, h)];
        }
    }
    [ccsfOrigCS removeAllObjects];
}

// 只检查「被我们撑大过」的容器。控制中心里还有不少自带偏移的嵌套滚动视图，
// 若把它们也算进来，会误判成「面板未回顶」，导致删掉按钮后容器永远不还原。
static BOOL CCSFScrollViewsAtTop(NSMutableArray *scrolls, UIScrollView *ov) {
    if (!ccsfOrigCS || ccsfOrigCS.count == 0) return YES;
    for (NSValue *val in scrolls) {
        UIScrollView *sv = (UIScrollView *)[val nonretainedObjectValue];
        if (!sv || ![ccsfOrigCS objectForKey:CCSFKey(sv)]) continue;
        if (fabs(sv.contentOffset.y) > 2.0) return NO;
    }
    if (ov && [ccsfOrigCS objectForKey:CCSFKey(ov)] && fabs(ov.contentOffset.y) > 2.0) return NO;
    return YES;
}

// 幂等地把 contentSize 对齐到当前判定，绝不因判定抖动反复改动系统状态。
static void CCSFApplyContentSize(int state, NSMutableArray *scrolls,
                                 UIView *host, UIScrollView *ov, CGFloat need) {
    if (state == 1) {
        if (need > 0.0) {
            if (host) CCSFExpandIfNeeded((UIScrollView *)host, need);
            if (ov && ov != host) CCSFExpandIfNeeded(ov, need);
            ccsfExpanded = YES;
        }
    } else if (ccsfExpanded && CCSFScrollViewsAtTop(scrolls, ov)) {
        CCSFRestoreContentSizes(scrolls);
        ccsfExpanded = NO;
    }
}

// 三态判定：
//   1 = 真溢出（竖屏下面有按钮超出可视区）
//   0 = 竖屏刚好铺满 / 没有按钮超出
//  -1 = 横屏 / 读不到 → 完全放行系统原逻辑
static int CCSFDecide(id vc, const char *where) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (ccsfCachedState != -2 && now - ccsfCacheTime < 0.10) {
        ccsfLastState = ccsfCachedState;
        return ccsfCachedState;
    }

    ccsfLastState = -1;
    if (!vc || ![vc respondsToSelector:@selector(view)]) return -1;
    UIView *root = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(view));
    if (!root) return -1;

    // 视图树重建后，旧的指针记录可能指向地址已复用的新对象，必须清空。
    uintptr_t rk = (uintptr_t)(__bridge void *)root;
    if (ccsfTrackedRootKey != rk) {
        [ccsfOrigCS removeAllObjects];
        ccsfExpanded = NO;
        ccsfTrackedRootKey = rk;
        CCSFLog("ROOT CHANGED -> reset contentSize records");
    }

    if (root.bounds.size.width > root.bounds.size.height + 8.0) {
        ccsfLastState = -1;
        ccsfCachedState = -1;
        ccsfCacheTime = now;
        return -1;                       // 横屏：原生左右滑动完全放行
    }

    int btn = 0;
    CGFloat maxBottom = 0;
    UIView *host = nil;
    NSMutableArray *scrolls = [NSMutableArray array];
    ccsfBottomClass[0] = '\0';
    ccsfBottomTop = 0;
    ccsfBottomComp = 0;
    // 从 root 起算，与 v1.0.16 的判定基准完全一致（convertRect 到 root）。
    CCSFWalkView(root, root, 0, 0.0, &btn, &maxBottom, &host, scrolls);

    UIScrollView *ov = nil;
    if ([vc respondsToSelector:@selector(overlayScrollView)]) {
        ov = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(overlayScrollView));
    }

    CGFloat visBottom = root.bounds.size.height;
    CGFloat over = maxBottom - visBottom;
    int state;
    if (btn == 0) {
        // 没识别到按钮：退回读 contentSize，宁可放行也不误伤收起。
        CGFloat csOver = ov ? (ov.contentSize.height - ov.frame.size.height) : 0;
        state = (csOver > kCCSFViewOverflowMin) ? 1 : 0;
        CCSFLog("%s NO_BTN fallback csOver=%.0f -> %s", where, csOver,
                state == 1 ? "OVERFLOW" : "FULL");
        CCSFApplyContentSize(state, scrolls, nil, ov, 0.0);
    } else {
        // 双条件：底边确实超出可视区，且这行按钮上边缘已贴到屏幕底部。
        // 铺满时最后一行上边缘离底部还有约一整行，不会误判；多一个按钮立即命中。
        BOOL bottomOut = (over > kCCSFViewOverflowMin);
        BOOL extraRow  = (ccsfBottomTop > visBottom - kCCSFBottomRowMin);
        state = (bottomOut && extraRow) ? 1 : 0;

        CGFloat need = maxBottom + 16.0;
        CGFloat cap = visBottom + kCCSFMaxReveal;
        if (need > cap) need = cap;
        CCSFApplyContentSize(state, scrolls, host, ov, need);

        CCSFLog("%s btn=%d bottom=%.0f top=%.0f comp=%.0f(%s) vis=%.0f over=%.0f out=%d row=%d host=%s -> %s",
                where, btn, maxBottom, ccsfBottomTop, ccsfBottomComp,
                ccsfBottomClass[0] ? ccsfBottomClass : "nil",
                visBottom, over, bottomOut, extraRow,
                host ? object_getClassName(host) : "nil",
                state == 1 ? "OVERFLOW(slide)" : "FULL(dismiss)");
    }

    ccsfLastState = state;
    ccsfCachedState = state;
    ccsfCacheTime = now;
    return state;
}

// clamp 只作用于「上滑方向、位移递增」。下滑回顶部时把原始位移完整交回系统，
// 保证交互式转场连续跟手，顶部状态栏模糊层不会被强制结束动画切掉。
static CGPoint CCSFClampShiftTracked(CGPoint t, const char *where, CCSFShiftTrack *tr) {
    if (!ccsfEnabled || ccsfLastState != 1) { CCSFTrackReset(tr); return t; }
    CGFloat ay = fabs(t.y);
    if (ay < 1.0) { CCSFTrackReset(tr); return t; }
    int sign = (t.y < 0.0) ? -1 : 1;
    if (ay > tr->lastAbs + 0.5) {
        tr->reversing = NO;
        if (!tr->armed && ay > 4.0) { tr->armed = YES; tr->upSign = sign; }
    } else if (ay < tr->lastAbs - 0.5) {
        tr->reversing = YES;
    }
    tr->lastAbs = ay;

    if (tr->reversing || (tr->armed && sign != tr->upSign)) return t;
    if (ay <= kCCSFMaxShift) return t;
    CGFloat capped = copysign(kCCSFMaxShift, t.y);
    CCSFLog("%s SHIFT y=%.0f -> %.0f (cap=%.0f)", where, t.y, capped, kCCSFMaxShift);
    return CGPointMake(t.x, capped);
}

// ============================================================
// overlayVC — 手势闸门（只读判定结果，不维护任何会话状态）
// ============================================================
%hook CCUIModularControlCenterOverlayViewController

// 铺满时强制 NO 让收起手势接管；真溢出时强制 YES 放行滚动。
- (BOOL)_scrollViewIsScrollable {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "SCL") : -1;
    if (state == 0) return NO;
    if (state == 1) return YES;
    return orig;
}

- (BOOL)_scrollPanGestureRecognizerShouldBegin:(id)gesture {
    CCSFInvalidateCache();              // 新手势：按当前真实布局重算一次
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "PAN") : -1;
    if (state == 1) {
        CCSFTrackReset(&ccsfTrackUpdate);
        CCSFTrackReset(&ccsfTrackTrans);
        return YES;
    }
    if (state == 0) return NO;
    return orig;
}

- (BOOL)_scrollPanGestureRecognizerCanBeginForGestureVelocity:(CGPoint)velocity {
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "VEL") : -1;
    if (state == 1) return YES;
    if (state == 0) return NO;
    return orig;
}

// 收起 pan / flick：真溢出时拦掉，让滚动独占上滑。
- (BOOL)_dismissalPanGestureRecognizerShouldBegin:(id)gesture {
    CCSFInvalidateCache();
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "DPAN") : -1;
    if (state == 1) return NO;
    return orig;
}
- (BOOL)_dismissalFlickGestureRecognizerShouldBegin:(id)gesture {
    CCSFInvalidateCache();
    BOOL orig = %orig;
    int state = ccsfEnabled ? CCSFDecide(self, "FLK") : -1;
    if (state == 1) return NO;
    return orig;
}

// 纯诊断用途，不再写入任何状态。
- (void)scrollViewDidScroll:(id)sv {
    %orig;
    if (ccsfEnabled && ccsfLastState == 1 && ccsfLines <= 600) {
        UIScrollView *s = ((id (*)(id, SEL))objc_msgSend)(self, @selector(overlayScrollView));
        if (s) CCSFLog("SCROLL offY=%.1f csH=%.0f", s.contentOffset.y, s.contentSize.height);
    }
}

- (id)_beginDismissalAnimated:(BOOL)animated interactive:(BOOL)interactive {
    CCSFLog(">>> DISMISS animated=%d interactive=%d", animated, interactive);
    CCSFInvalidateCache();
    CCSFTrackReset(&ccsfTrackUpdate);
    CCSFTrackReset(&ccsfTrackTrans);
    return %orig;
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    CCSFInvalidateCache();              // 控制中心重新出现，布局可能已变
    CCSFTrackReset(&ccsfTrackUpdate);
    CCSFTrackReset(&ccsfTrackTrans);
    CCSFLog("VIEW DID APPEAR -> invalidate decision cache");
}

// 只在上滑方向限制最大位移；下滑回顶部完全交还原生交互。
- (void)updatePresentationWithLocation:(CGPoint)location
                            translation:(CGPoint)translation
                               velocity:(CGPoint)velocity {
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
// 不再 hook CCUIOverlaySlideUpPresentationProvider._pullUpTranslation：
// 它返回松手后的「目标位移」，钳它会把交互式转场改成一次性动画 →
// 面板瞬间回顶、顶部状态栏模糊层被直接切掉（v1.0.15 结论）。
// ============================================================

// ============================================================
// 初始化 + 偏好实时刷新
// ============================================================
%ctor {
    CCSFRelaunchPrefs();
    ccsfOrigCS = [[NSMutableDictionary alloc] init];
    ccsfLog = fopen("/var/jb/tmp/ccsf_diag.txt", "w");
    if (ccsfLog) {
        fprintf(ccsfLog, "=== ControlCenterScrollFix v1.0.18 === enabled=%d maxShift=%.1f overflowMin=%.1f\n",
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
