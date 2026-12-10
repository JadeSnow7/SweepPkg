# SweepPkg 架构

- 状态：已确认（M2 演进中）
- 最后更新：2026-12-10

## 总览

扫描逻辑全部放在扫描库 `SweepPkgCore`。命令行程序 `sweep-pkg` 只负责解析参数和格式化输出。以后的 SwiftUI 图形界面直接复用扫描库。

```mermaid
flowchart TB
  dev["开发者（终端）"] --> cli
  agent["AI Agent / Atomium"] --> cli
  gui["SwiftUI 图形界面（后续）"] -.-> core

  subgraph pkg["SweepPkg Swift 包"]
    cli["sweep-pkg<br/>命令行程序"] --> core["SweepPkgCore<br/>扫描库"]
  end

  core --> brew["brew"]
  core --> npm["npm (多环境)"]
  core --> py["python3 -m pip (多环境)"]
  core --> gem["gem"]
  core --> cargo["cargo"]
  core --> uv["uv tool"]
  core --> files[("快照 JSON 文件")]
```

## 目录结构

```
Package.swift
LICENSE
README.md
Sources/
  SweepPkgCore/            扫描库
    Model/                 Package、PackageScanResult、PackageEnvironment、PackageIdentity
    Identity/              PathNormalizer、PortablePath、SHA256、EcosystemRegistry（M1）
    Discovery/             EnvironmentDiscoverer、Python/Node 环境发现（M1）
    Analysis/              依赖采集与内存依赖图、重复安装、失效路径、跨平台磁盘占用（M2）
    Scanner/               PackageProvider 协议、PackageScanner
    Providers/             Homebrew（Formula + Cask）、npm、pip、gem、cargo、uv_tool
    Support/               ToolLocator、ProcessRunner、StrictJSON
    Snapshot/              快照读写（v2 + v1 兼容）、快照比较
  SweepPkgCLI/             命令行程序，产物名为 sweep-pkg
    Commands/              每个子命令一个文件
    Output/                文本表格、JSON 输出
Tests/
  SweepPkgCoreTests/
    Fixtures/              从真实机器采集的包管理器输出样本
  SweepPkgCLITests/
  Integration/
    smoke.sh               对构建产物的端到端检查
doc/                       本文档目录
```

## 依赖规则

| 模块 | 可以依赖 | 不可以依赖 |
| --- | --- | --- |
| `SweepPkgCore` | Swift 标准库、Foundation | 命令行程序；任何界面框架；苹果专有框架（保证 Linux 能编译） |
| `SweepPkgCLI` | `SweepPkgCore`、`swift-argument-parser`（见 ADR 0003） | — |
| 测试 | 被测模块、XCTest 或 Swift Testing | 真实的包管理器（单元测试用样本，端到端测试才调用真实工具） |

不使用 SwiftSweep 的系统权限框架、数据库和特权辅助进程。

## 一次 `list --json` 的流程

```mermaid
sequenceDiagram
  participant U as 调用方
  participant C as sweep-pkg
  participant S as PackageScanner
  participant P as 各适配器
  participant T as 外部工具

  U->>C: sweep-pkg list --json
  C->>S: scanAll()
  par 并发扫描
    S->>P: scan()
    P->>T: 运行只读命令（如 brew list --formula --versions）
    T-->>P: 标准输出
    P-->>S: PackageScanResult
  end
  S-->>C: 按固定顺序排好的结果
  C-->>U: JSON（结构见 spec/json-output.md）
```

`PackageScanner` 是 actor（Swift 里保证同一时间只有一个任务访问其内部状态的类型），用 TaskGroup（任务组，一次启动多个并发任务并收集结果）同时扫描所有适配器，最后按注册顺序排序，保证每次输出顺序一致。

## 从 SwiftSweep 提取的对照表

基线：SwiftSweep 提交 `ab62275f30aa95fa2f7c2f591382cc61aacb02d4`（v1.7.6）。原路径都在 `Sources/SwiftSweepCore/` 下。

| 原文件 | 新位置 | 处理方式 |
| --- | --- | --- |
| `PackageScanner/PackageProvider.swift` | `Model/`、`Scanner/` | 保留公共接口。`PackageScanResult` 增加 `isComplete`、`executablePath` 两个字段，均有默认值，原调用方式不变 |
| `PackageScanner/PackageScanner.swift` | `Scanner/` | 原样保留：默认适配器列表、`scanAll()`、`scan(providerID:)`、`availableProviderIDs()` |
| `PackageScanner/ToolLocator.swift` | `Support/` | 保留接口，修改行为：先查当前 `PATH`，再查原有固定目录；子进程继承当前环境变量；不再写死 `HOMEBREW_PREFIX=/opt/homebrew`（原写法在 Intel Mac 上是错的） |
| `PrivilegedHelper/ProcessRunner.swift` | `Support/` | 保留超时、输出大小上限、退出原因。去掉可执行文件白名单和签名检查（见 ADR 0003）。增加一个协议，便于测试时替换成假的执行器 |
| `PackageScanner/Providers/HomebrewProvider.swift` 等 4 个文件 | `Providers/` | 只保留扫描部分，去掉卸载、升级、清理、过期检查。修复多版本解析（见 spec/providers.md） |
| `PackageScanner/PackageOperator.swift` | 不提取 | 写操作不在首版范围 |
| `PackageIdentity.swift`、`PathNormalizer.swift`、`EcosystemRegistry.swift` | `Model/`、`Identity/` | M1 提取并跨平台改造：macOS 用系统 `CryptoKit`，Linux 用内置纯 Swift SHA-256（见 ADR 0004）；去掉 `sysctlbyname` 改为复用 `HostInfo`；修复路径替换前缀边界问题；统一 `EcosystemRegistry` 显示名 |
| `DependencyGraphService.swift`、`GraphStore.swift`、`PackageSizeCalculator.swift`、`BrewJsonProvider.swift`、`NpmJsonProvider.swift`、`PipMetadataProvider.swift` | `Analysis/` | M2 评估后不引入 SQLite/`GraphStore`，重写为纯内存按环境隔离的 `DependencyGraph`、轻量 4 生态依赖采集器、重复安装/失效路径检查器与跨平台 `lstat` + inode 去重磁盘统计（见 ADR 0005） |

"保留公共接口"的含义：类型名、协议要求、公开方法签名不变，原 SwiftSweep 里调用这些类型的代码换个 import 就能编译。只读扫描以外的方法（如 `uninstall`）不提取。

提取时在提交信息里注明原文件路径和基线提交，方便以后追溯。
