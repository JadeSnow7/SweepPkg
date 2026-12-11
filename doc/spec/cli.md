# 规格：命令行接口

- 状态：已实现
- 适用阶段：M0 + M1 + M2 + M3
- 相关：[json-output.md](json-output.md)、[snapshot-diff.md](snapshot-diff.md)、[providers.md](providers.md)、[analysis.md](analysis.md)、[../decisions/0006-m3-release-and-ux.md](../decisions/0006-m3-release-and-ux.md)

## 命令一览

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg providers` | 列出支持的包管理器，以及本机是否找得到对应工具 |
| `sweep-pkg list` | 列出已安装的包（默认含多环境发现） |
| `sweep-pkg search <关键词>` | 按包名查找 |
| `sweep-pkg snapshot save <文件>` | 扫描并把结果保存为快照文件（v2 JSON，默认采集轻量依赖元数据） |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 比较两份快照（含版本与依赖变化，支持 v1 向后兼容） |
| `sweep-pkg deps [<包名>]` | 查看包的直接/传递依赖与删除影响，或列出顶层包摘要 |
| `sweep-pkg duplicates` | 查找跨环境或跨包管理器重复安装的包 |
| `sweep-pkg doctor` | 检查失效安装路径、悬空符号链接与缺失工具路径（支持 `--snapshot` 离线检查） |
| `sweep-pkg size` | 统计磁盘占用，区分自身、独占与共享依赖空间，全局不重复计数 |
| `sweep-pkg completion <zsh\|bash\|fish>` | 生成对应 Shell 的自动补全脚本 |
| `sweep-pkg --version` | 显示版本号 |
| `sweep-pkg --help`、`sweep-pkg <命令> --help` | 显示帮助 |

## 通用选项

| 选项 | 适用命令 | 说明 |
| --- | --- | --- |
| `--json` | 除 `snapshot save`、`completion` 外全部命令 | 输出 JSON（当前 `schemaVersion: 2`）。`snapshot save` 写入的文件总是 JSON，不需要此选项 |
| `--no-color` | 全部文本输出命令 | 禁用 ANSI 终端颜色（输出到管道、重定向、设置 `NO_COLOR` 或 `TERM=dumb` 时也会自动禁用） |
| `--strict` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 若任一适配器或环境扫描失败（`failed`）或不完整（`complete = false`），在照常输出结果后返回退出码 `1` |
| `--provider <id>` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 只扫描指定包管理器。可重复使用，如 `--provider npm --provider cargo`。可用 id：`homebrew_formula`、`homebrew_cask`、`npm`、`pip`、`gem`、`cargo`、`uv_tool` |
| `--env-path <路径>` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 显式纳入扫描的虚拟环境目录、项目目录（含 `.venv`/`venv`）或解释器可执行文件路径，可重复使用 |
| `--only-env-path` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 仅扫描通过 `--env-path` 显式指定的 Python/Node 环境，跳过宿主机其他环境自动发现（必须与至少一个 `--env-path` 联用，不能与 `--current-env-only` 同时使用） |
| `--current-env-only` | `list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size` | 只扫描当前 `PATH` 激活的默认环境，不执行多环境发现（兼容 M0 单环境模式） |
| `--summary` | `list` | 仅输出各适配器与环境的包数量摘要（不输出完整包明细），便于快速统计与节省上下文 |
| `--json` | 全部命令（除 `completion`） | 输出 JSON（当前 `schemaVersion: 2`）。`snapshot save --json` 在写完快照文件后向标准输出打印结构化保存摘要 |
| `--no-deps` | `snapshot save` | 跳过轻量依赖元数据采集 |
| `--leaves` | `deps` | 列出无人依赖的顶层包（不带 `<包名>` 时的默认行为） |
| `--snapshot <文件>` | `doctor` | 对已有快照文件进行离线失效路径检查（兼容 v1 与 v2 快照）。注意：发现失效路径时退出码仍为 `0`，自动化请检查 JSON 的 `summary.issueCount` |
| `--top <N>` | `size` | 仅显示按 `--sort` 排序后占用最高的前 N 个包（汇总统计仍基于全量扫描） |
| `--sort <own\|exclusive\|closure>` | `size` | 指定包明细排序指标，默认 `own`（`ownBytes` 降序）；可搭配可选 `<包名>` 参数精准查询单个包的字节归因 |

`--provider` 给了不存在的 id 时，按用法错误处理（退出码 2），并列出可用 id。
`--env-path` 给了不存在的路径时，按用法错误处理（退出码 2），给出清晰错误提示。

## 各命令行为

### `providers`

对每个适配器只查找主工具，不执行扫描，所以速度快。

文本输出示例：

```
ID                NAME                AVAILABLE  EXECUTABLE
homebrew_formula  Homebrew Formulae   yes        /opt/homebrew/bin/brew
homebrew_cask     Homebrew Casks      yes        /opt/homebrew/bin/brew
npm               npm Global          yes        /Users/me/.nvm/versions/node/v22.11.0/bin/npm
pip               pip (Python)        yes        /opt/homebrew/bin/python3
gem               Ruby Gems           yes        /usr/bin/gem
cargo             Cargo (Rust)        yes        /Users/me/.cargo/bin/cargo
uv_tool           uv Tools            yes        /opt/homebrew/bin/uv
```

### `list`

扫描后按以下顺序输出：适配器注册顺序 → 包名（不区分大小写）→ 版本 → 环境 → 安装路径。同一个包装了多个版本或装在多个环境时，每个安装实例占一行。

文本输出示例（当有包输出时包含 `ENVIRONMENT` 列以区分不同运行环境）：

```
PROVIDER          ENVIRONMENT         NAME        VERSION
homebrew_formula  homebrew            openssl@3   3.3.2
pip               venv (projA/.venv)  numpy       2.1.0
pip               venv (projB/.venv)  numpy       2.1.0
cargo             cargo               ripgrep     14.1.1
```

扫描失败或未安装的包管理器（以及部分失败的环境）在标准错误输出一行说明，例如：

```
gem: not installed
pip [venv:deadbeef]: scan failed: <错误信息>
```

### `search <关键词>`

在包名中查找关键词，不区分大小写，包含即算匹配。输出格式与 `list` 相同。JSON 输出保留失败和未安装的适配器及环境记录。

### `snapshot save <文件>`

- 扫描并写入 `schemaVersion: 2` 快照文件，结构见 [json-output.md](json-output.md)。
- 文件已存在时覆盖。先写到同目录的临时文件，再改名替换，避免中途出错留下半个文件。
- 成功后在标准错误输出一行摘要，例如 `saved 412 packages from 6 providers to before.json`。标准输出不写内容。

### `snapshot diff <旧快照> <新快照>`

- 规则见 [snapshot-diff.md](snapshot-diff.md)。
- 文本输出按"新增 / 移除 / 变化 / 无法比较"分组。带环境标识时附在适配器后方括号内，例如：

```
+ pip [venv:9e8f7a6b]  numpy      2.1.0
- npm [nvm:3a4b5c6d]   typescript 5.7.2
~ homebrew_formula     openssl@3  3.3.2 -> 3.3.2, 3.4.0
? pip [venv:deadbeef]  scan_failed (after)
```

- 两份快照没有差异时输出 `no changes`。
- 有没有差异都返回 0。

## 输出位置

- **标准输出（stdout）**：只放结果数据。使用 `--json` 时，标准输出只有一个完整的 JSON 文档。
- **标准错误（stderr）**：提示、警告、错误信息。

## 终端着色与错误提示（M3）

- **自动去色**：仅当输出连接到交互式终端（TTY）、环境变量 `NO_COLOR` 未设置（或为空）、`TERM != "dumb"` 且未传 `--no-color` / `--json` 时输出 ANSI 语义着色。输出到管道或文件时自动完全去除颜色控制符。
- **错误引导**：运行时错误与用法错误不仅说明原因，还给出下一步建议（例如拼错 `--provider` 别名时推荐最接近的 ID；读取高版本快照时提示升级 `sweep-pkg`；找不到快照文件时提示先运行 `snapshot save`）。

## 退出码

| 退出码 | 含义 | 例子 |
| --- | --- | --- |
| 0 | 命令执行完成 | 默认模式下包括部分包管理器或部分环境扫描失败的情况 |
| 1 | 运行错误或严格扫描失败 | 快照文件读不了或写不了；文件不是合法 JSON；快照 `schemaVersion` 高于支持版本（> 2）；开启 `--strict` 且存在失败或不完整扫描 |
| 2 | 用法错误 | 未知命令、缺少参数、未知的 `--provider` id、不存在的 `--env-path`、不支持的补全 Shell |
