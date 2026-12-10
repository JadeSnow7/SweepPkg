# 规格：快照比较

- 状态：已确认（M2 演进中）
- 适用阶段：M0 + M1 + M2（支持 v2 多环境与依赖变更比较，向后兼容 v1 快照）
- 相关：[json-output.md](json-output.md)

## 要解决的问题

Agent 在任务前后各存一份快照，想知道任务装了什么、删了什么、升级了什么。最需要避免的是**误报**：一次扫描失败或扫描范围不同，不能被说成"整批包被删了或新增了"。

M1 引入多环境后，比较粒度从「适配器」细化到「适配器 + 环境」，同时保留对 M0（v1）快照的完整向后兼容。

## 兼容模式判定

`SnapshotStore` 支持加载 `schemaVersion == 1` 和 `2` 的快照：

- **v1 vs v1**：沿用 M0 适配器级比较规则，结果中不输出 `environment` 字段。
- **v2 vs v2**：执行下方「环境级两步比较」。
- **v1 vs v2（或 v2 vs v1）**：按下方「跨版本对齐规则」比较。

## 第一步：判断能否比较（v2 vs v2）

按适配器顺序（`before.scope + after.scope` 去重保序）逐个判断：

1. **适配器级检查**：
   - 仅出现在一边 `scope` 中 → 适配器级 `incomparable: not_in_scope`；
   - 两边都是 `notInstalled` → 无变化；
   - 一边 `notInstalled`，另一边不是 → 适配器级 `incomparable: availability_changed`；
   - 若某一边缺少 `environments` 明细（如历史数据），退回按适配器级 `scan_failed` / `incomplete` / `executable_changed` 检查。
2. **环境级检查**（两边均有 `environments` 时）：
   按 `before.environments + after.environments` 的 `id` 去重保序，对每个环境逐一检查（命中第一条即止，标为带 `environment: <id>` 的 `incomparable`，不影响同一适配器的其他正常环境）：

| 情况 | `reason` | 为什么不比较 |
| --- | --- | --- |
| 环境只出现在其中一边 | `not_in_scope` | 两次扫描包含的环境范围不同（或环境未同时存在），不把整个环境误报为整批新增/移除 |
| 任一边该环境 `status == failed` | `scan_failed` | 失败时包列表为空，比较会误报整批移除 |
| 任一边该环境 `complete == false` | `incomplete` | 结果不全，缺的包不代表被删 |
| 两边该环境 `executablePath` 不同 | `executable_changed` | 同一环境 ID 下调用的可执行文件路径发生变化 |

```mermaid
flowchart TD
  A[取一个适配器] --> B{两边 scope 都包含?}
  B -- 否 --> X1[incomparable: not_in_scope]
  B -- 是 --> C{两边都 notInstalled?}
  C -- 是 --> OK0[无变化]
  C -- 否 --> D{仅一边 notInstalled?}
  D -- 是 --> X2[incomparable: availability_changed]
  D -- 否 --> E[遍历两边 environments 的 id 集合]
  E --> F{该环境两边都有?}
  F -- 否 --> X3[环境 incomparable: not_in_scope]
  F -- 是 --> G{任一边环境 failed?}
  G -- 是 --> X4[环境 incomparable: scan_failed]
  G -- 否 --> H{任一边环境 complete = false?}
  H -- 是 --> X5[环境 incomparable: incomplete]
  H -- 否 --> I{环境 executablePath 相同?}
  I -- 否 --> X6[环境 incomparable: executable_changed]
  I -- 是 --> J[进入第二步：该环境内逐包比较]
```

## 第二步：环境内逐包比较

在同一个可比较环境内，筛选出 `package.environmentId == env.id` 的包，以**包名**为键，值为该包在该环境内所有已安装版本组成的**版本集合**：

| 结果 | 条件 |
| --- | --- |
| `added`（新增） | 包名只在新快照该环境中出现 |
| `removed`（移除） | 包名只在旧快照该环境中出现 |
| `changed`（变化） | 两边都有，但版本集合不同 |
| 不报告 | 两边都有，版本集合相同 |

规则细节：
- 版本按字符串精确比较，不解析语义版本；输出中的版本集合按字符串排序。
- 包名按字符串精确比较，区分大小写。
- `changes` 顺序：适配器顺序 → 环境顺序 → 包名（不区分大小写，同小写时按原样）。
- `installPath`、`scanDurationMs`、`fingerprint` 不单独触发无版本差异的变更事件（若同一环境内同时存在全局与 `--user` 同名包不同版本，两者版本都会进入集合）。

## 第三步：依赖变化比较（M2）

在同一个可比较环境内，对**前后均存在的包**，若两边记录中至少有一条提供了 `dependencies` 字段（不为 `nil`）：
- 将该包前后所有安装版本的 `dependencies` 合并为去重集合 `beforeDeps` 与 `afterDeps`；
- 计算 `added = (afterDeps - beforeDeps).sorted()`、`removed = (beforeDeps - afterDeps).sorted()`；
- 若 `added` 或 `removed` 非空，则在 `DiffDocument.dependencyChanges` 中输出一条 `DependencyChange(provider, environment, name, added, removed)`；
- 若任意一边该包未采集依赖信息（全部记录的 `dependencies == nil`，例如 v1 快照或 `--no-deps` 快照），则跳过该包的依赖比较，绝不把缺失的依赖字段误报成全部依赖被删除或新增；
- 若没有任何依赖变化，JSON 中省略 `dependencyChanges` 字段（保持输出精简）。

## 跨版本对齐规则（v1 vs v2 / v2 vs v1）

当一份快照为 v1、另一份为 v2 时，对同时在两边 `scope` 内的适配器：
1. 先检查 `notInstalled` / `availability_changed` 与 v1 侧的 `scan_failed` / `incomplete`；
2. 将 v1 侧视为单个隐式环境（使用 v1 的 `executablePath`、`packages`）；
3. 在 v2 侧的 `environments` 中查找 `executablePath == v1.executablePath` 的环境：
   - 若**唯一匹配**到一个 v2 环境：
     - 对该环境检查 `scan_failed` / `incomplete` 并逐包比较（产生的 `changes` 附带该 v2 环境的 `environment` ID）；
     - v2 侧其余未匹配的环境各自记为 `incomparable: not_in_scope`（`side` 为 v1 所在那一侧）。
   - 若没有匹配到（或有多个相同 `executablePath` 无法唯一对齐）：
     - 适配器整体记为 `incomparable: executable_changed`（`side: both`）。

## 示例

| 旧快照 | 新快照 | 结果 |
| --- | --- | --- |
| `pip` 下 `venv:A` 无 `numpy`，`venv:B` 有 `numpy 2.0.0` | `venv:A` 装了 `numpy 2.1.0`，`venv:B` 不变 | `added`，`provider: pip`，`environment: venv:A`，`name: numpy`，`after: ["2.1.0"]` |
| `pip` 下 `venv:A`、`venv:B` 均正常 | `venv:A` 正常且新增 `pytest`，`venv:B` 扫描失败 | `changes` 正常报告 `venv:A` 新增 `pytest`；`incomparable` 仅报告 `venv:B` 的 `scan_failed` |
| v1 快照（`/opt/homebrew/bin/python3`） | v2 快照（含 `/opt/homebrew/bin/python3` 和一个新增 `venv:A`） | `/opt/homebrew/bin/python3` 正常逐包比较；`venv:A` 记为 `incomparable: not_in_scope (before)` |
