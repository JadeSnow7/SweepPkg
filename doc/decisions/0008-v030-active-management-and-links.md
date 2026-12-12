# ADR 0008：v0.3.0 主动包管理、重复包治理、环境登记与重链接引擎

- 状态：已确认
- 日期：2026-12-11
- 相关：[../roadmap.md](../roadmap.md)、[../spec/v0.3.0.md](../spec/v0.3.0.md)、[0007-v020-dev-space-and-ui-foundation.md](0007-v020-dev-space-and-ui-foundation.md)

## 背景

`v0.2.0` 已在 `main` 分支发布并上架 Homebrew Tap，完成了 7 生态只读扫描、多环境实例标识、内存依赖图、开发空间深度分析与单次内存快照闭环。在实际开发与 AI Agent 使用场景中，用户和 Agent 进一步需要以下四类能力：

1. 持久化登记散落在各项目目录中的 `.venv`、自定义 Node 环境与开发工作区根目录，避免每次重复传 `--env-path` / `--root`；
2. 诊断并修复 `$PATH` 阴影覆盖（Shadowing）、Homebrew 未链接公式、悬空符号链接，以及外接硬盘或目录迁移导致的批量断链；
3. 对重复安装的包给出带体积、入度与 `$PATH` 命中证据的白盒去重建议，并提供跨 7 生态、带依赖/运行时供养拦截的受控包变更操作；
4. 导出跨生态可移植清单并在新机器上核对、补齐环境。

为确保既有只读命令的纯洁性与跨平台零外部依赖优势不受破坏，本决策记录 `v0.3.0` 的 5 项核心设计决定（D22–D26）。

## 决定

### D22：受控包写操作的 CLI 命令组织方式
- **决定**：将包变更写操作统一收口到分组子命令 `sweep-pkg ops <install|upgrade|uninstall|autoremove>`，不与既有 16 个顶层只读命令混排；环境登记、链接引擎、清单复现分别对应 `env`、`link`、`manifest` 分组子命令。
- **理由**：
  - 避免 `sweep-pkg pkg` 的叠词冗余，仅 3 个字母（`ops`）且与核心模块 `Operations` 语义一致；
  - 人类开发者和 AI Agent 一眼即可区分只读查询与写操作；
  - 顶层子命令维持克制（20 个），且未来若扩展清理类写操作（如 `ops clean`）也能自然收纳。
- **代价**：执行包变更时比平级动词多输入 4 个字符（`ops `）。

### D23：本地配置文件与自动审计快照的存储路径
- **决定**：遵循 XDG（Linux/Unix 通用的用户目录分层规范，分离配置文件与运行状态数据）：
  - **环境登记簿**：`~/.config/sweep-pkg/registry.json`（优先遵循环境变量 `SWEEP_PKG_REGISTRY_PATH`，其次 `$XDG_CONFIG_HOME/sweep-pkg/registry.json`）；
  - **写操作自动审计目录**：`~/.local/state/sweep-pkg/audit/<timestamp>-<op-id>/`（优先遵循环境变量 `SWEEP_PKG_STATE_DIR`，其次 `$XDG_STATE_HOME/sweep-pkg/audit`），存放 `before.json`、`after.json` 与 `receipt.json`，默认保留最近 30 次自动轮转旧记录。
- **理由**：配置与运行态分离，不污染 `$HOME` 根目录；通过环境变量覆盖路径使单元测试与 CI 达到 100% 隔离。
- **代价**：文件分布在两个标准目录下。

### D24：写操作确认机制与安全闸门放行规则
- **决定**：采用**非交互三道保险**，不在终端阻塞等待 `y/N` 输入：
  1. 所有写操作命令**默认执行 Dry-Run（演练模式，不修改磁盘）**，文本输出末尾必须打印醒目提示，明确告知用户需手动附加 `--apply` 才会真正执行；
  2. 显式传入 `--apply` 时才执行落盘操作；
  3. 命中安全闸门标为 `blocked` 的高危项（同生态有依赖方、跨生态波及已登记/已发现的 `.venv` 或 Node 环境、目标不唯一、重链接新目标不存在），即使传入 `--apply` 也默认拦截，必须显式追加 `--force` 才允许放行（Dry-Run 与拦截输出均明确提示受影响证据与所需参数）。
- **理由**：完全兼容 AI Agent 与自动化脚本（不会因等待标准输入而挂起），同时通过默认演练与显式提示最大程度降低误操作风险。
- **代价**：习惯交互确认的用户需要显式加 `--apply`（及必要时的 `--force`）再次运行。

### D25：已登记环境与工作区自动融入只读命令的边界
- **决定**：
  - 已登记的运行环境（`python`、`node`）默认自动融入 `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size`、`graph`、`reclaim`；
  - 已登记的开发工作区根目录（`workspace`）在用户未显式传 `--root` 时，默认自动融入 `worktrees`、`artifacts`、`reclaim`；
  - 新增 `--no-registry` 开关用于显式忽略登记簿；既有的 `--only-env-path` 与 `--current-env-only` 保持严格隔离语义，自动忽略登记簿；
  - `SweepPkgCore` 的扫描与分析 API 保持纯显式传参，不隐式读取磁盘全局配置，由 CLI 层读取登记簿后显式注入，保证 Core 库和单元测试 100% 确定性。
- **理由**：满足「登记一次，全链路可见」的日常体验，同时保留严格隔离和测试零污染。
- **代价**：需要完全隔离本机配置的 CLI 自动化测试需传 `--no-registry`、`--only-env-path` 或覆写 `SWEEP_PKG_REGISTRY_PATH`。

### D26：`manifest` 导出范围与复现默认策略
- **决定**：
  - `manifest export` 默认仅导出**显式安装的核心包**（Homebrew `installedOnRequest == true`、全部 Cask、Cargo、uv tool、全局 npm、非内置顶层 gem、已登记环境的顶层 pip 包）与**便携路径化**的已登记环境列表；传入 `--include-all` 时导出全量包；
  - `manifest sync` 默认仅补装**缺失项（`missing`）**并按包名安装最新兼容版本，版本不一致项（`version_mismatch`）仅报告不强制覆盖；传入 `--upgrade-mismatch` 时升级不一致项，传入 `--pin-versions` 时在支持版本锁定的生态（pip、npm、cargo、gem）尝试按清单版本安装，对不支持任意旧版本锁定的生态（如 Homebrew）明确提示限制。
- **理由**：跨机迁移清单保持精简、可移植，不把大量被动传递依赖混入导致版本冲突。
- **代价**：默认不保证跨机逐小版本号 100% 一致（精确版本锁定仍由各语言锁文件负责）。

## 考虑过的其他方案

| 编号 | 备选方案 | 为什么不选 |
| --- | --- | --- |
| D22 | `sweep-pkg pkg <verb>` 或平铺顶层 `install`/`uninstall` | `sweep-pkg pkg` 存在叠词冗余；平铺顶层会使顶层命令达到 23 个并模糊只读与写操作边界 |
| D23 | 所有配置与快照统一放进 `~/.sweep-pkg/` | 污染 `$HOME` 根目录，且将可同步配置与运行态大快照混在一起 |
| D24 | `--apply` 在 TTY 下弹 `y/N` 确认并额外提供 `--yes` | 增加交互分支复杂度，AI Agent 在伪终端下容易被提示卡住 |
| D25 | 默认不读取登记簿，需每次手动加 `--use-registry` | 失去「登记一次，全局可见」的便捷性 |
| D26 | `manifest export` 默认全量导出并强锁所有版本号 | 会导出数百个传递依赖，跨平台/跨时间复现极易失败 |

## 影响

- 保持 JSON `schemaVersion: 2` 与 `SweepPkgCore` 零外部依赖、macOS + Linux 双平台编译测试。
- 路标图在 `v0.2.0` 与 M4（Atomium 集成）之间插入 **`v0.3.0`**，分 4 个递增子阶段实施并独立验收。
- 顺手修复 `v0.2.0` 实测发现的 `CacheCatalog.swift` 中 `pip cache purge` 改为 `python3 -m pip cache purge`。
