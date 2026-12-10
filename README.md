# SweepPkg

SweepPkg 是面向开发者和 AI Agent 的只读包管理工具。它可以扫描 Homebrew 的 Formula 和 Cask，以及 npm、pip 和 RubyGems 已安装的软件包，并保存和比较扫描快照。项目提供扫描库 `SweepPkgCore` 和命令行工具 `sweep-pkg`。

## 构建与测试

需要 Swift 6.0 或更新版本。macOS 最低支持 13。

```sh
swift build -c release --product sweep-pkg
swift test
Tests/Integration/smoke.sh
```

端到端检查需要 `python3`，默认使用 `.build/release/sweep-pkg`。也可以把其他构建产物的路径传给脚本。

## M0 命令

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg providers` | 查看支持的包管理器及其可用状态 |
| `sweep-pkg list` | 列出已安装的软件包 |
| `sweep-pkg search <关键词>` | 按包名查找软件包 |
| `sweep-pkg snapshot save <文件>` | 将扫描结果保存为快照 |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 比较两份快照，查看新增、移除和版本变化 |

在仓库根目录构建后，可以直接运行发布版二进制文件：

```sh
sweep_pkg=.build/release/sweep-pkg
"$sweep_pkg" providers
"$sweep_pkg" list --provider npm --json
"$sweep_pkg" search openssl
"$sweep_pkg" snapshot save before.json
# 在软件包发生变化后保存第二份快照
"$sweep_pkg" snapshot save after.json
"$sweep_pkg" snapshot diff before.json after.json --json
```

脚本和 AI Agent 可以用 `--json` 读取结构化结果。使用 `--help` 查看各命令的参数，使用 `--version` 查看版本。

参见[项目文档](doc/README.md)和[命令行规格](doc/spec/cli.md)。本项目采用 [Apache-2.0 许可证](LICENSE)。
