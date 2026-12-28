# iOS SDK 接入指南

本文适用于当前 `SandboxExplorer 0.4.x`。

## 1. 环境要求

- iOS 16+
- Xcode 16 推荐；Swift tools version 5.9+
- Swift Package Manager
- 真机 USB 调试需要已配置开发签名和信任电脑

SDK 只访问宿主 App 自己的 Data Container，以及显式配置的 App Group。它不能访问其他 App 的沙盒或钥匙串。

## 2. 添加依赖

### 本地开发

在 Xcode 中选择：

```text
File → Add Package Dependencies… → Add Local…
```

选择 `boxpier-sdk` 仓库根目录（包含 `Package.swift` 的目录）。

把 `SandboxExplorer` library 加入 iOS App target。

如果 App 仓库与 SDK 仓库是同级目录，也可以在 XcodeGen 中使用：

```yaml
packages:
  BoxPierKit:
    path: ../boxpier-sdk
```

或在另一个 Swift Package 中使用：

```swift
.package(path: "../boxpier-sdk")
```

并在 target 中添加：

```swift
.product(name: "SandboxExplorer", package: "BoxPierKit")
```

### 已发布的 Git 仓库

```swift
.package(url: "https://github.com/<your-org>/boxpier-sdk.git", from: "0.4.0")
```

Xcode 中输入仓库 URL，Dependency Rule 选择 **Up to Next Minor Version**，然后勾选 `SandboxExplorer`。

## 3. 配置 Info.plist

如果启用 WebSocket/Bonjour，需要：

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>用于连接 macOS 沙盒调试客户端</string>
<key>NSBonjourServices</key>
<array>
    <string>_boxpier._tcp</string>
</array>
```

只使用 USB 时，本地网络配置不是必需的，但保留也不会影响 USB。

访问 App Group 还需要在 Xcode 的 Signing & Capabilities 中添加 **App Groups**，并确保 Group ID 与描述一致。

## 4. 启动 SDK

```swift
import UIKit
import SandboxExplorer

final class DebugSandboxServer {
    private var server: SandboxServer?

    func start() {
        let token = Self.makePairingToken()

        // 按需注册 App Group；没有 App Group 时传空数组。
        let fileSystem = SandboxFileSystem(
            appGroupIdentifiers: ["group.com.example.shared"]
        )

        // 最小权限示例：只读 Data Container。
        let permissions = SandboxPermissions(
            canRead: true,
            canWrite: false,
            canRestore: false,
            allowedRootIDs: ["container"]
        )

        let configuration = SandboxServer.Configuration(
            port: 47823,
            webSocketPort: 47824,
            bonjourEnabled: true,
            bonjourServiceName: "\(UIDevice.current.name) · Sandbox",
            token: token,
            permissions: permissions,
            fileSystem: fileSystem
        )

        let server = SandboxServer(configuration: configuration)
        self.server = server

        server.start { error in
            if let error {
                print("Peertalk/USB start failed: \(error)")
            }
        }

        server.startWebSocket { error in
            if let error {
                print("WebSocket/Bonjour start failed: \(error)")
            }
        }

        // SDK 没有内置配对 UI，宿主 App 需要把 token 展示给开发者。
        print("Sandbox pairing token: \(token)")
    }

    func stop() {
        server?.stop()
        server = nil
    }

    private static func makePairingToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
```

需要 `import Security` 才能使用 `SecRandomCopyBytes`。

### 开放编辑和恢复

```swift
let permissions = SandboxPermissions(
    canRead: true,
    canWrite: true,
    canRestore: true,
    allowedRootIDs: ["container", "appGroup:group.com.example.shared"]
)
```

- `canWrite`：文本保存、文件上传、创建目录。
- `canRestore`：`.sbbackup` 恢复和文件夹整体替换。
- `allowedRootIDs == nil`：允许文件系统中注册的全部 Root。
- 正式环境建议只开放必要的 Root 和权限。

## 5. 展示连接信息

宿主 App 应提供一个调试页面，至少显示：

- 配对 Token；
- Peertalk 端口 `47823`；
- WebSocket 端口 `47824`；
- 当前是否在前台。

macOS 客户端中输入同一个 Token。自动路由会依次尝试 USB、Bonjour 和模拟器 loopback；也可以手动选择设备。

## 6. 生命周期和后台限制

- 调试期间保持 App 在前台，尤其是备份、恢复和大文件传输。
- iOS 挂起 App 后，USB/WebSocket 连接可能中断；Mac 端会超时并重连。
- 不建议为了保活添加无实际用途的后台音频、定位等模式。
- 调试入口关闭时调用 `server.stop()`。
- Token 应在每次启动或每次调试会话时重新生成，不要使用示例中的 `debug-token`。

## 7. Release / App Store 建议

当前通过 Swift Package 集成时，依赖仍会链接进 App。若要求 Release 包完全不包含调试服务：

- 推荐建立独立的 Debug 配置或 Debug 专用 App Target，只在该 Target 链接 `SandboxExplorer`。
- 或在发布 App Store 前移除 Package 依赖和启动代码。
- 仅使用 `#if DEBUG` 可以阻止服务启动，但不等于从二进制中移除 SDK 符号。

如果 SDK 随生产 App 发布，还需要完成：

- 本地网络用途和隐私清单核对；
- Required Reason API 声明；
- 配对鉴权和 TLS 评估；
- 安全审计；
- App Review 相关说明。

## 8. 验证集成

1. 在模拟器运行 App，确认 `47823/47824` 监听。
2. macOS 客户端选择模拟器 WebSocket 或 Peertalk。
3. 完成 Hello、鉴权和目录读取。
4. 真机连接时，在 Xcode 中选择开发 Team，信任电脑并保持 App 前台。
5. 分别验证只读、写入和恢复权限是否符合预期。
