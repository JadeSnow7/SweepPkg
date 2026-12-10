# SweepPkg

SweepPkg 是面向开发者和 AI Agent 的只读包管理工具。首版计划扫描 Homebrew、npm、pip 和 RubyGems 的已安装软件包，并支持保存和比较扫描快照。项目提供扫描库 `SweepPkgCore` 和命令行工具 `sweep-pkg`。

## 构建与测试

需要 Swift 6.0 或更新版本。macOS 最低支持 13。

```sh
swift build
swift test
.build/debug/sweep-pkg --version
.build/debug/sweep-pkg --help
```

## 首版命令

当前仓库骨架提供 `--version` 和 `--help`。以下五个命令将在首版中实现。

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg providers` | 查看支持的包管理器及其可用状态 |
| `sweep-pkg list` | 列出已安装的软件包 |
| `sweep-pkg search <关键词>` | 按包名查找软件包 |
| `sweep-pkg snapshot save <文件>` | 将扫描结果保存为快照 |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 比较两份快照 |

参见[项目文档](doc/README.md)和[命令行规格](doc/spec/cli.md)。本项目采用 [Apache-2.0 许可证](LICENSE)。
