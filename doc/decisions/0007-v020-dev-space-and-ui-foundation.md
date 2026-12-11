# ADR 0007：v0.2.0 架构演进（开发空间深度分析、内存快照与 UI 数据底座）

- 状态：已确认
- 日期：2026-12-11

## 背景

`v0.1.0` / `v0.1.1` 已完成只读包管理与多环境快照对比闭环，但在真实开发机盘点中发现：已安装包仅占总开发磁盘占用的小部分，真正导致磁盘告急的大头是 AI Agent 缓存与历史数据、废弃 Git Worktree、以及各语言项目的编译产物。同时，回顾原仓库 SwiftSweep 后，项目决定在启动 M4（Atomium 集成）前，先落地 `v0.2.0` 迭代，在 `SweepPkgCore` 中预埋未来 SwiftUI 图形界面（依赖星图 2.0、语义分块磁盘图、白盒决策检查器）所需的统一数据模型，并补齐单次内存状况反馈能力。

## 决定

1. **D18 原 SwiftSweep 能力取舍**：
   - **保留并跨平台重构**：依赖星图数据模型、分块磁盘目录树（升级为带语义分类与安全等级的目录树）、Git 仓库与编译产物扫描（补齐多 Worktree 与 AI 工具工作树审计）、带证据链的清理推荐模型、以及单次内存快照读取。
   - **继续舍弃**：系统提权辅助进程（`PrivilegedHelper`）、实时内核/文件事件监控（`IOAnalyzer`）、相册相似图（`MediaAnalyzer`）、独立文件管理器（`Workspace`）与重型 SQLite 持久化。
   - `SweepPkgCore` 保持零外部依赖、纯只读分析、支持 macOS 与 Linux 双平台编译测试。

2. **D19 `v0.2.0` CLI 命令布局（7 个平级只读命令）**：
   - `graph`：导出依赖星图结构数据（节点、边、环境/生态星团、跨生态运行时供养关联，以及 `--diff` 快照变更标注）。
   - `memory`：单次本机内存状况反馈（总览、内存压力等级、Swap、构成明细与 Top N 占用进程）。
   - `worktrees`：Git 仓库与 Worktree 安全审计（覆盖指定工作区及主流 AI 工具 worktree 目录）。
   - `artifacts`：按项目特征文件识别可重建编译产物与本地依赖。
   - `caches`：声明式规则注册表，识别包管理器下载缓存与 AI Agent 生态足迹。
   - `disk`：输出带语义分类与安全等级的层级目录树，为未来 Treemap / Sunburst 可视化预埋数据。
   - `reclaim`：聚合孤儿包、废弃 Worktree、编译产物与缓存，输出统一分级（`safe` / `caution` / `protected`）与白盒证据链。

3. **D20 JSON 契约版本策略**：
   - 保持 `schemaVersion: 2`，所有新增命令均作为独立的新 `kind`（`graph`、`memory`、`worktrees`、`artifacts`、`caches`、`disk`、`reclaim`）扩展，不破坏既有 `v0.1.x` 命令的字段结构。
   - 所有清理建议坚持「只读诊断 + `suggestedCommand`」分离，不引入破坏性删除写操作。

4. **D21 跨平台内存快照口径**：
   - macOS 使用 `host_statistics64` + `sysctlbyname`（`vm.swapusage`、`kern.memorystatus_vm_pressure_level`），按活动监视器口径区分活跃/联动/压缩/缓存内存；
   - Linux 直接读取 `/proc/meminfo`，零外部依赖；
   - Top N 进程统一通过 `CommandRunning` 调用 POSIX 标准只读 `ps -axo pid=,rss=,comm=`，便于双平台复用与单元测试替身注入。

## 考虑过的其他方案

| 编号 | 备选方案 | 为什么不选 |
| --- | --- | --- |
| D18 | 直接把 SwiftSweep 的 `AnalyzerEngine` 和 `SystemMonitor` 原样拷贝进来 | 原版 `AnalyzerEngine` 跳过 `node_modules`/`.git`/`.cache`，且强依赖 macOS 专有 API 与第三方日志库 |
| D19 | 把新增命令全部收进 `sweep-pkg space <子命令>` 二级菜单 | 已有 9 个分析命令均为平级（ADR 0005 D10），平级短命令更利于 AI Agent 记忆与按需单步调用 |
| D20 | 升级 `schemaVersion` 到 3 | 既有命令结构未发生破坏性变更，保持 `schemaVersion: 2` 可让下游与 Atomium 平滑过渡 |
| D21 | 引入常驻守护进程或实时流式监控内存 | 当前定位为轻量只读 CLI 与按需快照；单次反馈即可满足开发与 Agent 诊断需求，未来 UI 层可按周期定时拉取 |

## 影响

- 路标图在 M3（`v0.1.1`）与 M4（Atomium 集成）之间插入 **`v0.2.0`（开发空间深度分析与 UI 数据底座）**，分 4 个递增子阶段实施。
- `GemProvider` 同步修复 Ruby 内置 `default:` 标准库路径解析，消除 `doctor` 误报。
