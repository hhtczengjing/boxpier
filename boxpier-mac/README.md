# BoxPier for macOS

iOS 沙盒浏览、文件下载/还原、SQLite 预览和备份恢复的桌面客户端。

## 依赖

与 `boxpier-sdk` 仓库同级放置。本仓库的 XcodeGen 配置使用：

```yaml
packages:
  BoxPierKit:
    path: ../boxpier-sdk
```

## 运行

```bash
xcodegen generate
open BoxPierMac.xcodeproj
```

选择 `BoxPierMac` Scheme 运行。

- 默认示例配对 Token：`debug-token`
- 模拟器可选择 WebSocket 或 Peertalk loopback
- 真机 USB 需要 iOS 示例或自有 App 已启动 SDK
- 自动路由顺序：USB → Bonjour/WebSocket → loopback

## 调试启动参数

仅 Debug 构建支持：

```text
--auto-connect-simulator
--open-path Documents/Nested/nested.txt
```

用于自动连接模拟器并打开指定文件。
