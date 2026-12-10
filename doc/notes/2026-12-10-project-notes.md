# SweepPkg 项目讨论纪要 · 2026-12-10

SweepPkg 作为 SwiftSweep 重启后的第一个独立项目，优先交付只读命令行工具 `sweep-pkg`。开发者可以用它查清机器上装了哪些包、分别来自什么环境。AI Agent（能调用工具执行任务的程序）可以读取同一份清单，在任务前后比较环境变化。第一步是把已有原型导入独立仓库，在 macOS 上验收。

## 首版范围

| 使用者要回答的问题 | 原型中的命令 |
| --- | --- |
| 能扫描哪些包管理器？ | `sweep-pkg providers` |
| 装了哪些包？哪些来自 npm？ | `sweep-pkg list`、`sweep-pkg list --provider npm` |
| 是否安装了某个包？ | `sweep-pkg search openssl` |
| Agent 如何读取清单？ | `sweep-pkg list --json`，输出 JSON（机器可读的结构化数据） |
| 两次扫描之间发生了什么？ | 分别运行 `sweep-pkg snapshot save before.json` 和 `sweep-pkg snapshot save after.json`，再运行 `sweep-pkg snapshot diff before.json after.json --json` |

快照记录扫描时看到的已安装版本。比较时区分新增（`added`）、移除（`removed`）、版本集合变化（`changed`）和无法比较（`incomparable`）。某个包管理器扫描失败、返回不完整，或两次扫描范围不同，对应结果应标为无法比较。否则，一次扫描失败就可能把整批软件误报为已移除。原型尚不能可靠识别虚拟环境切换，比较前需要确认两次使用了同一环境。

## 从 SwiftSweep 继承什么

沿用 Swift 和 Swift Package Manager（Swift 的构建与包管理工具）。从原项目提取 `PackageScanner` 的并发扫描与稳定排序、`PackageProvider` 的数据模型与适配器协议，以及五个扫描适配器：Homebrew Formula、Homebrew Cask、npm 全局包、pip 和 RubyGems。可执行程序与扫描库分开，后续 SwiftUI 图形界面也能复用扫描库。提取时保留原 SwiftSweep 的公共接口和使用方式。

只读扫描核心依赖 Swift 标准库和 Foundation。查找外部工具时优先使用当前环境的 `PATH`（可执行文件搜索路径），兼顾 Intel Mac、Apple Silicon 和虚拟环境。安装、升级、卸载及清理操作不在首版范围内，扫描也无需引入原应用的系统权限框架或数据库。

## 原型进度与首次验收

当天的原型交付记录以 SwiftSweep 提交 `ab62275f30aa95fa2f7c2f591382cc61aacb02d4` 为提取基线。记录报告 Linux 上使用 Swift 6.2.1 通过了 7 项单元测试、发布模式构建及命令行端到端测试。Homebrew 安装配方仅检查过 Ruby 语法。整理本纪要时，当前项目目录尚无原型源码，以上结果来自原型记录。

1. 导入原型源码、测试和分发示例，核对原项目许可证及复用条件。MIT 是讨论中的候选许可证。
2. 在独立仓库运行 `swift test` 和 `swift build -c release --product sweep-pkg`，再用原型的 `Tests/Integration/smoke.sh` 检查构建出的命令行程序。将可重复的检查接入持续集成。
3. 在真实 Mac 上核对清单、搜索、JSON 和快照比较，覆盖同包多版本、工具缺失及扫描失败。原图形界面的兼容性和 Homebrew 实际安装仍待验证。正式发布安排在验收之后。

## 后续路线建议

讨论提出约六周的安排，具体进度取决于实机验收与扫描质量。

| 阶段 | 建议交付 |
| --- | --- |
| M0 · 第 1 周 | 完成原型导入和首次验收，记录首版范围、构建方式与验收结果。 |
| M1 · 第 2–3 周 | 发现多个运行环境，给每个安装实例建立稳定标识。例如两个 Python 虚拟环境各装一份 NumPy，应能分别查到。新增适配器优先考虑 Cargo 和 uv，其次是 pipx 和 pnpm。 |
| M2 · 第 4 周 | 用快照追踪环境变化，分析重复安装、依赖关系和失效路径。统计磁盘占用时区分共享依赖与独占空间，避免重复计数。 |
| M3 · 第 5 周 | 完善终端输出、管道、补全、错误提示和使用文档。通过验收后再发布 v0.1.0，并通过 Homebrew Tap（自维护的安装配方仓库）分发。 |
| M4 · 第 6 周 | 让 Atomium 在 Agent 任务前后各保存一份快照，生成依赖变更报告。SweepPkg 提供审计数据，任务隔离由 Atomium 负责。 |

技术演进优先保持机器接口稳定：先用文件保存 JSON 快照，为输出结构标注版本，让 Agent 直接调用命令行。SQLite 数据库、交互式终端界面和 MCP（模型上下文协议）服务均属于后续选项。多环境识别、依赖分析和体积统计仍是规划中的能力。

讨论来源：[《仓库拆分决策》](https://chatgpt.com/c/6b1a3fb2-19a8-83ea-8eaa-854d94a5a0f4) · [SwiftSweep 提取基线](https://github.com/JadeSnow7/SwiftSweep/tree/ab62275f30aa95fa2f7c2f591382cc61aacb02d4)
