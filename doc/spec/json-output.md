# 规格：JSON 输出与快照文件

- 状态：已实现
- 适用阶段：M1 + M2（`schemaVersion: 2`，向后兼容读取 `schemaVersion: 1` 快照）；M4 起作为对 Atomium 的接口约定
- 当前 `schemaVersion`：2

这份规格是 Agent 读取 SweepPkg 结果的依据，字段改动需要遵守下面的版本规则。

## 通用约定

- 字段名使用 camelCase（小驼峰，如 `displayName`）。
- 时间使用 ISO 8601 格式的 UTC 时间，如 `2026-12-10T08:00:00Z`。
- 时长使用毫秒整数，字段名以 `Ms` 结尾。
- 可选字段没有值时直接省略，不输出 `null`。
- 数组顺序固定，同样的输入每次得到同样的输出。

## 公共外层

每个 JSON 文档都有以下字段：

```json
{
  "schemaVersion": 2,
  "kind": "list",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" }
}
```

| 字段 | 说明 |
| --- | --- |
| `schemaVersion` | 结构版本号，整数（当前为 `2`） |
| `kind` | 文档类型：`providers`、`list`、`list_summary`、`search`、`snapshot`、`snapshot_saved`、`diff`、`deps`、`duplicates`、`doctor`、`size`（分析类文档详见 [analysis.md](analysis.md)）、`graph`、`memory`、`worktrees`、`artifacts`、`caches`、`disk`、`reclaim`（开发空间与 UI 数据底座文档详见 [v0.2.0.md](v0.2.0.md)）、`env_list`、`env_mutation`、`link_check`、`operation_plan`、`operation_receipt`、`manifest`、`manifest_exported`、`manifest_check`（`v0.3.0` 新增文档详见 [v0.3.0.md](v0.3.0.md)） |
| `generatedAt` | 生成时间 |
| `tool` | 生成它的程序名和版本 |

## `providers`

```json
{
  "schemaVersion": 2,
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
    { "id": "cargo", "displayName": "Cargo (Rust)", "available": true, "executablePath": "/Users/me/.cargo/bin/cargo" },
    { "id": "uv_tool", "displayName": "uv Tools", "available": false }
  ]
}
```

## `list`

```json
{
  "schemaVersion": 2,
  "kind": "list",
  "generatedAt": "2026-12-10T08:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "providers": [
    {
      "id": "pip",
      "displayName": "pip (Python)",
      "status": "ok",
      "complete": true,
      "executablePath": "/opt/homebrew/bin/python3",
      "scanDurationMs": 320,
      "environments": [
        {
          "id": "homebrew:1a2b3c4d",
          "label": "homebrew",
          "kind": "homebrew",
          "executablePath": "/opt/homebrew/bin/python3",
          "rootPath": "/opt/homebrew",
          "status": "ok",
          "complete": true,
          "scanDurationMs": 140
        },
        {
          "id": "venv:9e8f7a6b",
          "label": "venv (projA/.venv)",
          "kind": "venv",
          "executablePath": "/Users/me/projA/.venv/bin/python3",
          "rootPath": "/Users/me/projA/.venv",
          "status": "ok",
          "complete": true,
          "scanDurationMs": 180
        }
      ],
      "packages": [
        {
          "name": "numpy",
          "version": "2.1.0",
          "installPath": "/Users/me/projA/.venv/lib/python3.12/site-packages",
          "environmentId": "venv:9e8f7a6b",
          "fingerprint": "a1b2c3d4e5f60718",
          "instanceId": "pip::::numpy::2.1.0#a1b2c3d4e5f60718"
        }
      ]
    },
    {
      "id": "gem",
      "displayName": "Ruby Gems",
      "status": "notInstalled",
      "complete": true,
      "scanDurationMs": 0,
      "environments": [],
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
| `status` | 是 | `ok`：至少一个环境扫描成功；`notInstalled`：找不到任何工具；`failed`：全部已发现环境均扫描失败 |
| `complete` | 是 | 结果是否完整。全部已发现环境均为 `ok` 且 `complete = true` 时为 `true` |
| `error` | 否 | `status` 为 `failed` 时的错误信息 |
| `warning` | 否 | 非致命问题（如部分环境失败、npm 退出码非 0 但输出完整） |
| `executablePath` | 否 | 主工具路径。找不到工具时省略 |
| `scanDurationMs` | 是 | 扫描总耗时 |
| `environments` | 否（v2 输出，v1 缺失） | 按环境拆分的扫描状态数组；`notInstalled` 时为空数组 |
| `packages` | 是 | 包列表，聚合所有 `status == ok` 环境的包并按固定顺序排序 |

### 环境结果字段（`environments[]`）

| 字段 | 必有 | 说明 |
| --- | --- | --- |
| `id` | 是 | 稳定环境标识，如 `venv:9e8f7a6b`、`homebrew:1a2b3c4d` |
| `label` | 是 | 可读短标签，如 `venv (projA/.venv)`、`nvm v22.11.0` |
| `kind` | 是 | 环境类型：`system`、`homebrew`、`venv`、`pyenv`、`uv`、`conda`、`mise`、`asdf`、`nvm`、`fnm`、`volta`、`custom`、`default` |
| `executablePath` | 是 | 该环境实际调用的工具路径 |
| `rootPath` | 否 | 该环境的根目录绝对路径 |
| `status` | 是 | `ok` 或 `failed` |
| `complete` | 是 | 该环境结果是否完整 |
| `error` | 否 | 该环境失败时的错误信息 |
| `warning` | 否 | 该环境的非致命警告 |
| `scanDurationMs` | 是 | 该环境扫描耗时 |

### 包字段（`packages[]`）

| 字段 | 必有 | 说明 |
| --- | --- | --- |
| `name` | 是 | 包名，保持包管理器给出的原样 |
| `version` | 是 | 版本号字符串，保持原样，不做解析 |
| `installPath` | 否 | 安装目录。适配器能确定时才输出 |
| `environmentId` | 否（v2 输出，v1 缺失） | 所属环境 ID，对应 `environments[].id` |
| `fingerprint` | 否（v2 输出，v1 缺失） | 16 位小写十六进制实例指纹 |
| `instanceId` | 否（v2 输出，v1 缺失） | 全局唯一实例标识（`PackageIdentity.canonicalKey`） |
| `dependencies` | 否（M2 可选） | 该包直接依赖的包名数组（已排序）；未采集或该生态不支持时省略 |

同一个包装了多个版本或装在多个环境时，每个安装实例各占一条记录。

排序规则：`name`（小写）→ `version` → `name`（原样）→ `environmentId` → `installPath` → `instanceId`。

## `search`

与 `list` 相同，另加 `query` 字段；`packages` 只包含包名包含 `query`（不区分大小写）的条目。失败或未安装的适配器与环境记录仍然保留。

## `snapshot`（快照文件）

与 `list` 相同，`kind` 为 `snapshot`，另加两个字段：

| 字段 | 说明 |
| --- | --- |
| `scope` | 本次扫描范围：适配器 id 数组。不带 `--provider` 时为全部 7 个适配器 |
| `host` | 扫描时的机器信息：`os`（如 `macOS`、`Linux`）、`osVersion`、`arch`（如 `arm64`、`x86_64`） |

`host` 不包含主机名和用户名。`installPath`、`executablePath` 和 `rootPath` 中可能含有用户目录，分享快照前需注意。

## `diff`

```json
{
  "schemaVersion": 2,
  "kind": "diff",
  "generatedAt": "2026-12-10T08:05:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "before": { "file": "before.json", "generatedAt": "2026-12-10T08:00:00Z" },
  "after": { "file": "after.json", "generatedAt": "2026-12-10T08:04:00Z" },
  "summary": { "added": 1, "removed": 0, "changed": 1, "incomparable": 1 },
  "changes": [
    {
      "kind": "added",
      "provider": "pip",
      "environment": "venv:9e8f7a6b",
      "name": "numpy",
      "before": [],
      "after": ["2.1.0"]
    }
  ],
  "incomparable": [
    {
      "provider": "pip",
      "environment": "venv:deadbeef",
      "reason": "scan_failed",
      "side": "after",
      "detail": "..."
    }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `before`、`after` | 两份快照的文件路径（按命令行原样）和生成时间 |
| `summary` | 各类结果的数量 |
| `changes[].kind` | `added`、`removed`、`changed` |
| `changes[].environment` | 可选。v2 多环境/按环境比较时输出环境 ID；v1 兼容且无环境 ID 时省略 |
| `changes[].before`、`changes[].after` | 比较前后的版本集合，已排序；不存在时为空数组 |
| `incomparable[].environment` | 可选。问题仅影响某个具体环境时输出该环境 ID |
| `incomparable[].reason` | 无法比较的原因，取值见 [snapshot-diff.md](snapshot-diff.md) |
| `incomparable[].side` | `before`、`after`、`both` |
| `incomparable[].detail` | 可选，补充说明 |
| `dependencyChanges` | 可选（M2 新增）。当两份快照包含依赖信息且存在依赖集合变化时输出数组，每项含 `provider`、`environment`（可选）、`name`、`added`、`removed` |

## 版本变更记录

### v1 → v2（M1）
- `ProviderScanRecord` 新增 `environments` 数组（记录多环境扫描状态与路径）。
- `PackageRecord` 新增 `environmentId`、`fingerprint`、`instanceId` 三个字段。
- `DiffDocument` 的 `changes[]` 与 `incomparable[]` 新增可选 `environment` 字段，比较粒度细化至环境维度。
- `SnapshotStore` 与 `SnapshotDiffer` 向后兼容读取 `schemaVersion: 1` 快照。

### v2 追加可选字段（M2 / v0.1.1，不升版本）
- `PackageRecord` 追加可选 `dependencies` 字段（直接依赖包名列表）。
- `DiffDocument` 追加可选 `dependencyChanges` 字段（记录同环境内已有包的直接依赖新增/移除）。
- 新增 4 类分析文档：`kind` 为 `deps`、`duplicates`、`doctor`、`size`（结构见 [analysis.md](analysis.md)）。
- v0.1.1 新增轻量 Agent 摘要文档：`list --summary --json`（`kind: "list_summary"`）与 `snapshot save --json`（`kind: "snapshot_saved"`）；`DepsMatchRecord` 追加 `directDependentCount`、`transitiveDependentCount`；`SizeDocument` 追加可选 `query`、`sortBy`；v1→v2 `not_in_scope` 补充 `detail` 解释。

### v2 追加可选字段（v0.3.0，不升版本）
- `duplicates` 的 `DuplicateInstance` 追加可选 `ownBytes`、`exclusiveBytes`、`inDegree`、`installedOnRequest`、`pathHit`，`DuplicateGroup` 追加可选 `recommendation` 与文档级可选 `warnings`。
- 新增 `env_list`、`env_mutation`、`link_check`、`operation_plan`、`operation_receipt`、`manifest`、`manifest_exported`、`manifest_check`（详见 [v0.3.0.md](v0.3.0.md)）。

## 版本规则

- **加字段**：`schemaVersion` 不变。读取方必须忽略不认识的字段。
- **改名、删字段、改变字段含义或取值范围**：`schemaVersion` 加 1，并在本文件记录变化。
- `snapshot diff` 读到高于自身支持的 `schemaVersion`（当前 > 2）时，以退出码 1 报错；读到低版本（v1）时，按旧版兼容规则读取。
- 文本输出不承诺格式稳定，脚本和 Agent 应使用 `--json`。

### 清单文件与命令输出

`manifest export <file> --json` 把 `manifest` 写入目标文件，标准输出为 `manifest_exported`，含 `file`、`selectionMode`、`environmentCount`、`packageCount` 和 `warnings`。
文件中的 `environments[]` 按环境类型和路径排序。`packages[]` 按生态、环境路径、包名和版本排序。绑定环境的包带有 `environmentPath`，主目录下的路径使用 `~/`。

`manifest check <file> --json` 返回 `manifest_check`，含环境存在性、逐包状态与嵌套的 `plan`。`summary.missingEnvironments` 统计缺失环境，`summary.missing` 统计可核对环境中缺失的包。
包状态 `items[].status` 可取 `satisfied`、`missing`、`version_mismatch`、`missing_environment`。`items[].version` 是清单要求的版本，`installedVersions` 列出本机匹配环境中已安装的版本。

`manifest sync <file> --json` 默认返回 `operation_plan`，传入 `--apply` 返回 `operation_receipt`。
