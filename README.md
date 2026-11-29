# 控制中心上滑修复

iOS 15.4.1 / Dopamine rootless 越狱插件。

控制中心图标堆满时，上滑图标区域会像未堆满时一样原地收起回到主界面，而不是触发整板滑行。只有模块真正溢出（面板满了下面还要多加控制按钮）时才保留系统原生滑行。

- 包名：`com.roxy.controlcenterscrollfix`
- 架构：arm64 + arm64e（fat）
- 环境：iOS 15.4.1 / Dopamine rootless
- 安装后在设置中开启主开关，注销时机由 Sileo 完成页自行选择。

## 编译

推送到 main 触发 GitHub Actions，编译成功后在 Actions 页面下载 artifact。
