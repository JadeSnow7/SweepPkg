# ADR 0004：M1 阶段技术选型（跨平台 SHA-256、JSON v2、多环境范围与新适配器 ID）

- 状态：已确认
- 日期：2026-12-10

## 背景

启动 M1（多环境发现 + 稳定实例标识 + Cargo / uv 适配器）前，需要确定 4 项影响扫描库依赖、JSON 契约和扫描范围的重大决定（含原 [roadmap.md](../roadmap.md) 遗留的 D5，以及新增的 D7、D8、D9）。

## 决定

1. **D5 跨平台 SHA-256 指纹实现**：
   - macOS（`#if canImport(CryptoKit)`）直接使用系统内置的 `CryptoKit.SHA256`；
   - Linux（`#else`）使用 `SweepPkgCore` 内置的标准纯 Swift SHA-256（FIPS 180-4，约 70 行，通过 NIST 测试向量校验，并在 macOS 单元测试中与 `CryptoKit.SHA256` 逐字节交叉验证）。
   - `Package.swift` **不引入** `swift-crypto`，`SweepPkgCore` 继续保持零外部包依赖，同时避免 Linux 构建编译 BoringSSL。
2. **D7 JSON `schemaVersion` 升级与兼容**：
   - `schemaVersion` 从 `1` 升至 `2`，在 `ProviderScanRecord`、`PackageRecord`、`DiffDocument` 中增加多环境与稳定实例标识字段。
   - `SnapshotStore` 与 `SnapshotDiffer` 同时支持读取 `schemaVersion == 1` 和 `2`（高于 `2` 仍以退出码 `1` 报错），保证 `v1 vs v1`、`v1 vs v2`、`v2 vs v2` 均安全可比且不误报移除。
3. **D8 多环境发现默认范围与参数**：
   - 默认扫描「当前激活环境（`PATH`、`VIRTUAL_ENV`、`CONDA_PREFIX`）+ 已知版本管理器固定目录（pyenv、uv 托管 Python、conda/mamba/miniforge、mise、asdf、poetry/pipenv/virtualenvwrapper 默认目录、nvm、fnm、volta）+ 当前工作目录下的 `.venv`/`venv`」。
   - 不做全盘递归搜索，避免耗时和 macOS 目录隐私弹窗。
   - 提供 `--env-path <路径>`（可重复，显式指定虚拟环境、含 `.venv`/`venv` 的项目目录或可执行文件）和 `--current-env-only`（只扫当前激活环境）。
4. **D9 新适配器 ID 与本阶段多环境边界**：
   - 新增两个只读适配器：`cargo`（`Cargo (Rust)`）与 `uv_tool`（`uv Tools`，沿用 `homebrew_formula`、`homebrew_cask` 的下划线风格），追加注册在默认适配器列表末尾。
   - M1 多环境发现先覆盖 **Python（`pip`）** 与 **Node（`npm`）**，通过统一的 `EnvironmentDiscoverer` 协议抽象，Ruby（rbenv 等）留待后续按需接入。

## 考虑过的其他方案

| 编号 | 备选方案 | 为什么不选 |
| --- | --- | --- |
| D5 | 在 `Package.swift` 引入 `swift-crypto` | 即使只在 Linux 生效，SwiftPM 也会拉取整个依赖链并在 Linux 编译 BoringSSL，违背核心库轻量化目标 |
| D7 | 维持 `schemaVersion = 1` 仅追加可选字段 | 多环境引入后，单环境时代的顶层 `executablePath` 与逐包比较语义已变化，升版本更符合版本规则 |
| D8 | 默认保持单环境，必须加 `--all-envs` 才发现多环境 | 无法开箱满足 M1“直接看到多个虚拟环境/版本中的包”的目标 |
| D9 | uv 适配器命名 `uv` | `uv` 同时管理独立工具与项目虚拟环境，命名 `uv_tool` 更准确，与归入 `pip` 的项目 venv 界限清晰 |

## 影响

- `SweepPkgCore` 保持零外部依赖，macOS 与 Linux CI 构建速度不受影响。
- `doc/spec/` 下四份规格文档升级为 M1 规格（`schemaVersion: 2`），M0 既有测试和 v1 快照样本需通过向后兼容测试继续保持绿色。
