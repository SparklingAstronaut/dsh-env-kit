param([Parameter(Mandatory=$true)][string[]]$Components,[string]$DshHome,[string]$DshExe,[switch]$Force,[string]$TestFailpoint)
. "$PSScriptRoot\Common.ps1"
trap { Write-Host ''; Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json'); $platform=Get-KitPlatform
$DshHome=Assert-KitHomeSafe (Resolve-DshHome $DshHome)
if ($DshExe) { $DshExe=Resolve-DshExe $DshExe }
elseif ($script:KitIsMacOS) { $DshExe=Resolve-DshExe $null }
if (-not $Force) { Assert-KitNotRunning $DshHome } else { Write-Warning '-Force 已跳过运行进程检查。' }
$markerPath=Join-Path $DshHome '.env-kit.json'; if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { throw '没有 v2 安装记录。' }
$marker=Read-Json $markerPath; if ($marker.version -ne $manifest.version -or $marker.layout -ne 'official-home') { throw '需要 v2 marker。' }
$removed=@(); foreach ($c in $Components) { foreach ($x in ($c -split ',')) { $id=$x.Trim().ToLowerInvariant(); if(-not $id){continue}; if($id -eq 'core'){throw 'core 不能单独卸载；请使用 Rollback-DSHKit.ps1。'}; if(@($manifest.components | ForEach-Object { $_.id }) -notcontains $id){throw "未知组件：$id"}; if(@($marker.components) -notcontains $id){throw "组件未安装：$id"}; if($removed -notcontains $id){$removed+=$id} } }
if(-not $removed.Count){throw '未指定要卸载的组件。'}
$remaining=@($marker.components | Where-Object { $removed -notcontains $_ }); if(-not ($remaining -contains 'core')){throw 'invalid state: core missing'}
$lockPath=Join-Path $DshHome '.env-kit.lock'; try { $lockStream=[IO.File]::Open($lockPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) } catch { throw '另一个套件事务正在运行。' }
$oldMarkerText=[IO.File]::ReadAllText($markerPath); $backup=$null; $changed=$false; $profileDir=Get-ProfileRel $DshHome; $packagePath=Join-Path $profileDir 'package.json'; $compPath=Join-Path $DshHome 'companions/whale-desktop'
try {
    $profile=Read-Json $packagePath; $oldDeps=@{}; foreach($p in $profile.dependencies.PSObject.Properties){$oldDeps[$p.Name]=$p.Value}; $oldBundles=@($profile.dsh.profile.bundles)
    $removedPlugins=@(); foreach($p in $manifest.plugins){ if($removed -contains $p.component){$removedPlugins+=$p} }
    $remainingPlugins=@(Get-ComponentPlugins $manifest $remaining); $remainingNames=@($remainingPlugins|ForEach-Object{$_.name}); $removedNames=@($removedPlugins|ForEach-Object{$_.name})
    # projected external roots: post-uninstall dependencies excluding remaining kit plugins; only roots with an actual projected directory are traversed
    $projectedDeps=@{}; foreach($kv in $oldDeps.GetEnumerator()){ if($removedNames -notcontains $kv.Key -or $kv.Key -in @($marker.pluginProvenance.PSObject.Properties | Where-Object { $_.Value.state -eq 'preexisting' -and $_.Value.originalSpec -ne $null } | ForEach-Object {$_.Name})){ if($remainingNames -notcontains $kv.Key){$projectedDeps[$kv.Key]=$kv.Value} } }
    $backup=New-KitSnapshot $DshHome; $changed=$true
    $externalClosure=New-Object 'Collections.Generic.HashSet[string]'; $rangeEdges=New-Object Collections.Generic.List[object]
    function Visit-External([string]$Root,[string]$PkgDir) {
        if(-not $PkgDir -or -not (Test-Path -LiteralPath (Join-Path $PkgDir 'package.json') -PathType Leaf)){ return }
        $visitedPkgs=@{}; $queue=New-Object Collections.Queue; $queue.Enqueue($PkgDir)
        while($queue.Count){
            $dir=[string]$queue.Dequeue(); $real=Full-Path $dir; if($visitedPkgs.ContainsKey($real)){continue}; $visitedPkgs[$real]=$true
            try { $pkg=Read-Json (Join-Path $dir 'package.json') } catch { throw "外部插件依赖无法解析（package.json 损坏）：$dir" }
            $meta=$null; if(Test-Member $pkg 'peerDependenciesMeta'){$meta=$pkg.peerDependenciesMeta}
            $req=[ordered]@{}; if(Test-Member $pkg 'dependencies'){foreach($p in $pkg.dependencies.PSObject.Properties){$req[$p.Name]=@('dependencies',[string]$p.Value,$true)}}
            if(Test-Member $pkg 'peerDependencies'){foreach($p in $pkg.peerDependencies.PSObject.Properties){$optional=($meta -and (Test-Member $meta $p.Name) -and $meta.$($p.Name).optional -eq $true); $req[$p.Name]=@('peerDependencies',[string]$p.Value,(-not $optional))}}
            if(Test-Member $pkg 'optionalDependencies'){foreach($p in $pkg.optionalDependencies.PSObject.Properties){$req[$p.Name]=@('optionalDependencies',[string]$p.Value,$false)}}
            foreach($name in $req.Keys){
                $field=$req[$name][0]; $range=$req[$name][1]; $required=$req[$name][2]
                # resolve nested first then profile top-level
                $nested=Join-Path (Join-Path $dir 'node_modules') $name; $top=Join-Path (Join-Path $profileDir 'node_modules') $name; $found=$null
                if(Test-Path -LiteralPath (Join-Path $nested 'package.json') -PathType Leaf){$found=$nested}elseif(Test-Path -LiteralPath (Join-Path $top 'package.json') -PathType Leaf){$found=$top; $null=$externalClosure.Add($name)}
                if(-not $found){ if($required){ throw "外部插件依赖缺失：$($pkg.name) -> $name（$field $range）" }; continue }
                if($found -eq $top){ $rangeEdges.Add([ordered]@{from=$pkg.name;field=$field;name=$name;range=$range;required=$required}) }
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
    # semver helper for overwritten candidates
    function Test-Range([string]$ver,[string]$range){
        if([string]::IsNullOrWhiteSpace($range)){return $false}; $v=$ver.Split('-')[0].Split('.'); $vv=@([int]$v[0],[int]$v[1],[int]$v[2]); $range=$range.Trim()
        foreach($or in ($range -split '\|\|')){ $all=$true; foreach($part in ($or.Trim() -split '\s+')){ if(-not $part -or $part -eq '*'){continue}; if($part -match '^\^(\d+)(?:\.(\d+))?(?:\.(\d+))?$'){ $maj=[int]$Matches[1]; $min=if($Matches[2]){[int]$Matches[2]}else{0}; $pat=if($Matches[3]){[int]$Matches[3]}else{0}; $ok=($vv[0] -gt $maj) -or ($vv[0] -eq $maj -and $vv[1] -gt $min) -or ($vv[0] -eq $maj -and $vv[1] -eq $min -and $vv[2] -ge $pat); if(-not $ok){$all=$false;break} } elseif($part -match '^(\d+)(?:\.(\d+))?$'){ $maj=[int]$Matches[1]; $min=if($Matches[2]){[int]$Matches[2]}else{0}; if(-not($vv[0]-eq $maj -and ($Matches[2] -eq $null -or $vv[1]-eq $min))){$all=$false;break} } elseif($part -match '^(>=|>|<=|<|=)?(\d+)\.(\d+)\.(\d+)$'){ $op=$Matches[1]; $ref=@([int]$Matches[2],[int]$Matches[3],[int]$Matches[4]); $cmp=0; for($i=0;$i-lt 3;$i++){ if($vv[$i]-lt$ref[$i]){$cmp=-1;break}; if($vv[$i]-gt$ref[$i]){$cmp=1;break} }; $ok=switch($op){'>='{$cmp-ge 0}'>'{$cmp-gt 0}'<='{$cmp-le 0}'<'{$cmp-lt 0}default{$cmp-eq 0}}; if(-not $ok){$all=$false;break} } else { throw "不支持的 semver 范围语法：$range" } }; if($all){return $true} }; return $false
    }
    # validate overwritten candidates that external closure still requires
    $oldMod=$marker.moduleProvenance; $remainingMods=@(Get-ComponentModules $manifest $remaining)
    foreach($m in @($oldMod.PSObject.Properties | ForEach-Object {$_.Name})){
        $mp=$oldMod.$m; if($mp.state -ne 'overwritten'){continue}; if($remainingMods -contains $m){continue}; if(-not $externalClosure.Contains($m)){continue}
        $origDir=Join-Path $mp.originalBackup ('files/profiles/desktop/node_modules/'+(Get-ModuleRelPath $m)); if(-not(Test-Path -LiteralPath (Join-Path $origDir 'package.json') -PathType Leaf)){throw "overwritten 模块缺少原版本快照：$m"}
        $origVer=(Read-Json (Join-Path $origDir 'package.json')).version
        foreach($edge in $rangeEdges){ if($edge.name -eq $m -and $edge.required){ try{$ok=Test-Range $origVer $edge.range}catch{throw "无法验证外部依赖约束：$($edge.from) -> $m ($($edge.range))：$_"}; if(-not $ok){throw "外部插件约束不满足：$($edge.from) 要求 $m $($edge.range) ($($edge.field))，但 kit 接管前原版本是 $origVer（kit 当前版本 $($mp.managedVersion)）；拒绝卸载并保持原状。"} } }
    }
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
            $kitPin=Join-Rel $profileDir $prov.kitPinRel; if(Test-Path -LiteralPath $kitPin){ if($prov.originalKitPinExisted){ $origPin=Join-Path $ob ('files/profiles/desktop/'+$prov.kitPinRel); if(Test-Path -LiteralPath $origPin){ Copy-Item -LiteralPath $origPin -Destination $kitPin -Force } else { throw '原 pin 快照缺失' } } else { Remove-Item -LiteralPath $kitPin -Force } }
            if($prov.originalSpec -and $prov.originalSpec -like 'file:./pinned-packages/*'){ $orel=$prov.originalSpec -replace '^file:\./',''; $odst=Join-Rel $profileDir $orel; if($odst -ne $kitPin -and -not(Test-Path -LiteralPath $odst)){ $osrc=Join-Path $ob ('files/profiles/desktop/'+$orel); if(Test-Path -LiteralPath $osrc){ Copy-Item -LiteralPath $osrc -Destination $odst -Force } } }
        } else {
            if((Test-Member $profile.dependencies $name)){$profile.dependencies.PSObject.Properties.Remove($name)}
            $liveDir=Join-Path (Join-Path $profileDir 'node_modules') $name; if((Test-Path -LiteralPath $liveDir) -or (Test-IsLink $liveDir)){Remove-Tree $liveDir}
            $kitPin=Join-Rel $profileDir ($p.source -replace '^file:\./',''); if(Test-Path -LiteralPath $kitPin){Remove-Item -LiteralPath $kitPin -Force}
        }
    }
    Set-Member $profile.dsh.profile 'bundles' @($profile.dsh.profile.bundles | Where-Object { $removedNames -notcontains $_ })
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
    if($residual.Count){ $lp=Join-Path $profileDir 'pnpm-lock.yaml'; if(Test-Path -LiteralPath $lp){Remove-Item -LiteralPath $lp -Force}; $lockState='needs-regeneration' } else { Copy-Item -LiteralPath (Join-Path $KitRoot ('locks/' + (Get-SelectionKey $remaining) + '.yaml')) -Destination (Join-Path $profileDir 'pnpm-lock.yaml') -Force -ErrorAction SilentlyContinue; $lockState='matched'; if(-not(Test-Path -LiteralPath (Join-Path $profileDir 'pnpm-lock.yaml'))){ Copy-Item -LiteralPath (Join-Path (Join-Path $KitRoot 'payload-src') 'none') -ErrorAction SilentlyContinue } }
    # lock variants are in payload zip not repo; extract chosen lock from payload
    if($lockState -eq 'matched'){
        Add-Type -AssemblyName System.IO.Compression.FileSystem; $z=[IO.Compression.ZipFile]::OpenRead((Join-Path $KitRoot $manifest.payload.file)); try { $entry=$z.GetEntry('profiles/desktop/locks/'+(Get-SelectionKey $remaining)+'.yaml'); if(-not $entry){throw '缺少选区 lock'}; [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,(Join-Path $profileDir 'pnpm-lock.yaml'),$true) } finally { $z.Dispose() }
    }
    $companionState=$marker.companionState
    if($removed -contains 'pet'){
        if(Test-Path -LiteralPath $compPath){ $prov=$companionState.provenance; $orig=$companionState.originalBackup
            if($prov -eq 'preexisting' -and $orig -and (Test-Path -LiteralPath $orig)){
                $null=Test-KitSnapshot $orig; $origState=Read-Json (Join-Path $orig 'snapshot.json')
                if(-not $origState.targets.'companions/whale-desktop'.existed){ throw '原 companion 快照不完整。' }
                $srcComp=Join-Path $orig 'files/companions/whale-desktop'; if(-not(Test-Path -LiteralPath $srcComp)){throw '原 companion 快照目录缺失。'}
                if(Test-Path -LiteralPath $compPath){ Remove-Tree $compPath }; Copy-Tree $srcComp $compPath; $fp=Get-TreeDigest @(Get-KitTreeManifest $compPath)
            } else { Remove-Tree $compPath; $fp=$null }
            $companionState=[ordered]@{installed=$false;sourceDigest=$companionState.sourceDigest;provenance=$prov;originalBackup=$orig;lastRuntimeBackup=$backup;restoredRuntimeFingerprint=$fp}
        }
    }
    if($TestFailpoint -eq 'AfterCompanionSwap'){throw 'TestFailpoint: AfterCompanionSwap'}
    $null=Reset-PackageManagerState $DshHome
    $stillPlugins=@(Get-ComponentPlugins $manifest $remaining); $stillNames=@($stillPlugins|ForEach-Object{$_.name})
    $profile.dshEnvKit=[ordered]@{version=$manifest.version;source='https://github.com/SparklingAstronaut/dsh-env-kit';platform=$platform;components=$remaining;installedPlugins=$stillNames}
    Write-Json $packagePath $profile
    $removedProv=@($removedPlugins|ForEach-Object{$_.name})
    $newPlugProv=[ordered]@{}; foreach($p in $marker.pluginProvenance.PSObject.Properties){ if($removedProv -notcontains $p.Name){$newPlugProv[$p.Name]=$p.Value} }
    $newModProv=[ordered]@{}; foreach($p in $marker.moduleProvenance.PSObject.Properties){ if($remainingMods -notcontains $p.Name){ if($p.Value.state -eq 'created' -and $externalClosure.Contains($p.Name)){continue}; if($p.Value.state -eq 'overwritten' -and $externalClosure.Contains($p.Name) -and -not (@($oldMod.PSObject.Properties|Where-Object{$_.Name -eq $p.Name}).Count)){continue} } else {$newModProv[$p.Name]=$p.Value} }
    $newMarker=[ordered]@{version=$marker.version;layout='official-home';payloadSha256=$marker.payloadSha256;platform=$marker.platform;components=$remaining;installedPlugins=$stillNames;pluginProvenance=$newPlugProv;moduleProvenance=$newModProv;companionState=$companionState;lockState=$lockState;backup=$backup;originBackup=$marker.originBackup;originPolicy=$marker.originPolicy;originHadProfile=$marker.originHadProfile;hadProfile=$marker.hadProfile;desktopPet=($remaining -contains 'pet');dshExe=$marker.dshExe;installedUtc=[DateTime]::UtcNow.ToString('o')}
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
