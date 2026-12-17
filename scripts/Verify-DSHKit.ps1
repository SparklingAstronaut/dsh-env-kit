param([string]$DshHome,[string]$DshExe)
. "$PSScriptRoot\Common.ps1"
trap { Write-Host ''; Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json')
Assert-Hash (Join-Path $KitRoot $manifest.payload.file) $manifest.payload.sha256
$DshExe=Resolve-DshExe $DshExe; Assert-Host $DshExe $manifest
$DshHome=Assert-KitHomeSafe (Resolve-DshHome $DshHome)
$markerPath=Join-Path $DshHome '.env-kit.json'
if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { throw '这个 DSH 数据目录没有 v2 套件安装记录。旧 v1 环境请先运行 Install-DSHKit 升级；不要用旧版校验器冒充 v2。' }
$marker=Read-Json $markerPath
if ($marker.layout -ne 'official-home' -or -not $marker.version -or [Version]($marker.version.Split('-')[0]) -lt [Version]'2.0.0') { throw '不是 v2 marker；旧版请先升级或使用旧版校验。' }
if ($marker.platform -ne (Get-KitPlatform)) { throw "platform mismatch: $($marker.platform)" }
$null=Test-KitInstalled $DshHome $manifest @($marker.components)
if (@($marker.components) -contains 'pet') {
    $einfo=$manifest.companion.electron.$($marker.platform); $exe=if($marker.platform -eq 'darwin-arm64'){Join-Path $DshHome 'companions/whale-desktop/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron'}else{Join-Path $DshHome 'companions/whale-desktop/node_modules/electron/dist/electron.exe'}
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw '桌宠 Electron 运行组件缺失，请重新运行安装。' }
    if ($marker.platform -eq 'darwin-arm64') {
        & /bin/test -x $exe
        if ($LASTEXITCODE -ne 0) { throw '桌宠 Electron 不可执行。' }
    }
}
Write-Output "检查通过：官方 DSH $($manifest.hostVersion) + 组件 $($marker.components -join ', ')；插件 $(@($marker.installedPlugins).Count) 个；平台 $($marker.platform)。"
if ((Test-Member $marker 'linkedWarmCollab') -and $marker.linkedWarmCollab) { Write-Output '暖流使用外部本地链接，仅检查注册与包名，不校验套件版文件哈希。' }
if ($marker.lockState -eq 'needs-regeneration') { Write-Output '提示：存在 kit 外第三方依赖，活动 pnpm-lock.yaml 已暂不保留（needs-regeneration）；请让 DSH 插件管理器 / pnpm 重建一次。' }
Write-Output '这里只检查文件、版本与 pin；登录、API Key、模型和语音需要你在 DSH 里实际试一次。'
