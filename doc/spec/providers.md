# 规格：扫描适配器与多环境发现

- 状态：已实现
- 适用阶段：M0 + M1
- 相关：[../architecture.md](../architecture.md)、[json-output.md](json-output.md)、[../decisions/0004-m1-tech-decisions.md](../decisions/0004-m1-tech-decisions.md)

适配器（provider）负责对接一个包管理器：发现运行环境、运行只读命令、把输出解析成带稳定实例标识的包列表。

## 协议

沿用 SwiftSweep 的 `PackageProvider`，并支持接收扫描选项：

```swift
public struct ScanOptions: Sendable, Equatable {
  public let includeMultipleEnvironments: Bool
  public let extraEnvironmentPaths: [String]
  public let workingDirectory: String
}

public protocol PackageProvider: Sendable {
  var id: String { get }           // 唯一 id，写进 JSON，发布后不再修改
  var displayName: String { get }  // 显示名
  var iconName: String { get }     // SF Symbol 图标名，供图形界面使用
  var executablePath: String? { get }
  func scan() async -> PackageScanResult
  func scan(options: ScanOptions) async -> PackageScanResult
}
```

默认扩展让 `scan(options:)` 默认调用 `scan()`，保持原有适配器调用方式兼容。

### `PackageScanResult` 与 `EnvironmentScanResult`

`PackageScanResult` 保留原有全部字段与默认值，M1 新增 `environments: [EnvironmentScanResult]`（默认空数组，用于多环境/单环境详细结果）：

| 字段 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `isComplete` | `Bool` | `true` | 对应 JSON 的 `complete` |
| `executablePath` | `String?` | `nil` | 主工具路径（多环境时优先取当前激活环境，否则取第一个环境） |
| `environments` | `[EnvironmentScanResult]` | `[]` | 按环境拆分后的扫描明细（未安装时为空数组） |

`Package` 保留 `id = "\(providerID)_\(name)"` 以兼容原 SwiftSweep 调用，M1 新增可选元数据字段（均有默认值 `nil`）：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `environmentId` | `String?` | 所属环境稳定 ID，如 `venv:9e8f7a6b` |
| `environmentLabel` | `String?` | 所属环境可读标签，如 `venv (.venv)` |
| `fingerprint` | `String?` | 16 位小写十六进制实例指纹 |
| `instanceId` | `String?` | 规范键（`PackageIdentity.canonicalKey`），同包多版本或多环境唯一 |

## 稳定实例标识（`PackageIdentity` 与 `PathNormalizer`）

1. **路径规范化（`PathNormalizer`）**：
   - 先对绝对路径执行标准规范化（移除多余 `/`、末尾 `/` 及 `.`/`..`）。
   - 按前缀长度从长到短匹配，且**必须满足路径边界**（路径等于前缀，或以 `前缀 + "/"` 开头，防止 `/Users/me` 误替换 `/Users/me2`）。
   - 标准替换变量：`$HOMEBREW_PREFIX`（已知 Homebrew 前缀时）、`$HOME`（用户主目录）。
2. **跨平台 SHA-256**：
   - macOS（`#if canImport(CryptoKit)`）：调用系统内置 `CryptoKit.SHA256`；
   - Linux（`#else`）：调用 `SweepPkgCore` 内置纯 Swift SHA-256（FIPS 180-4）。
   - 不引入 `swift-crypto`，双平台输出逐字节一致。
3. **实例指纹与规范键**：
   - 指纹输入：`"\(normalizedPath)|\(arch)"`，其中 `arch` 来自 `HostInfo.current().arch`（如 `arm64`、`x86_64`）。
   - `normalizedPath` 优先取包的规范化 `installPath`；当包没有 `installPath`（如 `cargo` 或缺少 `location` 的旧 pip 输出）时，回退取所属环境的规范化 `rootPath`（若仍无则取 `executablePath`）。
   - `fingerprint`：SHA-256 摘要前 8 字节，编码为 16 位小写十六进制字符串。
   - `environmentId`：`"\(kind.rawValue):\(fp8)"`，其中 `fp8` 为环境规范化 `rootPath` 与 `arch` 算出的 SHA-256 前 4 字节（8 位小写十六进制）。
   - `PackageIdentity.logicalKey`：`"\(ecosystemId)::\(escape(scope))::\(escape(name))::\(version.normalized)"`（npm 作用域包如 `@anthropic-ai/claude-code` 的 `scope = "@anthropic-ai"`、`name = "claude-code"`，但 `Package.name` 仍保持原样 `"@anthropic-ai/claude-code"`）。
   - `PackageIdentity.canonicalKey`（即 `instanceId`）：`"\(logicalKey)#\(fingerprint)"`。

## 结果状态怎么定

单环境及每个 `EnvironmentScanResult` 按以下规则判定：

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

当一个适配器扫描了多个环境时，顶层 `PackageScanResult` 聚合规则：
- 未发现任何环境：`status = .notInstalled`，`isComplete = true`，`environments = []`；
- 至少一个环境 `status == .ok`：顶层 `status = .ok`，`packages` 为所有 `ok` 环境包的合并排序结果；仅当**全部**环境均为 `status == .ok && isComplete` 时顶层 `isComplete = true`，否则 `isComplete = false` 并在顶层 `warning` 说明异常环境数量；
- 全部环境均 `failed`：顶层 `status = .failed(...)`，`isComplete = false`。

## 适配器清单（M0 + M1，共 7 个）

按 `PackageScanner` 默认注册顺序排列（新适配器固定追加在末尾）：

| id | 显示名 | 工具 | 扫描命令 | 安装路径 | 多环境发现 |
| --- | --- | --- | --- | --- | --- |
| `homebrew_formula` | Homebrew Formulae | `brew` | `brew list --formula --versions` | `<brew --prefix>/Cellar/<名称>/<版本>` | 单环境 |
| `homebrew_cask` | Homebrew Casks | `brew` | `brew list --cask --versions` | `<brew --prefix>/Caskroom/<名称>/<版本>` | 单环境 |
| `npm` | npm Global | `npm` | `npm ls -g --depth=0 --json` | `<npm root -g>/<名称>` | 支持（M1） |
| `pip` | pip (Python) | `python3` | `python3 -m pip list --format=json --verbose` | `location` 字段（`site-packages` 目录） | 支持（M1） |
| `gem` | Ruby Gems | `gem` | `gem list --local` | `<gem env gemdir>/gems/<名称>-<版本>` | 单环境 |
| `cargo` | Cargo (Rust) | `cargo` | `cargo install --list` | 不输出（环境根路径取 `CARGO_HOME` 或 `~/.cargo`） | 单环境 |
| `uv_tool` | uv Tools | `uv` | `uv tool list --show-paths --color never` | 输出括号内的工具环境路径（缺省时用 `<uv tool dir>/<名称>`） | 单环境 |

辅助命令 `brew --prefix`、`npm root -g`、`gem env gemdir`、`uv tool dir` 只用于拼安装路径或环境根路径。辅助命令失败时省略对应路径，不影响扫描状态。

适配器只允许运行上表列出的命令。每个适配器都有测试，检查它发出的命令和参数与上表完全一致。

### 解析规则

| 适配器 | 输出格式 | 解析规则 |
| --- | --- | --- |
| Homebrew（两个） | 每行 `名称 版本1 版本2 …` | 第一个词是名称，后面每个词各是一个版本，每个版本一条记录 |
| npm | JSON，`dependencies` 下每个键是包名，值里有 `version` | 每个键一条记录；跳过无 `version` 的条目时标 `isComplete = false` |
| pip | JSON 数组，每项有 `name`、`version`，可选 `location` | 每项一条记录；`location` 为以 `/` 开头的非空字符串时写入 `installPath`；缺失 `location` 时省略，不报错 |
| gem | 每行 `名称 (版本1, 版本2, default: 版本3)` | 括号内按逗号拆分，去掉 `default: ` 前缀，取空格前的版本号，每个版本一条记录 |
| cargo | 顶格行 `名称 v版本:` 或 `名称 v版本 (来源):`，缩进行为二进制名 | 跳过缩进行；解析顶格行并去掉版本前导 `v` 与括号来源；无法解析的顶格行记 `skipped` 并标 `isComplete = false`；空输出（退出码 0）为 0 个包 |
| uv_tool | 顶格行 `名称 v版本 (路径)`（或无括号路径），`- ` 开头行为可执行文件；空安装时 stdout 为空、stderr 为 `No tools installed` | 跳过 `- ` 行；解析顶格行并去掉版本前导 `v`，提取括号内以 `/` 开头的路径作 `installPath`；stdout 为空且退出码 0 为 0 个包；无法解析的顶格行记 `skipped` 并标 `isComplete = false` |

## 多环境发现规则（M1：`EnvironmentDiscoverer`）

当 `ScanOptions.includeMultipleEnvironments == false`（对应 `--current-env-only`）时，仅查找当前激活的单个工具（兼容 M0 行为）。

当 `includeMultipleEnvironments == true`（默认）时：

### Python（`pip`）发现源与去重

按优先级收集候选环境（不递归全盘，仅扫描直接子目录）：
1. **当前激活环境**：`VIRTUAL_ENV`、`CONDA_PREFIX`、当前 `PATH` 中的 `python3`；
2. **显式指定路径**：`ScanOptions.extraEnvironmentPaths`（支持直接传 venv 目录、传包含 `.venv`/`venv` 的项目目录、或传 `python3` 可执行文件路径）；
3. **当前工作目录**：`<workingDirectory>/.venv`、`<workingDirectory>/venv`；
4. **已知固定目录**：
   - `ToolLocator` 固定目录中的 `python3` 及 `python3.<minor>`；
   - pyenv：`${PYENV_ROOT:-$HOME/.pyenv}/versions/*/bin/python3`；
   - uv 托管 Python：`${UV_PYTHON_INSTALL_DIR:-$HOME/.local/share/uv/python}/*/bin/python3`；
   - conda / mamba / miniforge：`~/miniconda3`、`~/anaconda3`、`~/miniforge3`、`~/mambaforge`、`/opt/homebrew/Caskroom/miniconda/base` 的 `bin/python3` 与 `envs/*/bin/python3`；
   - mise / asdf：`~/.local/share/mise/installs/python/*/bin/python3`、`~/.asdf/installs/python/*/bin/python3`；
   - 集中虚拟环境：`~/.local/share/virtualenvs/*/bin/python3`、`~/.virtualenvs/*/bin/python3`、`~/Library/Caches/pypoetry/virtualenvs/*/bin/python3`（Linux：`~/.cache/pypoetry/virtualenvs/*/bin/python3`）。

**去重规则（关键）**：
- 若 `<python所在目录>/../pyvenv.cfg` 存在，判定为虚拟环境（`kind = .venv`）：以 `<python所在目录>/..` 的 `realpath` 作为环境根路径和去重键，**不**顺着 `bin/python3` 符号链接解析到基础 Python，防止共享同一基础 Python 的两个虚拟环境被误合并。
- 否则解析 `python3` 的 `realpath` 作为去重键，环境根路径取其上级安装前缀目录。

### Node（`npm`）发现源与去重

按优先级收集候选环境（不递归全盘，仅扫描直接子目录）：
1. **当前激活环境**：当前 `PATH` 中的 `npm`；
2. **显式指定路径**：`ScanOptions.extraEnvironmentPaths`（支持传 Node 安装目录或 `npm` 可执行文件路径）；
3. **已知固定目录**：
   - nvm：`${NVM_DIR:-$HOME/.nvm}/versions/node/*/bin/npm`；
   - fnm：`${FNM_DIR:-$HOME/.local/share/fnm}/node-versions/*/installation/bin/npm`（macOS 另查 `~/Library/Application Support/fnm/node-versions/*/installation/bin/npm`）；
   - volta：`${VOLTA_HOME:-$HOME/.volta}/tools/image/node/*/bin/npm`；
   - mise / asdf：`~/.local/share/mise/installs/node/*/bin/npm`、`~/.asdf/installs/nodejs/*/bin/npm`；
   - Homebrew / 系统：`/opt/homebrew/bin/npm`、`/usr/local/bin/npm`、`/usr/bin/npm`。

**去重规则**：
- 发现阶段按 `realpath(npm)` 去重；
- 扫描阶段拿到各环境的 `npm root -g` 后，若两个环境解析出相同的 `realpath(npm root -g)`，保留优先级更高的一份，避免同一全局 `node_modules` 重复计数。

## 查找外部工具（`ToolLocator`）

按以下顺序查找，取第一个可执行文件：
1. 当前进程的 `PATH`，按顺序；
2. 工具专属环境变量路径（如 `$CARGO_HOME/bin`）；
3. 固定目录列表（`/opt/homebrew/bin`、`/usr/local/bin`、`/usr/bin`、`~/.cargo/bin`、`~/.local/bin` 等）。

找到的路径原样记录到 `executablePath`，不解析符号链接。

## 运行外部命令

**环境变量**：继承当前进程的全部环境变量（保留 `VIRTUAL_ENV`、`PYENV_VERSION`、`CARGO_HOME`、`UV_TOOL_DIR` 等），再覆盖以下几项：

| 变量 | 值 | 作用 |
| --- | --- | --- |
| `PATH` | 当前 `PATH` + 固定目录列表 | 工具内部再调用其他程序时也能找到 |
| `LANG`、`LC_ALL` | `en_US.UTF-8` | 让输出格式稳定，不随系统语言变化 |
| `HOMEBREW_NO_AUTO_UPDATE` | `1` | 扫描时不触发 Homebrew 自动更新 |
| `HOMEBREW_NO_INSTALL_CLEANUP` | `1` | 防止触发清理 |
| `NO_UPDATE_NOTIFIER` | `1` | npm 不检查自身更新 |
| `PIP_DISABLE_PIP_VERSION_CHECK` | `1` | pip 不检查自身更新 |
| `CARGO_TERM_COLOR` | `never` | 禁止 Cargo 输出 ANSI 颜色码 |

注：扫描多环境中的非激活 `npm` 时，需将该环境自身 `bin` 目录置于子进程 `PATH` 最前面，避免 `npm` 内部调用错 `node` 版本。

**限制**：单条命令超时 60 秒，输出大小上限 10 MB。

## 测试要求

- 每个适配器的解析逻辑用 `Tests/SweepPkgCoreTests/Fixtures/` 下的样本测试，覆盖正常输出、空输出、多版本/多来源、格式错误。
- 每个适配器测试"结果状态怎么定"表中的每一行，以及它发出的命令和参数。
- 跨平台 SHA-256 必须验证 NIST 标准测试向量，并在 macOS 上与 `CryptoKit.SHA256` 交叉验证一致性。
- 多环境发现必须覆盖：两个共享同一基础 Python 的虚拟环境去重不合并、重复路径去重、显式 `--env-path` 发现、连续两次扫描标识稳定不变。
