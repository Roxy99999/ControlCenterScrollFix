# 控制中心上滑修复

iOS 15.4.1 / Dopamine rootless 越狱插件。

控制按钮刚好铺满、下面没有额外按钮时，上滑图标区域会像没堆满时一样直接收起控制中心，而不是被一层整板滑行挡住。只有下面真的还有控制按钮要露出（真溢出）时，才保留系统原生滑行。

判定依据：`overlayScrollView` 的可滚动内容高度减去视图实际占位高度（frame），超过 30pt（一整行控制按钮的高度）才算真溢出；刚好铺满时二者几乎相等，上滑即收起。横屏（内容左右排布）完全放行系统原生左右滑动。

- 包名：`com.roxy.controlcenterscrollfix`
- 架构：arm64 + arm64e（fat）
- 环境：iOS 15.4.1 / Dopamine rootless
- 当前版本：1.0.6（真溢出但可滚距离不足一行时撑开 contentSize + 放大上滑位移改转场判定 + 补齐手势闸门；含全链路日志，确认后移除）
- 安装后在设置中开启主开关，开关即时生效；注销时机由 Sileo 完成页自行选择。

## 编译

推送到 main 触发 GitHub Actions，编译成功后在 Actions 页面下载 artifact。
