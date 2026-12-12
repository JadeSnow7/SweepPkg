# SweepPkg

SweepPkg 是面向开发者和 AI Agent 的包管理与开发空间诊断工具，提供**多环境包盘点与依赖图、单次内存快照、Git Worktree 安全审计、编译产物与包/AI 缓存分析，以及语义磁盘树与一站式可回收空间体检**。

## 安装

通过 Homebrew Tap（第三方软件源）安装预编译版本，支持 macOS arm64 和 Linux x86_64，并自动安装 zsh、bash、fish 补全脚本。

```sh
brew install jadesnow7/tap/sweep-pkg
sweep-pkg --version
```

从源码构建需要 Swift 6.0 或更新版本，macOS 最低支持 13。在仓库根目录运行以下命令，构建产物位于 `.build/release/sweep-pkg`。

```sh
swift build -c release --product sweep-pkg
export PATH="$PWD/.build/release:$PATH"
```

## 快速上手

查看可用的包管理器、列出已安装的包或按包名查找。

```sh
sweep-pkg providers
sweep-pkg list
sweep-pkg search openssl
```

扫描默认发现多个 Python 和 Node.js 环境。可以显式加入项目虚拟环境，也可以只扫描当前 `PATH` 对应的环境。

```sh
sweep-pkg list --provider pip --env-path "$HOME/projects/my-project/.venv" --only-env-path --json
sweep-pkg list --summary --json
sweep-pkg list --provider npm --current-env-only
```

在软件包变更前后各保存一份快照，再比较差异。

```sh
sweep-pkg snapshot save before.json --json
# 软件包变更后运行以下命令
sweep-pkg snapshot save after.json --json
sweep-pkg snapshot diff before.json after.json --json
```

查看依赖与删除影响、重复安装、失效路径和占用最高的软件包。

```sh
sweep-pkg deps openssl@4 --provider homebrew_formula
sweep-pkg duplicates
sweep-pkg doctor --snapshot after.json
sweep-pkg size openjdk@17 --provider homebrew_formula --json
sweep-pkg size --sort own --top 10
```

深度开发空间诊断、依赖图导出与单次内存快照（v0.2.0 新增）：

```sh
sweep-pkg memory --top 10
sweep-pkg graph --provider homebrew_formula --provider pip --no-size --json
sweep-pkg worktrees --root ~/workspace --only-reclaimable
sweep-pkg artifacts --root ~/workspace --stale-days 14
sweep-pkg caches
sweep-pkg disk ~/workspace/my-project --max-depth 2
sweep-pkg reclaim --root ~/workspace --top 20
```

依赖分析支持 Homebrew Formula、pip、npm 和 RubyGems，在同一包管理器的同一环境内解析依赖。删除影响基于已采集的依赖信息。

## v0.3.0 环境登记与清单迁移

在源机器登记 Python 虚拟环境后导出清单。在目标机器准备相应环境，再核对差异并预览补装命令。清单中的 `~/` 按目标用户的主目录展开。

```sh
sweep-pkg env add ~/projects/my-project/.venv
sweep-pkg manifest export packages.json
sweep-pkg manifest check packages.json
sweep-pkg manifest sync packages.json
sweep-pkg manifest sync packages.json --apply
```

默认导出显式安装的包，pip 只包含已登记环境中的顶层包。`--include-all` 导出所选生态的全部扫描结果。`sync` 默认补装缺失项。`--upgrade-mismatch` 追加版本不一致项的升级步骤，`--pin-versions` 让 pip、npm、Cargo 和 RubyGems 按清单版本补装。Homebrew 按名称安装。

`ops`、链接修复和 `manifest sync` 默认演练。查看计划和拦截原因后，用 `--apply` 执行。需要覆盖可执行步骤的拦截时再加 `--force`。缺失环境须先恢复并使其能被本机发现。包操作和清单同步默认保存执行前后快照及回执，可用 `SWEEP_PKG_STATE_DIR` 指定状态目录。登记簿可用 `SWEEP_PKG_REGISTRY_PATH` 指定，`--no-registry` 可忽略登记簿。

## 命令

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg providers` | 查看支持的包管理器及其可用状态 |
| `sweep-pkg list` | 列出已安装的软件包及其环境；支持 `--summary` 仅输出包数量摘要 |
| `sweep-pkg search <关键词>` | 按包名查找软件包 |
| `sweep-pkg snapshot save <文件>` | 保存 v2 JSON 快照（默认含轻量依赖），支持 `--json` 输出保存摘要 |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 比较包、版本和可比较的依赖变化，兼容 v1 与 v2 快照 |
| `sweep-pkg deps [包名]` | 查看直接依赖、传递依赖与删除影响。省略包名或使用 `--leaves` 可列出无人依赖的包 |
| `sweep-pkg duplicates` | 根据依赖方数量、命令搜索路径及磁盘占用给出保留与移除建议。`--no-size` 跳过体积统计 |
| `sweep-pkg env add/list/remove/prune` | 登记、检查和移除 Python、Node 或工作区路径，预览并清理失效登记 |
| `sweep-pkg link check/repair/switch/relink` | 检查命令遮蔽与断链，修复链接、切换 Homebrew 公式或改写迁移后的链接目标 |
| `sweep-pkg ops install/upgrade/uninstall/autoremove` | 预览并执行原生包管理命令，检查受影响的依赖方和运行环境 |
| `sweep-pkg manifest export/check/sync` | 导出便携清单、核对环境与版本、补装缺失包 |
| `sweep-pkg doctor` | 检查失效的安装路径、工具路径和符号链接 |
| `sweep-pkg size [包名]` | 统计包自身、独占与共享依赖空间，支持单包查询与 `--sort`，全局对硬链接去重 |
| `sweep-pkg graph` | 导出依赖星图结构（节点、边、环境星团、跨生态运行时关联，以及 `--diff` 快照变更标注） |
| `sweep-pkg memory` | 单次本机内存快照（压力等级、Swap、构成明细与 Top N 进程） |
| `sweep-pkg worktrees` | 审计 Git 仓库与工作树（覆盖 `--root` 与 T3/Codex/Cursor 目录），按安全等级输出清理依据 |
| `sweep-pkg artifacts` | 按项目特征文件扫描可重建的编译产物与本地依赖（`.build`、`target`、`node_modules`、`out` 等） |
| `sweep-pkg caches` | 扫描包管理器下载缓存与 AI Agent 缓存/历史会话/本地模型足迹 |
| `sweep-pkg disk [路径]` | 生成带 8 大语义分类、安全等级与小项折叠守恒的目录树（为分块磁盘可视化预埋数据） |
| `sweep-pkg reclaim` | 一站式聚合孤儿包、废弃工作树、编译产物与包/AI 缓存，自动去重并输出分级可回收清单 |
| `sweep-pkg completion <Shell>` | 生成 zsh、bash 或 fish 的自动补全脚本 |
| `sweep-pkg --version` | 显示版本 |
| `sweep-pkg --help` 或 `sweep-pkg <命令> --help` | 查看帮助 |

## 常用选项

扫描选项适用于 `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor` 和 `size`。使用 `doctor --snapshot` 时请省略扫描选项。

| 选项 | 作用 |
| --- | --- |
| `--json` | 将 v2 JSON 结果写到标准输出，供脚本和 AI Agent 读取。每个安装实例都有稳定的 `instanceId`。`snapshot save --json` 在写完快照后向标准输出打印保存摘要 |
| `--provider <id>` | 限定扫描的包管理器，可重复使用 |
| `--env-path <路径>` | 加入环境目录、含 `.venv` 或 `venv` 的项目目录或解释器路径，可重复使用 |
| `--only-env-path` | 仅扫描通过 `--env-path` 显式指定的 Python/Node 环境，跳过宿主机其他环境自动发现 |
| `--current-env-only` | 只扫描当前 `PATH` 对应的默认环境 |
| `--summary` | 运行 `list` 时仅输出各适配器与环境的包数量摘要 |
| `--no-color` | 禁用终端颜色。通过管道或重定向输出时也会自动去色 |
| `--strict` | 所选适配器或环境扫描失败或不完整时，照常输出结果并返回退出码 1 |
| `--no-deps` | 保存快照时跳过依赖信息采集 |
| `--leaves` | 运行 `deps` 时列出无人依赖的包 |
| `--snapshot <文件>` | 让 `doctor` 检查快照中记录的路径。发现问题时退出码仍为 0，自动化可读取 JSON 的 `summary.issueCount` |
| `--top <N>` | 让 `size` 仅显示按 `--sort` 排序后占用最高的前 N 个包，汇总覆盖全量扫描结果 |
| `--sort <指标>` | 让 `size` 按 `own`（默认）、`exclusive` 或 `closure` 排序 |

`--provider` 支持 `homebrew_formula`、`homebrew_cask`、`npm`、`pip`、`gem`、`cargo` 和 `uv_tool`。

## AI Agent 技能文件（Skill）

仓库内置了官方 Agent Skill [skills/sweep-pkg/SKILL.md](skills/sweep-pkg/SKILL.md)，包含规范适配器 ID、环境隔离、紧凑 JSON 查询与快照审计闭环，可直接交给 Antigravity、Codex、Claude Code 或 Atomium 使用，省去重复探索 `--help` 的上下文开销。

## 手动配置 Shell 补全

**zsh** — 生成补全文件，然后把最后两行加入 `~/.zshrc`，让 `fpath` 在 `compinit` 执行前包含补全目录。若已有 `compinit`，只需在它前面加入 `fpath` 设置。

```zsh
mkdir -p ~/.zfunc
sweep-pkg completion zsh > ~/.zfunc/_sweep-pkg
fpath=(~/.zfunc $fpath)
autoload -Uz compinit && compinit
```

**bash** — 将下面这行加入 `~/.bashrc`，再启动新的 Bash 会话。

```bash
source <(sweep-pkg completion bash)
```

**fish** — 在 Fish 中将脚本写入补全目录。

```fish
mkdir -p "$__fish_config_dir/completions"
sweep-pkg completion fish > "$__fish_config_dir/completions/sweep-pkg.fish"
```

## 退出码

| 退出码 | 含义 |
| --- | --- |
| `0` | 命令执行完成。默认模式下，局部扫描失败仍返回 0，失败详情会随结果输出 |
| `1` | 运行错误，例如无法读取快照，或 `--strict` 检测到扫描失败或不完整 |
| `2` | 用法错误，例如缺少参数、未知包管理器 ID 或不支持的补全 Shell |

[项目文档](doc/README.md) · [命令行规范](doc/spec/cli.md) · [更新日志](CHANGELOG.md) · [Apache-2.0 许可证](LICENSE)
