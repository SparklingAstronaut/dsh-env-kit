# 来源与许可

新增安装、验证、启动和恢复脚本按根目录 MIT 许可提供。第三方组件保留各自许可，根目录许可不覆盖第三方权利。

`third-party.json` 列出了生产包的名称、版本、仓库信息和许可文件路径；原有 LICENSE、COPYING、NOTICE 与作者信息保留在插件压缩包内。

本地定制扩展包括任务完成提醒与桌宠联动。它们的套件副本包含相应 MIT 许可文件；本套件的发布不改变各第三方原有许可和署名。1.4.0 起不再随套件分发已被官方语音输入取代的 `dsh-gemini-voice` 与 `dsh-voice-router`。

`superpowers-dsh` 0.5.0 的 package.json 声明 MIT，但其 npm 包和当前移植仓库没有独立 LICENSE 文件。套件保留该声明及来源，并补附原项目 obra/superpowers 的 MIT 许可（Copyright 2025 Jesse Vincent）；这不是代替移植作者作出的额外授权。

`dsh-ego-browser` 0.17.2 来自 omdsh-dev/dsh-ego-browser，许可是 GPL-3.0-only，随包保留完整 LICENSE。其依赖 `schemastery` 3.18.0 的 package.json 声明 MIT，但未附独立 LICENSE 文件；`cosmokit` 1.8.1 为 MIT 并附 LICENSE。套件保留这些声明、来源与许可文件，不改变各第三方的原有许可。

`fastdom`、`strictdom` 的完整 MIT 条款原在 README，已原样整理为 LICENSE 文件，README 仍保留。桌面伴侣保留 whale-girl 的 MIT 许可。Electron 独立下载包保留其 LICENSE 和 Chromium 第三方许可。

官方 DSH 软件不包含在此套件中；使用者需要另行安装并遵守其条款。模型权重、语音模型和本地推理引擎也不包含在套件中。

dsh-deepseek-chat 来自 xingxingbk-git/dsh-deepseek-chat。自套件 1.2.0 起使用上游正式发布的 0.3.0 归档，保留上游 README、仓库信息及预编译产物；该版本未声明 package.json license 字段，也未提供独立 LICENSE，本套件 MIT 许可不授予该第三方组件的额外权利。

whale-girl 来自 vlln/whale-girl（MIT），本套件使用 SparklingAstronaut/whale-girl fork 的 DSH 0.3 路由匿名兼容补丁；dsh-suggest-ghost 来自 dsh-plugin-collection/dsh-suggest-ghost（MIT），本套件使用 SparklingAstronaut/dsh-suggest-ghost fork 的 DSH 0.3 兼容、去发光、Cordis 根上下文兼容与多会话建议保留补丁。两个补丁包均保留原项目的 MIT LICENSE。

## 2.0.0

2.0.0 的 `third-party.json` 覆盖共享 payload 的 89 个顶层生产包（含传递依赖）。新增纳入的组件：`@tt-a1i/archify-dsh`（MIT，含 Archify 技能及其第三方声明）、`dsh-egm`（Apache-2.0，本地 DSH 0.3 fork，保留 LICENSE/NOTICE，打包排除 tests/backups/.git 与本地工作文档）、`dsh-quota-dashboard`（MIT）、`dsh-opencode-go`（MIT）及其依赖闭包（`@opencode/ai`、`@opencode/schema`、`undici`、AWS SDK/Smithy、google-auth-library 等，各自保留版本与许可文件）。`dsh-whale-desktop-integration` 1.1.7 为 kit 2.0.0 共享源码重打包（MIT），桌面伴生应用保留 whale-girl MIT 许可。

`dsh-computer-use-win` 不再分发；私有 `@local/dsh-anchored-standard-preset` 不在公开 kit 中。

## 暖流 · Warm Collab

可选插件 [dsh-warm-collab](https://github.com/SparklingAstronaut/dsh-warm-collab) 0.1.1，独立仓库提交 `15c98e807b625f654d22541b08a518f1e7bb89c3`。Copyright (c) 2026 Warm Collab contributors。套件仅分发运行文件和 MIT LICENSE，未打包评测数据。
