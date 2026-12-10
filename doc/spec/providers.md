# 规格：扫描适配器

- 状态：已实现
- 适用阶段：M0（M1 起新增适配器时按本文档的"新增适配器清单"执行）
- 相关：[../architecture.md](../architecture.md)、[json-output.md](json-output.md)

适配器（provider）负责对接一个包管理器：找到工具、运行只读命令、把输出解析成包列表。

## 协议

沿用 SwiftSweep 的 `PackageProvider`，要求不变：

```swift
public protocol PackageProvider: Sendable {
  var id: String { get }           // 唯一 id，写进 JSON，发布后不再修改
  var displayName: String { get }  // 显示名
  var iconName: String { get }     // SF Symbol 图标名，供图形界面使用
  func scan() async -> PackageScanResult  // 不抛错，所有错误都转成结果
}
```

`PackageScanResult` 在原有字段基础上新增两个，均有默认值，不影响原调用方式：

| 字段 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `isComplete` | `Bool` | `true` | 对应 JSON 的 `complete` |
| `executablePath` | `String?` | `nil` | 实际调用的工具路径 |

`Package.id` 仍为 `"{providerID}_{name}"`。同一个包有多个版本时会出现多条 `id` 相同的记录，所以 `id` 不能当唯一键用。M1 引入稳定的实例标识后解决。

## 结果状态怎么定

| 情况 | `status` | `isComplete` |
| --- | --- | --- |
| 找不到工具 | `notInstalled` | `true` |
| 工具启动失败、超时、被信号终止 | `failed` | `false` |
| 退出码非 0，且输出无法解析 | `failed` | `false` |
| 输出整体无法解析（如 JSON 格式错误） | `failed` | `false` |
| 输出超过大小上限被截断 | `ok` | `false` |
| 部分条目无法解析而被跳过 | `ok` | `false`，并在 `warning` 里写明跳过的条目数 |
| 退出码非 0，但输出完整可解析（npm 常见） | `ok` | `true`，并写 `warning` |
| 其他 | `ok` | `true` |

## 首批 5 个适配器

| id | 显示名 | 工具 | 扫描命令 | 安装路径 |
| --- | --- | --- | --- | --- |
| `homebrew_formula` | Homebrew Formulae | `brew` | `brew list --formula --versions` | `<brew --prefix>/Cellar/<名称>/<版本>` |
| `homebrew_cask` | Homebrew Casks | `brew` | `brew list --cask --versions` | `<brew --prefix>/Caskroom/<名称>/<版本>` |
| `npm` | npm Global | `npm` | `npm ls -g --depth=0 --json` | `<npm root -g>/<名称>` |
| `pip` | pip (Python) | `python3` | `python3 -m pip list --format=json` | 不输出 |
| `gem` | Ruby Gems | `gem` | `gem list --local` | `<gem env gemdir>/gems/<名称>-<版本>` |

辅助命令 `brew --prefix`、`npm root -g`、`gem env gemdir` 只用于拼安装路径。辅助命令失败时省略 `installPath`，不影响状态。

适配器只允许运行上表列出的命令。每个适配器都有测试，检查它发出的命令和参数与上表完全一致。

### 解析规则与相对 SwiftSweep 的修正

| 适配器 | 输出格式 | 解析规则 | 相对 SwiftSweep 的修正 |
| --- | --- | --- | --- |
| Homebrew（两个） | 每行 `名称 版本1 版本2 …` | 第一个词是名称，后面每个词各是一个版本，每个版本一条记录 | 原代码只取第一个版本，丢掉了其余版本 |
| npm | JSON，`dependencies` 下每个键是包名，值里有 `version` | 每个键一条记录 | 原代码静默跳过没有 `version` 的条目；改为跳过时标记 `isComplete = false` |
| pip | JSON 数组，每项有 `name`、`version` | 每项一条记录 | 无 |
| gem | 每行 `名称 (版本1, 版本2, default: 版本3)` | 括号内按逗号拆分，去掉 `default: ` 前缀，每个版本一条记录 | 原代码只取第一个版本，且会把 `default: 3.1.1` 整体当成版本号 |

gem 的版本后可能带平台后缀，如 `nokogiri (1.16.0 arm64-darwin)`。M0 只取空格前的版本号，平台信息不记录。

## 查找外部工具（`ToolLocator`）

按以下顺序查找，取第一个可执行文件：

1. 当前进程的 `PATH`，按顺序。这样能找到虚拟环境、nvm、pyenv、rbenv 等目录里的工具。
2. SwiftSweep 原有的固定目录列表（`/opt/homebrew/bin`、`/usr/local/bin`、`/usr/bin` 等）。用于 `PATH` 很短的场景，例如图形界面程序从访达启动时。

找到的路径原样记录到 `executablePath`，不解析符号链接。快照比较用它判断两次是否用的同一个工具。

## 运行外部命令

**环境变量**：继承当前进程的全部环境变量（保留 `VIRTUAL_ENV`、`PYENV_VERSION` 等），再覆盖以下几项：

| 变量 | 值 | 作用 |
| --- | --- | --- |
| `PATH` | 当前 `PATH` + 固定目录列表 | 工具内部再调用其他程序时也能找到 |
| `LANG`、`LC_ALL` | `en_US.UTF-8` | 让输出格式稳定，不随系统语言变化 |
| `HOMEBREW_NO_AUTO_UPDATE` | `1` | 扫描时不触发 Homebrew 自动更新 |
| `HOMEBREW_NO_INSTALL_CLEANUP` | `1` | 同上，防止触发清理 |
| `NO_UPDATE_NOTIFIER` | `1` | npm 不检查自身更新 |
| `PIP_DISABLE_PIP_VERSION_CHECK` | `1` | pip 不检查自身更新 |

不再设置 `HOMEBREW_PREFIX`、`HOMEBREW_CELLAR`、`HOMEBREW_REPOSITORY`。原代码写死为 `/opt/homebrew`，在 Intel Mac（Homebrew 装在 `/usr/local`）上是错的；交给 `brew` 自己判断。

**限制**：

| 项 | 建议值 | 说明 |
| --- | --- | --- |
| 单条命令超时 | 60 秒 | 只读命令通常几秒内完成。原代码为写操作设了 300 秒 |
| 输出大小上限 | 10 MB | 沿用原值，超过时截断并标记不完整 |

**测试替身**：`ProcessRunner` 抽出一个协议，单元测试用假的执行器返回预先准备的输出，不调用真实工具。适配器保留原有的 `init(runner:)` 写法。

## 测试要求

- 每个适配器的解析逻辑用 `Tests/SweepPkgCoreTests/Fixtures/` 下的样本测试。样本从真实机器采集，至少覆盖：正常输出、空输出、多版本、格式错误。
- 每个适配器测试"结果状态怎么定"表中的每一行。
- 每个适配器测试它发出的命令和参数。

## 新增适配器清单

M1 起新增适配器（Cargo、uv、pipx、pnpm 等）时，按以下步骤：

1. 在本文档"首批适配器"表中加一行：id、显示名、工具、扫描命令、安装路径。id 发布后不再修改。
2. 写明解析规则和已知输出格式变化。
3. 采集真实输出样本，放入 `Fixtures/`。
4. 实现适配器并注册到 `PackageScanner` 默认列表末尾（加在末尾，保持已有输出顺序不变）。
5. 补齐上面的测试要求，并在真实机器上核对，结果写进当期验收记录。
