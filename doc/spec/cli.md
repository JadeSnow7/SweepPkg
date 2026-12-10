# 规格：命令行接口

- 状态：已确认
- 适用阶段：M0
- 相关：[json-output.md](json-output.md)、[snapshot-diff.md](snapshot-diff.md)

## 命令一览

| 命令 | 作用 |
| --- | --- |
| `sweep-pkg providers` | 列出支持的包管理器，以及本机是否找得到对应工具 |
| `sweep-pkg list` | 列出已安装的包 |
| `sweep-pkg search <关键词>` | 按包名查找 |
| `sweep-pkg snapshot save <文件>` | 扫描并把结果保存为快照文件 |
| `sweep-pkg snapshot diff <旧快照> <新快照>` | 比较两份快照 |
| `sweep-pkg --version` | 显示版本号 |
| `sweep-pkg --help`、`sweep-pkg <命令> --help` | 显示帮助 |

## 通用选项

| 选项 | 适用命令 | 说明 |
| --- | --- | --- |
| `--json` | `providers`、`list`、`search`、`snapshot diff` | 输出 JSON。`snapshot save` 写入的文件总是 JSON，不需要此选项 |
| `--provider <id>` | `list`、`search`、`snapshot save` | 只扫描指定包管理器。可重复使用，如 `--provider npm --provider pip`。可用的 id 见 [providers.md](providers.md) |

`--provider` 给了不存在的 id 时，按用法错误处理（退出码 2），并列出可用 id。

## 各命令行为

### `providers`

对每个适配器只查找工具，不执行扫描，所以速度快。

文本输出示例：

```
ID                NAME                AVAILABLE  EXECUTABLE
homebrew_formula  Homebrew Formulae   yes        /opt/homebrew/bin/brew
homebrew_cask     Homebrew Casks      yes        /opt/homebrew/bin/brew
npm               npm Global          yes        /Users/me/.nvm/versions/node/v22.11.0/bin/npm
pip               pip (Python)        yes        /opt/homebrew/bin/python3
gem               Ruby Gems           no         -
```

### `list`

扫描后按以下顺序输出：适配器注册顺序 → 包名（不区分大小写）→ 版本（按字符串）。同一个包装了多个版本时，每个版本占一行。

文本输出示例：

```
PROVIDER          NAME        VERSION
homebrew_formula  openssl@3   3.3.2
homebrew_formula  openssl@3   3.4.0
npm               typescript  5.7.2
```

扫描失败或未安装的包管理器不出现在表格里，在标准错误输出一行说明，例如：

```
gem: not installed
pip: scan failed: <错误信息>
```

### `search <关键词>`

在包名中查找关键词，不区分大小写，包含即算匹配。输出格式与 `list` 相同。JSON 输出会保留扫描失败的包管理器，让调用方知道结果可能不全。

### `snapshot save <文件>`

- 扫描并写入快照文件，结构见 [json-output.md](json-output.md)。
- 文件已存在时覆盖。先写到同目录的临时文件，再改名替换，避免中途出错留下半个文件。
- 成功后在标准错误输出一行摘要，例如 `saved 412 packages from 4 providers to before.json`。标准输出不写内容。

### `snapshot diff <旧快照> <新快照>`

- 规则见 [snapshot-diff.md](snapshot-diff.md)。
- 文本输出按"新增 / 移除 / 变化 / 无法比较"分组，例如：

```
+ npm               typescript  5.7.2
- pip               requests    2.32.3
~ homebrew_formula  openssl@3   3.3.2 -> 3.3.2, 3.4.0
? gem               scan_failed (after)
```

- 两份快照没有差异时输出 `no changes`。
- 有没有差异都返回 0。是否有变化看输出内容。

## 输出位置

- **标准输出（stdout）**：只放结果数据。使用 `--json` 时，标准输出只有一个完整的 JSON 文档，可以直接交给 `jq` 等工具处理。
- **标准错误（stderr）**：提示、警告、错误信息。

## 退出码

| 退出码 | 含义 | 例子 |
| --- | --- | --- |
| 0 | 命令执行完成 | 包括部分包管理器扫描失败的情况（见 ADR 0003）；失败情况写在输出里 |
| 1 | 运行错误 | 快照文件读不了或写不了；文件不是合法 JSON；快照的 `schemaVersion` 高于本程序支持的版本 |
| 2 | 用法错误 | 未知命令、缺少参数、未知的 `--provider` id |
