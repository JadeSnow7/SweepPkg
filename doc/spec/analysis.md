# 规格：依赖关系、重复安装、失效路径与磁盘占用分析

- 状态：已实现
- 适用阶段：M2
- 相关：[cli.md](cli.md)、[json-output.md](json-output.md)、[snapshot-diff.md](snapshot-diff.md)、[../decisions/0005-m2-tech-decisions.md](../decisions/0005-m2-tech-decisions.md)

本文档定义 M2 新增的 4 项只读分析能力、底层算法规则与对应 JSON 输出结构（统一使用 `schemaVersion: 2`）。

---

## 一、依赖采集与内存依赖图（`deps`）

### 1. 采集源（覆盖 4 个生态，按环境严格隔离）

所有采集器均只读，且遵循 `CommandRunning` 超时/截断规则，失败时记录到分析警告（`warnings`），不影响其余生态：

| 适配器 | 采集方式 | 依赖提取规则 | 附加信息 |
| --- | --- | --- | --- |
| `homebrew_formula` | 运行 `brew info --json=v2 --installed` | 优先取对应已安装版本的 `runtime_dependencies` 中 `declared_directly == true` 的包名（去掉 tap 前缀取 formula 名）；无 `runtime_dependencies` 时回退 `formula.dependencies`。按 `(name, version)` 匹配已扫描实例 | `installedOnRequest`（`Bool`） |
| `pip` | 直接读取包所在 `site-packages` 下的 `<name>-<version>.dist-info/METADATA`（忽略大小写与 PEP 503 差异匹配 `.dist-info` 目录） | 读取所有 `Requires-Dist:` 行，忽略包含 `extra ==` 或 `extra==` 的可选开发依赖，提取分号/版本符号/方括号之前的依赖包名并做 PEP 503 归一化（小写、`[-_.]+` 合并为 `-`） | — |
| `npm` | 直接读取 `<installPath>/package.json` | 提取 `dependencies` 对象的所有键（保留原名，含 `@scope/name`） | — |
| `gem` | 运行 `gem dependency --local` | 按 `Gem <name>-<version>` 分块，读取缩进依赖行，忽略含 `, development)` 的开发依赖，提取首个空白前的 gem 名称 | — |
| `homebrew_cask`、`cargo`、`uv_tool` | 不采集 | 依赖列表保持空（不支持跨包运行期依赖图） | — |

### 2. 纯内存依赖图（`DependencyGraph`）

- **节点键**：以已安装包的唯一实例（`providerID`, `environmentId`, `name`, `version`, `instanceId`）为节点。
- **连边范围**：仅在**同一个 `(providerID, environmentId)`** 内解析依赖边，绝不跨虚拟环境或跨包管理器误连边。
- **名称匹配规则**：
  - `pip`：按 PEP 503 归一化后的名字匹配同环境已安装包；
  - `homebrew_formula`、`npm`、`gem`：按包名精确匹配（不区分大小写兜底）。
  - 依赖指向未在本环境安装的包时，仍保留在包的 `declaredDependencies` 列表里，并标记为未解析（`unresolved`），不伪造节点。
- **查询操作**：
  - `dependencies(of:)`：直接依赖（`direct`）与传递依赖（`transitive`，BFS 去重，防环）；
  - `dependents(of:)`：直接依赖它的包（`direct`）与传递受影响的全部包（`transitive`，反向 BFS 去重，防环）；
  - `removalImpact(of:)`：`directDependents`、`transitiveDependents`、`totalAffected`、`isSafeToRemove`（`transitiveDependents.isEmpty`）；
  - `leaves()`：入度为 0 的顶层包列表（无人依赖的包）。

### 3. `deps` JSON 输出（`kind: "deps"`）

支持两种形态：
- 指定 `<包名>`（如 `sweep-pkg deps openssl@3 --json`）：返回所有匹配实例（按包名不区分大小写精确匹配，若无精确匹配则不返回并给出空 `matches`）的依赖与删除影响；
- 不带 `<包名>`（如 `sweep-pkg deps --json` 或 `sweep-pkg deps --leaves --json`）：返回图统计摘要与顶层包列表（`leaves`）。

```json
{
  "schemaVersion": 2,
  "kind": "deps",
  "generatedAt": "2026-12-10T10:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "query": "openssl@3",
  "summary": { "totalPackages": 240, "totalEdges": 310, "leafCount": 68 },
  "warnings": [],
  "matches": [
    {
      "provider": "homebrew_formula",
      "environment": "homebrew:1a2b3c4d",
      "environmentLabel": "homebrew",
      "name": "openssl@3",
      "version": "3.4.0",
      "instanceId": "homebrew_formula::::openssl%403::3.4.0#...",
      "installedOnRequest": false,
      "directDependencies": ["ca-certificates"],
      "transitiveDependencies": ["ca-certificates"],
      "unresolvedDependencies": [],
      "directDependents": ["python@3.14", "curl"],
      "directDependentCount": 2,
      "transitiveDependents": ["python@3.14", "curl", "gh"],
      "transitiveDependentCount": 3,
      "isSafeToRemove": false
    }
  ]
}
```

不带 `<包名>` 时省略 `query` 与 `matches`，输出 `leaves` 数组（每项包含 `provider`、`environment`、`environmentLabel`、`name`、`version`、`instanceId`、`installedOnRequest`（可选）、`directDependencies`）。

---

## 二、重复安装分析（`duplicates`）

### 1. 检测规则

- **同生态跨环境重复（`same_ecosystem`）**：在同一个 `provider` 内，同名包（`pip` 按 PEP 503 归一化，其余按小写）出现在 **2 个及以上不同的 `environmentId`** 中（或同一环境出现多个不同版本也归入同生态多实例？为清晰起见：`same_ecosystem` 区分 `cross_environment`（跨不同环境）和 `multi_version`（同环境多版本），两类均报告并在 `reason` 标明）。
- **跨包管理器重复（`cross_ecosystem`）**：同名包（按小写及 `[-_]` 归一化）出现在 **2 个及以上不同的 `provider`** 中（例如 `homebrew_formula` 与 `cargo` 同时安装了 `ripgrep`）。
- 排序：按 `kind`（`same_ecosystem` 优先于 `cross_ecosystem`）→ 归一化名称 → 实例原顺序。

### 2. `duplicates` JSON 输出（`kind: "duplicates"`）

```json
{
  "schemaVersion": 2,
  "kind": "duplicates",
  "generatedAt": "2026-12-10T10:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "summary": { "groupCount": 2, "sameEcosystemGroups": 1, "crossEcosystemGroups": 1, "instanceCount": 4 },
  "groups": [
    {
      "kind": "same_ecosystem",
      "reason": "cross_environment",
      "normalizedName": "numpy",
      "provider": "pip",
      "instances": [
        { "provider": "pip", "environment": "venv:a9c011ae", "environmentLabel": "venv (projA/.venv)", "name": "numpy", "version": "2.5.5", "installPath": "...", "instanceId": "..." },
        { "provider": "pip", "environment": "venv:9674e19a", "environmentLabel": "venv (projB/.venv)", "name": "numpy", "version": "2.5.5", "installPath": "...", "instanceId": "..." }
      ]
    }
  ]
}
```

---

## 三、失效路径检查（`doctor`）

### 1. 检测规则

支持两种输入来源：
- 默认实时扫描当前机器；
- `--snapshot <文件>`：读取已有快照文件（兼容 v1 与 v2）在当前磁盘上逐项校验路径是否仍然有效。

检查以下 4 类问题：

| `issue` | 对象 | 判定条件 |
| --- | --- | --- |
| `broken_symlink` | 包 `installPath` 或环境路径 | `lstat` 显示路径本身是符号链接，但 `stat`（跟随目标）失败（悬空链接） |
| `missing_install_path` | 包 `installPath` | 记录了非空 `installPath`，但 `lstat` 失败（文件或目录已不存在） |
| `missing_executable` | 环境 `executablePath` | `lstat` 失败，或目标不可执行 |
| `missing_root_path` | 环境 `rootPath` | 记录了非空 `rootPath`，但 `lstat` 失败 |

### 2. `doctor` JSON 输出（`kind: "doctor"`）

```json
{
  "schemaVersion": 2,
  "kind": "doctor",
  "generatedAt": "2026-12-10T10:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "source": "live",
  "summary": { "checkedPackages": 240, "checkedEnvironments": 12, "issueCount": 1 },
  "issues": [
    {
      "issue": "missing_install_path",
      "provider": "homebrew_formula",
      "environment": "homebrew:1a2b3c4d",
      "name": "openssl@3",
      "version": "3.3.2",
      "instanceId": "homebrew_formula::::openssl%403::3.3.2#...",
      "path": "/opt/homebrew/Cellar/openssl@3/3.3.2"
    }
  ]
}
```

当传入 `--snapshot <文件>` 时，`source` 为 `"snapshot"`，另附 `snapshotFile` 字段。

---

## 四、磁盘占用统计（`size`）

### 1. 底层口径（对齐 `du`，跨平台 macOS + Linux）

- 使用 POSIX `lstat`（不跟随符号链接，防止循环与外部目录重复计入）。
- 每个文件的大小取**磁盘实际分配字节**：`Int64(st.st_blocks) * 512`。
- 以物理文件键 `FileIdentity(dev: UInt64(st.st_dev), ino: UInt64(st.st_ino))` 去重：硬链接指向的同一物理文件在单包内部与全局总计中均只计一次。
- **各生态统计源**：
  - `homebrew_formula`、`homebrew_cask`、`npm`、`gem`、`uv_tool`：遍历各自的 `installPath` 目录（跳过不存在路径并标记 `sizeUnavailable`）。
  - `pip`：在 `installPath`（`site-packages`）中定位对应的 `.dist-info/RECORD` 文件，解析 CSV 首列相对路径（支持引号转义并过滤越界 `..` 路径仅在环境目录内统计）逐文件计算并去重；若找不到 `RECORD`，尝试回退统计 `<site-packages>/<normalized_or_raw_name>` 目录与 `.dist-info` 目录，并将该包的 `estimated` 置为 `true`。
  - `cargo`：读取 `<environment.rootPath>/.crates2.json` 中的 `installs` 映射，按 `"<name> <version> ("` 前缀匹配对应条目的 `bins` 数组，统计 `<rootPath>/bin/<bin>` 的分配字节；无法匹配时省略大小（`unknownCount += 1`）。

### 2. 共享依赖与独占空间计算

在已构建的内存 `DependencyGraph` 上，对每个同环境内的包 $P$：
- **`ownBytes`**：$P$ 自身文件集合的去重物理字节；
- **`closureBytes`**：$P$ 及其全部传递依赖（已安装节点）的文件集合并集去重字节；
- **独占节点集（exclusive closure）**：在同环境依赖图中，**除去 $P$ 及其仅由 $P$ 可达的节点后，其余所有其他节点（含其他顶层包）都无法到达的节点集合**。
  - 若有其他包依赖 $P$（$P$ 的入度 > 0），则 $P$ 自身被共享，`exclusiveBytes = 0`，`sharedBytes = closureBytes`；
  - 若没有其他包依赖 $P$（$P$ 为顶层包），则 `exclusiveBytes` = 独占节点集的文件去重字节（至少包含 $P$ 自身的 `ownBytes`），`sharedBytes = closureBytes - exclusiveBytes`（即被其他包共同依赖的公共部分）。
- **汇总总计（不重复计数）**：
  - `byProvider[].totalBytes` 与全局 `summary.totalBytes` 均按物理 `(st_dev, st_ino)` 合并去重后计算，确保即使多个包共享依赖或硬链接，总占用也绝不重复累加。

### 3. `size` JSON 输出（`kind: "size"`）

```json
{
  "schemaVersion": 2,
  "kind": "size",
  "generatedAt": "2026-12-10T10:00:00Z",
  "tool": { "name": "sweep-pkg", "version": "0.1.0" },
  "summary": {
    "totalBytes": 1284505600,
    "measuredPackages": 235,
    "unknownPackages": 5
  },
  "warnings": [],
  "byProvider": [
    { "provider": "homebrew_formula", "displayName": "Homebrew Formulae", "packageCount": 115, "totalBytes": 912345600 }
  ],
  "packages": [
    {
      "provider": "homebrew_formula",
      "environment": "homebrew:1a2b3c4d",
      "environmentLabel": "homebrew",
      "name": "python@3.14",
      "version": "3.14.11",
      "instanceId": "homebrew_formula::::python%403.14::3.14.11#...",
      "installPath": "/opt/homebrew/Cellar/python@3.14/3.14.11",
      "ownBytes": 58400768,
      "exclusiveBytes": 58400768,
      "sharedBytes": 24576000,
      "closureBytes": 82976768,
      "estimated": false
    }
  ]
}
```

默认按 `ownBytes` 降序排列（同字节时按 `provider` → `name` → `version` → `instanceId` 固定排序）；支持通过 `--sort own|exclusive|closure` 调整排序指标（对应输出 `sortBy` 字段），支持可选 `<包名>` 参数精准查询单包归因（对应输出 `query` 字段）；传入 `--top <N>` 时只保留前 `N` 条包明细（`summary` 和 `byProvider` 仍反映全量统计）。
