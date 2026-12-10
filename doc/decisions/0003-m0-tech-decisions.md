# ADR 0003：M0 阶段技术选型（参数解析、最低版本、CI、退出码与命令执行）

- 状态：已确认
- 日期：2026-12-10

## 背景

开始 M0 编码前，需要确定 5 项影响项目骨架和核心行为的技术选型（原 [roadmap.md](../roadmap.md) 中的 D1、D2、D3、D4、D6）。

## 决定

1. **D1 命令行参数解析**：`SweepPkgCLI` 引入苹果官方的 `swift-argument-parser`；扫描库 `SweepPkgCore` 仍只依赖 Swift 标准库和 Foundation，不引入外部依赖。
2. **D2 最低版本**：`Package.swift` 使用 `swift-tools-version: 6.0`，macOS 平台最低版本为 macOS 13（`.macOS(.v13)`）。
3. **D3 CI 运行平台**：GitHub Actions 同时运行 macOS 与 Linux 构建和测试任务，保证核心库跨平台兼容。
4. **D4 部分扫描失败时的退出码**：当部分包管理器扫描失败但命令本身正常完成时，退出码仍返回 `0`，失败明细写入输出（JSON 的 `status`/`error` 字段或标准错误）；未来在 M3 可按需增加 `--strict` 选项。
5. **D6 外部命令执行限制**：去掉原 SwiftSweep `ProcessRunner` 的固定路径可执行文件白名单（避免拦住虚拟环境、nvm、pyenv 等目录中的工具）；改为各适配器只运行 [providers.md](../spec/providers.md) 规定的只读命令，并通过单元测试校验每个适配器发出的命令与参数。

## 影响

- M0.1 搭建 `Package.swift` 时直接接入 `swift-argument-parser`，并开启 Swift 6 工具链版本与 macOS 13 最低版本要求。
- `SweepPkgCore` 代码不能依赖任何苹果专有框架，以确保 Linux CI 通过。
- 每个适配器都必须具备命令参数校验测试，防止意外执行规格之外的命令。
