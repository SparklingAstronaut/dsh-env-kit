param([string]$DshHome,[string]$DshExe,[switch]$Force,[string]$TestFailpoint)
. "$PSScriptRoot\Common.ps1"
trap { Write-Host ''; Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json'); $platform=Get-KitPlatform
$DshHome=Assert-KitHomeSafe (Resolve-DshHome $DshHome)
$markerPath=Join-Path $DshHome '.env-kit.json'
if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { throw '没有套件安装记录，无需撤销。' }
$marker=Read-Json $markerPath
if ($marker.version -ne $manifest.version -or $marker.layout -ne 'official-home') { throw '不是 v2 套件 marker；旧版请先升级。' }
if (-not $Force) { Assert-KitNotRunning $DshHome } else { Write-Warning '-Force 已跳过运行进程检查。' }
$origin=$marker.originBackup
$allowed=Join-Path $DshHome 'env-kit-backups'
$originFull=Full-Path $origin
if (-not $originFull.StartsWith((Full-Path $allowed)+[IO.Path]::DirectorySeparatorChar,[StringComparison]::Ordinal)) { throw "非法 origin 备份路径：$origin" }
Assert-HomeBackup $DshHome $originFull
$s=Read-Json (Join-Path $originFull 'snapshot.json')
$lockPath=Join-Path $DshHome '.env-kit.lock'
try { $lockStream=[IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) } catch { throw '另一个套件事务正在运行。' }
$started=$false; $safety=$null; $v2Bytes=[IO.File]::ReadAllBytes($markerPath)
try {
    $safety=New-KitSnapshot $DshHome
    if ($TestFailpoint -eq 'RollbackBeforeSwap') { throw 'TestFailpoint: RollbackBeforeSwap' }
    $started=$true
    Restore-KitSnapshot $DshHome $originFull
    if ($TestFailpoint -eq 'RollbackAfterTreeBeforeMarker') { throw 'TestFailpoint: RollbackAfterTreeBeforeMarker' }
    if ($s.markerKind -eq 'official-v1') { Copy-Item -LiteralPath (Join-Path $originFull 'marker.bin') -Destination $markerPath -Force } elseif ($s.markerKind -eq 'v2') { Copy-Item -LiteralPath (Join-Path $originFull 'marker.bin') -Destination $markerPath -Force } else { Remove-Item -LiteralPath $markerPath -Force }
    if ($TestFailpoint -in @('RollbackBeforeVerify','RollbackMarkerWriteFail')) { throw "TestFailpoint: $TestFailpoint" }
    Write-Output "已回滚到：$(if($marker.originPolicy -eq 'pre-v2-upgrade'){'v2 升级前（不保证首次 v1 安装前的更早状态）'}else{'首次 v2 安装前'})。"
    Write-Output "带插件/后改的 profile 与受管文件已移入 origin 快照的 current-after：$originFull"
    Write-Output '公共 skills、AGENTS.md、companion 按首次 v2 前状态恢复/移除；登录与聊天记录不在本套件受管范围。'
} catch {
    $reason=$_.Exception.Message
    if ($started -and $safety) { try { Restore-KitSnapshot $DshHome $safety; [IO.File]::WriteAllBytes($markerPath,$v2Bytes); $u='已撤销本事务恢复，回到回滚前状态。' } catch { $u="回滚撤销失败：$($_.Exception.Message)。rollback safety=$safety" } } else { $u='尚未变更 live。' }
    throw "回滚失败：$reason $u"
} finally { if ($lockStream) { $lockStream.Dispose(); try { Remove-Item -LiteralPath $lockPath -Force } catch {} } }
