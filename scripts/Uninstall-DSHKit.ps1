param([Parameter(Mandatory=$true)][string[]]$Components,[string]$DshHome,[string]$DshExe,[switch]$Force,[string]$TestFailpoint)
. "$PSScriptRoot\Common.ps1"
trap { Write-Host ''; Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json'); $platform=Get-KitPlatform
$DshHome=Assert-KitHomeSafe (Resolve-DshHome $DshHome)
if ($DshExe) { $DshExe=Resolve-DshExe $DshExe }
elseif ($script:KitIsMacOS) { $DshExe=Resolve-DshExe $null }
if (-not $Force) { Assert-KitNotRunning $DshHome } else { Write-Warning '-Force 已跳过运行进程检查。' }
$markerPath=Join-Path $DshHome '.env-kit.json'; if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { throw '没有 v2 安装记录。' }
$marker=Read-Json $markerPath
# 2.0.1 through 2.0.3 share the same payload and component layout. Never assume this for other releases.
$compatiblePatch=$manifest.version -eq '2.0.3' -and $marker.version -in '2.0.1','2.0.2'
if ($marker.layout -ne 'official-home' -or ($marker.version -ne $manifest.version -and !$compatiblePatch) -or
    $marker.platform -ne $platform -or $marker.payloadSha256 -ne $manifest.payload.sha256) {
    throw '安装版本、平台或插件包不匹配，请先用当前套件安装器升级。'
}
$removed=@(); foreach ($c in $Components) { foreach ($x in ($c -split ',')) { $id=$x.Trim().ToLowerInvariant(); if(-not $id){continue}; if($id -eq 'core'){throw 'core 不能单独卸载；请使用 Rollback-DSHKit.ps1。'}; if(@($manifest.components | ForEach-Object { $_.id }) -notcontains $id){throw "未知组件：$id"}; if(@($marker.components) -notcontains $id){throw "组件未安装：$id"}; if($removed -notcontains $id){$removed+=$id} } }
if(-not $removed.Count){throw '未指定要卸载的组件。'}
$remaining=@($marker.components | Where-Object { $removed -notcontains $_ }); if(-not ($remaining -contains 'core')){throw 'invalid state: core missing'}
$lockPath=Join-Path $DshHome '.env-kit.lock'; try { $lockStream=[IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) } catch { throw '另一个套件事务正在运行。' }
$oldMarkerText=[IO.File]::ReadAllText($markerPath); $backup=$null; $changed=$false; $profileDir=Get-ProfileRel $DshHome; $packagePath=Join-Path $profileDir 'package.json'; $compPath=Join-Path $DshHome 'companions/whale-desktop'
try {
    $profile=Read-Json $packagePath; $oldDeps=@{}; foreach($p in $profile.dependencies.PSObject.Properties){$oldDeps[$p.Name]=$p.Value}; $oldBundles=@($profile.dsh.profile.bundles)
    $pinActions=@(Get-OldPinActions $DshHome $marker $manifest $profile)
    $linkedWarm=($marker.components -contains 'warm-collab') -and (Test-WarmCollabLink $profileDir $profile $marker)
    $removedPlugins=@(Get-ComponentPlugins $manifest $removed $linkedWarm)
    $remainingPlugins=@(Get-ComponentPlugins $manifest $remaining $linkedWarm); $remainingNames=@($remainingPlugins|ForEach-Object{$_.name}); $removedNames=@($removedPlugins|ForEach-Object{$_.name})
    # projected external roots: post-uninstall dependencies excluding remaining kit plugins; only roots with an actual projected directory are traversed
    $projectedDeps=@{}; foreach($kv in $oldDeps.GetEnumerator()){ if($removedNames -notcontains $kv.Key -or $kv.Key -in @($marker.pluginProvenance.PSObject.Properties | Where-Object { $_.Value.state -eq 'preexisting' -and $_.Value.originalSpec -ne $null } | ForEach-Object {$_.Name})){ if($remainingNames -notcontains $kv.Key){$projectedDeps[$kv.Key]=$kv.Value} } }
    Assert-Hash (Join-Path $KitRoot $manifest.payload.file) $manifest.payload.sha256
    $verified=@{}
    function Assert-Original($Path) {
        if (!$Path) { throw '原始备份路径缺失' }
        if (!$verified.ContainsKey($Path)) {
            Assert-HomeBackup $DshHome $Path
            $verified[$Path]=$true
        }
    }
    $projected=@{}
    foreach ($plugin in $removedPlugins) {
        $name=$plugin.name
        $prov=$marker.pluginProvenance.$name
        $projected[$name]=$null
        if ($prov.state -eq 'preexisting') {
            Assert-Original $prov.originalBackup
            $allowedPins=@(Get-PinRel $plugin)
            if (Test-Member $plugin 'previousPins') {
                foreach ($pin in $plugin.previousPins) { $allowedPins+=Get-PinRel $pin }
            }
            if ($allowedPins -cnotcontains $prov.kitPinRel) { throw "原 pin 路径不符：$name" }
            $original=Join-Path $prov.originalBackup 'files/profiles/desktop'
            if ($prov.originalDirExisted) {
                $projected[$name]=Join-Path $original "node_modules/$name"
                if (!(Test-Path -LiteralPath $projected[$name])) { throw "原插件目录缺失：$name" }
            }
            if ($prov.originalKitPinExisted -and !(Test-Path -LiteralPath (Join-Path $original $prov.kitPinRel) -PathType Leaf)) { throw "原 pin 缺失：$name" }
        } elseif ($prov.state -notin 'kit-created','legacy-kit') { throw "未知插件来源：$name" }
    }
    $companionState=if (Test-Member $marker 'companionState') { $marker.companionState } else { $null }
    if ($removed -contains 'pet') {
        if ($companionState.provenance -eq 'preexisting') {
            Assert-Original $companionState.originalBackup
            $srcComp=Join-Path $companionState.originalBackup 'files/companions/whale-desktop'
            if (!(Test-Path -LiteralPath $srcComp -PathType Container)) { throw '原 companion 备份缺失' }
        } elseif ($companionState.provenance -notin 'kit-created','legacy-kit') { throw '未知 companion 来源' }
    }
    $oldMod=$marker.moduleProvenance
    $remainingMods=@(Get-ComponentModules $manifest $remaining)
    foreach ($entry in $oldMod.PSObject.Properties) {
        $m=$entry.Name
        $mp=$entry.Value
        $null=Get-ModuleRelPath $m
        if ($remainingMods -contains $m -or $mp.state -eq 'created') { continue }
        if ($mp.state -ne 'overwritten') { throw "未知模块来源：$m" }
        Assert-Original $mp.originalBackup
        $src=Join-Path $mp.originalBackup "files/profiles/desktop/node_modules/$m"
        if (!(Test-Path -LiteralPath $src) -or (Get-TreeDigest @(Get-KitTreeManifest $src)) -ne $mp.originalHash) { throw "原模块校验失败：$m" }
        $projected[$m]=$src
    }
    $moduleRoots=@((Join-Path $profileDir 'node_modules'))
    foreach ($path in $verified.Keys) { $moduleRoots+=Join-Path $path 'files/profiles/desktop/node_modules' }
    $externalClosure=New-Object 'Collections.Generic.HashSet[string]'; $rangeEdges=New-Object Collections.Generic.List[object]
    function Visit-External([string]$Root,[string]$PkgDir) {
        if(-not $PkgDir -or -not (Test-Path -LiteralPath (Join-Path $PkgDir 'package.json') -PathType Leaf)){ return }
        $visitedPkgs=@{}; $queue=New-Object Collections.Queue; $queue.Enqueue($PkgDir)
        while($queue.Count){
            $dir=[string]$queue.Dequeue(); $real=Full-Path $dir; if($visitedPkgs.ContainsKey($real)){continue}; $visitedPkgs[$real]=$true
            try { $pkg=Read-Json (Join-Path $dir 'package.json') } catch { throw "外部插件依赖无法解析（package.json 损坏）：$dir" }
            $meta=$null; if(Test-Member $pkg 'peerDependenciesMeta'){$meta=$pkg.peerDependenciesMeta}
            $req=foreach ($field in 'dependencies','optionalDependencies','peerDependencies') {
                if (!(Test-Member $pkg $field)) { continue }
                foreach ($dep in $pkg.$field.PSObject.Properties) {
                    if ($field -eq 'dependencies' -and (Test-Member $pkg 'optionalDependencies') -and (Test-Member $pkg.optionalDependencies $dep.Name)) { continue }
                    $optional=$field -eq 'optionalDependencies'
                    if ($field -eq 'peerDependencies' -and (Test-Member $meta $dep.Name)) {
                        $info=$meta.$($dep.Name)
                        $optional=(Test-Member $info 'optional') -and $info.optional -eq $true
                    }
                    [pscustomobject]@{field=$field;name=$dep.Name;range=[string]$dep.Value;required=!$optional}
                }
            }
            foreach ($edge in $req) {
                $name=$edge.name; $range=$edge.range; $field=$edge.field; $required=$edge.required
                $null=Get-ModuleRelPath $name
                $found=$null
                $cursor=$dir
                while ($cursor) {
                    $parent=Split-Path $cursor -Parent
                    if ((Split-Path $cursor -Leaf) -ne 'node_modules') {
                        $nested=Join-Path $cursor "node_modules/$name"
                        if (Test-Path -LiteralPath (Join-Path $nested 'package.json') -PathType Leaf) { $found=$nested; break }
                    }
                    if ($parent -in $moduleRoots) { break }
                    $cursor=$parent
                }
                if (!$found) {
                    $top=Join-Path $profileDir "node_modules/$name"
                    if ($projected.ContainsKey($name)) { $top=$projected[$name] }
                    if ($top -and (Test-Path -LiteralPath (Join-Path $top 'package.json') -PathType Leaf)) {
                        $found=$top
                        $null=$externalClosure.Add($name)
                    }
                }
                if(-not $found){ if($required){ throw "外部插件依赖缺失：$($pkg.name) -> $name（$field $range）" }; continue }
                $version=(Read-Json (Join-Path $found 'package.json')).version
                $rangeEdges.Add([ordered]@{from=$pkg.name;name=$name;range=$range;version=$version})
                $queue.Enqueue($found)
            }
        }
    }
    foreach($root in $projectedDeps.Keys){

        $prov=$null; if($marker.pluginProvenance -and (Test-Member $marker.pluginProvenance $root)){$prov=$marker.pluginProvenance.$root}
        $pdir=Join-Path (Join-Path $profileDir 'node_modules') (Get-ModuleRelPath $root)
        if($removedNames -contains $root -and $prov -and $prov.state -eq 'preexisting'){
            if($prov.originalDirExisted -and $prov.originalBackup){ $cand=Join-Path $prov.originalBackup ('files/profiles/desktop/node_modules/'+(Get-ModuleRelPath $root)); if(Test-Path -LiteralPath (Join-Path $cand 'package.json')){ Visit-External $root $cand } }
        } elseif(Test-Path -LiteralPath (Join-Path $pdir 'package.json')) { Visit-External $root $pdir }
    }
    Assert-DependencyRanges $rangeEdges $DshExe
    $backup=New-KitSnapshot $DshHome
    $changed=$true
    if($TestFailpoint -eq 'AfterProfileCopy'){throw 'TestFailpoint: AfterProfileCopy'}
    # restore/remove plugins
    foreach($p in $removedPlugins){
        $name=$p.name; $prov=$marker.pluginProvenance.$name
        if($prov.state -eq 'preexisting'){
            $ob=$prov.originalBackup
            if($prov.originalSpec){ Set-Member $profile.dependencies $name $prov.originalSpec } else { if(Test-Member $profile.dependencies $name){$profile.dependencies.PSObject.Properties.Remove($name)} }
            $liveDir=Join-Path (Join-Path $profileDir 'node_modules') $name
            if((Test-Path -LiteralPath $liveDir) -or (Test-IsLink $liveDir)){Remove-Tree $liveDir}
            if($prov.originalDirExisted){ $src=Join-Path $ob ('files/profiles/desktop/node_modules/'+$name); if(-not(Test-Path -LiteralPath $src) -and -not(Test-IsLink $src)){throw "原插件目录快照缺失：$name"}; $null=New-Item -ItemType Directory -Path (Split-Path $liveDir -Parent) -Force; Copy-Tree $src $liveDir }
            $originalPin=$null
            if ($prov.originalKitPinExisted -and $prov.kitPinRel -ceq (Get-PinRel $p)) {
                $originalPin=Join-Path $ob ('files/profiles/desktop/'+$prov.kitPinRel)
            }
            Undo-KitPin $profileDir $profile $p $originalPin
            if ($prov.originalSpec -and $prov.originalSpec -cmatch '^file:\./(pinned-packages/[a-zA-Z0-9_+.-]+\.tgz)$') {
                $orel=$Matches[1]
                $odst=Join-Path $profileDir $orel
                $osrc=Join-Path $ob ('files/profiles/desktop/'+$orel)
                if (!(Test-IsLink $odst) -and !(Test-Path -LiteralPath $odst) -and (Test-Path -LiteralPath $osrc -PathType Leaf) -and !(Test-IsLink $osrc)) {
                    Copy-Item -LiteralPath $osrc -Destination $odst
                }
            }
        } else {
            if((Test-Member $profile.dependencies $name)){$profile.dependencies.PSObject.Properties.Remove($name)}
            $liveDir=Join-Path (Join-Path $profileDir 'node_modules') $name; if((Test-Path -LiteralPath $liveDir) -or (Test-IsLink $liveDir)){Remove-Tree $liveDir}
            Undo-KitPin $profileDir $profile $p $null
        }
    }
    $pinCleanup=@(Invoke-OldPinActions $pinActions $profileDir $profile $marker)
    $restoreBundles=@($removedNames | Where-Object {
        $pr=$marker.pluginProvenance.$_
        $pr.state -eq 'preexisting' -and $pr.originalBundleExisted
    })
    Set-Member $profile.dsh.profile 'bundles' @($oldBundles | Where-Object { $_ -notin $removedNames -or $_ -in $restoreBundles })
    # modules
    foreach($m in @($oldMod.PSObject.Properties | ForEach-Object {$_.Name})){
        $mp=$oldMod.$m; if($remainingMods -contains $m){continue}
        $rel=Get-ModuleRelPath $m; $live=Join-Path (Join-Path $profileDir 'node_modules') $rel
        if($mp.state -eq 'overwritten'){
            if(-not(Test-Path -LiteralPath (Join-Path $mp.originalBackup 'snapshot.json'))){throw "overwritten 模块原始快照缺失：$m"}
            $src=Join-Path $mp.originalBackup ('files/profiles/desktop/node_modules/'+$rel)
            if(-not(Test-Path -LiteralPath $src)){throw "overwritten 模块原始目录缺失：$m"}
            $origHash=Get-TreeDigest @(Get-KitTreeManifest $src); if($mp.originalHash -and $origHash -ne $mp.originalHash){throw "overwritten 模块原始目录校验失败：$m"}
            if((Test-Path -LiteralPath $live) -or (Test-IsLink $live)){Remove-Tree $live}; Copy-Tree $src $live
        } elseif($mp.state -eq 'created'){
            if($externalClosure.Contains($m)){continue}; if((Test-Path -LiteralPath $live) -or (Test-IsLink $live)){Remove-Tree $live}
        }
        # remove empty scope container only
        if($m.StartsWith('@')){ $scope=Join-Path (Join-Path $profileDir 'node_modules') $m.Split('/')[0]; if(Test-Path -LiteralPath $scope){ if(-not(Get-ChildItem -LiteralPath $scope -Force | Select-Object -First 1)){Remove-Item -LiteralPath $scope -Force} } }
    }
    # lock/residual
    $residual=@($profile.dependencies.PSObject.Properties | ForEach-Object { $_.Name } | Where-Object { $remainingNames -notcontains $_ })
    if($residual.Count){ $lp=Join-Path $profileDir 'pnpm-lock.yaml'; if(Test-Path -LiteralPath $lp){Remove-Item -LiteralPath $lp -Force}; $lockState='needs-regeneration' } else { $lockState='matched' }
    if($lockState -eq 'matched'){
        Add-Type -AssemblyName System.IO.Compression.FileSystem; $z=[IO.Compression.ZipFile]::OpenRead((Join-Path $KitRoot $manifest.payload.file)); try { $entry=$z.GetEntry('profiles/desktop/locks/'+(Get-SelectionKey $remaining)+'.yaml'); if(-not $entry){throw '缺少选区 lock'}; [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,(Join-Path $profileDir 'pnpm-lock.yaml'),$true) } finally { $z.Dispose() }
    }
    if ($removed -contains 'pet') {
        $hadLive=(Test-Path -LiteralPath $compPath) -or (Test-IsLink $compPath)
        if ($hadLive) { Remove-Tree $compPath; $companionState.lastRuntimeBackup=$backup }
        $fp=$null
        if ($companionState.provenance -eq 'preexisting') {
            Copy-Tree $srcComp $compPath
            $fp=Get-TreeDigest @(Get-KitTreeManifest $compPath)
        }
        $companionState.installed=$false
        $companionState.restoredRuntimeFingerprint=$fp
    }
    if($TestFailpoint -eq 'AfterCompanionSwap'){throw 'TestFailpoint: AfterCompanionSwap'}
    $null=Reset-PackageManagerState $DshHome
    $stillPlugins=@(Get-ComponentPlugins $manifest $remaining $linkedWarm); $stillNames=@($stillPlugins|ForEach-Object{$_.name})
    $profile.dshEnvKit=[ordered]@{version=$manifest.version;source='https://github.com/SparklingAstronaut/dsh-env-kit';platform=$platform;components=$remaining;installedPlugins=$stillNames}
    Write-Json $packagePath $profile
    $removedProv=@((Get-ComponentPlugins $manifest $removed)|ForEach-Object{$_.name})
    $newPlugProv=[ordered]@{}; foreach($p in $marker.pluginProvenance.PSObject.Properties){ if($removedProv -notcontains $p.Name){$newPlugProv[$p.Name]=$p.Value} }
    $newModProv=[ordered]@{}; foreach($p in $marker.moduleProvenance.PSObject.Properties){ if($remainingMods -notcontains $p.Name){ if($p.Value.state -eq 'created' -and $externalClosure.Contains($p.Name)){continue}; if($p.Value.state -eq 'overwritten' -and $externalClosure.Contains($p.Name) -and -not (@($oldMod.PSObject.Properties|Where-Object{$_.Name -eq $p.Name}).Count)){continue} } else {$newModProv[$p.Name]=$p.Value} }
    $newMarker=[ordered]@{pinCleanup=$pinCleanup;version=$manifest.version;layout='official-home';linkedWarmCollab=($linkedWarm -and $remaining -contains 'warm-collab');payloadSha256=$marker.payloadSha256;platform=$marker.platform;components=$remaining;installedPlugins=$stillNames;pluginProvenance=$newPlugProv;moduleProvenance=$newModProv;companionState=$companionState;lockState=$lockState;backup=$backup;originBackup=$marker.originBackup;originPolicy=$marker.originPolicy;originHadProfile=$marker.originHadProfile;hadProfile=$marker.hadProfile;desktopPet=($remaining -contains 'pet');dshExe=$marker.dshExe;installedUtc=[DateTime]::UtcNow.ToString('o')}
    Write-Json $markerPath $newMarker
    if($TestFailpoint -eq 'AfterMarkerWrite'){throw 'TestFailpoint: AfterMarkerWrite'}
    $null=Test-KitInstalled $DshHome $manifest $remaining
    if($TestFailpoint -eq 'BeforeFinalVerify'){throw 'TestFailpoint: BeforeFinalVerify'}
    Write-Output "已卸载组件：$($removed -join ', ')；保留组件：$($remaining -join ', ')；剩余插件 $($stillNames.Count) 个。"
    Write-Output "事务前快照：$backup；lockState=$lockState"
} catch {
    $reason=$_.Exception.Message
    if($changed -and $backup){ try{Restore-KitSnapshot $DshHome $backup; [IO.File]::WriteAllText($markerPath,$oldMarkerText,(New-Object Text.UTF8Encoding($false))); $s='已恢复到卸载前状态。'}catch{$s="恢复失败：$($_.Exception.Message)。快照：$backup"} }else{$s='未修改。'}
    throw "卸载失败：$reason $s"
} finally { if($lockStream){$lockStream.Dispose(); try{Remove-Item -LiteralPath $lockPath -Force}catch{}} }
