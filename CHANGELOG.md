# 更新记录

## 未发布

- 重打 `dsh-suggest-ghost 0.13.0-beta.0` 固定包，合入三处已定位的通用修复：Cordis 4.2 根上下文改用符号键读取（恢复 `_ops` 消费与 HMR 事务外补写）、输入区重挂载后按真实绘制状态重绘浮层、多会话并发时保留当前查看会话已经收到的建议且不自动回拉（避免多客户端写入乒乓）。升级前归档哈希 `68a3526f…` 登记为 `previousSha256`；来源为 `SparklingAstronaut/dsh-suggest-ghost` 的 `219ad415…`。插件版本号、无发光补丁与用户配置不变。上游修复提案见 dsh-plugin-collection/dsh-suggest-ghost#16、#17。
- 同步重打共享载荷、更新 32 份选区 lock 的 Ghost integrity 与 `payload-files.json` 哈希；新增隔离载荷回归 `tests/plugins/ghost-multisession.test.mjs`，并把 Ghost 纳入精确适配字节与 pin 哈希审计。

## 2.0.4 · 2026-12-18

- 将四个内置插件的 12 个本机适配持久纳入公开载荷：由套件重打对应 pinned tgz、更新全部 32 份选区 lock 的 integrity 与 manifest 哈希；插件版本号保持 `dsh-ego-browser 0.17.2`、`dsh-quota-dashboard 0.2.5`、`dsh-opencode-go 0.7.0`、`whale-girl 0.2.3`。不再依赖手工覆盖 `node_modules`。
- 公开载荷根级 `AGENTS.md` 同步为已审阅的本机当前版本（4049 字节）：包含简体中文偏好、工程纪律、Archify explainer 常驻规则与 EGM 本地模型路由。安装器仍只在目标没有 `AGENTS.md` 时写入，不覆盖已有个人规则。**EGM 路由依赖 `dsh-opencode-go`，即套件 `opencode` 可选组件；只装默认 core 时该路由不可用，须在安装时选择 `-WithOpenCode`（或 `-Components core,opencode`）并配置可用的 OpenCode Go 账号。**
- 修复从 v2.0.3 升级时的同名固定包替换校验：安装器只允许磁盘上的旧归档精确匹配清单登记的 `previousSha256`（或已是新哈希）时替换，其余本地修改/未知归档仍在事务快照前拒绝。新增 `tests/upgrade-v203.ps1`，在隔离环境实测 v2.0.3（core+opencode+pet）升级到 v2.0.4、四个 pin 替换、Verify 与篡改拒绝。
- `dsh-ego-browser`：macOS 不再强制 `--force-device-scale-factor=1`，保留 Retina 原生清晰度；Windows/Linux 的启动参数不变。补丁见 [Retina 缩放适配](docs/patches/ego-browser-retina-scale.patch)。
- `dsh-quota-dashboard`：DeepSeek 余额卡按“有余额的钱包”选择主钱包，不再随 `balance_infos` 返回顺序在 CNY/USD 间漂移或误报不可用；OpenCode Go 改用官方 usage 接口的三窗口百分比，未提供金额时保持 `null`，不再显示失效的旧 Console 分模型卡。补丁见 [余额与用量适配](docs/patches/quota-dashboard-usage-api-wallet.patch)。
- `dsh-opencode-go`：补回三处 DSH 布局兼容规则。侧栏额度卡在 footer 操作区独占一行、保持 264px 满宽并保留进度条；原生输入区 dock 窄于 699px 时隐藏重复的内联汇总；原生控制行不宽于 543px 时让出控制行并隐藏额外用量胶囊（侧栏额度卡不受影响）。补丁见 [DSH 布局兼容](docs/patches/opencode-go-dsh-layout-compat.patch)。
- `whale-girl`：只有用户可见主会话的一轮完整工作成功结束才记一次任务并庆祝；同一轮内的工具作业、子代理、失败、取消、阻塞或截断的回合不再误计数/欢呼，服务端可撤销庆祝窗口并隔离各会话；保留原有 DSH 0.3 路由适配并同步重建浏览器 bundle。补丁见 [完成庆祝修复](docs/patches/whale-girl-celebrate-on-complete.patch)。
- 新增隔离载荷回归测试与精确适配字节审计。发布资产仍为普通跨平台包、Windows x64 离线包与 SHA-256 校验文件；已选组件、个人设置与运行数据的安装行为不变。

## 2.0.3 · 2026-12-18

- 安装和 Verify 不再要求 DSH 与测试基准版本完全一致。版本不同时显示提示并继续，Verify 显示实际检测到的版本。
- 卸载检查使用宿主提供的 semver 接口，不再限定 7.8.5。缺少所需接口或实际依赖冲突时仍会停止。
- 可直接卸载平台、布局及插件包哈希匹配的 2.0.1 和 2.0.2 可选组件。插件包内容保持不变。

## 2.0.2 · 2026-12-18

### 升级与修复

- 从 1.4 默认升级时自动迁移已启用的桌宠，保留位置和运行数据。桌宠文件与运行环境正常时，重复安装会跳过 Electron 解压。
- 修复经 2.0.1 升级后可能缺失的桌宠归属记录。仅在旧版安装记录和快照能够确认来源时自动修复。
- Verify 检查桌宠启用状态、来源、内容摘要记录、原始备份和 Electron 可执行文件。卸载旧桌宠后自行装入的用户副本，在套件重新安装、卸载后可以恢复。
- 允许用 2.0.2 直接卸载 2.0.1 的可选组件。平台、安装布局和插件包哈希必须匹配。
- 清理已被替换的暖流和旧版桌宠联动归档。校验归属、文件哈希和依赖引用，保留已修改、链接或仍被引用的文件。

### 安装前

退出 DSH 并保留 `env-kit-backups`。Windows 离线包包含 Electron。macOS 可使用普通包。默认仍安装 11 个核心插件。本次修复沿用 2.0.1 的插件版本。

## 2.0.1

可选暖流升级到 0.1.1，修复从 2.0.0 升级时组件选择丢失的问题。

[更早版本](docs/version-history.md) · [验证范围](docs/verification.md)
