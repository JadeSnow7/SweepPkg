# 规格：JSON 输出与快照文件

- 状态：已实现
- 适用阶段：M0；M4 起作为对 Atomium 的接口约定
- 当前 `schemaVersion`：1

这份规格是 Agent 读取 SweepPkg 结果的依据，字段改动需要遵守下面的版本规则。

## 通用约定

- 字段名使用 camelCase（小驼峰，如 `displayName`）。
- 时间使用 ISO 8601 格式的 UTC 时间，如 `2026-12-10T08:00:00Z`。
- 时长使用毫秒整数，字段名以 `Ms` 结尾。
- 可选字段没有值时直接省略，不输出 `null`。
- 数组顺序固定，与文本输出的排序规则相同（见 [cli.md](cli.md)），同样的输入每次得到同样的输出。

## 公共外层

每个 JSON 文档都有以下字段：

```json
{
  "schemaVersion": 1,
  "kind": "list",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" }
}
```

| 字段 | 说明 |
| --- | --- |
| `schemaVersion` | 结构版本号，整数 |
| `kind` | 文档类型：`providers`、`list`、`search`、`snapshot`、`diff` |
| `generatedAt` | 生成时间 |
| `tool` | 生成它的程序名和版本 |

## `providers`

```json
{
  "schemaVersion": 1,
  "kind": "providers",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "providers": [
    {
      "id": "homebrew_formula",
      "displayName": "Homebrew Formulae",
      "available": true,
      "executablePath": "/opt/homebrew/bin/brew"
    },
    { "id": "gem", "displayName": "Ruby Gems", "available": false }
  ]
}
```

## `list`

```json
{
  "schemaVersion": 1,
  "kind": "list",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "providers": [
    {
      "id": "homebrew_formula",
      "displayName": "Homebrew Formulae",
      "status": "ok",
      "complete": true,
      "executablePath": "/opt/homebrew/bin/brew",
      "scanDurationMs": 412,
      "packages": [
        { "name": "openssl@3", "version": "3.3.2", "installPath": "/opt/homebrew/Cellar/openssl@3/3.3.2" },
        { "name": "openssl@3", "version": "3.4.0", "installPath": "/opt/homebrew/Cellar/openssl@3/3.4.0" }
      ]
    },
    {
      "id": "npm",
      "displayName": "npm Global",
      "status": "ok",
      "complete": true,
      "warning": "npm reported warnings: ...",
      "executablePath": "/opt/homebrew/bin/npm",
      "scanDurationMs": 803,
      "packages": [{ "name": "typescript", "version": "5.7.2", "installPath": "/opt/homebrew/lib/node_modules/typescript" }]
    },
    {
      "id": "pip",
      "displayName": "pip (Python)",
      "status": "failed",
      "complete": false,
      "error": "...",
      "executablePath": "/opt/homebrew/bin/python3",
      "scanDurationMs": 120,
      "packages": []
    },
    {
      "id": "gem",
      "displayName": "Ruby Gems",
      "status": "notInstalled",
      "complete": true,
      "scanDurationMs": 0,
      "packages": []
    }
  ]
}
```

### 适配器结果字段

| 字段 | 必有 | 说明 |
| --- | --- | --- |
| `id` | 是 | 适配器 id |
| `displayName` | 是 | 显示名 |
| `status` | 是 | `ok`：扫描成功；`notInstalled`：找不到对应工具；`failed`：找到了工具但扫描失败 |
| `complete` | 是 | 结果是否完整。`status` 为 `failed`，或输出被截断、部分条目无法解析时为 `false`。规则见 [providers.md](providers.md) |
| `error` | 否 | `status` 为 `failed` 时的错误信息 |
| `warning` | 否 | 非致命问题，例如 npm 退出码非 0 但输出完整。不影响 `complete` |
| `executablePath` | 否 | 实际调用的工具路径。找不到工具时省略 |
| `scanDurationMs` | 是 | 扫描耗时 |
| `packages` | 是 | 包列表，失败或未安装时为空数组 |

### 包字段

| 字段 | 必有 | 说明 |
| --- | --- | --- |
| `name` | 是 | 包名，保持包管理器给出的原样 |
| `version` | 是 | 版本号字符串，保持原样，不做解析 |
| `installPath` | 否 | 安装目录。适配器能确定时才输出 |

同一个包装了多个版本时，每个版本一条记录。

## `search`

与 `list` 相同，另加 `query` 字段；`packages` 只包含匹配的包。失败或未安装的适配器仍然列出。

```json
{ "schemaVersion": 1, "kind": "search", "query": "openssl", "...": "其余同 list" }
```

## `snapshot`（快照文件）

与 `list` 相同，`kind` 为 `snapshot`，另加两个字段：

| 字段 | 说明 |
| --- | --- |
| `scope` | 本次扫描范围：适配器 id 数组。不带 `--provider` 时为全部适配器 |
| `host` | 扫描时的机器信息：`os`（如 `macOS`）、`osVersion`、`arch`（如 `arm64`） |

```json
{
  "schemaVersion": 1,
  "kind": "snapshot",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "scope": ["homebrew_formula", "homebrew_cask", "npm", "pip", "gem"],
  "host": { "os": "macOS", "osVersion": "26.7.3", "arch": "arm64" },
  "providers": []
}
```

`host` 不包含主机名和用户名，快照文件可以直接分享。安装路径中可能含有用户目录，分享前需注意。

## `diff`

```json
{
  "schemaVersion": 1,
  "kind": "diff",
  "generatedAt": "2026-12-10T08:05:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "before": { "file": "before.json", "generatedAt": "2026-12-10T08:00:00Z" },
  "after": { "file": "after.json", "generatedAt": "2026-12-10T08:04:00Z" },
  "summary": { "added": 1, "removed": 0, "changed": 1, "incomparable": 1 },
  "changes": [
    { "kind": "added", "provider": "npm", "name": "typescript", "before": [], "after": ["5.7.2"] },
    { "kind": "changed", "provider": "homebrew_formula", "name": "openssl@3", "before": ["3.3.2"], "after": ["3.3.2", "3.4.0"] }
  ],
  "incomparable": [
    { "provider": "pip", "reason": "scan_failed", "side": "after", "detail": "..." }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `before`、`after` | 两份快照的文件路径（按命令行原样）和生成时间 |
| `summary` | 各类结果的数量 |
| `changes[].kind` | `added`、`removed`、`changed` |
| `changes[].before`、`changes[].after` | 比较前后的版本集合，已排序；不存在时为空数组 |
| `incomparable[].reason` | 无法比较的原因，取值见 [snapshot-diff.md](snapshot-diff.md) |
| `incomparable[].side` | 问题出在哪一边：`before`、`after`、`both`；与两边都有关的原因（如工具路径变化）为 `both` |
| `incomparable[].detail` | 可选，补充说明 |

## 版本规则

- **加字段**：`schemaVersion` 不变。读取方必须忽略不认识的字段。
- **改名、删字段、改变字段含义或取值范围**：`schemaVersion` 加 1，并在本文件记录变化。
- `snapshot diff` 读到高于自身支持的 `schemaVersion` 时，以退出码 1 报错；读到低版本时，按旧版规则读取。
- 文本输出不承诺格式稳定，脚本和 Agent 应使用 `--json`。
