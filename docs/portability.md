# 便携修复

所有改动仅限所需适配，来源版本保存在 manifest 中，最终文件以 payload-files 的 SHA-256 为准。

- 语音提醒：去掉指向原电脑个人脚本目录的依赖，随插件提供 Windows System.Speech 提醒脚本。通知仍只触发于用户发起的主会话成功完成，取消、子任务和重复结束事件不重复播报。
- 语音识别：1.4.0 起移除被官方语音输入取代的 dsh-gemini-voice 0.3.7 与 dsh-voice-router 0.1.2，保留官方语音输入 Bundle 的 DeepSeek 云端识别与本地 SenseVoice。旧版套件升级时，安装脚本按 manifest.retiredPlugins 移除这两个插件的依赖、启用项、固定包、锁定项与旧 speech-to-text 设置，并恢复官方默认「自动」。
- 本地模型控制器：通过启动器或 Electron 的实际 resources 路径定位官方运行库，不依赖原电脑盘符。保留原本地模型启停逻辑，不复制模型路径或密钥。
- 首次注册本地模型：使用通用 `dsh-local` 标识；点击“添加到模型列表”时允许创建缺失的供应商，模型显示名来自实际文件名。不会写入原作者的供应商标识或固定模型名称，也不在日志中打印鉴权头。
- 设置导航：电脑操控、本地模型、虚拟宠物使用官方 `settings.section.icon` 注册显示器和芯片。标签只保留文字，不再靠旧界面 CSS 隐藏齿轮。
- 桌面宠物：组件、配置和位置保存在 DSH 数据目录的 `companions\whale-desktop`。1.1.0 起，没有设置 `DSH_HOME` 时使用官方默认目录 `%USERPROFILE%\.dsh`，因此不需要启动器。
- Ghost：保留 `text-shadow:none` 的无发光补丁。
- 打包：全部 13 个插件保留相对路径 tarball、SHA-256 与 pnpm 锁定文件，固定生产依赖，去掉 npm/pnpm 本机状态、junction、源码映射和测试夹具。所有运行文件都是真实文件；不复制任何应用核心、用户会话、凭据、日志、运行缓存或模型权重。
- 默认配置：中文、Doublecheck 提醒级别、官方插件索引源、关闭自动对抗审查。模型和本地路径由使用者自行填写。
- 插件市场与会话搜索：默认启用官方 Custom plugin indexes、官方 Session search，并预置 Awesome DSH Plugin 社区索引源。旧 v0 会话如果带有旧式内联文件块（缺少 `attachment`），会使 Session search 报 `session history storage is unavailable`；先将其移出活动会话目录即可恢复，详见 README 的说明。
- 浏览器自动化：dsh-ego-browser 0.17.2（GPL-3.0-only）使用包内运行时与本机 Chrome/Chromium；不携带浏览器配置或登录态。其 npm 依赖 schemastery 3.18.0、cosmokit 1.8.1 一并固定。

- CHAT：1.0.5 使用基于作者 0.2.25 的文字头像修复候选 0.2.26；来源为 PR #20，尚待作者合并。归档文件名包含 SHA-256 前缀，manifest 记录完整校验值、源码提交和作者基线。独立附带 zod 4.6.6，其他插件继续使用原来的 zod 4.6.7。详细来源与实测见 [修复记录](chat-text-avatar-0.2.26.md)。

本套件不是插件自动升级器。所有内置插件均来自 `file:./pinned-packages/`，其版本和实际文件一同固定。新增、卸载其他插件可以正常进行；包管理器重建依赖时从这些包恢复内置插件。不能把手工覆盖 `node_modules` 当成持久修复。

网页聊天使用明确标注的修复候选；后续内置插件升级仍须使用验证过的新套件或明确迁移来源。启动检查允许额外插件及依赖目录重排，但仍逐项核对内置包、安装来源和插件自身文件；首次解压则校验整个发布负载。旧版官方程序的支持范围不会由此自动扩大。

恢复已被 pnpm 管理过的 home 时，移除 node_modules 下的 `.modules.yaml` 和 `.pnpm-workspace-state-v1.json`，避免沿用旧机器或旧目录的绝对存储路径。顶层 lockfile、安装声明、归档和全部实际插件文件保留。

1.0.3 补齐 Doublecheck 守卫及报告中的 Python unittest/pytest 与测试文件识别默认配置，同时携带现有工程规则 AGENTS.md。设置和工程规则在首次安装后归用户所有，同版本恢复保留自定义内容。完整核对见 [插件审计](plugin-audit-1.0.3.md)。

1.1.0 起套件不再自带启动器，也不新建独立数据目录：安装脚本把同一批固定安装包装进官方 DSH 的 `profiles\desktop`，保留用户已有的设置、其他插件与工程规则，并在安装前备份。下文中“启动器”“新的 DSH home”等说法描述的是 1.0.x 的做法，插件侧的适配仍然有效。
