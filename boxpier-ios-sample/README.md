# BoxPier iOS Sample

集成 `SandboxExplorer` 的示例 App，生成文本、JSON、Plist、图片、嵌套目录和 WAL SQLite 数据。

## 依赖

与 `boxpier-sdk` 仓库同级放置：

```yaml
packages:
  BoxPierKit:
    path: ../boxpier-sdk
```

## 运行

```bash
xcodegen generate
open BoxPieriOSSample.xcodeproj
```

选择 `BoxPierSample` Scheme 和模拟器运行。

- 默认配对 Token：`debug-token`
- Peertalk：`47823`
- WebSocket/Bonjour：`47824`
- 真机运行需要在 Signing & Capabilities 中选择开发 Team
- 示例使用 `fullAccess` 以演示编辑和恢复；生产集成应按需收缩权限
