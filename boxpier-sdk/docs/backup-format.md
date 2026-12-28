# Backup Format v1

备份包是一个目录，建议使用 `.sbbackup` 后缀：

```text
MyApp-2026-12-14-143000.sbbackup/
├─ manifest.json
└─ files/
   ├─ container/
   │  ├─ Documents/...
   │  └─ Library/...
   └─ appGroup:group.com.example.shared/
      └─ ...
```

## manifest.json

`BackupManifest` 包含：

- `formatVersion`：当前为 `1`。
- `createdAt`：Unix 秒。
- `appName`、`bundleIdentifier`、`appVersion`。
- `roots`：备份时开放的 Root 列表。
- `entries`：文件和目录数组。

每个 `BackupEntry`：

```json
{
  "rootID": "container",
  "path": "Documents/welcome.txt",
  "isDirectory": false,
  "size": 147,
  "modifiedAt": 757382400.0,
  "sha256": "..."
}
```

目录条目的 `size` 为 `0`，`sha256` 为 `null`。文件哈希是下载字节的 SHA-256；如果备份期间文件继续变化，清单记录的是实际读取到的字节数和哈希。

## 排除项

以下受管目录不会进入备份：

```text
tmp/SandboxExplorer/uploads/
tmp/SandboxExplorer/snapshots/
```

## 恢复语义

当前恢复是**覆盖/合并**：

- 清单中的目录会被创建。
- 清单中的文件会通过原子上传覆盖到目标。
- 备份中不存在的现有文件不会被删除。
- 默认要求 Bundle ID 匹配；跨 Bundle 恢复需要用户显式确认。
- Root 必须存在于当前 SDK 开放的 Root 列表中。
- 本地路径必须位于 `files/<rootID>/` 内，拒绝绝对路径和 `..`。
- 上传时再次校验文件大小和 SHA-256。
- 恢复完成后建议终止并重启 App，尤其是 SQLite、NSUserDefaults 和缓存状态。

## 本地文件/文件夹整体还原

文件右键菜单还支持选择本地文件直接替换；文件夹支持选择本地目录：

1. macOS 将本地文件夹压缩为 ZIP（包含顶层目录）。
2. 上传到 `tmp/SandboxExplorer/archives/`。
3. 服务端校验 ZIP 条目并解压到暂存目录。
4. 原目标文件夹先移动到回滚位置，再用解压后的文件夹整体替换。

因此，**本地文件夹还原是精确替换**：目标文件夹中旧的、但新文件夹不存在的文件会被移除。覆盖前 UI 会询问是否先把当前文件或文件夹下载到 Mac 作为备份；这与 `.sbbackup` 的合并恢复语义不同。

当前不会自动创建“恢复前安全备份”，也不会恢复钥匙串、App 二进制、iCloud 未下载的占位文件或系统数据。
