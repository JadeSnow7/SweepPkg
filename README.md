# SweepPkg

SweepPkg 是面向开发者和 AI Agent 的只读包管理工具。它支持 7 个扫描适配器，包括 Homebrew Formula、Homebrew Cask、npm、pip、RubyGems、Cargo 和 uv Tools。项目提供扫描库 `SweepPkgCore` 和命令行工具 `sweep-pkg`。

## 构建与测试

需要 Swift 6.0 或更新版本。macOS 最低支持 13。

```sh
swift build -c release --product sweep-pkg
swift test
Tests/Integration/smoke.sh
```

端到端检查需要 `python3`，默认使用 `.build/release/sweep-pkg`。也可以把其他构建产物的路径传给脚本。

## 命令

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg providers` | 查看支持的包管理器及其可用状态 |
| `sweep-pkg list` | 列出已安装的软件包及其环境 |
| `sweep-pkg search <关键词>` | 按包名查找软件包 |
| `sweep-pkg snapshot save <文件>` | 将扫描结果保存为快照 |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 按环境比较两份快照，查看新增、移除和版本变化 |

`list`、`search` 和 `snapshot save` 默认发现多个 Python 和 Node.js 环境。用 `--env-path <路径>` 加入指定的环境目录、项目目录或可执行文件，可重复传入。用 `--current-env-only` 只扫描当前 `PATH` 对应的默认环境。

在仓库根目录构建后，可以直接运行发布版二进制文件。

```sh
sweep_pkg=.build/release/sweep-pkg
"$sweep_pkg" providers
"$sweep_pkg" list --provider pip --env-path ./my-project --json
"$sweep_pkg" list --provider npm --current-env-only
"$sweep_pkg" search openssl
"$sweep_pkg" snapshot save before.json
# 在软件包发生变化后保存第二份快照
"$sweep_pkg" snapshot save after.json
"$sweep_pkg" snapshot diff before.json after.json --json
```

JSON 输出和新快照使用 v2。每个软件包安装实例都有稳定的 `instanceId`，可用于区分不同环境中的同名包。`snapshot diff` 也能读取 v1 快照，并按工具的可执行文件路径与 v2 环境对齐。脚本和 AI Agent 可以用 `--json` 读取结构化结果。使用 `--help` 查看各命令的参数，使用 `--version` 查看版本。

参见[项目文档](doc/README.md)和[命令行规格](doc/spec/cli.md)。本项目采用 [Apache-2.0 许可证](LICENSE)。
