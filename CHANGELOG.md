# 更新日志

## [0.1.0] - 2026-12-11

- 只读扫描 7 个来源，覆盖 Homebrew Formula、Homebrew Cask、npm、pip、RubyGems、Cargo 和 uv Tools。
- 自动发现多个 Python 和 Node.js 环境，为每个安装实例提供稳定的 `instanceId`。
- 输出 v2 JSON，支持保存和比较快照，并兼容 v1 快照对比。
- 查看依赖图和移除影响，查找重复安装，检查失效路径并分析磁盘占用。
- 交互式终端自动着色，支持 `--no-color` 禁用着色，以及 `--strict` 用退出码报告失败或不完整的扫描。
- 提供 zsh、bash、fish 补全，支持通过 Homebrew Tap 分发 macOS arm64 和 Linux x86_64 预编译包。
