# 规格：快照比较

- 状态：已确认
- 适用阶段：M0
- 相关：[json-output.md](json-output.md)

## 要解决的问题

Agent 在任务前后各存一份快照，想知道任务装了什么、删了什么、升级了什么。最需要避免的是**误报**：一次扫描失败，不能被说成"这个包管理器下的所有包都被删了"。

所以比较分两步：先判断每个包管理器能不能比较，再比较能比较的部分。

## 第一步：判断能否比较

按适配器逐个判断。命中下表任意一条，该适配器整体标为无法比较（`incomparable`），不报告它下面的任何包变化。按表中顺序检查，记录第一条命中的原因。

| 情况 | `reason` | 为什么不比较 |
| --- | --- | --- |
| 适配器只出现在一份快照的 `scope` 里 | `not_in_scope` | 两次扫描范围不同，缺的一边不代表没装 |
| 任意一边 `status` 为 `failed` | `scan_failed` | 失败时包列表为空，比较会误报整批移除 |
| 任意一边 `complete` 为 `false` | `incomplete` | 结果不全，缺的包不代表被删 |
| 一边 `notInstalled`，另一边 `ok` | `availability_changed` | 可能真的装上或卸掉了工具，也可能只是 `PATH` 不同导致没找到，无法区分 |
| 两边 `executablePath` 不同 | `executable_changed` | 调用的不是同一个工具，例如切换了虚拟环境或 Node 版本 |

两边都是 `notInstalled` 时可以比较，结果为没有变化。

```mermaid
flowchart TD
  A[取一个适配器] --> B{两份快照的 scope 都包含它?}
  B -- 否 --> X1[incomparable: not_in_scope]
  B -- 是 --> C{任一边 failed?}
  C -- 是 --> X2[incomparable: scan_failed]
  C -- 否 --> D{任一边 complete = false?}
  D -- 是 --> X3[incomparable: incomplete]
  D -- 否 --> E{一边 notInstalled 一边 ok?}
  E -- 是 --> X4[incomparable: availability_changed]
  E -- 否 --> F{executablePath 不同?}
  F -- 是 --> X5[incomparable: executable_changed]
  F -- 否 --> G[进入第二步：逐包比较]
```

## 第二步：逐包比较

在同一个适配器内，以**包名**为键，值为该包所有已安装版本组成的**版本集合**。

| 结果 | 条件 |
| --- | --- |
| `added`（新增） | 包名只在新快照中出现 |
| `removed`（移除） | 包名只在旧快照中出现 |
| `changed`（变化） | 两边都有，但版本集合不同 |
| 不报告 | 两边都有，版本集合相同 |

规则细节：

- 版本按字符串精确比较，不解析语义版本，所以不区分升级和降级，只说明前后集合。
- 包名按字符串精确比较，区分大小写。
- 输出中的版本集合按字符串排序。
- `changes` 的顺序：适配器注册顺序 → 包名（不区分大小写）。
- `installPath` 和 `scanDurationMs` 不参与比较。

## 示例

| 旧快照 | 新快照 | 结果 |
| --- | --- | --- |
| npm 无 `typescript` | npm 有 `typescript 5.7.2` | `added`，`before: []`，`after: ["5.7.2"]` |
| Homebrew `openssl@3`: `3.3.2` | `openssl@3`: `3.3.2`、`3.4.0` | `changed`，新版本装上了，旧版本还在 |
| Homebrew `openssl@3`: `3.3.2`、`3.4.0` | `openssl@3`: `3.4.0` | `changed`，旧版本被清理 |
| pip 正常，120 个包 | pip `failed` | pip 整体 `incomparable: scan_failed`，不报告 120 个移除 |
| `python3` 为 `/opt/homebrew/bin/python3` | `python3` 为 `~/proj/.venv/bin/python3` | pip 整体 `incomparable: executable_changed` |

## 已知限制

- 工具路径相同、但实际包目录不同时识别不出来，例如同一个 `python3` 配合不同的 `PYTHONPATH`，或 pip 的 `--user` 安装。M1 的多环境识别会处理。
- pip 包名在不同写法间等价（如 `Foo_Bar` 和 `foo-bar`），M0 不做归一化。`pip list` 对同一个包每次给出的名字一致，所以同一环境内的比较不受影响。
