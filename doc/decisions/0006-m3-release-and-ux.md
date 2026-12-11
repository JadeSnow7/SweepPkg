# ADR 0006：M3 阶段技术选型（终端着色、错误引导、`--strict`、预编译发布与 Homebrew Tap）

- 状态：已确认
- 日期：2026-12-11

## 背景

进入 M3（体验打磨与 `v0.1.0` 发布）前，需要确定 4 项面向外部用户与分发流程的重大决定（D14–D17）。

## 决定

1. **D14 Homebrew 分发方式**：
   - 采用预编译二进制 GitHub Release + `.github/workflows/release.yml` 自动打包（macOS arm64、Linux x86_64，附带 `sha256` 校验和）。
   - Homebrew Formula 下载对应平台压缩包安装 `sweep-pkg`，并自动调用 `sweep-pkg completion` 生成并安装 zsh、bash、fish 补全脚本，无需用户本机安装 Xcode 或 Swift 工具链。
2. **D15 复用既有 Tap 仓库与发布流程**：
   - 直接复用作者现有的公开仓库 `JadeSnow7/homebrew-tap`，新增 `sweep-pkg.rb`（安装命令 `brew install jadesnow7/tap/sweep-pkg`），并在 SweepPkg 仓库内保留 `packaging/homebrew/sweep-pkg.rb` 模板。
   - 在全部测试、冒烟检查与双平台 CI 通过后，打 `v0.1.0` 标签触发 Release，更新 Tap 并在本机完成真实 `brew install` 验收。
3. **D16 `--strict` 退出码选项**：
   - 落地 [ADR 0003](0003-m0-tech-decisions.md) D4 预留的 `--strict` 选项：扫描类命令（`list`、`search`、`snapshot save`、`deps`、`duplicates`、`doctor`、`size`）默认仍返回退出码 `0`（局部失败写入输出）；传入 `--strict` 后，只要任一已选适配器或环境扫描失败（`failed`）或不完整（`complete == false`），命令仍输出完整结果但以退出码 `1` 结束。
4. **D17 终端颜色控制策略**：
   - 仅当标准输出（或标准错误）连接到交互式终端（TTY）、环境变量 `NO_COLOR` 未设置、`TERM != "dumb"`、且未传 `--no-color` / `--json` 时，启用克制的 ANSI 语义着色。
   - 表格列宽计算剥离 ANSI 控制序列，确保着色与管道去色后的对齐完全一致。

## 考虑过的其他方案

| 编号 | 备选方案 | 为什么不选 |
| --- | --- | --- |
| D14 | Homebrew Formula 走本机源码编译 | 需要用户安装完整 Xcode/Swift 6 且编译耗时 30–60 秒 |
| D15 | 新建独立的 `homebrew-sweep-pkg` 仓库 | 作者已有 `JadeSnow7/homebrew-tap`，复用更便于统一维护 |
| D16 | 暂不加 `--strict` | 严格 CI 脚本难以只靠退出码感知局部扫描失败 |
| D17 | 全程纯黑白文本 | 交互式终端下 diff 与状态扫描可读性较弱；自动去色已彻底消除管道污染 |

## 影响

- 新增 `completion <zsh|bash|fish>` 子命令、`--no-color` 与 `--strict` 通用选项。
- 仓库新增 `.github/workflows/release.yml`、`CHANGELOG.md` 与 `packaging/homebrew/sweep-pkg.rb`。
