# 验证记录

## 2026-12-20 Windows 修复与复验（通过，仅隔离文件级验收）

环境：Windows x64、Windows PowerShell `5.1.26100.10248` 与 PowerShell `7.7.1`、Electron `electron-v45.1.0-win32-x64.zip`（SHA-256 `55eaba17…2ccbe2`，158,224,448 字节）。所有测试均在隔离短路径根 `C:\kt`（`$env:DSH_KIT_TEST_ROOT='C:\kt'`）下的随机 `DSH_HOME` 运行，未触碰真实 profile。`official-home-install`、`v2-provenance`、`warm-collab`、`upgrade-v203` 使用本机已安装的官方 DSH `0.3.0-rc.4`（按预期提示与基准 `0.3.0-rc.2` 不同）；`upgrade-v14` 因 v1.4.0 严格校验基准版本，使用从官方 `0.3.0-rc.2` 安装包隔离解包的 `DeepSeek Harness.exe` 与 `resources/app.asar`（验证后已删除）。

修复内容：

- **PowerShell 5.1 空值序列化与 StrictMode 修复**：`scripts/Install-DSHKit.ps1`、`scripts/Common.ps1`、`scripts/Uninstall-DSHKit.ps1` 的 `companionState` 缺失分支补齐 `else { $null }`，避免 PowerShell 5.1 将 AutomationNull 序列化为 `{}` 导致 `Assert-CompanionState` 失败；`New-KitSnapshot` 增加 `version` 成员检查。
- **Windows 并行快照/复制/删除/校验优化（`DshKitWinFast`）**：在 `scripts/Common.ps1` 增加仅 Windows 编译执行的 C# 5.0 辅助类（macOS/Linux 不编译不调用），并采用 Win32 `CreateFileW`（`FILE_FLAG_OPEN_REPARSE_POINT`、目录句柄不共享 `FILE_SHARE_DELETE`）、`GetFileInformationByHandle` 与 `SetFileInformationByHandle`（`FileDispositionInfo` / 句柄级清除 `ReadOnly`）防链接跟随与目录替换竞态；`Test-KitInstalled` 在读取 `package.json`/归档前拒绝链接并单遍并行校验哈希。完整生命周期测试从此前 >30 分钟未完成降至约 5–7 分钟并 exit 0。
- **`tests/upgrade-v14.ps1` 与 `tests/v2-pure.ps1` Windows 兼容修复**：`upgrade-v14.ps1` 支持 `$env:DSH_KIT_TEST_ROOT`、将 `$Candidate` 默认值移出 `param(...)`（避开 PS 5.1 `$PSScriptRoot` 为空）、在 Windows PS 7 下用 `powershell.exe` 运行仅兼容 PS 5.1 的 v1.4.0 旧安装器、对 Windows 子进程统一传 `-ExecutionPolicy Bypass`，并在 `IntermediateKit` 分支校验 `缺少 companionState` 诊断；`v2-pure.ps1` 回滚子进程补齐 Windows `-ExecutionPolicy Bypass`，并新增 `companionState` null 序列化、`Get-TreeDigest` 校验和一致性、`Copy-Tree`/`Remove-Tree` 嵌套 Junction 保护、`VerifyFileHashes` 匹配字节 Junction 祖先拒绝及 `ReadOnly` 文件覆盖/删除回归。

| 项目 | PowerShell 5.1.26100.10248 | PowerShell 7.7.1 |
|---|---|---|
| PS 5.1 AST 语法检查（`scripts/*.ps1`、`tests/*.ps1`，12 文件） | PASS（exit 0） | — |
| `python tests/audit.py` / `python tools/run-plugin-tests.py` | PASS：10,518 文件、17 插件、6 组件、32 选区 lock、89 顶层第三方包、0 发现；插件回归 34/34 | — |
| `tests/v2-pure.ps1` / `tests/voice-migration.ps1` | PASS（exit 0） | PASS（exit 0） |
| 定向 Win32 链接与句柄锁定探针 | PASS：`Test-KitInstalled` 拒绝指向匹配字节的 Junction 插件目录（`@tt-a1i/archify-dsh`）；句柄锁定期间 `Directory.Move` 被阻止 | — |
| `tests/official-home-install.ps1 -ElectronArchive <win32-x64>`（DSH `0.3.0-rc.4`） | PASS（exit 0，初跑 `313.2s`；加固后复跑 `312.6s`） | PASS（exit 0，初跑 `282.3s`；加固后复跑 `436.3s`） |
| `tests/v2-provenance.ps1`（DSH `0.3.0-rc.4`） | PASS（exit 0，初跑 `296.4s`；加固后复跑 `243.9s`） | PASS（exit 0，`337.9s`） |
| `tests/warm-collab.ps1`（DSH `0.3.0-rc.4`） | PASS（exit 0，`343.2s`） | PASS（exit 0，`295.6s`） |
| `tests/upgrade-v203.ps1 -PreviousKit C:\kt\prev203\dsh-env-kit -ElectronArchive <win32-x64>`（DSH `0.3.0-rc.4`） | PASS（exit 0，初跑 `172.1s`；加固后复跑 `174.8s`） | PASS（exit 0，`167.1s`） |
| `tests/upgrade-v14.ps1 -PreviousKit C:\kt\prev140\dsh-env-kit -ElectronArchive <win32-x64>`（解包官方 `0.3.0-rc.2`） | PASS（exit 0，显式 `-Candidate` `69.9s`；默认参数 `78.9s`） | PASS（exit 0，默认 `65s`；`-ExplicitPet -CheckReadoption` `100.2s`） |

**已知边界与说明**：

- 本次仅验证文件、版本、哈希、快照、安装/升级/卸载/回滚及句柄防竞态逻辑，未进行图形 DSH / Electron 桌宠界面交互点击，也未在本机创建文件级 SymbolicLink（需管理员权限；代码已用 `FILE_FLAG_OPEN_REPARSE_POINT` 拒绝所有 reparse point）。
- 既有的快照 `format: 1` 使用宿主 `ConvertTo-Json -Compress` 生成摘要：Windows PowerShell 5.1 与 PowerShell 7 对 `'`, `&`, `<`, `>` 的默认转义不同（当前载荷 10,518 文件与 Electron 73 文件均不含这些字符）；为保持与已发布 v2.0.x 快照兼容，本轮未更改 `format: 1`。
- `AGENTS.md`（3759 字节）在隔离安装与静态审计范围内验证，未做付费账号在线探测；macOS/Linux 静态复检以推送后的 GitHub Actions 为准。
- 第二、三轮对抗复审后的增量加固（`NumberOfLinks > 1` 硬链接拒绝、受管根 `PinAncestorsFromAnchor`/`EnsurePinnedParentDir` 祖先句柄锁定、独立文件复制/`-Move`/根链接复制统一走锚定句柄校验、句柄锁定期内联执行链接复制回调，以及 `Test-KitInstalled` 以 `$DshHome` 为锚并通过剥离 UTF-8 BOM 的 `Read-JsonNoFollow`/`VerifySingleFileHash`/`VerifyFileHashes` 校验清单与归档）已通过 `v2-pure.ps1`（PS 5.1 与 PS 7.7.1 含上述全部回归）、`voice-migration.ps1`（PS 5.1 与 PS 7.7.1）、PS 5.1 语法检查、`audit.py` 与 `run-plugin-tests.py`（34/34）；上表完整生命周期与升级耗时为这组增量加固紧前的同日实测结果（未再次重跑耗时约 20 分钟的全生命周期矩阵）。第四轮复审确认全部 `critical`/`high` 与关键 `medium` 项关闭；另跳过两项非核心 `medium` 边缘项（流复制未保留 NTFS ADS/时间戳/只读位，删除只读硬链接会清除外部别名只读位）。

## 2.0.4 四插件适配持久化（2026-12-18）

环境：macOS arm64、PowerShell 7.7.1、Node.js v26.0.0、官方 DSH 0.3.0-rc.4（套件测试基准仍为 0.3.0-rc.2，版本提示按预期出现）。所有安装/迁移测试只使用 macOS `/private/tmp` 下的随机 `DSH_HOME`；未用真实用户 profile 运行安装脚本。

| 检查 | 结果 |
|---|---|
| 适配前官方 v2.0.3 固定包基线（同一轮修复材料实测） | 配额余额主钱包 4/6 通过、2 失败（零余额钱包排在首位时误选）；鲸鱼宠物庆祝/记账 2/23 通过、21 失败。证明旧公开文件确有回归。 |
| `python3 tests/audit.py` | PASS，退出 0：10,518 文件、17 插件、6 组件、32 选区 lock、89 顶层第三方包，0 敏感/个人路径发现。新增精确核对 12 个适配文件 SHA-256、四 pin 的 `previousSha256`/新哈希/patchSource、32 份 lock 的 SHA-512 integrity、关键行为标记，并扫描 `docs/patches`、`tests/plugins`、新测试工具。 |
| `python3 tools/run-plugin-tests.py` | PASS，退出 0：只从新公开载荷临时隔离解出文件，运行 4 个测试文件共 **34/34**：余额主钱包 6 项、Go usage 契约 3 项（三窗口百分比、拒绝非法值、host/client 接入）、布局/启动静态合同 2 项、鲸鱼宠物 23 项。 |
| `AGENTS.md` 公开载荷规则（2026-12-20 更新） | PASS（静态审计）：`tests/audit.py` 核对载荷内文件为 3759 字节、SHA-256 `eaf3c7ce…e0e59f0d`，含工程纪律、Archify 及更新后的 EGM 路由（默认 `deepseek-account/deepseek-flash`/`max`；仅显式强评审时 Steps 5、7、9 用 `dsh-opencode-go/kimi-k3.1-pro`/`high`，Steps 6、8 仍用 DeepSeek），0 敏感/个人路径发现；公开默认 `profiles/desktop/cordis.patch.yml` 已启用 `subagent-model-selection-settings` 并放行 DeepSeek 与 Kimi 两条路由，审计对此加了精确断言；`python tests/audit.py` exit 0，`python tools/run-plugin-tests.py` 34/34，`tests/v2-pure.ps1` PASS。组件清单确认只有 `opencode` 组件含 `dsh-opencode-go`，默认 `core` 不含；强评审须选择该组件并配置 OpenCode Go，默认 DeepSeek 路由不依赖它。2026-12-19 的安装器隔离验证（全新 `DSH_HOME` 写入 `AGENTS.md`、预置个人文件不覆盖）只覆盖旧 4049 字节版本；2026-12-20 的 Windows 全套件隔离复验已通过，见文首记录。 |
| pnpm 11.28.5 冻结锁物化（独立 QA 在隔离目录执行，新载荷的 canonical full lock：`core+opencode+pet+win-voice-notify+win-local-llm.yaml`） | PASS：`install --frozen-lockfile --ignore-scripts` 退出 0，按新载荷固定包与锁文件解析 91 个包，用时 1 分 28.3 秒；随后以 `--frozen-lockfile --ignore-scripts --offline` 在另一空目录重复物化退出 0、91/91 复用本机隔离 store、1.1 秒。验证未接触真实 DSH profile。 |
| `pwsh -NoProfile -File tests/v2-pure.ps1` | PASS，退出 0：组件选择/模块键、快照往返/篡改拒绝、pin 归属/共享引用/链接/原始归档及回滚故障注入。 |
| `pwsh -NoProfile -File tests/official-home-install.ps1`（无 ElectronArchive） | PASS，退出 0：用官方 DSH 0.3.0-rc.4 + 新载荷在隔离 `DSH_HOME` 完成 core 11 → 重复安装幂等 → +opencode 12 → +warm-collab 13 → Verify → v2.0.0 marker 升级保留组件 → Rollback；本项未安装桌宠/Electron。 |
| `pwsh -NoProfile -File tests/official-home-install.ps1 -ElectronArchive <macOS arm64 官方 Electron 45.1.0 归档>` | PASS，退出 0：在隔离 `DSH_HOME` 额外覆盖 core → +opencode → 预存用户桌宠副本后 +pet 14（官方 Electron SHA-256 精确匹配 `002b71ef…8b0f3b`、120,939,367 字节）→ 桌宠归属/异常快照拒绝 → 卸载 pet 保留 core/opencode 与用户副本 → 重装恢复 → warm-collab 15 → Verify → 整树 Rollback。只验证安装/卸载/恢复文件与进程可执行位，不是图形桌宠实机行为验收。 |
| `pwsh -NoProfile -File tests/upgrade-v203.ps1 -PreviousKit <从 v2.0.3 tag 导出的目录> -ElectronArchive <macOS Electron>` | PASS，退出 0：在隔离 `DSH_HOME` 先实际安装已发布 v2.0.3（core+opencode+pet，14 插件），核对四个旧 pin 为 `previousSha256`；篡改旧归档时被 `Refusing to overwrite an unverified archive` 在快照前拒绝且 marker 字节不变；恢复旧字节后升级到 v2.0.4，四个同名 pin 切换为新哈希、插件版本不变、组件保留、Verify 通过。此项覆盖发布前 fresh-install 测试漏掉的真实同版本升级路径。 |
| `pwsh -NoProfile -File tests/v2-provenance.ps1` | PASS，退出 0：既有本地链接安装/组件移除/回滚存活；overwritten 原版恢复、semver 冲突拒绝、created 模块闭包保留与 scoped 同 scope 处理。 |
| `pwsh -NoProfile -File tests/voice-migration.ps1` | PASS，退出 0：退役语音插件迁移不触碰无关 profile 数据。 |
| Windows x64 离线构建输入 | 官方 `electron-v45.1.0-win32-x64.zip` 下载后 SHA-256 精确等于 `55eaba17…2ccbe2`（158,224,448 字节）；离线包由 `tools/pack-release.py --electron-archive` 内嵌同一归档。2026-12-20 已在 Windows x64 隔离 `DSH_HOME` 上以 PS 5.1 与 PS 7.7.1 通过全套安装/升级/卸载/回滚脚本验证（见文首；不含图形界面点击验收）。 |

补丁归档与固定包来源、旧 pin 哈希及行为说明见 [便携修复](portability.md)。本轮没有重新宣称 Windows 实机验收、第三方作者评审通过或真实付费账号在线探测；第三方 PR 是独立贡献流程，不阻塞本套件发布。

## 2.0.2 升级回归

- 在装有官方 DSH 0.3.0-rc.2 的机器上，用 `pwsh -NoProfile -File tests/upgrade-v14.ps1 -PreviousKit <已解压的1.4.0目录> -ElectronArchive <本平台Electron归档>` 测试默认升级。另分别加上 `-ExplicitPet`、`-IntermediateKit <已解压的2.0.1目录>` 和 `-CheckReadoption`，覆盖显式安装、中转升级修复和保留用户副本。
- Windows 分支调用旧版安装器。macOS 分支使用官方 1.4.0 的实际插件包，去除两个仅限 Windows 的插件，重建旧版安装记录并使用 macOS Electron。这项回放不能代替 Windows 实机验收。
- `tests/official-home-install.ps1` 在指定 Electron 归档时还会验证异常桌宠记录。暖流完整回归需向 `tests/warm-collab.ps1` 分别传入 `-PreviousKit`（2.0.0）和 `-ReleasedKit`（2.0.1）。

## 2.0.1 历史验证（2026-12-18）

- 本版只把可选暖流升到 0.1.1（`15c98e8`）：包含 `a3630f2` 的过期锁回收 TOCTOU 修复和稳定化后的回归测试；同时修复 v2.0.0→v2.0.1 升级被误判为 v1 legacy 的问题。
- `python3 tests/audit.py`：PASS，10,518 文件、17 插件、6 组件、32 选区 lock、89 顶层第三方包，0 敏感/个人路径发现。
- macOS arm64、PowerShell 7.7.1、官方 DSH 0.3.0-rc.2：`v2-pure.ps1`、`official-home-install.ps1 -ElectronArchive <官方 45.1.0 mac 归档>`（含模拟 v2.0.0 marker 的升级回归）、`v2-provenance.ps1`、`warm-collab.ps1`、`voice-migration.ps1` 均 PASS。
- 用已发布的 v2.0.0 ZIP 实装（`-WithOpenCode -WithWarmCollab`）→ 用 2.0.1 安装器升级：marker 2.0.1、components 仍为 core,opencode,warm-collab、originPolicy=first-v2-install、暖流 0.1.1，`Verify` 通过。
- 2.0.0 当时未验证的边界仍同上一节（Windows 完整生命周期未实机验证；CI 不运行本机生命周期测试）。

## 2.0.0 验证（2026-12-17 发布前复核）

- `python3 tests/audit.py`：PASS，10,518 文件、17 插件、6 组件、32 选区 lock、89 顶层第三方包，0 敏感/个人路径发现。
- macOS arm64、PowerShell 7.7.1、官方 DSH 0.3.0-rc.2：`tests/v2-pure.ps1`、`tests/v2-provenance.ps1`、`tests/official-home-install.ps1 -ElectronArchive <官方 45.1.0 mac 归档>`、`tests/warm-collab.ps1`、`tests/voice-migration.ps1` 均 PASS（临时 DSH_HOME，未触碰真实 profile）。
- GitHub Actions [run 50012879975](https://github.com/SparklingAstronaut/dsh-env-kit/actions/runs/50012879975)（`cc90bf7`）：static、windows-static、macos-static 均 success。windows-static 覆盖 PowerShell 5.1 语法+pure、PowerShell 7 ASAR/path/rollback pure 与 voice migration；不覆盖 Windows 的完整安装/卸载生命周期。
- 详细记录见文末「2.0.0 本地验证」。Windows 完整生命周期仍未被实机验证，不要将本记录解读为 Windows 实机验收通过。

## 1.4.0 移除第三方语音插件（2026-12-16）

| 项目 | 结果 |
|---|---|
| `python tests/audit.py`（3052 个文件、13 个插件、密钥与个人路径扫描） | 通过，0 项发现 |
| `tests/voice-migration.ps1`（PowerShell 7.7.1） | 通过：退役插件的依赖、启用项、文件、固定包、lock 与旧语音选择被移除；无关插件、设置保留；再次运行无操作 |
| 旧负载 lock 经 `Remove-RetiredKitLockEntries` 处理后 | 与新 `pnpm-lock.yaml` 逐字节一致 |
| 新负载解压后 `node tests/contracts.mjs` | 通过，91 项检查 |
| macOS DSH 0.3.0-rc.2 实际 catalog / 转写 | 两个旧 bundle 已卸载；speech catalog 选择 auto → deepseek-asr，`ready`；5.78 秒规范 WAV 的正式转写返回文本，约 1.65 秒 |
| Windows PowerShell 7 / 5.1 安装、撤销与包操作 | 1.4.0 当时的 GitHub Actions workflow 曾执行；2.0.0 的 workflow 改为 static/pure 测试 |

在 macOS PowerShell 7.7.1 上用临时路径兼容垫片运行 `tests/official-home-install.ps1` 也通过。本轮没有重新测试真实麦克风采集、DeepSeek 登录界面、本地 SenseVoice 模型下载或付费语音服务。

## 1.3.0 新增（2026-12-15，macOS 离线验证）

本轮只在 macOS 上完成了新增部分的离线检查，未在 Windows 上重跑 PowerShell 安装/撤销全量测试；Windows 结果见 GitHub Actions。

| 项目 | 结果 |
|---|---|
| `python tests/audit.py`（3074 个文件、15 个插件、密钥与个人路径扫描） | 通过，0 项发现 |
| 空目录 `pnpm install --frozen-lockfile --ignore-scripts`（pnpm 11.28.5） | 通过，能从 tarball 与锁文件还原 |
| DSH 0.3.0-rc.2 macOS：dsh-ego-browser 0.17.2 | 已加载；`ego_navigate` / `ego_snapshot` 实测 example.com |
| 官方 Custom plugin indexes + Awesome DSH Plugin 索引源 | 拉取成功；搜索 browser 返回 506 条 |
| 官方 Session search | 可用；本机 3 个 v0 旧会话的内联 file 块缺 `attachment`，会触发全局 `SESSION_QUERY_PERSISTENCE_FAILED`（上游讨论 #4811），隔离后恢复 |

## 1.2.0 适配 DSH 0.3.0-rc.2（2026-12-15 本地实测）

环境：Windows PowerShell 5.1 + PowerShell 工具进程，pnpm 11.28.5，官方 DSH 0.3.0-rc.2。载荷/安装检查均在临时目录进行，没有改动正在使用的 DSH 数据目录。

| 项目 | 结果 |
|---|---|
| `python tests/audit.py`（2991 个文件、14 个插件、密钥与个人路径扫描） | 通过，0 项路径/密钥发现 |
| `node tests/contracts.mjs <数据目录>` | 通过，101 项检查 |
| `tests/official-home-install.ps1`：只打开过一次的官方环境；已有设置、工程规则、其他插件的环境；重复安装；撤销 | 通过 |
| `tests/package-operations.ps1`：新增、卸载、空目录按锁文件重装、目录迁移、相对来源与篡改拒绝 | 通过 |
| 载荷中插件版本与本地 tarball 文件逐一比对 | 通过（14 个固定插件） |

本轮未在真实默认数据目录安装套件后重新启动 DSH 图形界面逐项点测；当前这 14 个插件版本已在同机的 DSH 0.3.0-rc.2 profile 中加载运行。下面的旧版本记录保留作历史证据。

## 1.1.0 官方目录安装（2026-11-12 实测）

环境：Windows PowerShell 5.1，官方 DSH 0.2.2-rc.1。全部在临时目录进行，没有改动任何正在使用的 DSH 环境。

| 项目 | 结果 |
|---|---|
| `python tests/audit.py`（新负载 14157 个文件、14 个插件、密钥与路径扫描） | 通过 |
| `tests/official-home-install.ps1`：只打开过一次的官方环境；已有设置、工程规则、其他插件的环境；重复安装；撤销 | 通过 |
| 以一份真实的官方 `profiles\desktop` 副本为目标运行 `Install-DSHKit.ps1` | 约 15 秒完成，14 个插件到位，原有 5 条设置保留并补上 3 条默认项 |
| 再次运行安装 | 提示已装好，不重复安装 |
| `Verify-DSHKit.ps1` | 通过；撤销后再运行按预期报未安装 |
| `Rollback-DSHKit.ps1` | `package.json` 与设置文件同安装前逐字节一致 |
| DSH 运行时拒绝安装与撤销 | 按预期拒绝 |
| DSH 自带包管理器 `plugin --profile desktop list` | 列出 14 个插件及正确版本 |
| DSH 配置解析（同一 profile 的副本） | 成功，14 个插件均出现在配置中 |

尚未覆盖：没有在真实的默认数据目录里启动 DSH 图形界面逐项点测；“已有其他插件”的合并只用模拟插件验证，没有用真实第三方插件联网验证。下面是 1.0.x 的历史记录。

2026-11-11：CHAT 使用基于作者 0.2.25 的 0.2.26 修复候选，PR #20 待作者处理。真实密码登录、聊天主页与历史显示、输入和清除草稿、CHAT/HARNESS 往返、刷新、完整退出重启恢复均已测试通过。最终重建包再次通过登录状态恢复和刷新。详见 [原因、来源与测试边界](chat-text-avatar-0.2.26.md)。

- 公开负载 14,157 个文件校验通过；14 个内置插件均有固定的相对安装来源、归档及哈希。未发现检查规则覆盖的个人路径或密钥。
- 其他 13 个公开插件的归档和自身文件与 1.0.4 一致，原有公开配置不变。本机 15 个插件共 971 个归档文件逐一匹配，其他插件文件、启用顺序和配置保持不变，Host 加载 CHAT 0.2.26 且无启用插件加载失败。
- 本机从空目录安装，再增加和卸载 dsh-prompt-history 1.11.2 后，全部 15 个内置插件文件仍与固定归档一致。
- 公共安装脚本在独立目录完成安装；新增/卸载插件、空目录重装、目录迁移、修改来源和文件的拒绝测试通过。没有启动新的测试桌宠。
- 设置图标、通知去重、猜字无发光及 Python 测试识别共 104 项检查通过。GitHub Actions 对发布提交重复执行公开负载、104 项检查及安装生命周期验证。

未在第二台实体电脑验证，也未重测所有账号类型、第三方重新授权或真实消息生成。旧设置浏览器测试存在与作者基线相同的 10 项失败，已在 PR 和修复记录注明。以下保留各旧版本当时的结果。

<details>
<summary>历史版本验收记录（以顶部当前结果为准）</summary>

# 1.0.4 同步作者 CHAT 正式版

2026-11-11：网页聊天改用作者 0.2.23 原始 npm 归档，其余 13 个插件保持 1.0.3 的内容。完整来源、代码检查和实际安装范围见 [同步记录](chat-upstream-0.2.23.md)。下方为各版本当时的历史记录。

# 1.0.3 全插件核对与遗漏修复

2026-11-11：公开套件 14 个插件 / 14,156 个负载文件，本机 15 个插件。完整发现、逐项版本来源表及本机有意差异见 [插件审计](plugin-audit-1.0.3.md)。

本机和套件各 104 项检查通过；公开包的新增/卸载、空目录重装、换路径重建、篡改拒绝及自定义规则保留通过。本机另实际从空目录安装 15 个固定包，再安装和卸载 dsh-prompt-history 1.11.2，970 个归档文件均保留。本机 Host 没有报告启用插件加载失败，五个导航栏目各一个可见图标。本轮没有新启动测试 Host 或桌宠。

旧虚拟宠物图标和旧公开 Python 测试识别规则均先复现失败，再以修正负载验证通过。语音仍是独立发布的 0.3.7；未重新宣称真实录音、模型推理或登录全部正常。GitHub Actions 对最终提交执行相同负载与安装操作测试。

# 1.0.2 持久修复与插件操作验收

环境：Windows x64，官方 DSH 0.2.2-rc.1，PowerShell 7，pnpm 11.28.5。日期：2026-11-11。

- 语音正式包 0.3.7 使用官方图标槽位，标签仅为文字。源码构建与 30 项自动测试通过；套件直接使用独立 Release 的同一 `.tgz`，版本、提交和 SHA-256 登记在 manifest。
- 14 个内置插件全部固定到相对路径安装包，188 个生产包、14,155 个负载文件通过哈希及敏感信息扫描。旧版 whale-girl 0.2.3 不能再按原版本号从 npm 获取，也由随包归档恢复。
- 实际使用官方插件管理器在新 home 安装 dsh-prompt-history 1.11.2，结果 applied；原有 14 个插件仍启用且没有报告加载失败，均显示不可常规更新。语音设置栏目只显示一个 SVG 图标。
- 将含新增插件的完整 home 复制恢复到另一条中文/空格路径，再通过官方插件管理器卸载 dsh-prompt-history，结果 applied。内置插件来源、内容、15 项界面与通知合同检查均通过，语音栏目仍只有一个图标。
- 恢复测试发现并修复 pnpm 记住旧绝对路径导致的 ERR_PNPM_UNEXPECTED_VIRTUAL_STORE。恢复脚本仅移除两个机器相关状态文件，让下一次操作从便携安装记录重建；不删除插件、设置或安装包。
- 自动回归实际执行新增/移除测试包、空目录冻结重装、移动已有依赖目录后再次新增/移除；并确认旧版语音来源及被覆盖的界面文件均会被拒绝。完整测试加入 GitHub Actions。
- Ghost 无发光补丁随固定包保留。使用实际发布 client.js 中的 GhostOverlay 构造器在真实浏览器中显示测试文字，计算样式为 text-shadow: none；没有执行模型预测请求。
- 新 home 的 Gemini 配置仍未配置，没有导入全局个人密钥。测试实例已停止。完整包安装会准备桌宠组件；本轮运行验收关闭了测试 home 的桌宠显示偏好。

这些结果来自同一台机器上的隔离环境。未重新测试真实麦克风、付费转写、模型推理或账号登录。该阶段尚未包含后续文字头像适配；套件 1.0.5 已完成对应修复与真实密码登录验证。

机器可读汇总：[persistent-fixes-verification.json](persistent-fixes-verification.json)。线上检查见 [GitHub Actions](https://github.com/SparklingAstronaut/dsh-env-kit/actions/workflows/verify.yml)。

# 1.0.1 Google 登录修复与版本固定验收

环境：Windows x64，官方 DSH 0.2.2-rc.1，PowerShell 7。日期：2026-11-11。

- 套件包含 14 个插件、188 个生产包、14,141 个文件。离线审计的文件哈希、本地修复包对应内容、敏感路径和密钥特征扫描全部通过。
- 在原公开负载上新增修复插件及其独立的 zod 4.6.6；原有 13,256 个文件字节不变，仅修改 profile 的 package.json 以登记新增插件。
- 在含中文和空格的新目录安装，官方 Host 的插件清单确认全部 14 个插件 active；原有 15 项图标、菜单与通知检查通过。
- 官方插件管理器报告修复插件 enabled=true、updatable=false；查询更新版本返回 not-updatable。修复包的 43 个发布文件与本机安装内容一致。
- 复制恢复到第二个中文/空格目录后，14 个插件再次全部 active；固定来源自动解析至新 home 内的修复包，仍拒绝常规更新。测试实例均已停止。
- 仅验证同一物理电脑上的隔离安装和路径变化。本次安装使用 SkipDesktopPet；没有重新执行真实 Google 登录、麦克风、付费云服务、本地模型或桌宠行为测试。此前本机 Google 登录已由用户完成并确认能聊天，不能据此替代另一台电脑的账号登录测试。

固定的是 fork 提交 4ba6ade65efc851bd2607501956fd2836060596b 构建的 0.2.22 候选包，不是已发布的 npm 正式版。该历史来源已在后续版本更新；当前套件的来源与实测结果见本页顶部和 manifest。

机器可读证据：[google-login-pin-verification.json](google-login-pin-verification.json)。线上结果见 [GitHub Actions](https://github.com/SparklingAstronaut/dsh-env-kit/actions/workflows/verify.yml)。

# 1.0.0 历史验收记录

环境：Windows x64，官方 DSH 0.2.2-rc.1，PowerShell 7，官方随附 Node 24.21.0。日期：2026-11-10。

这是同一台 Windows 电脑上的隔离目录恢复测试，模拟新 home 和路径变化；未声称已在另一台物理电脑或另一个 Windows 用户账号测试。

| 检查 | 结果与证据 |
|---|---|
| 发布负载 | 13 个顶层插件、186 个生产包、13,257 个文件；SHA-256 清单逐项通过 |
| 脱敏 | 归档文件、敏感路径和常见密钥特征扫描通过；不包含用户会话、凭据、运行缓存、日志或权重 |
| 新目录安装 | 在含中文和空格的全新路径安装成功；插件离线恢复，桌宠使用校验过的官方 Electron 压缩包 |
| 实际加载 | 官方 Host 的 `pluginInventory/list` 返回全部 13 个插件 active；Doublecheck 两个模块均 active |
| 干净语音配置 | 新环境的 Gemini 与语音路由接口均返回 configured=false，没有沿用原环境的旧密钥 |
| 桌面宠物 | 新 home 的桌宠控制接口返回 running=true、error 为空 |
| 图标和通知 | 15 项行为断言通过：三个官方图标注册、纯文字标签、通知去重、Ghost 无发光、语音目录隔离 |
| 重复安装 | 校验成功，用户修改的测试设置文件哈希未变 |
| 拒绝错误输入 | 已有普通目录、缺失官方程序、错误 DSH 版本、损坏归档、ZIP 路径穿越均被拒绝；未覆盖目标 |
| 运行中保护 | 测试实例运行时，回滚脚本拒绝执行 |
| 本地模型 | 新环境首次创建通用供应商成功；实际启动已有本地推理引擎，HTTP 推理返回精确内容 `391`；随后停止，测试端口关闭 |
| 回滚与换路径恢复 | 回滚保留原备份；复制至第三个中文/空格路径后，13,462 个文件内容完全一致（仅安装元数据允许更新）。再次启动后 13 个插件 active，字号设置、本地供应商和桌宠状态均恢复 |

本地模型测试使用本机已有的模型和引擎，只把路径写进私有测试 home；这些路径和文件没有进入发布套件。该次推理通过新控制器启动的 OpenAI 兼容接口完成，没有把它表述为一次新环境内的完整聊天/UI 测试。

本次没有真实录音或付费云端转写测试，没有替接收者安装 GPU 驱动/模型，没有测试未来 DSH 版本。语音提醒做了事件触发逻辑检查，未把系统实际扬声器播放当作已验收项目。

新套件解决了隔离测试发现的长路径解压、Electron 启动环境变量、旧语音共享配置、本地模型首次注册问题。最终需使用 PowerShell 7；Windows PowerShell 5.1 会被明确拒绝。

线上 CI 的最新结果见 [GitHub Actions](https://github.com/SparklingAstronaut/dsh-env-kit/actions/workflows/verify.yml)，与上述本地验收分开记录。验收会话没有 DSH 原生 doublecheck 工具，采用实际命令与测试结果记录，没有声称运行过原生 `/gate run`。

机器可读汇总见 [verification-results.json](verification-results.json)。测试结束后隔离实例和模型服务均已停止；测试与恢复备份保留在私有工作目录，未放入发布包。

</details>

## 2.0.0 本地验证（2026-12-17，macOS arm64，pwsh 7.7.1，官方 DSH 0.3.0-rc.2）

- `python3 tests/audit.py`：PASS，10,518 文件、17 插件、6 组件、32 选区 lock、89 顶层第三方包，0 敏感/个人路径发现。
- `tests/v2-pure.ps1`：PASS（组件选择、模块键、快照往返与篡改拒绝）。
- `tests/official-home-install.ps1 -ElectronArchive <官方 45.1.0 mac 归档>`：PASS（fresh core 11 → 幂等 → +opencode 12 → +pet 14 → Verify → 卸载 pet → Verify → Rollback 回首次前空状态）。使用临时 `DSH_HOME`、公开脚本子进程、`-Force`；未触碰真实 profile。
- `tests/v2-provenance.ps1`：PASS（overwritten `undici` 原版恢复、semver 冲突拒绝且无改动、created 模块被外部 dependencies/peer 闭包保留并 demote、scoped 同 scope 用户包保留）。
- `tests/warm-collab.ps1`：PASS（fresh + upgrade；warm-collab 安装、已选保留、卸载、故障注入恢复、重装、Rollback）。
- `tests/voice-migration.ps1`：PASS。
- 手动/公开脚本场景验证（未纳入自动化）：official-v1 marker 升级 `originPolicy=pre-v2-upgrade` 且 Rollback 逐字节恢复旧 `.env-kit.json`；preexisting companion 卸载恢复原件、用户修改后重装更新 originalBackup、再卸载保留新偏好；安装 failpoint `AfterCompanionSwap` 自动恢复事务前空树；kit-created companion 卸载/重装运行数据延续。
- 真实本机：官方 `plugin_manager remove_bundle` 卸载 `@local/dsh-anchored-standard-preset` 返回 `application: applied`；package.json 依赖 15→14，bundle 与 pnpm-lock 无 anchored 引用；官方留下的 node_modules symlink 单独 unlink；源目录及历史 legacy 备份副本已永久删除。
- **官方 Host RPC 冒烟（通过）**：在隔离临时 DSH_HOME 把安装后的 `profiles/desktop` 复制为非保留名 `kit-smoke-core` / `kit-smoke-opencode`，用官方 CLI `dsh --profile <alias> --no-open --port 0 --host 127.0.0.1` 启动并解析完整认证 URL，调用 `pluginInventory/list` 与 `pluginManager/listBundles`；core-only 11 个第三方插件 bundle 的全部声明 rows 均 active、无 diagnostic；core+opencode 12 个 bundle 全部 active（entries 263、active 233、failed 0）；未安装可选/退役插件未加载。
- **验证边界**：Windows 完整安装/卸载/Electron 生命周期未实机验证（GitHub Actions 的 windows-static 只跑 PowerShell 5.1/7 的静态/pure 测试与 voice migration）；完整 EGM 故障注入矩阵未自动化；CI 不运行 `official-home-install.ps1`、`v2-provenance.ps1`、`warm-collab.ps1`（这些在本机 macOS 上实跑）。不要将本记录解读为 Windows 实机验收通过。
