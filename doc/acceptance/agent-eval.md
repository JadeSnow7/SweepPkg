# 多 Agent 零提示盲测报告（M4 前置验收）

- 评测日期：2026-12-11
- 被测版本：`sweep-pkg 0.1.0`（通过 Homebrew 正式安装于 `/opt/homebrew/bin/sweep-pkg`）
- 评测模式：**纯零提示盲测（Zero-Shot Blind Eval）** — 3 个参测 Agent 无历史上下文、严禁读取 SweepPkg 源码与文档，仅靠 `sweep-pkg --help`、子命令帮助与真实命令输出独立完成 5 项任务。
- 隔离保障：每个 Agent 分配独立沙盒 `/tmp/sweep-agent-eval/{antigravity,codex,claude}`（含两个真实 Python 3.12 虚拟环境、失效路径快照 `stale.json` 与历史 v1 快照 `legacy-v1.json`），评测完成后已彻底清理，宿主机零污染。

---

## 一、总览与量化评分

| 指标 | Antigravity（`gemini-4-neon`） | Codex（`gpt-6.2-astra`） | Claude（`claude-sonnet-5-5`） |
| --- | :---: | :---: | :---: |
| **T1 多环境发现与重复检测** | 通过（精确一致） | 通过（精确一致） | 通过（精确一致） |
| **T2 依赖链与删除影响评估** | 通过（精确一致） | 通过（精确一致） | 通过（精确一致） |
| **T3 磁盘占用与共享/独占归因** | 通过（精确一致） | 通过（精确一致） | 通过（精确一致） |
| **T4 生态发现、错误自愈与失效诊断** | 通过（精确一致） | 通过（精确一致） | 通过（精确一致） |
| **T5 快照审计闭环与 v1 兼容 diff** | 通过（精确一致） | 通过（精确一致） | 通过（精确一致） |
| **总任务准确率** | **5 / 5（100%）** | **5 / 5（100%）** | **5 / 5（100%）** |
| **命令总次数** | 25 次（含 10 次 `--help`） | 24 次（含 10 次 `--help`） | ~30 次 |
| **失败 / 重试次数** | **0 次** | 1 次（试探 `--provider brew`，凭建议 1 次修正） | 1 次（试探 `--provider brew`，凭建议 1 次修正） |

**总体结论**：`sweep-pkg v0.1.0` 的命令行发现性、别名错误引导、JSON 契约与多环境快照比较已达到**三大主流 Agent 零提示 100% 准确完成全部任务**的水准。同时，3 个互不通气的 Agent 高度一致地暴露出了 **3 项共性摩擦点**，对下一阶段 M4（Atomium 集成）极具指导意义。

---

## 二、逐项客观核对结果

| 任务 | 客观基线 | 3 Agent 命中情况 |
| --- | --- | --- |
| **T1** | 各自沙盒 `projA/.venv` 与 `projB/.venv` 均装 `numpy 2.5.5`，拥有不同 `environmentId` 与 `instanceId`；`duplicates` 检出 `same_ecosystem` / `cross_environment` | 3/3 全部精确匹配各自沙盒的 `environmentId`、`installPath` 与 `instanceId` |
| **T2** | `openssl@4`（`4.1.1`）：10 直接依赖方 / 12 传递依赖方，`isSafeToRemove = false`；`openssl@3`（`3.5.10`）：0 / 0，`true` | 3/3 数值与安全结论完全一致 |
| **T3** | Top 3：`llvm`（`1,884,332,032`）、`openjdk@17`（`320,671,744`）、`go`（`283,987,968`）；`openjdk@17` 独占 `447,762,432`、共享 `153,882,624`、闭包 `601,645,056` | 3/3 精确到单个字节一致 |
| **T4** | `homebrew_formula` 116 包（含刚通过 Brew 安装的 `sweep-pkg`）、`uv_tool` 0 包；`stale.json` 检出 `abseil`（`missing_install_path`）与 `ada-url`（`broken_symlink`） | 3/3 完全一致；Codex 与 Claude 试探 `--provider brew` 时均被错误提示一次引导到 `homebrew_formula` |
| **T5** | `before.json`（213 包）→ `projA/.venv` 装 `six 1.17.0` → `after.json`（214 包）→ `diff` 精确仅报 `projA` 新增 `six`；`legacy-v1.json` 兼容 diff 退出码 `0`、`changes = []`、`incomparable = 7`（`not_in_scope`，`side = before`） | 3/3 精确命中；仅 Claude 在未读取 `legacy-v1.json` 原文时因 `not_in_scope` 缺少 `detail` 说明而误以为 v1 无 `scope` 字段 |

---

## 三、共性摩擦点日志（Friction Log）

以下 4 项问题由 2–3 个 Agent 在完全隔离的盲测中独立命中：

| 优先级 | 摩擦点 | 命中 Agent | 实测现象与对 M4 的影响 |
| --- | --- | --- | --- |
| **P0** | **`--env-path` 仅能“追加”而不能“限定仅扫指定环境”** | Antigravity、Codex、Claude（**3/3**） | 传入 2 个测试 `.venv` 后仍自动扫描宿主机其余 6 个 Python 环境，`list --json` 膨胀到 77 KB 触发截断，`before/after.json` 混入 209 个无关包。**M4 Atomium 只需审计当前任务虚拟环境时，迫切需要“仅扫显式环境”开关。** |
| **P1** | **缺少单包体积查询与轻量汇总输出** | Antigravity、Codex、Claude（**3/3**） | `size` 不支持 `<包名>` 参数且 `--help` 未明示 `--top` 按 `ownBytes` 排序（导致 Claude 误猜按 `closureBytes` 排序）；`list --json` 无 `packageCount` 摘要，查数量需吐出 38–77 KB 全量 JSON 后用 `python3` 计数。 |
| **P1** | **退出码与 `v1 → v2` 不可比说明对自动化不够透明** | Antigravity、Codex、Claude（**3/3**） | `doctor` 有问题、`snapshot diff` 有 `incomparable` 均返回 `0` 且 `--help` 未提示脚本检查 `summary`；`v1 vs v2` 产生的 `not_in_scope` 缺少 `detail` 解释；`snapshot save` 缺少 `--json` 摘要输出。 |
| **P2** | **JSON 字段命名轻微不一致与文档提示** | Antigravity、Codex（**2/3**） | `list` 包记录用 `environmentId`，分析类命令与 `diff` 用 `environment`（v2 保持稳定暂不改名，应在 Skill/文档注明）；`deps` 的 `transitiveDependents` 包含直接依赖方，值得在 `--help` 说明。 |

---

## 四、反哺 M4 的优先改进建议（建议在 M4 前以 `v0.1.1` 快速收口）

1. **新增 `--only-env-path`（或与 `--env-path` 组合生效的环境隔离选项）**：当 Agent 或 Atomium 只关心指定虚拟环境时，跳过宿主机其他环境自动发现，快照体积与耗时下降 90% 以上。
2. **增强面向 Agent 的紧凑查询能力**：
   - `sweep-pkg size [<包名>]` 支持按包名精准查询单包字节归因，并在 `--help` 明确写出 `--top` 默认按 `ownBytes` 降序；
   - `sweep-pkg snapshot save --json` 输出结构化保存摘要（`file`、`packageCount`、`providerCount`、`environments`）；
   - `v1 vs v2` 比较产生的 `not_in_scope` 补充 `detail`（例如 `"Environment not recorded in schemaVersion 1 snapshot"`）；
   - 在 `doctor --help` 与 `snapshot diff --help` 明确说明退出码语义及自动化应检查的 `summary` 字段。
3. **沉淀官方 `skills/sweep-pkg/SKILL.md`**：将最佳调用范式（7 个适配器 ID、优先 `--only-env-path`、M4 快照审计工作流、`--json` 字段速查）写进轻量 Skill，把 Agent 首次调用时的 10 次 `--help` 探索压缩到 0–1 次。
