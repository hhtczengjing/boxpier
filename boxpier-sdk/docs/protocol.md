# Sandbox Wire Protocol v1

当前协议可运行在两种传输上：

1. **Peertalk / usbmuxd**：USB 和模拟器 loopback TCP，端口 `47823`。
2. **WebSocket**：局域网/Bonjour 和模拟器 loopback，端口 `47824`。

## 传输层

### Peertalk

- Peertalk frame type：`47823`
- `tag`：与 Header 中的 `requestID` 相同，非 0。
- 每个 Peertalk frame 承载一个完整的 Sandbox 消息；大文件在应用层拆成多个 `read` 请求，每个响应一个 frame。

### WebSocket

- URL：`ws://<host>:47824/`
- Bonjour 类型：`_boxpier._tcp`
- Bonjour TXT：`appName`、`bundleIdentifier`、`protocolVersion`、`transport`。
- 每条 WebSocket binary message 承载一个完整的 Sandbox payload（即下方的长度前缀 + JSON Header + Body）。
- 当前未启用 TLS，仅适用于受信任局域网。

## Payload 编码

```text
┌──────────────────────┬──────────────────────┬──────────────────┐
│ headerLength: uint32 │ header JSON (UTF-8)  │ body (raw bytes) │
│ big-endian           │                      │                  │
└──────────────────────┴──────────────────────┴──────────────────┘
```

- `headerLength` 最大为 1 MiB。
- `body` 可以是 JSON，也可以是文件二进制内容。
- Header 中的 `operation` 决定 Body 的具体格式。
- Header 不包含 Body 长度；底层 Peertalk frame 的 payload 长度可用于确定完整消息边界。

Header 示例：

```json
{
  "protocolVersion": 1,
  "requestID": 17,
  "operation": "list",
  "kind": "request"
}
```

错误响应：

```json
{
  "protocolVersion": 1,
  "requestID": 17,
  "operation": "list",
  "kind": "response",
  "error": {
    "code": "unauthorized",
    "message": "Pairing is required"
  }
}
```

## 会话流程

```text
Mac                               iOS SDK
 │── hello(requestID=1) ───────────▶│
 │◀─ HelloResponse ─────────────────│
 │── auth(token, requestID=2) ──────▶│
 │◀─ AuthResponse ──────────────────│
 │── list/read ─────────────────────▶│
 │◀─ JSON / binary ─────────────────│
```

`hello` 和 `ping` 不需要鉴权；`auth` 用于配对。`list/read` 要求先成功鉴权，并检查 `canRead` 和 Root 白名单。连续 5 次鉴权失败后，SDK 会关闭连接。

## Roots

所有路径均使用：

```text
rootID + 相对于 Root 的 path
```

当前只有：

```text
container
```

表示宿主 App 的 Data Container。后续可加入：

```text
appGroup:<group-identifier>
```

Mac 不应发送绝对路径。`path` 使用 `/` 分隔，根目录为空字符串。

## 操作

### `hello`

请求 Body：`HelloRequest` JSON。

响应 Body：`HelloResponse` JSON，包含 Bundle ID、App 版本、系统版本、SDK 版本和 Root 列表。

### `auth`

请求 Body：

```json
{
  "token": "debug-token",
  "clientName": "BoxPier Mac",
  "clientVersion": "0.2.0"
}
```

响应 Body：

```json
{
  "authenticated": true,
  "sessionID": "D2D0C5E4-...",
  "permissions": {
    "canRead": true,
    "canWrite": false,
    "canRestore": false,
    "allowedRootIDs": null
  }
}
```

`allowedRootIDs` 为 `null` 表示不限制 Root；为数组时只允许列出/读取数组中的 Root。

### `list`

请求 Body：

```json
{
  "rootID": "container",
  "path": "Documents",
  "offset": 0,
  "limit": 200
}
```

- `limit` 最大为 `500`。
- 目录项先按“目录优先、名称本地化排序”排序，再分页。

响应 Body：`ListResponse` JSON。

```json
{
  "rootID": "container",
  "path": "Documents",
  "totalCount": 2,
  "offset": 0,
  "limit": 200,
  "entries": [
    {
      "id": "Documents/Nested",
      "name": "Nested",
      "path": "Documents/Nested",
      "isDirectory": true,
      "isSymlink": false,
      "size": 0,
      "modifiedAt": 757382400.0
    }
  ]
}
```

`modifiedAt` 是 Unix 秒；无法读取时为 `null`。

### `read`

请求 Body：

```json
{
  "rootID": "container",
  "path": "Documents/welcome.txt",
  "offset": 0,
  "length": 262144
}
```

- `length` 最大为 `262144` 字节。
- 响应 Body 是原始文件字节，不做 Base64。
- 文件信息放在 Header 的 `metadata` 字符串字典中：

```text
offset=0
total-size=147
eof=true
```

调用方应按顺序递增 `offset`，直到 `eof=true`、返回空 Body，或达到所需的预览/导出上限。

### `ping`

请求和响应 Body 均为空。客户端默认每 10 秒发送一次，请求超时为 5 秒；超时后关闭连接并进入重连流程。

### `createDirectory`

请求 Body：`CreateDirectoryRequest`。要求 Write 权限；`restore=true` 时还要求 Restore 权限。可递归创建父目录。

### `uploadBegin` / `uploadChunk` / `uploadCommit` / `uploadCancel`

上传流程：

```text
uploadBegin(path, expectedSize, sha256, conflict metadata)
  → uploadID
uploadChunk(metadata: upload-id + upload-offset, body: raw bytes)
  → receivedBytes
uploadCommit(uploadID)
  → path + size + sha256
```

- Chunk 必须按 offset 顺序写入，且总字节数不能超过 `expectedSize`。
- 服务端在 `tmp/SandboxExplorer/uploads/` 创建临时文件，Commit 时校验大小和 SHA-256，再原子移动/替换目标。
- `expectedModifiedAt` 和 `expectedSizeBeforeWrite` 用于检测预览后发生的外部修改；不匹配返回 `conflict`。
- `restore=true` 的 Begin 额外要求 Restore 权限。
- 失败或取消时删除暂存文件，不完整文件不会覆盖目标。

### `restoreArchive`

用于本地文件夹整体还原。客户端先通过 `uploadBegin/Chunk/Commit` 将 ZIP 上传到：

```text
tmp/SandboxExplorer/archives/<uuid>.zip
```

然后发送 `ArchiveRestoreRequest`：

```json
{
  "rootID": "container",
  "archivePath": "tmp/SandboxExplorer/archives/<uuid>.zip",
  "destinationPath": "Documents/Nested"
}
```

服务端只接受受管 Archives 路径，拒绝绝对路径、`..` 和符号链接条目。解压到暂存目录后，将原目录移动到回滚位置，再用新目录整体替换目标；替换失败会尝试恢复旧目录。成功后删除归档和旧目录。该操作同时要求 Write 与 Restore 权限。

### `databaseSnapshot` / `databaseRelease`

`databaseSnapshot` 使用 SQLite Backup API 为运行中的数据库生成一致性快照，返回 `snapshotPath` 和大小。客户端通过普通 `read` 分块读取该路径，完成后调用 `databaseRelease` 删除受管快照。

快照只允许位于：

```text
tmp/SandboxExplorer/snapshots/
```

## 常见错误码

| Code | 含义 |
|---|---|
| `protocol_error` | Frame 或 Header 非法 |
| `unsupported_protocol` | 协议版本不匹配 |
| `unknown_operation` | 不支持的操作 |
| `unauthorized` | 未鉴权或令牌错误 |
| `forbidden` | 当前权限不允许该操作 |
| `read_only` | 当前连接没有 Write 权限 |
| `restore_forbidden` | 当前连接没有 Restore 权限 |
| `forbidden_root` | 当前权限不允许访问该 Root |
| `conflict` | 文件在预览后被其他写入修改 |
| `checksum_mismatch` | 上传内容 SHA-256 不匹配 |
| `incomplete_upload` | 上传大小未达到声明值 |
| `unknown_root` | Root ID 不存在 |
| `timeout` | 请求或连接超时 |
| `invalid_path` | 绝对路径或格式非法 |
| `path_escape` | `..` 或符号链接试图逃逸 Root |
| `not_found` | 文件/目录不存在 |
| `not_directory` | 期望目录但得到文件 |
| `not_file` | 期望文件但得到目录 |
| `invalid_offset` / `invalid_length` | 读取范围非法 |
| `io_error` | 其他文件读写错误 |

## 安全说明

当前版本使用配对令牌，但 USB/loopback 和明文 WebSocket 都没有额外传输加密。不要在不可信网络上暴露服务；后续应增加 TLS 和证书固定。USB 端口目前固定为 `47823`，多 App 共存时需要增加端口注册/发现机制。
