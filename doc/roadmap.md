# SweepPkg 路标图

- 状态：已确认
- 最后更新：2026-12-11
- 当前阶段：**`v0.3.0`（主动包管理、重复包治理、环境登记与重链接引擎）已完成开发与双平台验收；待提交/发布，下一阶段 M4（Atomium 集成）**

## 一句话目标

用 Swift 做一个只读的包清单工具 `sweep-pkg`：开发者能查清机器上装了什么，AI Agent 能在任务前后各拍一份快照并比较差异。

## 阶段总览

```mermaid
flowchart LR
  M0["M0 · 第 1 周<br/>重新提取 + 首次验收"] --> M1["M1 · 第 2–3 周<br/>多环境 + 稳定实例标识"]
  M1 --> M2["M2 · 第 4 周<br/>依赖 / 重复安装 / 磁盘占用"]
  M2 --> M3["M3 · 第 5 周<br/>体验打磨 + v0.1.0/v0.1.1 发布"]
  M3 --> V020["v0.2.0 · 开发空间深度分析<br/>星图/内存/Worktree/语义磁盘"]
  V020 --> V030["v0.3.0 · 主动包管理与链接引擎<br/>登记簿/重链接/安全闸门/清单复现"]
  V030 --> M4["M4 · Atomium 集成"]
```

| 阶段 | 建议时间 | 目标 | 状态 |
| --- | --- | --- | --- |
| M0 | 第 1 周 | 从 SwiftSweep 提取扫描代码，做出首版 5 个命令，在真实 Mac 上验收 | 已完成（见 [acceptance/m0.md](acceptance/m0.md)） |
| M1 | 第 2–3 周 | 识别多个运行环境，给每个安装实例一个稳定标识；新增 Cargo、uv 适配器 | 已完成（见 [acceptance/m1.md](acceptance/m1.md)） |
| M2 | 第 4 周 | 分析重复安装、依赖关系、失效路径和磁盘占用 | 已完成（见 [acceptance/m2.md](acceptance/m2.md)） |
| M3 | 第 5 周 | 完善终端体验和文档，发布 v0.1.0 / v0.1.1，提供 Homebrew Tap 与官方 Skill | 已完成（见 [acceptance/m3.md](acceptance/m3.md)） |
| v0.2.0 | 第 6 周 | 预埋依赖星图与语义磁盘分块树数据底座；新增内存快照、Git/Worktree、编译产物、包/AI 缓存与一站式可回收体检 | 已完成（见 [acceptance/v0.2.0.md](acceptance/v0.2.0.md)、[ADR 0007](decisions/0007-v020-dev-space-and-ui-foundation.md)） |
| v0.3.0 | 第 7 周 | 读写严格分层：新增环境登记簿、链接诊断与原子重链接、重复包白盒治理、带安全闸门与自动快照审计的 `ops` 写操作、以及跨生态 `manifest` 清单复现 | 已完成（见 [acceptance/v0.3.0.md](acceptance/v0.3.0.md)、[spec/v0.3.0.md](spec/v0.3.0.md)、[ADR 0008](decisions/0008-v030-active-management-and-links.md)） |
| M4 | 第 8 周 | Atomium 在 Agent 任务前后调用快照与空间体检，生成依赖与空间变更报告 | 未开始 |

时间是建议值。每个阶段以"完成标准"全部满足为准，进度取决于实机验收和扫描质量。

## 与纪要相比的变化

2026-12-10 纪要（[notes/2026-12-10-project-notes.md](notes/2026-12-10-project-notes.md)）假设已有一份原型可以导入。核对后发现：

- 纪要中的提取基线 `ab62275` 是 SwiftSweep 自身的 v1.7.6 发布提交，其中没有 `sweep-pkg` 代码，也没有 `Tests/Integration/smoke.sh`，其他分支也没有。
- 因此 M0 从"导入原型"改为"从 SwiftSweep 重新提取并实现"（见 [ADR 0001](decisions/0001-standalone-repo-and-baseline.md)）。
- SwiftSweep 仓库没有许可证文件。SweepPkg 采用 Apache-2.0（见 [ADR 0002](decisions/0002-license.md)）。

---

## M0 · 重新提取与首次验收

**目标**：在本仓库里跑通 `providers`、`list`、`search`、`snapshot save`、`snapshot diff` 五个命令，并在真实 Mac 上验收。

**交付物**

- 可构建的 Swift 包：扫描库 `SweepPkgCore` + 命令行程序 `sweep-pkg`（结构见 [architecture.md](architecture.md)）
- `LICENSE`（Apache-2.0 全文）、根目录 `README.md`（安装与用法）
- 单元测试、`Tests/Integration/smoke.sh` 端到端检查、CI（持续集成，每次提交自动构建和测试）
- `doc/acceptance/m0.md`：实机验收记录（验收时创建）

**任务拆分**

| 编号 | 内容 | 依据 | 建议执行模型 |
| --- | --- | --- | --- |
| M0.1 | 仓库骨架：`Package.swift`、目录、`LICENSE`、`.gitignore`、`README.md` | architecture.md | Sol |
| M0.2 | 提取数据模型、扫描器、`ToolLocator`、`ProcessRunner`，按规格修正查找规则 | architecture.md、spec/providers.md | Astra |
| M0.3 | 提取 5 个适配器的只读部分，修复多版本和 `default:` 解析问题，补解析测试 | spec/providers.md | Astra |
| M0.4 | 快照保存与比较逻辑，补比较规则测试 | spec/snapshot-diff.md、spec/json-output.md | Astra |
| M0.5 | 命令行入口、文本输出、JSON 输出、退出码 | spec/cli.md、spec/json-output.md | Astra |
| M0.6 | `smoke.sh` 与 CI 配置 | spec/cli.md | Sol |
| M0.7 | 真实 Mac 验收并写验收记录 | 下方完成标准 | 人工 + Sol |

**完成标准**

1. `swift build -c release --product sweep-pkg` 和 `swift test` 在本地和 CI 都通过。
2. `smoke.sh` 对构建产物检查 5 个命令的退出码和 JSON 结构。
3. 真实 Mac 上逐项核对：
   - `list` 结果和各包管理器自己列出的结果一致（抽查每个包管理器至少 5 个包）。
   - 同一个包装了多个版本（如 Homebrew 的 `openssl@3` 旧版本未清理），能看到全部版本。
   - 某个包管理器不存在时，显示为未安装，不报错。
   - 人为让某个包管理器扫描失败（如临时改坏 `PATH`），`snapshot diff` 把它标为无法比较，不会报成整批移除。
   - 装一个 npm 全局包前后各存一份快照，`diff` 正确报告新增。
4. 验收结果写入 `doc/acceptance/m0.md`，路标图状态更新。

**风险**

- 没有原型可对照，工作量比纪要估计的大。
- 包管理器输出格式随版本变化。对策：解析测试使用从真实机器采集的输出样本。

---

## M1 · 多环境与稳定实例标识

**目标**：同一个包在不同环境各装一份时，能分别查到。例如两个 Python 虚拟环境各装一份 NumPy，结果是两条记录。

**交付物**

- 环境发现：找出机器上的多个 Python 解释器 / 虚拟环境、多个 Node 版本等，具体范围在 M1 规格中确定。
- 安装实例标识：评估复用 SwiftSweep 的 `PackageIdentity`（包身份）和 `PathNormalizer`（路径规范化）。
- 新适配器：优先 Cargo、uv，其次 pipx、pnpm。
- 若 JSON 结构有不兼容变化，`schemaVersion` 升到 2，`diff` 能读旧版快照。

**完成标准**

- 两个虚拟环境各装一份 NumPy，`list` 显示两条记录，标识不同。
- 同一环境连续扫描两次，所有标识不变。
- 新适配器各自有解析测试和实机核对记录。

**已知问题与决策**：M1 相关技术选型（D5 跨平台 SHA-256、D7 `schemaVersion: 2`、D8 多环境默认范围、D9 `uv_tool` 与范围边界）已确认并记入 [ADR 0004](decisions/0004-m1-tech-decisions.md)。

---

## M2 · 依赖、重复安装与磁盘占用

**目标**：回答"哪些包重复装了""删掉某个包会影响谁""这些包一共占多少空间"。

**交付物**

- 依赖关系：评估复用 SwiftSweep 的 `DependencyGraphService`（依赖图服务），先在内存里计算，不引入数据库。
- 重复安装：同名包在多个环境 / 多个包管理器中出现。
- 失效路径：记录的安装目录已不存在。
- 磁盘占用：评估复用 `PackageSizeCalculator`。区分共享依赖和独占空间，共享部分不重复计数。
- 快照比较报告新增依赖变化。
- 新增命令的名称和参数在 M2 规格中确定。

**完成标准**

- 对一台真实 Mac，磁盘统计的总数与 `du` 结果误差在可解释范围内，并在验收记录中说明误差来源。
- 重复安装和失效路径各有测试用例。

---

## M3 · 体验打磨与 v0.1.0 发布

**目标**：工具可以给别人用。

**交付物**

- 终端输出：表格对齐；输出到管道（非终端）时自动去掉颜色。
- Shell 补全（按 Tab 自动补全命令和参数），支持 zsh、bash、fish。
- 错误提示：告诉用户出了什么错、可以怎么做。
- 使用文档：根目录 `README.md` 和 `sweep-pkg --help`。
- Homebrew Tap（自维护的安装配方仓库）和安装配方。
- 发布 v0.1.0。

**完成标准**

- 全部验收项通过后才打 `v0.1.0` 标签。
- 在一台干净的 Mac 上用 `brew install` 实际装一遍并跑通 5 个命令。

---

## M4 · Atomium 集成

**目标**：Atomium 在 Agent 任务前后各保存一份快照，生成依赖变更报告。

**分工**：SweepPkg 提供快照和比较数据；任务隔离、报告展示由 Atomium 负责。

**交付物**

- `spec/json-output.md` 标记为已确认，作为对 Atomium 的接口约定。
- 一份集成示例：Atomium 调用 `sweep-pkg snapshot save` 和 `sweep-pkg snapshot diff --json` 的方式。
- 如 Atomium 需要新字段，按 JSON 版本规则加字段，不破坏已有字段。

**完成标准**

- Atomium 跑一个会安装依赖的 Agent 任务，报告里能看到正确的新增 / 变化项。

---

## 后续选项（未排期）

以下方向有讨论，但不放进 M0–M4，等 v0.1.0 之后再评估：

- SQLite 数据库保存历史快照
- 交互式终端界面
- MCP（Model Context Protocol，模型上下文协议，让 Agent 以标准方式调用工具）服务
- 复用 `SweepPkgCore` 的 SwiftUI 图形界面
- 安装、升级、卸载、清理等写操作

---

## 技术选型与待确认事项

M0 相关的 5 项决定（D1–D4、D6）已确认并记入 [ADR 0003](decisions/0003-m0-tech-decisions.md)；M1 相关的 4 项决定（D5、D7–D9）已确认并记入 [ADR 0004](decisions/0004-m1-tech-decisions.md)；M2 相关的 4 项决定（D10–D13）已确认并记入 [ADR 0005](decisions/0005-m2-tech-decisions.md)；M3 相关的 4 项决定（D14–D17）已确认并记入 [ADR 0006](decisions/0006-m3-release-and-ux.md)。

| 编号 | 问题 | 结论 / 建议 | 理由 | 代价 | 状态 |
| --- | --- | --- | --- | --- | --- |
| D1 | 命令行参数怎么解析 | 用 swift-argument-parser（苹果官方的命令行参数库，SwiftSweep 已在用） | 自动生成 `--help` 和 Shell 补全（M3 需要），子命令写法清晰 | 命令行程序多一个依赖；扫描库仍只依赖 Foundation | 已确认（ADR 0003） |
| D2 | 最低 Swift 版本和 macOS 版本 | `swift-tools-version: 6.0`，macOS 13 及以上 | Swift 6 的并发检查能提早发现数据竞争；macOS 13 覆盖绝大多数在用机器 | 更老的系统用不了 | 已确认（ADR 0003） |
| D3 | CI 跑哪些平台 | macOS + Linux | 原型记录在 Linux 上测过；Linux 跑得快、免费额度多；Homebrew 也能装在 Linux 上 | 需要保证扫描库不用苹果专有框架 | 已确认（ADR 0003） |
| D4 | 部分包管理器扫描失败时退出码 | 仍返回 0，失败信息写在输出里 | Agent 能拿到其余结果；失败已在 JSON 的 `status` 字段中体现 | 只看退出码的脚本发现不了失败；可在 M3 加 `--strict` 选项 | 已确认（ADR 0003） |
| D5 | M1 指纹计算不用 CryptoKit 怎么做 | macOS 使用系统内置 `CryptoKit`，Linux 回退使用内置纯 Swift SHA-256（不引入 `swift-crypto`） | 保持扫描库零外部依赖，避免 Linux 编译 BoringSSL，双平台输出逐字节一致 | 需维护约 70 行标准 SHA-256 实现并交叉测试 | 已确认（ADR 0004） |
| D6 | 去掉 `ProcessRunner` 的可执行文件白名单 | 去掉，改为"只运行规格里写死的只读子命令" | 白名单是固定路径，会挡住虚拟环境、nvm 等目录里的工具，和"优先使用当前 `PATH`"冲突 | 失去一层防护；用测试检查每个适配器只发出规定的命令来补偿 | 已确认（ADR 0003） |
| D7 | M1 JSON `schemaVersion` 是否升到 2 | 升到 `2`，`snapshot diff` 向后兼容读取 v1 快照 | 引入多环境改变了结构和比较语义，符合版本规则 | 增加 v1 兼容解码与对齐逻辑 | 已确认（ADR 0004） |
| D8 | 多环境发现的默认扫描范围 | 默认扫当前激活环境 + 已知版本管理器固定目录 + 当前目录 `.venv`/`venv`，提供 `--env-path` 和 `--current-env-only` | 开箱可用且不递归全盘，避免隐私弹窗与性能问题 | 其他项目目录的 `.venv` 需通过 `--env-path` 指定 | 已确认（ADR 0004） |
| D9 | 新适配器 ID 与多环境边界 | `cargo` 与 `uv_tool`；M1 多环境先覆盖 Python（`pip`）和 Node（`npm`） | 与现有下划线风格一致、语义清晰、范围聚焦 | Ruby 多环境留待后续扩展 | 已确认（ADR 0004） |
| D10 | M2 新增 CLI 分析命令结构 | 4 个平级子命令：`deps`、`duplicates`、`doctor`、`size` | 少敲一层，贴近 `brew deps`/`brew doctor` 直觉 | 顶层命令增至 9 个 | 已确认（ADR 0005） |
| D11 | M2 JSON 版本与 `snapshot save` 依赖采集 | 保持 `schemaVersion: 2`（仅加可选字段）；`snapshot save` 默认采轻量依赖，提供 `--no-deps` | 零破坏，Agent 直接从 `snapshot diff` 拿依赖变更 | `snapshot save` 略增不到 1 秒 | 已确认（ADR 0005） |
| D12 | M2 磁盘占用口径 | POSIX `lstat`（`st_blocks * 512`）+ `(dev, ino)` 硬链接去重 + 不跟随符号链接 | 与 `du` 同口径，可解释且不重复计数 | 极小文件按文件系统块对齐计费 | 已确认（ADR 0005） |
| D13 | M2 依赖图存储与覆盖边界 | 纯内存计算（不引入 SQLite）；依赖图覆盖 Brew Formula / pip / npm / gem；磁盘占用覆盖全部 7 个生态 | 保持扫描库零外部依赖、跨平台构建极快 | 单次查询按需构建内存图 | 已确认（ADR 0005） |
| D14 | M3 Homebrew 分发方式 | 预编译二进制 GitHub Release（`release.yml`）+ Homebrew Formula 自动装补全 | `brew install` 秒装，无需用户安装 Xcode/Swift | 需维护 Release 工作流 | 已确认（ADR 0006） |
| D15 | M3 Tap 仓库与发布时机 | 复用现有 `JadeSnow7/homebrew-tap`，双平台 CI 与验收通过后打 `v0.1.0` 并实装验收 | 统一管理个人 Tap，避免多仓库碎片化 | — | 已确认（ADR 0006） |
| D16 | M3 是否加入 `--strict` | 加入 `--strict`，失败或不完整扫描时仍输出结果但返回退出码 `1` | 满足严格 CI 流水线需求 | — | 已确认（ADR 0006） |
| D17 | M3 终端着色策略 | TTY 自动语义着色；管道 / `NO_COLOR` / `TERM=dumb` / `--no-color` / `--json` 自动去色 | 终端更易读，脚本与管道零污染 | 列宽计算需剥离 ANSI 控制符 | 已确认（ADR 0006） |
| D18 | 原 SwiftSweep 能力取舍 | 保留并跨平台重构星图模型、语义分块树、Git/Worktree 与编译产物、白盒证据链、单次内存快照；继续舍弃提权/IO 监控/相似图/文件管理器 | 聚焦开发者空间与依赖诊断，保持跨平台零权限简洁优势 | 不覆盖非开发向个人文件管理 | 已确认（ADR 0007） |
| D19 | v0.2.0 命令布局 | 新增 7 个平级只读命令：`graph`、`memory`、`worktrees`、`artifacts`、`caches`、`disk`、`reclaim` | 与现有平级分析命令一致，便于 Agent 按需低流量调用 | 顶层命令增至 16 个 | 已确认（ADR 0007） |
| D20 | v0.2.0 JSON 版本策略 | 保持 `schemaVersion: 2`，新增命令使用独立 `kind`，坚持只读 + `suggestedCommand` | 零破坏兼容 `v0.1.x` 与 Atomium 集成 | 写操作延后独立规划 | 已确认（ADR 0007） |
| D21 | 跨平台单次内存快照 | macOS 用 `host_statistics64` + `sysctlbyname`，Linux 读 `/proc/meminfo`，Top 进程用只读 `ps` | 零外部依赖、单次调用无常驻开销、双平台可测试 | 暂不做持续采样曲线 | 已确认（ADR 0007） |
| D22 | v0.3.0 包写操作命令命名 | 分组子命令 `sweep-pkg ops <install\|upgrade\|uninstall\|autoremove>` | 避免 `sweep-pkg pkg` 叠词，清晰分隔只读与写操作边界，便于未来扩展写操作 | 比平级动词多输入 4 字符 | 已确认（ADR 0008） |
| D23 | 本地配置与自动审计快照路径 | 遵循 XDG：登记簿 `~/.config/sweep-pkg/registry.json`，审计快照 `~/.local/state/sweep-pkg/audit/`（环境变量可覆盖，保留 30 次） | 配置与运行状态分离，不污染 `$HOME`，测试 100% 隔离 | 文件位于两个标准目录 | 已确认（ADR 0008） |
| D24 | 写操作确认与安全闸门规则 | 非交互三道保险：默认 Dry-Run 并醒目提示需手动加 `--apply`；`blocked` 项必须显式 `--force` 放行 | 兼容 AI Agent 自动化不阻塞 stdin，同时防止误删 | 需手动附加 `--apply` 二次运行 | 已确认（ADR 0008） |
| D25 | 已登记环境/工作区融合边界 | 默认自动融入对应只读命令，提供 `--no-registry` 关闭；`--only-env-path` / `--current-env-only` 保持严格隔离；Core 层纯显式传参 | 登记一次全局可见，同时保持 Core 确定性与单测隔离 | 隔离测试需加开关或覆写环境变量 | 已确认（ADR 0008） |
| D26 | `manifest` 导出与复现策略 | 默认仅导出显式安装核心包与便携路径（`--include-all` 导全量）；`sync` 默认只补装缺失项并装最新兼容版（支持 `--upgrade-mismatch` / `--pin-versions`） | 清单精简可跨机移植，避免传递依赖冲突 | 默认不强锁每个小版本号 | 已确认（ADR 0008） |
