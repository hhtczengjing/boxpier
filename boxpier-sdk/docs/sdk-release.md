# SDK 发布指南

当前仓库根目录就是 Swift Package 根目录，发布时不需要再导出子目录。

推荐使用 **Git tag + Swift Package Manager 源码发布**。暂不建议首先制作 XCFramework：SDK 同时包含 Swift、Objective-C（Peertalk）、ZIPFoundation 和隐私资源，二进制打包需要额外处理依赖、资源、签名和多架构。

## 1. 发布前检查

```bash
swift test
swift build -c release
```

然后：

1. 用真实 iOS Device 完成一次签名构建。
2. 在一个新的空 iOS 工程中通过本地路径引用本仓库，验证集成。
3. 检查 Info.plist、App Group、Token、Read/Write/Restore 权限。
4. 真机验证 USB、WebSocket、前后台切换和断线重连。
5. 确认 `Licenses/` 中的 Peertalk 与 ZIPFoundation 许可证保留。
6. 核对 SDK 与 ZIPFoundation 的 PrivacyInfo.xcprivacy。
7. 更新 `README.md`、变更记录和版本号。

版本位置：

- `Sources/SandboxProtocol/Operations.swift` 的 `sdkVersion`
- `Sources/SandboxClient/ConnectionManager.swift` 的 `clientVersion`
- 外部 App 的 `MARKETING_VERSION` 由各 App 仓库维护

## 2. 提交并打 tag

```bash
git status
git add .
git commit -m "Release 0.4.0"
git tag 0.4.0
```

在 GitHub/GitLab 创建空仓库后：

```bash
git remote add origin https://github.com/<your-org>/boxpier-sdk.git
git push -u origin main
git push origin 0.4.0
```

SwiftPM 使用语义化版本 tag，推荐 `0.4.0`，不要只使用 `v0.4.0`。

## 3. 验证正式依赖

```swift
.package(url: "https://github.com/<your-org>/boxpier-sdk.git", from: "0.4.0")
```

或在 Xcode 中输入仓库 URL，选择 **Up to Next Minor Version**，勾选 `SandboxExplorer`。

执行 Clean Build，确认：

- Peertalk Objective-C 头文件可以编译；
- ZIPFoundation 资源正常；
- 示例代码可以启动服务；
- 不需要 CocoaPods。

## 4. 后续版本

- Patch：`0.4.1`，修复问题且保持 API 兼容。
- Minor：`0.5.0`，新增功能；`0.x` 阶段仍可能包含小幅 API 调整。
- Major：`1.0.0`，在 API 稳定、真机和安全验证完成后发布。

每次发布记录：

- 新增能力；
- 协议版本是否变化；
- 是否要求新的 Info.plist 或 entitlement；
- 是否有破坏性 API 变更；
- 已知问题和真机验证范围。

## 5. CocoaPods / XCFramework

等 SwiftPM 发布稳定后再考虑：

- CocoaPods：需要 podspec 声明 Swift/ObjC 源文件、头文件搜索路径、隐私资源和部署版本。
- XCFramework：需要归档 iOS device/simulator 架构，处理 Peertalk、ZIPFoundation、资源拷贝、调试符号和签名。
