param(
    [string]$DshExe,[string]$DshHome,[string]$ElectronArchive,[string[]]$Components,
    [switch]$WithOpenCode,[switch]$WithWarmCollab,[switch]$WithPet,[switch]$WithVoiceNotify,[switch]$WithLocalLlm,[switch]$WithWindowsExtras,[switch]$SkipDesktopPet,
    [switch]$Force,[string]$TestFailpoint
)
. "$PSScriptRoot\Common.ps1"
trap { Write-Host ''; Write-Host $_.Exception.Message -ForegroundColor Red; Write-Host $_.ScriptStackTrace; exit 1 }
$manifest = Read-Json (Join-Path $KitRoot 'manifest.json')
$platform = Get-KitPlatform
$DshExe = Resolve-DshExe $DshExe
$null=Assert-Host $DshExe $manifest
$DshHome = Assert-KitHomeSafe (Resolve-DshHome $DshHome)
if (-not $Force) { Assert-KitNotRunning $DshHome } else { Write-Warning '-Force 已跳过运行进程检查；仅应作用于隔离测试/明确危险覆盖。' }
$requested = @(Get-SelectedComponents $platform $Components $manifest -WithOpenCode:$WithOpenCode -WithWarmCollab:$WithWarmCollab -WithPet:$WithPet -WithVoiceNotify:$WithVoiceNotify -WithLocalLlm:$WithLocalLlm -WithWindowsExtras:$WithWindowsExtras -SkipDesktopPet:$SkipDesktopPet)
$archive = Join-Path $KitRoot $manifest.payload.file
Assert-Hash $archive $manifest.payload.sha256
$null = New-Item -ItemType Directory -Path $DshHome -Force
$lockPath = Join-Path $DshHome '.env-kit.lock'
try { $lockStream = [IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) } catch { throw '另一个套件事务正在运行（.env-kit.lock 已存在）。' }
$profileDir = Get-ProfileRel $DshHome; $packagePath = Join-Path $profileDir 'package.json'; $markerPath = Join-Path $DshHome '.env-kit.json'
$stage = Join-Path $DshHome ('.kit-stage-' + [guid]::NewGuid().ToString('N').Substring(0,8)); $backup = $null; $oldMarkerBytes = $null; $oldMarkerText = $null; $changed = $false
try {
    $oldMarker = $null; $oldMarkerText = $null; $hadProfileBefore = Test-Path -LiteralPath $packagePath -PathType Leaf
    if (Test-Path -LiteralPath $markerPath -PathType Leaf) { $oldMarker = Read-Json $markerPath; $oldMarkerText = [IO.File]::ReadAllText($markerPath) }
    $existing = $null; if (Test-Path -LiteralPath $packagePath -PathType Leaf) { $existing = Read-Json $packagePath }
    $compPath=Join-Path $DshHome 'companions/whale-desktop'
    $oldComp=if (Test-Member $oldMarker 'companionState') { $oldMarker.companionState } else { $null }
    $previousV2=(Test-Member $oldMarker 'components') -and $oldMarker.layout -eq 'official-home'
    $repairLegacy=$previousV2 -and $oldMarker.components -contains 'pet' -and $null -eq $oldComp
    if ($repairLegacy) {
        # Only adopt an orphaned pet when its v1 origin can be verified.
        if ($oldMarker.originPolicy -ne 'pre-v2-upgrade' -or
            $oldMarker.pluginProvenance.'whale-girl'.state -ne 'legacy-kit' -or
            $oldMarker.pluginProvenance.'dsh-whale-desktop-integration'.state -ne 'legacy-kit') {
            throw '缺少 companionState，无法确认原桌宠归属，已停止安装。'
        }
        Assert-HomeBackup $DshHome $oldMarker.originBackup
        $origin=Read-Json (Join-Path $oldMarker.originBackup 'snapshot.json')
        if ($origin.markerKind -eq 'official-v1') {
            $v1=Read-Json (Join-Path $oldMarker.originBackup 'marker.bin')
            if ($v1.version -notlike '1.*' -or $v1.desktopPet -ne $true) { throw '原始记录无法确认旧版桌宠归属。' }
        } elseif ($origin.markerKind -ne 'absent' -or !(Test-Path -LiteralPath (Join-Path $DshHome '.env-kit-mac.json'))) {
            throw '缺少旧版桌宠迁移记录。'
        }
        if (!$origin.targets.'companions/whale-desktop'.existed) { throw '原快照没有旧版桌宠。' }
    }
    $refreshPet=$previousV2 -and $oldMarker.components -contains 'pet' -and
        ($repairLegacy -or $oldComp.sourceDigest -ne $manifest.companion.sourceDigest -or !(Test-ElectronRuntime $DshHome $platform))
    $pinActions=@(Get-OldPinActions $DshHome $oldMarker $manifest $existing)
    if ($oldMarker -and $oldMarker.version -eq $manifest.version -and $oldMarker.payloadSha256 -eq $manifest.payload.sha256 -and $oldMarker.platform -eq $platform) {
        $missing = @($requested | Where-Object { @($oldMarker.components) -notcontains $_ })
        if (-not $missing.Count -and !$refreshPet) {
            $null=Test-KitInstalled $DshHome $manifest @($oldMarker.components)
            if ($pinActions.Count) {
                $backup=New-KitSnapshot $DshHome
                $changed=$true
                $done=@(Invoke-OldPinActions $pinActions $profileDir $existing $oldMarker)
                Set-Member $oldMarker pinCleanup $done
                $oldMarker.backup=$backup
                Write-Json $markerPath $oldMarker
                if ($TestFailpoint -eq 'AfterMarkerWrite') { throw 'TestFailpoint: AfterMarkerWrite' }
                Write-Output '已检查旧版套件归档。'
            } else { Write-Output '所选组件已安装且校验通过，无需重复安装。' }
            exit 0
        }
    }
    $legacyOfficial = ($oldMarker -and $oldMarker.version -ne $manifest.version -and $oldMarker.layout -eq 'official-home' -and -not $previousV2)
    $legacyMac = (-not $oldMarker) -and (Test-Path -LiteralPath (Join-Path $DshHome '.env-kit-mac.json') -PathType Leaf)
    $legacy = [bool]($legacyOfficial -or $legacyMac)
    $already = @('core'); $legacyOwned = @()
    if ($oldMarker -and ($oldMarker.version -eq $manifest.version -or $previousV2)) { $already = @($oldMarker.components) }
    elseif ($legacy -and $existing) {
        if ($legacyMac) { if ($existing.dshEnvKit -and $existing.dshEnvKit.plugins) { $legacyOwned = @($existing.dshEnvKit.plugins) } }
        else { $legacyOwned = @('dsh-better-sidebar','dsh-context','dsh-deepseek-chat','dsh-doublecheck','dsh-ego-browser','dsh-paste-spill','dsh-suggest-ghost','superpowers-dsh','dsh-voice-notify','dsh-local-llm-controller','dsh-whale-desktop-integration','whale-girl') }
        foreach ($c in @($manifest.components | Where-Object { $_.id -ne 'core' })) {
            if ($c.id -eq 'warm-collab') { continue }
            $all = $true; foreach ($cn in @($c.modules)) { $all=$false }
            foreach ($p in @($manifest.plugins | Where-Object { $_.component -eq $c.id })) { if (-not (Test-Member $existing.dependencies $p.name) -or -not (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $profileDir 'node_modules') $p.name) 'package.json') -PathType Leaf)) { $all=$false } }
            if ($c.id -eq 'pet') { $desktop = ($oldMarker -and (Test-Member $oldMarker 'desktopPet') -and $oldMarker.desktopPet) -or ($legacyMac -and (Read-Json (Join-Path $DshHome '.env-kit-mac.json')).desktopPet); if (-not $desktop -or -not (Test-Path -LiteralPath (Join-Path $DshHome 'companions/whale-desktop'))) { $all=$false } }
            if ($all) { $already += $c.id }
        }
    }
    $final = @($manifest.components | Where-Object { ($already -contains $_.id) -or ($requested -contains $_.id) } | ForEach-Object { $_.id })
    $final = @(Get-SelectedComponents $platform $final $manifest)
    # The final selection includes components inherited from older installations.
    $touchComp = ($final -contains 'pet') -and (!$oldComp -or !$oldComp.installed -or $refreshPet)
    $electronPath=$null
    $companionState=$oldComp
    if ($touchComp) {
        $einfo = $manifest.companion.electron.$platform
        if (-not $ElectronArchive) {
            $bundled = Join-Path (Split-Path $KitRoot -Parent) ('electron-v' + $einfo.version + '-' + $platform + '.zip')
            if (Test-Path -LiteralPath $bundled -PathType Leaf) { $ElectronArchive = $bundled }
        }
        if (-not $ElectronArchive) {
            $cache = Join-Path ([IO.Path]::GetTempPath()) ('electron-v' + $einfo.version + '-' + $platform + '.zip')
            if (-not (Test-Path -LiteralPath $cache -PathType Leaf) -or (Get-FileHash -LiteralPath $cache -Algorithm SHA256).Hash.ToLowerInvariant() -ne $einfo.sha256) {
                $cache = Join-Path ([IO.Path]::GetTempPath()) ('dsh-kit-electron-' + [guid]::NewGuid().ToString('N') + '.zip')
                Write-Output '下载桌宠 Electron 运行组件……'
                $old = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
                try { Invoke-WebRequest -UseBasicParsing -Uri $einfo.url -OutFile $cache } finally { $ProgressPreference = $old }
            }
            $electronPath = $cache
        } else { $electronPath = Full-Path $ElectronArchive }
        Assert-Hash $electronPath $einfo.sha256
        $liveExists=(Test-Path -LiteralPath $compPath) -or (Test-IsLink $compPath)
        $runtimeSource=$null; $liveFp=$null; if($liveExists){ $liveFp=Get-TreeDigest @(Get-KitTreeManifest $compPath) }
        $useLast = $false
        if (-not $liveExists -and $oldComp -and $oldComp.lastRuntimeBackup) { $useLast=$true }
        elseif ($liveExists -and $oldComp -and -not $oldComp.installed -and $oldComp.provenance -eq 'preexisting' -and $oldComp.lastRuntimeBackup -and $oldComp.restoredRuntimeFingerprint -and $liveFp -eq $oldComp.restoredRuntimeFingerprint) { $useLast=$true }
        if ($useLast) { Assert-HomeBackup $DshHome $oldComp.lastRuntimeBackup; $runtimeSource=Join-Path $oldComp.lastRuntimeBackup 'files/companions/whale-desktop' } elseif ($liveExists) { $runtimeSource=$compPath }
        if ($useLast -and !(Test-Path -LiteralPath $runtimeSource -PathType Container)) { throw '桌宠运行数据备份缺失' }
    }
    $linkedWarm = ($final -contains 'warm-collab') -and (Test-WarmCollabLink $profileDir $existing $oldMarker)
    if ($linkedWarm) { Write-Output '保留暖流本地链接，跳过套件副本。' }
    $finalPlugins = @(Get-ComponentPlugins $manifest $final $linkedWarm); $finalNames = @($finalPlugins | ForEach-Object { $_.name }); $finalModules = @(Get-ComponentModules $manifest $final)
    if ($script:KitIsWindows) {
        $packages = @{}
        foreach ($name in ($finalNames + $finalModules)) { $packages[$name] = $true }
        Assert-WindowsArchiveBudget $DshHome $archive $packages $touchComp
        if ($touchComp) { Assert-WindowsArchiveBudget $DshHome $electronPath $packages $true -Electron }
    }
    foreach ($plugin in $finalPlugins) {
        $pinPath=Join-Path $profileDir (Get-PinRel $plugin)
        if (Test-IsLink $pinPath) { throw "Refusing to overwrite linked pin: $pinPath" }
        if ($oldMarker -and (Test-Member $oldMarker 'pluginProvenance') -and
            (Test-Member $oldMarker.pluginProvenance $plugin.name) -and (Test-Path -LiteralPath $pinPath)) {
            # A same-name repack (for example v2.0.3 -> v2.0.4) may replace a pin only
            # when the bytes on disk are exactly the new pin or the previously
            # published pin digest recorded in the reviewed manifest. Local edits
            # and unknown archives are still refused before the transaction snapshot.
            $verifiedPin = Test-PinBytes $pinPath $plugin
            if (!$verifiedPin -and (Test-Member $plugin 'previousSha256')) {
                $verifiedPin = (Get-FileHash -LiteralPath $pinPath -Algorithm SHA256).Hash -eq ([string]$plugin.previousSha256)
            }
            if (!$verifiedPin -or $existing.dependencies.$($plugin.name) -ne $plugin.source) {
                throw "Refusing to overwrite an unverified archive: $pinPath"
            }
        }
    }
    $backup = New-KitSnapshot $DshHome
    $changed = $true
    if (-not $existing) { $existing = [pscustomobject]@{name='dsh-profile-desktop';private=$true;dependencies=[pscustomobject]@{};dsh=[pscustomobject]@{profile=[pscustomobject]@{bundles=@()}};dshEnvKit=$null} }
    if (-not (Test-Member $existing 'dependencies')) { Set-Member $existing 'dependencies' (New-Object PSObject) }
    if (-not (Test-Member $existing.dsh 'profile')) { Set-Member $existing.dsh 'profile' (New-Object PSObject) }
    $null = Remove-RetiredKitPlugins $profileDir $manifest
    if (-not (Test-Path -LiteralPath $profileDir)) { $null = New-Item -ItemType Directory -Path $profileDir -Force }
    if (-not (Test-Path -LiteralPath $packagePath)) { Write-Json $packagePath $existing }
    $existing = Read-Json $packagePath
    $oldMod = @{}; if ($oldMarker -and (Test-Member $oldMarker 'moduleProvenance')) { foreach ($prop in $oldMarker.moduleProvenance.PSObject.Properties) { $oldMod[$prop.Name]=$prop.Value } }
    $oldPlug = @{}; if ($oldMarker -and (Test-Member $oldMarker 'pluginProvenance')) { foreach ($prop in $oldMarker.pluginProvenance.PSObject.Properties) { $oldPlug[$prop.Name]=$prop.Value } }
    $oldDeps = @{}; if ($existing.dependencies) { foreach ($prop in $existing.dependencies.PSObject.Properties) { $oldDeps[$prop.Name]=$prop.Value } }
    $oldBundles = @($existing.dsh.profile.bundles)
    $pluginProv = [ordered]@{}
    foreach ($p in $finalPlugins) {
        if ($oldPlug.ContainsKey($p.name)) { $pluginProv[$p.name]=$oldPlug[$p.name]; continue }
        $depExisted=$oldDeps.ContainsKey($p.name); $dir=Join-Path (Join-Path (Join-Path $profileDir 'node_modules') $p.name) ''; $dirExisted=(Test-Path -LiteralPath $dir); $bundleExisted=$oldBundles -contains $p.name; $kitPinRel=$p.source -replace '^file:\./',''; $pinExisted=Test-Path -LiteralPath (Join-Rel $profileDir $kitPinRel)
        if (-not ($depExisted -or $dirExisted -or $bundleExisted -or $pinExisted)) { $pluginProv[$p.name]=[ordered]@{state='kit-created'} }
        elseif ($legacyOwned -contains $p.name) { $pluginProv[$p.name]=[ordered]@{state='legacy-kit';originalSpec=$(if($depExisted){$oldDeps[$p.name]}else{$null});originalBundleExisted=$bundleExisted;originalDirExisted=$dirExisted;kitPinRel=$kitPinRel} }
        else { $pluginProv[$p.name]=[ordered]@{state='preexisting';originalBackup=$backup;originalSpec=$(if($depExisted){$oldDeps[$p.name]}else{$null});originalBundleExisted=$bundleExisted;originalDirExisted=$dirExisted;kitPinRel=$kitPinRel;originalKitPinExisted=$pinExisted} }
    }
    $modProv = [ordered]@{}
    foreach ($m in $finalModules) {
        if ($oldMod.ContainsKey($m)) { $modProv[$m]=$oldMod[$m]; continue }
        $dir=Join-Path (Join-Path (Join-Path $profileDir 'node_modules') (Get-ModuleRelPath $m)) ''
        if (Test-Path -LiteralPath $dir) { $ver=(Read-Json (Join-Path $dir 'package.json')).version; $modProv[$m]=[ordered]@{state='overwritten';originalBackup=$backup;originalVersion=$ver;originalHash=(Get-TreeDigest @(Get-KitTreeManifest $dir));managedVersion=''} }
        else { $modProv[$m]=[ordered]@{state='created';originalBackup=$null;originalVersion=$null;originalHash=$null;managedVersion=''} }
    }
    Write-Output '[1/4] 解压共享 payload / Electron……'
    Expand-SafeZip $archive $stage
    if ($touchComp) { $edist = Join-Path $stage 'companions/whale-desktop/node_modules/electron/dist'; Expand-TrustedElectronArchive $electronPath $edist $platform }
    $null = New-Item -ItemType Directory -Path (Join-Path $profileDir 'node_modules') -Force
    $snm=Join-Path $stage 'profiles/desktop/node_modules'; $dnm=Join-Path $profileDir 'node_modules'
    Write-Output '[2/4] 复制所选组件文件……'
    foreach ($m in $finalModules) { $rel=Get-ModuleRelPath $m; $src=Join-Path $snm $rel; $dst=Join-Path $dnm $rel; $ver=(Read-Json (Join-Path $src 'package.json')).version; if($modProv[$m] -is [hashtable] -or $modProv[$m] -is [System.Collections.Specialized.OrderedDictionary]){$modProv[$m]['managedVersion']=$ver}else{Set-Member $modProv[$m] 'managedVersion' $ver}; if (Test-Path -LiteralPath $dst) { Remove-Tree $dst }; Copy-Tree $src $dst }
    foreach ($p in $finalPlugins) { $src=Join-Path $snm $p.name; $dst=Join-Path $dnm $p.name; if (Test-Path -LiteralPath $dst) { Remove-Tree $dst }; Copy-Tree $src $dst }
    $pinsDst=Join-Path $profileDir 'pinned-packages'; $null=New-Item -ItemType Directory -Path $pinsDst -Force
    foreach ($p in $finalPlugins) { $fn=Split-Path ($p.source -replace '^file:\./','') -Leaf; Copy-Item -LiteralPath (Join-Path $stage ('profiles/desktop/pinned-packages/'+$fn)) -Destination (Join-Path $pinsDst $fn) -Force }
    foreach ($p in $finalPlugins) {
        Set-Member $existing.dependencies $p.name $p.source
    }
    $legacyPinActions=@(Get-LegacyPinActions $profileDir $manifest $pluginProv)
    foreach ($action in $legacyPinActions) {
        if (@($pinActions | Where-Object { $_.pin.source -ceq $action.pin.source -and $_.pin.sha256 -eq $action.pin.sha256 }).Count -eq 0) { $pinActions=@($pinActions)+@($action) }
    }
    $pinCleanup=@(Invoke-OldPinActions $pinActions $profileDir $existing $oldMarker)
    $bundleList=@($manifest.officialBundles)
    foreach ($p in $finalPlugins) { if ($bundleList -notcontains $p.name) { $bundleList += $p.name } }
    foreach ($b in $oldBundles) { if ($bundleList -notcontains $b) { $bundleList += $b } }
    Set-Member $existing.dsh.profile 'bundles' $bundleList
    $external = @($existing.dependencies.PSObject.Properties | ForEach-Object { $_.Name } | Where-Object { $finalNames -notcontains $_ })
    $lockState = 'matched'
    if ($external.Count) { $lockPathP=Join-Path $profileDir 'pnpm-lock.yaml'; if (Test-Path -LiteralPath $lockPathP) { Remove-Item -LiteralPath $lockPathP -Force }; $lockState='needs-regeneration' }
    else { Copy-Item -LiteralPath (Join-Path $stage ('profiles/desktop/locks/' + (Get-SelectionKey $final) + '.yaml')) -Destination (Join-Path $profileDir 'pnpm-lock.yaml') -Force }
    $ws=Join-Path $stage 'profiles/desktop/pnpm-workspace.yaml'; if (-not (Test-Path -LiteralPath (Join-Path $profileDir 'pnpm-workspace.yaml'))) { Copy-Item -LiteralPath $ws -Destination (Join-Path $profileDir 'pnpm-workspace.yaml') -Force }
    # public settings merge (only missing ids)
    $defaultPatch=Join-Path $stage 'profiles/desktop/cordis.patch.yml'; $userPatch=Join-Path $profileDir 'cordis.patch.yml'
    if (-not (Test-Path -LiteralPath $userPatch)) { Copy-Item -LiteralPath $defaultPatch -Destination $userPatch -Force } else { $userText=[IO.File]::ReadAllText($userPatch); $have=@([regex]::Matches($userText,'(?m)^- id:\s*["'']?([^"''\r\n]+?)["'']?\s*$') | ForEach-Object { $_.Groups[1].Value }); $tokens=[regex]::Matches([IO.File]::ReadAllText($defaultPatch),'(?ms)^- id:.*?(?=^- id:|\z)'); $add=''; foreach($m in $tokens){ $id=[regex]::Match($m.Value,'^- id:\s*(.+?)\s*$').Groups[1].Value; if($have -notcontains $id){$add+=$m.Value.TrimEnd()+"`n"} }; if($add){[IO.File]::WriteAllText($userPatch,$userText.TrimEnd()+"`n"+$add,(New-Object Text.UTF8Encoding($false)))} }
    # home files
    Write-Output '[3/4] 安装公共文件/桌宠……'
    $agents=Join-Path $DshHome 'AGENTS.md'; if (-not (Test-Path -LiteralPath $agents)) { Copy-Item -LiteralPath (Join-Path $stage 'AGENTS.md') -Destination $agents }
    foreach ($sn in 'anima-prompt','qwen-prompt','story') { $dst=Join-Path (Join-Path $DshHome 'skills') $sn; if (-not (Test-Path -LiteralPath $dst)) { $null=New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force; Copy-Tree (Join-Path $stage ('skills/'+$sn)) $dst } }
    if ($touchComp) {
        $stageComp=Join-Path $stage 'companions/whale-desktop'
        if ($runtimeSource) { foreach ($r in 'user-data','integration.json','position.json') { $s=Join-Path $runtimeSource $r; if (Test-Path -LiteralPath $s) { Copy-Tree $s (Join-Path $stageComp $r) } } }
        if ($liveExists) { $prev=Join-Path (Join-Path $DshHome 'companions') ('.whale-desktop.previous-' + [guid]::NewGuid().ToString('N').Substring(0,8)); Copy-Tree $compPath $prev -Move; try { Copy-Tree $stageComp $compPath -Move } catch { Copy-Tree $prev $compPath -Move; throw }; Remove-Tree $prev }
        else { $null=New-Item -ItemType Directory -Path (Split-Path $compPath -Parent) -Force; Copy-Tree $stageComp $compPath -Move }
        if ($TestFailpoint -eq 'AfterCompanionSwap') { throw 'TestFailpoint: AfterCompanionSwap' }
        $prov=$null; $orig=$null
        if ($oldComp) { $prov=$oldComp.provenance; $orig=$oldComp.originalBackup }
        if (-not $oldComp) {
            if ($repairLegacy -or ($legacy -and $already -contains 'pet')) { $prov='legacy-kit' }
            elseif ($liveExists) { $prov='preexisting'; $orig=$backup } else { $prov='kit-created' }
        }
        # Uninstall relinquishes ownership, even when the old pet came from v1.
        if ($oldComp -and !$oldComp.installed -and $liveExists) { $prov='preexisting'; $orig=$backup }
        $companionState=[ordered]@{installed=$true;sourceDigest=$manifest.companion.sourceDigest;provenance=$prov;originalBackup=$orig;lastRuntimeBackup=$(if($oldComp){$oldComp.lastRuntimeBackup}else{$null});restoredRuntimeFingerprint=$(if($oldComp){$oldComp.restoredRuntimeFingerprint}else{$null})}
    }
    if ($TestFailpoint -eq 'AfterProfileCopy') { throw 'TestFailpoint: AfterProfileCopy' }
    $null=Reset-PackageManagerState $DshHome
    Set-Member $existing dshEnvKit ([ordered]@{version=$manifest.version;source='https://github.com/SparklingAstronaut/dsh-env-kit';platform=$platform;components=$final;installedPlugins=$finalNames})
    Write-Json $packagePath $existing
    $marker=[ordered]@{pinCleanup=$pinCleanup;version=$manifest.version;layout='official-home';linkedWarmCollab=$linkedWarm;payloadSha256=$manifest.payload.sha256;platform=$platform;components=$final;installedPlugins=$finalNames;pluginProvenance=$pluginProv;moduleProvenance=$modProv;companionState=$companionState;lockState=$lockState;backup=$backup;originBackup=$(if($oldMarker -and ($oldMarker.version -eq $manifest.version -or $previousV2)){$oldMarker.originBackup}else{$backup});originPolicy=$(if($oldMarker -and ($oldMarker.version -eq $manifest.version -or $previousV2)){$oldMarker.originPolicy}elseif($legacy){'pre-v2-upgrade'}else{'first-v2-install'});originHadProfile=$(if($oldMarker -and ($oldMarker.version -eq $manifest.version -or $previousV2)){$oldMarker.originHadProfile}else{$hadProfileBefore});hadProfile=$hadProfileBefore;desktopPet=($final -contains 'pet');dshExe=$DshExe;installedUtc=[DateTime]::UtcNow.ToString('o')}
    Write-Json $markerPath $marker
    if ($TestFailpoint -eq 'AfterMarkerWrite') { throw 'TestFailpoint: AfterMarkerWrite' }
    Write-Output '[4/4] 校验安装结果……'
    $null=Test-KitInstalled $DshHome $manifest $final
    if ($TestFailpoint -eq 'BeforeFinalVerify') { throw 'TestFailpoint: BeforeFinalVerify' }
    $extras=@($existing.dependencies.PSObject.Properties | ForEach-Object { $_.Name } | Where-Object { @($manifest.plugins | ForEach-Object { $_.name }) -notcontains $_ -and $legacyOwned -notcontains $_ })
    Write-Output "安装完成：组件 $($final -join ', ')；已装插件 $($finalNames.Count) 个。"
    if ($legacy) { Write-Output "迁移策略：$($marker.originPolicy)。本套件保留旧版已安装的可选组件；回滚仅恢复到 v2 升级前。" }
    Write-Output "事务前快照：$backup"
    if ($extras.Count) { Write-Output "检测到 kit 外的第三方依赖：$($extras -join '、')；活动 lock 已移除（lockState=needs-regeneration），请在 DSH 插件管理器或 pnpm 下一次操作时重建。" }
} catch {
    Write-Host $_.ScriptStackTrace
    $reason=$_.Exception.Message
    if ($changed -and $backup) { try { Restore-KitSnapshot $DshHome $backup; if ($null -ne $oldMarkerText -and $oldMarkerText.Length -gt 0) { [IO.File]::WriteAllText($markerPath,$oldMarkerText,(New-Object Text.UTF8Encoding($false))) } elseif (Test-Path -LiteralPath $markerPath) { Remove-Item -LiteralPath $markerPath -Force }; $state='已自动恢复到事务前状态。' } catch { $state="自动恢复失败：$($_.Exception.Message)。事务前快照在：$backup" } } else { $state='未修改 DSH 环境。' }
    throw "安装失败：$reason $state"
} finally {
    if (Test-Path -LiteralPath $stage) { try { Remove-Tree $stage } catch {} }
    if ($lockStream) { $lockStream.Dispose(); try { Remove-Item -LiteralPath $lockPath -Force } catch {} }
}
