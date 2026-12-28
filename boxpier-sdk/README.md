# BoxPier SDK

iOS 沙盒浏览、文件传输、备份恢复和 SQLite 快照能力的 Swift Package。

## Products

- `SandboxExplorer`：iOS 端服务、权限、沙盒文件系统、上传、ZIP 恢复和 SQLite 快照。
- `SandboxClient`：macOS/跨平台设备发现、Peertalk/WebSocket、多 Session 和自动重连。
- `SandboxBackup`：备份包、下载、恢复和流式上传。
- `SandboxProtocol`：双端共享模型、权限和帧编解码。
- `Peertalk`、`ZIPFoundation`：vendored 第三方源码。

## 接入

```swift
.package(path: "../boxpier-sdk")
```

```swift
.product(name: "SandboxExplorer", package: "BoxPierKit")
```

完整步骤见 [iOS SDK 接入指南](docs/ios-sdk-integration.md)。

## 文档

- [通信协议](docs/protocol.md)
- [备份格式](docs/backup-format.md)
- [整体架构](docs/architecture.md)
- [发布流程](docs/sdk-release.md)

## 测试

```bash
swift test
```

## 许可证

Peertalk 和 ZIPFoundation 的许可证位于 `Licenses/`。
