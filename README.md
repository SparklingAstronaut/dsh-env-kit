# DSH Environment Kit 2.0.4

套件以官方 DeepSeek Harness `0.3.0-rc.2` 为测试基准。其他版本会显示提示，安装和校验仍会继续。共享 payload 支持 **Windows x64** 与 **macOS arm64**；新装默认只装跨平台核心 11 个插件。

> 本版本为本机 Mac 参考清单的重构：**私有 `@local/dsh-anchored-standard-preset` 不属于公开 kit**；`dsh-computer-use-win` 因官方 DSH 原生电脑操控而退役，旧版升级会自动清理。

## 2.0.4 升级说明

- 本版把此前仅存在于本机运行目录的四插件适配持久化到公开固定包：`dsh-ego-browser` 的 macOS Retina 缩放、`dsh-quota-dashboard` 的主钱包选择与官方 Go 用量展示、`dsh-opencode-go` 的三处 DSH 布局兼容、`whale-girl` 的“仅完整回合庆祝并记任务”修复。**四个插件仍使用原上游版本号；套件重打的固定包与旧哈希不同**，逐项来源、补丁与验证见 [更新记录](CHANGELOG.md) 和 [插件适配归档](docs/patches/)。
- 从 2.0.3 升级时请完全退出 DSH，再用 2.0.4 安装器重装。安装器只替换哈希与 v2.0.3 旧 pin 或新 pin 精确匹配的同名归档，篡改/未知归档仍拒绝；随后更新内置插件、活动锁与 manifest 哈希。隔离环境已实测 v2.0.3（core+opencode+pet）→ v2.0.4 升级、Verify 与回滚。设置默认值、个人配置、会话、桌宠位置和运行数据保持原有行为。不要只在旧版上手工替换 `node_modules`，否则包管理器重建依赖或后续校验仍可能回到旧内容。
- 公开载荷内置当前 `AGENTS.md`（工程纪律、Archify 解释模式、EGM 本地模型路由与中文偏好），全新数据目录首次安装时会写入，已有 `AGENTS.md` 的个人环境保持原文件不覆盖。**EGM 评审默认走 DeepSeek 官方账号（`deepseek-account/deepseek-flash`，`max`），不依赖 OpenCode Go；只有你在当轮明确要求“用 Kimi / 强评审”时，Steps 5、7、9 才改用 `dsh-opencode-go` 的 `kimi-k3.1-pro`（`high`），Steps 6、8 仍用 DeepSeek。** 要使用强评审，需选择 `opencode` 组件（例如 `./Install.command -WithOpenCode` 或 Windows 上 `.\scripts\Install-DSHKit.ps1 -WithOpenCode`）并配置可用的 OpenCode Go 账号；不可用时按规则停下报告，不静默换模型。公开默认 profile 已启用 `subagent-model-selection-settings` 并放行 DeepSeek 与 Kimi 两条 EGM 路由；安装器只补缺失 id，不覆盖已有个人设置。需要完整本机体验时可一起选择 `-WithPet -WithWarmCollab`（其他电脑的暖流为套件内置副本，本机开发链接仍保留）。
- 基准兼容提示、依赖冲突/损坏/备份不完整时的中止与回滚规则沿用 2.0.3：版本不同只提示并继续，实际依赖冲突或哈希不匹配仍拒绝。本版验证范围与环境见 [验证说明](docs/verification.md)。

[下载 2.0.4](https://github.com/SparklingAstronaut/dsh-env-kit/releases/tag/v2.0.4) · [更新记录](CHANGELOG.md)

退出 DSH 后，解压新版并按下方步骤安装。请保留原数据目录和 `env-kit-backups`。从 1.4 升级时，安装器会自动迁移已启用的桌宠，无需再次指定 `-WithPet`。首次迁移需要对应平台的 Electron，Windows 离线包已包含它。

如果此前升级到 2.0.1 后桌宠无法卸载，请用 2.0.4 重新安装并运行 Verify。安装器会核对旧版记录和原始快照。如果无法确认归属，安装会停止，请保留备份和报错信息，避免手工删除桌宠目录。

## 组件

| 组件 | 默认 | 平台 | 插件 |
|---|---|---|---|
| `core` | 默认 | 两平台 | dsh-better-sidebar 0.35.1、dsh-context 0.83.1、dsh-deepseek-chat 0.3.0、dsh-doublecheck 0.9.38、dsh-ego-browser 0.17.2、dsh-paste-spill 0.5.0、dsh-suggest-ghost 0.13.0-beta.0、superpowers-dsh 0.5.0、@tt-a1i/archify-dsh 1.2.0、dsh-egm 0.3.2-dsh030.2、dsh-quota-dashboard 0.2.5 |
| `opencode` | 可选 | 两平台 | dsh-opencode-go 0.7.0 及其独占依赖 |
| `pet` | 可选 | 两平台 | whale-girl 0.2.3、dsh-whale-desktop-integration 1.1.7 + whale-desktop Electron 伴生应用 |
| `win-voice-notify` | 可选 | 仅 win32-x64 | dsh-voice-notify 1.0.0 |
| `win-local-llm` | 可选 | 仅 win32-x64 | dsh-local-llm-controller 2.1.3 |
| `warm-collab` | 可选 | 两平台 | dsh-warm-collab 0.1.1 |

## 暖流 · Warm Collab

[暖流](https://github.com/SparklingAstronaut/dsh-warm-collab) 独立维护。默认安装和 `-WithWindowsExtras` 均不包含它。首次选择 `-WithWarmCollab` 或 `-Components warm-collab` 后，后续增量安装会保留这个选项。插件内新会话默认开启，可用输入框的三色开关单独关闭。

- 全新安装使用 0.1.1 的固定运行文件（源码提交 `15c98e8`），无需访问 GitHub。卸载只移除套件管理的副本，保留 `DSH_HOME/warm-collab-state.json`。
- 从 2.0.0 升级或卸载暖流时，套件会核对安装记录、归档路径和 SHA256，只清理可确认归属且不再被引用的旧包。若已升级到 2.0.1 或已经卸载暖流，重新运行修复版安装脚本即可补清理。请保留事务快照，缺少归属证据时旧包会保留。
- 已注册的本地 link 会继续指向原仓库。套件不复制开发源码，也不接管该插件。校验会检查链接、包名、依赖与 bundle 注册。此时暖流仍算作外部依赖，活动 lock 按下方迁移规则处理。取消组件选择会保留原链接及注册。
- 如果 link 失效，请先在 DSH 修复。完整回滚恢复首次安装前的 profile，之后新加的链接随原 profile 移至快照的 `current-after` 目录。

## 安装（Windows PowerShell 5.1/7）

请使用专用的 DSH 数据目录。安装器拒绝用户主目录、盘符根目录和常用系统目录。Windows 会根据完整解压路径、实际选中的包、受管文件树及回滚目录检查路径长度，按文件 259、目录 247 个字符保守预留。若出现 `MAX_PATH`，请按报错缩短路径。当前含 OpenCode 的安装仅共享包就要求数据目录不超过 38 个字符，已有文件或桌宠还可能进一步限制长度。

先完全退出 DeepSeek Harness，再双击 `Install.cmd`（默认只装 core）。可选组件用参数：

```powershell
.\scripts\Install-DSHKit.ps1 -WithWarmCollab
.\scripts\Install-DSHKit.ps1 -WithOpenCode
.\scripts\Install-DSHKit.ps1 -WithPet
.\scripts\Install-DSHKit.ps1 -WithVoiceNotify
.\scripts\Install-DSHKit.ps1 -WithLocalLlm
.\scripts\Install-DSHKit.ps1 -Components core,opencode,pet
```

也可传 `-DshExe <DeepSeek Harness.exe 完整路径>`、`-DshHome <DSH 数据目录>`、`-ElectronArchive <归档>`；`-Force` 只应用于隔离测试。

## 安装（macOS arm64）

需要 PowerShell 7：`brew install --cask powershell`。先完全退出 DSH 与桌宠，然后运行：

```sh
./Install.command                        # 默认 core
./Install.command -WithWarmCollab
./Install.command -WithOpenCode
./Install.command -WithPet               # 首次会下载并校验官方 Electron 45.1.0 darwin-arm64
./scripts/Install-DSHKit.ps1 -Components core,opencode,pet -Force   # 隔离测试/显式覆盖运行检查
```

`Install.command` 只是查找 `pwsh` 并转发给 `scripts/Install-DSHKit.ps1` 的包装。

## 校验、卸载、回滚

```powershell
./scripts/Verify-DSHKit.ps1 -DshHome <数据目录>
./scripts/Uninstall-DSHKit.ps1 -Components warm-collab -DshHome <数据目录>
./scripts/Uninstall-DSHKit.ps1 -Components pet -DshHome <数据目录>     # 仅可选组件；core 用 Rollback
./scripts/Rollback-DSHKit.ps1 -DshHome <数据目录>
```

- `Verify` 校验 host 版本、payload sha、已选组件的依赖/bundle、版本、pinned 归档 sha 与插件文件逐文件哈希；只做文件检查，不代替登录/模型/语音实测。
- `Uninstall` 只删除指定可选组件拥有的插件、bundle、归档；对安装前已有的 registry/scoped 插件尝试按 provenance 快照恢复。共享依赖按组件 `modules` 归属清理。
- 安装为只增（已有旧版可选组件保留）；每次事务先创建 `env-kit-backups/<timestamp>-<guid>` 快照。原生 v2 `Rollback` 恢复到首次 v2 安装前受管树（profile、AGENTS.md、三项 skills、companion，含新建空父目录移除；`env-kit-backups` 保留）。从 v1.4 升级时 `originPolicy=pre-v2-upgrade`，只恢复到 **v2 升级前**，不虚称首次 v1 安装前。

卸载前会检查外部插件的依赖及还原所需的原始备份。存在版本约束时使用官方 DSH 自带的 Node 和 pnpm 内的 semver，无需全局安装 Node。运行时缺失、版本检查接口不可用、依赖冲突或备份校验失败时会中止操作。请保留整个 `env-kit-backups` 目录，恢复时还需要临时空间来校验并重建文件树。

## 迁移与兼容

- 从 v1.4 升级：自动清理 `dsh-computer-use-win` 的依赖、bundle、目录、旧 pin 与 lock 条目；旧 `dsh-voice-notify`/`dsh-local-llm-controller`/桌宠若原已安装会保留并纳入已装状态。
- v1 旧语音插件 `dsh-gemini-voice`、`dsh-voice-router` 仍为 retired，不再分发。
- 存在 kit 外第三方依赖时不会保留已知不一致的旧活动 lock：`lockState=needs-regeneration`，请让 DSH 插件管理器或 pnpm 下次操作重建；无外部依赖时使用匹配选区 `locks/*.yaml`（`lockState=matched`）。
- 公开 payload 由 canonical full lock 的 frozen 物化树构建；32 份选区 lock 位于 payload `profiles/desktop/locks/`。

## 审计与测试

```sh
python3 tests/audit.py
python3 tools/run-plugin-tests.py
```

`tests/audit.py` 校验 manifest format 2、17 个 pinned 插件（组件归属 11+1+2+1+1+1）、组件 modules 完整覆盖、所有选区 lock、无敏感/个人路径、无 anchored/computer-use-win；2.0.4 起还精确核对 12 个插件适配文件的 SHA-256、对应固定包与 32 份 lock integrity，并检查关键行为标记。`tools/run-plugin-tests.py` 只从公开载荷的临时解包目录加载插件，不读取真实 DSH profile：覆盖余额主钱包、官方 Go usage 解析、三处 OpenCode 布局规则、Retina 启动参数，以及鲸鱼宠物 23 项完成庆祝/记账行为。CI 的 static 任务会运行这两项。

使用 `pwsh -NoProfile -File tests/warm-collab.ps1` 测试安装、增量升级、故障恢复、卸载、重装与回滚。可附加 `-PreviousKit <旧版套件绝对路径>`，从该版本的默认安装开始升级。`tests/v2-provenance.ps1` 另行验证已有本地链接的生命周期。

历史验证记录（macOS、PowerShell 7.7.1、官方 DSH 0.3.0-rc.2，详见 [验证说明](docs/verification.md)）：
- `tests/audit.py` 通过；官方 Host 隔离 RPC 冒烟：core-only 11 bundle / core+opencode 12 bundle 的所有声明 rows active，0 failed；
- 临时 `DSH_HOME` 下公开脚本真实跑通：fresh core-only、增量 core+opencode、增量 core+pet（官方 Electron 45.1.0 mac 归档 sha 匹配、内部 symlink 保留）、重复安装幂等、Verify、卸载 opencode/pet、重装 pet、Rollback 回首次前空状态。

Windows 上请分别使用 Windows PowerShell 5.1 和 PowerShell 7 运行 `tests/v2-pure.ps1`，覆盖 ASAR、路径预算、Junction 及回滚故障注入。运行完整集成测试时若临时目录过长，可将 `$env:DSH_KIT_TEST_ROOT` 设为短且可写的绝对目录，脚本会在其中创建独立的随机测试目录。

**验证边界：** GitHub Actions 在 `main` 上运行 static / windows-static / macos-static（static 与 pure tests；Windows 含 PowerShell 5.1/7 和 voice migration）。2026-12-20 已在 Windows x64 本地隔离 `DSH_HOME` 用 Windows PowerShell 5.1.26100.10248 与 PowerShell 7.7.1 实测通过 `official-home-install.ps1`、`v2-provenance.ps1`、`warm-collab.ps1`、`upgrade-v203.ps1`（DSH `0.3.0-rc.4`）与 `upgrade-v14.ps1`（解包的官方 `0.3.0-rc.2`），详见 [验证说明](docs/verification.md)；图形界面 / 桌宠交互点击与完整 EGM 故障注入矩阵仍不在本轮自动化范围内，macOS/Linux 静态复检以推送后的 CI 为准。
