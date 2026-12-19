# 便携修复

所有改动仅限所需适配，来源版本保存在 manifest 中，最终文件以 payload-files 的 SHA-256 为准。

### 未发布 · dsh-suggest-ghost 多会话与 Cordis 4.2 适配

`dsh-suggest-ghost 0.13.0-beta.0`（MIT）的套件固定包重打为来源 `219ad415…`：保留 DSH 0.3 导入与 `text-shadow:none` 去发光补丁，并在 `lib/client.js` / `lib/index.js` 合入三项通用修复。它们是当前上游 `0.15.0` 仍存在问题的独立提案：dsh-plugin-collection/dsh-suggest-ghost#16（Cordis 4.2 根上下文改用符号键读取）与 #17（多会话保留本会话建议、重挂载后按真实绘制态重绘）。归档：[ghost-multisession-root-context.patch](patches/ghost-multisession-root-context.patch)。

- **多会话**：宿主 `_push` 是全局广播格，A 会话收到自己的建议后可能被 B 的推送覆盖。客户端现在仅保留自己当前查看会话的 payload（含 frame / pending），异会话或无主 null 不覆盖；新回合或切会话清空。没有采用「失配就 pull」方案，避免两个客户端互相回拉形成写入循环。
- **重挂载**：composer 被替换时 `attach()` 会 `detach()` 清掉 `painted` 与 `display`，但旧 `shown` 缓存仍在。早退现在同时要求 `overlay.isPainted`；相同文本 key 也会重新画出来。
- **Cordis 4.2**：DSH `0.3.0-rc.4` 内置 Cordis `4.2.1`，根上下文只在 `Context.root`（符号键）上。`lib/index.js` 两处改读 `Symbol.for('cordis.root')` 并保留旧 `.root` 回落，恢复 `_ops` 的 pull/complete 消费与 HMR 事务外补泵。

固定包新 SHA-256 `a78da4ef…7cc0d`、旧哈希 `68a3526f…ca2a0a2` 登记在 manifest 的 `sha256` / `previousSha256`；共享载荷、全部 32 份选区 lock 的 SHA-512 integrity 与 `payload-files.json` 同步更新。`tests/audit.py` 精确核对新 `client.js` / `index.js` 与行为标记，`tests/plugins/ghost-multisession.test.mjs` 验证实际发布的文件。插件版本号和用户配置不变；上游提案是否合并由各自维护者决定，不阻塞套件先携带已验证补丁。

### 2.0.4 · 公开载荷中的 AGENTS.md

载荷根级 `AGENTS.md` 与已审阅的本机当前版本逐字节一致（4049 字节，SHA-256 `5d33b16a…c95dfb8b`），包含简体中文偏好、工程纪律、Archify explainer 常驻规则及 EGM 本地模型路由。`payload-files.json`、`manifest.payload.sha256` 与 `tests/audit.py` 固化该内容及关键规则标记。它是 Agent 行为规则，不是插件包；安装器只在目标 `$DSH_HOME/AGENTS.md` 不存在时复制，已有个人 AGENTS.md 不会被升级覆盖。

**组件依赖**：EGM 路由显式要求 `provider: "dsh-opencode-go"`、`model: "kimi-k3.1-pro"`。因此要完整使用此 AGENTS.md 的 EGM 评审路由，必须安装套件 `opencode` 组件（`-WithOpenCode` 或 `-Components core,opencode`）并配置可用的 OpenCode Go 账号。默认 core-only 没有 `dsh-opencode-go`，路由不可用时按 AGENTS.md 规则停下并报告，不静默降级到其他 provider/model。其余工程纪律、Archify 解释模式不依赖 OpenCode 插件。

### 2.0.4 · 四个固定插件的持久适配

2.0.3 的公开包已经包含此前登记的套件适配（例如桌面宠物图标、Ghost 无发光与本机 fork 的 `whale-girl` 路由兼容），但不包含本轮四插件的 12 个文件修复。2.0.4 将这 12 个文件（含 `dsh-ego-browser` 的补丁说明）整体纳入公开载荷，保持插件原版本号，由套件重打对应 pinned tgz。`manifest.json` 对四个固定包记录 v2.0.3 旧 pin 的 `previousSha256`（不一定是上游未经修改的原始字节）、新 `sha256` 与 `patchSource`；`patchedFiles` 登记全部套件适配文件；32 份选区 lock 的 resolution integrity 与载荷内固定包逐一对应。其他 13 个固定包的字节与版本不变。安装器从已安装 v2.0.3 升级时只替换精确匹配 `previousSha256` 或新 `sha256` 的同名归档，其他字节一律作为未验证归档拒绝并保持环境不变；回滚快照保存替换前的旧 pin。补丁归档位于 [docs/patches](patches/)，它们是本套件维护的适配，不表示第三方作者已合并或认可。

- **dsh-ego-browser 0.17.2（GPL-3.0-only）**：`runtime/ego-linux/src/chrome.mjs` 的 `LAUNCH_FLAGS` 仅在非 darwin 平台加入 `--force-device-scale-factor=1`。macOS Retina 不再被强制成 DPR=1 的低分辨率界面；Windows/Linux 行为保持原样。归档：[ego-browser-retina-scale.patch](patches/ego-browser-retina-scale.patch)。
- **dsh-quota-dashboard 0.2.5（MIT）**：`lib/data.js` 导出 `pickPrimaryBalance`，主钱包优先选择实际有正余额的项，全零回退第一项；`lib/host.js` 的 synthetic balance 与 `lib/client.js` 的余额卡使用同一规则，修复上游 issue #1 所描述的 CNY/USD 随机切换与误报不可用。Go 用量改为读取官方 `/inference/go/v1/usage`，仅展示接口提供的三窗口百分比和重置状态；金额字段保持 `null`，不估算金额，旧 Console 分模型卡标 skipped 后不再渲染。归档：[quota-dashboard-usage-api-wallet.patch](patches/quota-dashboard-usage-api-wallet.patch)。
- **dsh-opencode-go 0.7.0（MIT）**：构建后的 `lib/client.js` 含三处 DSH 布局兼容 CSS：原生输入区 dock 的 `.JZLxKW_root` 使用 `go-composer-root` 容器约束，窄于 699px 时隐藏内联「本会话」汇总；额外用量胶囊 `.W0wN9q_root:not(.Ye_ubq_sidebarRoot)` 在 543px 以下让出原生控制行；侧栏 footer action 的持有者允许 `flex-wrap:wrap;row-gap:4px`，额度卡 root `flex:0 0 auto` 保持满宽，不再被挤到 140px 而裁掉进度条。归档：[opencode-go-dsh-layout-compat.patch](patches/opencode-go-dsh-layout-compat.patch)。上游源码移植与套件固定包分别管理。
- **whale-girl 0.2.3（MIT）**：保留既有的 DSH 0.3 匿名路由适配，并修复任务完成庆祝记账。`lib/src/session-events.mjs` 以严格 `isCompletedTurnEnd` 只接受 `turn/end` 且 `reason.kind === 'completed'`；`lib/index.mjs` 以用户可见主会话的完整回合驱动任务/XP 与服务端窗口，排除子代理和逐作业误计；`lib/src/activity.mjs` 保留 error 优先于 celebrate 的失败反馈；`lib/client/logic.mjs` 与 `lib/client/index.mjs` 采用服务端可撤销的 `turnCompletedUntil` 并隔离会话；`lib/client.js` 由同一修复源码重建。清单中的 `sourceCommit` 是既有来源基线，不包含本轮六文件修复；本轮差异以 `patchSource` 与载荷哈希为准。归档：[whale-girl-celebrate-on-complete.patch](patches/whale-girl-celebrate-on-complete.patch)。

公开分发仅包含上述代码、构建产物与补丁说明；不包含本机账号标识、凭据、会话或桌宠运行数据。回归合同见 `tests/audit.py`（12 文件精确哈希 + 行为标记 + 锁完整性）与 `tools/run-plugin-tests.py`（从公开载荷隔离解包后运行 `tests/plugins/*.test.mjs`）。

- 语音提醒：去掉指向原电脑个人脚本目录的依赖，随插件提供 Windows System.Speech 提醒脚本。通知仍只触发于用户发起的主会话成功完成，取消、子任务和重复结束事件不重复播报。
- 语音识别：1.4.0 起移除被官方语音输入取代的 dsh-gemini-voice 0.3.7 与 dsh-voice-router 0.1.2，保留官方语音输入 Bundle 的 DeepSeek 云端识别与本地 SenseVoice。旧版套件升级时，安装脚本按 manifest.retiredPlugins 移除这两个插件的依赖、启用项、固定包、锁定项与旧 speech-to-text 设置，并恢复官方默认「自动」。
- 本地模型控制器：通过启动器或 Electron 的实际 resources 路径定位官方运行库，不依赖原电脑盘符。保留原本地模型启停逻辑，不复制模型路径或密钥。
- 首次注册本地模型：使用通用 `dsh-local` 标识；点击“添加到模型列表”时允许创建缺失的供应商，模型显示名来自实际文件名。不会写入原作者的供应商标识或固定模型名称，也不在日志中打印鉴权头。
- 设置导航：电脑操控、本地模型、虚拟宠物使用官方 `settings.section.icon` 注册显示器和芯片。标签只保留文字，不再靠旧界面 CSS 隐藏齿轮。
- 桌面宠物：组件、配置和位置保存在 DSH 数据目录的 `companions\whale-desktop`。1.1.0 起，没有设置 `DSH_HOME` 时使用官方默认目录 `%USERPROFILE%\.dsh`，因此不需要启动器。
- Ghost：保留 `text-shadow:none` 的无发光补丁，并携带上述多会话与 Cordis 4.2 根上下文修复。
- 打包：全部 17 个插件保留相对路径 tarball、SHA-256 与 pnpm 锁定文件，固定生产依赖，去掉 npm/pnpm 本机状态、junction、源码映射和测试夹具。所有运行文件都是真实文件；不复制任何应用核心、用户会话、凭据、日志、运行缓存或模型权重。
- 默认配置：中文、Doublecheck 提醒级别、官方插件索引源、关闭自动对抗审查。模型和本地路径由使用者自行填写。
- 插件市场与会话搜索：默认启用官方 Custom plugin indexes、官方 Session search，并预置 Awesome DSH Plugin 社区索引源。旧 v0 会话如果带有旧式内联文件块（缺少 `attachment`），会使 Session search 报 `session history storage is unavailable`；先将其移出活动会话目录即可恢复，详见 README 的说明。
- 浏览器自动化：dsh-ego-browser 0.17.2（GPL-3.0-only）使用包内运行时与本机 Chrome/Chromium；不携带浏览器配置或登录态。其 npm 依赖 schemastery 3.18.0、cosmokit 1.8.1 一并固定。

- CHAT：1.0.5 使用基于作者 0.2.25 的文字头像修复候选 0.2.26；来源为 PR #20，尚待作者合并。归档文件名包含 SHA-256 前缀，manifest 记录完整校验值、源码提交和作者基线。独立附带 zod 4.6.6，其他插件继续使用原来的 zod 4.6.7。详细来源与实测见 [修复记录](chat-text-avatar-0.2.26.md)。

本套件不是插件自动升级器。所有内置插件均来自 `file:./pinned-packages/`，其版本和实际文件一同固定。新增、卸载其他插件可以正常进行；包管理器重建依赖时从这些包恢复内置插件。不能把手工覆盖 `node_modules` 当成持久修复。

网页聊天使用明确标注的修复候选；后续内置插件升级仍须使用验证过的新套件或明确迁移来源。启动检查允许额外插件及依赖目录重排，但仍逐项核对内置包、安装来源和插件自身文件；首次解压则校验整个发布负载。旧版官方程序的支持范围不会由此自动扩大。

恢复已被 pnpm 管理过的 home 时，移除 node_modules 下的 `.modules.yaml` 和 `.pnpm-workspace-state-v1.json`，避免沿用旧机器或旧目录的绝对存储路径。顶层 lockfile、安装声明、归档和全部实际插件文件保留。

1.0.3 补齐 Doublecheck 守卫及报告中的 Python unittest/pytest 与测试文件识别默认配置，同时携带现有工程规则 AGENTS.md。设置和工程规则在首次安装后归用户所有，同版本恢复保留自定义内容。完整核对见 [插件审计](plugin-audit-1.0.3.md)。

1.1.0 起套件不再自带启动器，也不新建独立数据目录：安装脚本把同一批固定安装包装进官方 DSH 的 `profiles\desktop`，保留用户已有的设置、其他插件与工程规则，并在安装前备份。下文中“启动器”“新的 DSH home”等说法描述的是 1.0.x 的做法，插件侧的适配仍然有效。
