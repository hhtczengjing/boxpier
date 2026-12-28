# BoxPier

![BoxPier](brand/boxpier-banner-2880.png)

iOS 沙盒浏览、文件传输与备份恢复工具链。macOS 桌面客户端通过 USB(Peertalk)/ WebSocket 连接集成了 SDK 的 iOS App，实现 App 沙盒浏览、文件下载与还原、SQLite 快照预览和整包备份恢复。

## 仓库结构

```text
boxpier/
├─ boxpier-sdk/          # Swift Package：协议、iOS SDK、Mac 通信、备份、ZIP
├─ boxpier-mac/          # macOS SwiftUI 客户端
├─ boxpier-ios-sample/   # iOS 示例 App
└─ brand/                # 图标与品牌资源
```

## 依赖关系

```text
boxpier-mac ───────▶ boxpier-sdk
boxpier-ios-sample ────▶ boxpier-sdk
```

两个 App 的 XcodeGen 配置均通过相对路径引用 SDK：

```yaml
packages:
  BoxPierKit:
    path: ../boxpier-sdk
```

`*.xcodeproj` 由 XcodeGen 生成，不入库；克隆后需先执行 `xcodegen generate`。发布 SDK 后，可将本地依赖切换为版本依赖。

## 开发与验证

```bash
# SDK 测试
cd boxpier-sdk
swift test

# macOS App
cd ../boxpier-mac
xcodegen generate
open BoxPierMac.xcodeproj

# iOS 示例
cd ../boxpier-ios-sample
xcodegen generate
open BoxPieriOSSample.xcodeproj
```

默认示例配对 Token 为 `debug-token`。

## 文档

- [整体架构](boxpier-sdk/docs/architecture.md)
- [通信协议](boxpier-sdk/docs/protocol.md)
- [iOS SDK 接入指南](boxpier-sdk/docs/ios-sdk-integration.md)
- [备份格式](boxpier-sdk/docs/backup-format.md)
- [SDK 发布流程](boxpier-sdk/docs/sdk-release.md)

## 许可证

Peertalk、ZIPFoundation 为 vendored 源码，许可证见 `boxpier-sdk/Licenses/`。
