# 整体架构

本文描述当前 0.4 版本的实际实现，而不是最终规划。macOS App 和 iOS 示例位于独立的 App 仓库。

## 1. 架构总览

```text
┌──────────────────────────────────────────────────────────────┐
│                     macOS Companion App                     │
│                                                              │
│  SwiftUI                                                     │
│  ├─ ContentView / SessionsMenu                               │
│  └─ BrowserModel：目录、预览、传输进度、错误提示               │
│                                                              │
│  Connection Layer                                            │
│  ├─ DeviceRegistry：统一设备发现                              │
│  ├─ ConnectionManager：多 Session、鉴权、心跳、重连            │
│  └─ DeviceSession × N：状态、Hello、权限、Transport            │
│                                                              │
│  Transport Layer                                             │
│  ├─ SandboxTransport 协议                                    │
│  ├─ PeertalkTransport ── PTUSBHub ── usbmuxd                  │
│  ├─ WebSocketTransport ── NetService + URLSession             │
│  └─ RequestCoordinator：请求 ID、超时、响应分发                 │
└───────────────────────────┬──────────────────────────────────┘
                            │
                Sandbox Wire Protocol v1
          JSON Header + Binary Body / Request ID
                            │
┌───────────────────────────┴──────────────────────────────────┐
│                       iOS SDK                                │
│                                                              │
│  SandboxServer                                               │
│  ├─ Peertalk Listener：127.0.0.1:47823                       │
│  └─ WebSocketServer：0.0.0.0:47824 + Bonjour                  │
│                                                              │
│  SandboxRequestBroker                                       │
│  ├─ hello / auth / list / read / ping                        │
│  ├─ Session 鉴权与失败次数                                    │
│  └─ Read/Write/Restore 权限与 Root 白名单                     │
│                                                              │
│  SandboxFileSystem                                           │
│  ├─ Root 映射                                                 │
│  ├─ 路径穿越与符号链接检查                                     │
│  ├─ 目录分页                                                  │
│  └─ 文件分块读取                                              │
└──────────────────────────────────────────────────────────────┘

                                                        ┌──────────────────┐
                                                        │ SandboxProtocol  │
                                                        │ Codable 模型      │
                                                        │ 常量 / 权限 / 编解码│
                                                        └──────────────────┘
```

依赖方向：

- macOS App 依赖 `SandboxClient` 和 `SandboxProtocol`。
- iOS App 依赖 `SandboxExplorer`；`SandboxExplorer` 内部依赖 `SandboxProtocol` 和 vendored `Peertalk`。
- `SandboxClient` 依赖 `SandboxProtocol` 和 `Peertalk`。
- iOS 服务端与 macOS 客户端互不依赖对方的 UI 或业务代码，只共享协议模型。

## 2. 代码模块

| 模块 | 位置 | 职责 |
|---|---|---|
| App 示例 | `Apps/SampleApp` | 集成 SDK、生成测试数据、展示服务状态 |
| macOS App | `Apps/MacApp` | 设备选择、会话菜单、文件浏览和预览 |
| SandboxProtocol | `Sources/SandboxProtocol` | 帧格式、操作模型、权限、协议常量 |
| Peertalk | `Sources/Peertalk` | 第三方 USB/TCP 通道和 usbmuxd 客户端 |
| SandboxClient | `Sources/SandboxClient` | 设备发现、连接管理、Peertalk/WebSocket 客户端 |
| SandboxBackup | `Sources/SandboxBackup` | 备份扫描、manifest、下载、恢复和流式上传 |
| SandboxExplorer | `Sources/SandboxExplorer` | iOS 服务端、请求代理、权限、文件系统、上传和 SQLite 快照 |

工程由 `project.yml` 通过 XcodeGen 生成；双端共享同一个本地 Swift Package。

## 3. 设备发现与连接路径

### USB / usbmuxd

```text
DeviceRegistry
  ↓ 监听 PTUSBDeviceDidAttach / Detach
PTUSBHub
  ↓
/private/var/run/usbmuxd
  ↓ 端口转发
iOS PTChannel Listener :47823
```

- 当前 usbmuxd 协议实现复用 Peertalk 的 `PTUSBHub`，没有单独重写。
- 设备稳定 ID 优先使用 Serial Number；拿不到时回退到 usbmuxd DeviceID。
- Endpoint 保存当前 numeric DeviceID 和端口；同一设备重新插拔后可更新路由。

### WebSocket / Bonjour

```text
iOS NWListener :47824
  + NWListener.Service(_boxpier._tcp)
          ↑ Bonjour
NWBrowser
  ↓ 发现 service name/type/domain
NetService 解析 host + port
  ↓
URLSessionWebSocketTask
```

Bonjour TXT 记录包含：

- `appName`
- `bundleIdentifier`
- `protocolVersion`
- `transport=websocket`

### 模拟器 loopback

为了便于无真机开发，注册表固定提供两个端点：

- `127.0.0.1:47823`：Peertalk TCP。
- `127.0.0.1:47824`：WebSocket。

### 自动路由优先级

`DeviceSelectionPolicy` 对候选设备按以下顺序排序：

```text
USB / usbmuxd
  → Bonjour / WebSocket
  → 模拟器 loopback WebSocket
  → 其他 TCP 端点
```

macOS 客户端默认选择“自动：USB 优先”。自动连接不是只取第一个候选，而是按顺序尝试完整候选列表：

```text
for device in rankedDevices:
    transport.connect()
    hello()
    auth()
    成功 → 固定使用该 Session，停止尝试
    失败 → 记录错误，关闭残留 transport，尝试下一个
全部失败 → failed + lastRouteReport
```

因此 USB 已插入但 App 未运行、端口未监听、握手失败或鉴权失败时，会继续尝试后续 Bonjour 和 loopback 通道。用户也可以手动选择某个端点；手动模式不执行自动降级。

自动模式的已连接 Session 断线后，会先进行指数退避，然后重新执行完整降级链。这样 USB 断开后可以切换到仍可用的 Bonjour 服务。

**唯一保留的边界**：已经建立的 WebSocket 会话不会仅因为新插入一个 USB 设备就立即迁移。USB Serial 与 Bonjour 服务名尚不能在连接前可靠关联到同一台设备和同一个 App。若需要 USB 热插入后立即切换，应先通过 Hello/Bundle ID/实例 ID 确认两端身份，再迁移并关闭旧连接。

## 4. 会话与连接状态

`ConnectionManager` 维护：

```text
[deviceID: DeviceSession]
activeDeviceID
```

每个 `DeviceSession` 独立保存：

- 当前状态。
- `HelloResponse`。
- 权限。
- Transport。
- 心跳任务。
- 重连次数和重连任务。
- 设备是否曾经消失。

状态流转：

```text
idle
  → connecting
  → authenticating
  → connected

connected
  → reconnecting(attempt)       设备仍可发现
  → waitingForDevice            设备已消失
  → connecting                  设备重新出现
  → failed                      重试耗尽或鉴权失败
  → disconnected                用户主动断开
```

可靠性机制：

- 普通请求默认 30 秒超时。
- 连接建立超时 10 秒。
- Connected 后每 10 秒发送一次应用层 `ping`，5 秒未响应则判定连接失效。
- 重连采用指数退避，默认 0.5、1、2、4、8 秒，最多 6 次。
- 设备从注册表消失时取消无意义的重试；重新出现后重置次数并连接。
- `unauthorized` 被视为不可通过重试恢复的错误，会停止自动重连。
- 多设备可以同时保持连接；活动设备只决定 macOS 当前展示哪个会话的文件。

## 5. 协议与请求处理

传输层消息：

```text
Peertalk frame / WebSocket binary message
└─ payload
   ├─ uint32 headerLength (big-endian)
   ├─ JSON WireHeader
   └─ body
```

Header 包含：

- `protocolVersion`
- `requestID`
- `operation`
- `kind`
- `error`
- `metadata`

操作：

- `hello`：App、SDK、Root 和协议信息。
- `auth`：令牌、客户端信息；返回 Session ID 和权限。
- `list`：目录分页。
- `read`：按 offset/length 读取文件块，Body 为原始字节。
- `ping`：连接健康检查。

一次目录请求：

```text
BrowserModel
  → ConnectionManager(active session)
  → SandboxTransport.request(.list)
  → RequestCoordinator 编码并登记 requestID
  → iOS WebSocketServer / PTChannel
  → SandboxRequestBroker
  → 鉴权 + 权限 + Root 检查
  → SandboxFileSystem.list
  → JSON Response
  → RequestCoordinator 按 requestID 唤醒调用方
  → BrowserModel 更新 entries
```

文件读取类似，但响应 Body 是二进制数据，`metadata` 携带 `offset`、`total-size` 和 `eof`。

## 6. 权限与安全

当前安全边界：

- 每个 iOS Server 有一个配对令牌。
- 鉴权成功后生成 Session ID，并把权限绑定到该连接。
- 连续 5 次鉴权失败后关闭连接。
- `SandboxPermissions` 包含：
  - `canRead`
  - `canWrite`
  - `canRestore`
  - `allowedRootIDs`
- 当前只执行 `canRead` 和 Root 白名单；Write/Restore 是预留字段。
- `SandboxFileSystem` 只接受 `rootID + relativePath`：
  - 拒绝绝对路径。
  - 拒绝 `..`。
  - 解析真实路径并拒绝指向 Root 外的符号链接。
- iOS/macOS 均声明本地网络用途和 Bonjour 服务。

尚未完成：

- WebSocket TLS 与证书固定。
- 令牌 Keychain 持久化。
- 多设备/多客户端独立授权列表。
- 审计日志和更细粒度的目录权限。

## 7. 线程与 UI 更新

- `ConnectionManager` 和 `DeviceSession` 标注为 `@MainActor`，会话状态统一在主线程更新。
- 每个 Transport 有自己的串行 `DispatchQueue`；`RequestCoordinator` 在该队列上维护 pending 请求和超时任务。
- iOS Peertalk 服务使用独立串行队列；WebSocket Listener/Connection 使用自己的队列。
- `DeviceRegistry` 通过 Combine 发布设备列表，通过 `NotificationCenter` 和 `NWBrowser` 接收 USB/Bonjour 变化。
- `BrowserModel` 订阅活动 Session 的状态，加载目录和预览；`SessionsMenu` 直接观察各个 Session。

## 8. 后续功能的落点

- **备份/恢复**：在 `SandboxRequestBroker` 增加 `backup/restore` 操作，在 iOS SDK 新增独立 BackupEngine/RestoreEngine；macOS 只负责进度、文件选择和调用，不直接访问设备路径。
- **文件编辑**：扩展 `write/mkdir/delete/rename`，由 Broker 强制 `canWrite`，并在写入前做路径、哈希和乐观锁检查。
- **SQLite 预览**：优先在 iOS 端生成一致性快照，再通过现有 `read` 分块传输；若需要远程分页查询，再增加参数化查询操作。
- **App Group**：在 `SandboxFileSystem` 注册新的 Root，并由 `allowedRootIDs` 控制授权。
- **直接 usbmuxd**：可新增独立的 `USBMuxTransport` 实现，只要继续产出统一 payload 并实现 `SandboxTransport`，上层会话和 UI 无需变化。
