# 版本记录

当前使用版本为 **2.0.3**：以官方 DSH 0.3.0-rc.2 为测试基准，插件直接装进官方 DSH，只有一个入口。下面列的是版本演进，不是当前待解决清单。

| 版本 | 主要变化 |
| --- | --- |
| 2.0.3 | DSH 版本不同只提示，校验显示实际版本。依赖检查使用宿主提供的 semver 接口。 |
| 2.0.2 | 修复旧版桌宠自动迁移、归属校验与重装后的用户副本恢复。按哈希和引用关系清理旧暖流及桌宠归档。 |
| 2.0.1 | 可选暖流升级到 0.1.1（含过期锁并发回收修复与稳定化后的回归测试）；修复从 2.0.0 升级时误走 v1 分支导致组件选择丢失的问题。其余组件与 payload 不变。 |
| 2.0.0 | 以 Mac 参考清单重构：共享跨平台 payload；core 默认 11 插件；opencode/pet/win-voice-notify/win-local-llm 独立可选组件；新增可选 warm-collab 0.1.0（默认不安装，保留本地 link）；退役 dsh-computer-use-win；新增组件 Uninstall 与完整快照/回滚；移除私有 anchored preset（不进公开 kit）。 |
| 1.4.0 | 官方语音输入已内置 DeepSeek 云端识别，移除不再需要的 dsh-gemini-voice 0.3.7 与 dsh-voice-router 0.1.2（随包插件 13 个、生产包 20 个、负载 3052 个文件）；安装脚本会为旧版套件自动移除两个退役语音插件、旧固定包、锁定项与旧 speech-to-text 选择，并恢复官方默认「自动」。 |
| 1.3.0 | 新增 dsh-ego-browser 0.17.2（浏览器自动化，GPL-3.0-only）；默认启用官方 Custom plugin indexes 并预置 Awesome DSH Plugin 社区索引源，默认启用官方 Session search；补齐 schemastery 3.18.0、cosmokit 1.8.1 传递依赖（生产包 22 个）。 |
| 1.2.0 | 适配官方 DSH 0.3.0-rc.2：插件升级到 better-sidebar 0.35.1、deepseek-chat 0.3.0、doublecheck 0.9.38、paste-spill 0.5.0、local-llm-controller 2.1.3、suggest-ghost 0.13.0-beta.0（含 DSH 0.3 兼容与无发光修复）、whale-girl 0.2.3（含路由匿名兼容修复）；生产依赖精简为 19 个包。 |
| 1.1.0 | 改为装进官方 DSH 数据目录：不再新建独立目录，取消专用启动器，从官方图标启动；Windows 自带 PowerShell 即可安装；安装前自动备份并保留已有设置与其他插件；桌宠联动在没有启动器时使用官方默认目录。插件版本与 1.0.5 相同。 |
| 1.0.5 | CHAT 0.2.26 支持文字头像，密码登录、切换、刷新、重启实测通过；其他插件修复与固定安装来源保留。 |
| 1.0.4 | 同步当时作者发布的 CHAT 0.2.23；后续文字头像适配已由 1.0.5 补齐。 |
| 1.0.3 | 补齐虚拟宠物设置图标，统一 1.1.7 版本；完善 Python 测试识别与默认工程规则。 |
| 1.0.2 | 语音升级 0.3.7，修复重复设置图标；保留猜字无发光，固定全部插件来源并验证重装与迁移。 |
| 1.0.1 | 加入 CHAT/HARNESS 网页聊天和 Google 登录适配。 |
| 1.0.0 | 首次发布隔离安装、备份恢复与桌宠组件支持。 |

历史版本仅用于追溯或回退。新安装请使用 [2.0.3 下载页](https://github.com/SparklingAstronaut/dsh-env-kit/releases/tag/v2.0.3)。
