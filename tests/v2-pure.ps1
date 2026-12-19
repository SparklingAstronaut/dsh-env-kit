param([string]$Pwsh)
if (-not $Pwsh) { $exe = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } elseif ($env:OS -eq 'Windows_NT') { 'pwsh.exe' } else { 'pwsh' }; $Pwsh = Join-Path $PSHOME $exe }
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/Common.ps1"
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json')
function Assert-That($Condition,[string]$Message){ if ($args.Count) { throw "Unexpected assertion arguments: $args" }; if(-not $Condition){ throw "FAIL: $Message" } }
& {
    function Get-HostVersion { '0.3.0-rc.4' }
    $actual=Assert-Host 'fixture' ([pscustomobject]@{hostVersion='0.3.0-rc.2'}) 3>&1
    Assert-That ($actual[0] -is [System.Management.Automation.WarningRecord] -and $actual[-1] -eq '0.3.0-rc.4') 'different host version warns and continues'
}
$core=@(Get-SelectedComponents 'darwin-arm64' @() $manifest)
Assert-That (($core -join ',') -eq 'core') 'default selection is core'
Assert-That (((Get-SelectedComponents 'darwin-arm64' @() $manifest -WithPet) -join ',') -eq 'core,pet') 'WithPet selection'
Assert-That (((Get-SelectedComponents 'win32-x64' @('OPENCODE','opencode') $manifest) -join ',') -eq 'core,opencode') 'case-insensitive dedupe'
Assert-That (((Get-SelectedComponents 'win32-x64' @() $manifest -WithWindowsExtras) -join ',') -eq 'core,win-voice-notify,win-local-llm') 'windows extras selection'
$rejected=$false; try { $null=Get-SelectedComponents 'darwin-arm64' @('win-voice-notify') $manifest } catch { $rejected=$true }; Assert-That $rejected 'reject windows-only on mac'
$rejected=$false; try { $null=Get-SelectedComponents 'darwin-arm64' @() $manifest -WithPet -SkipDesktopPet } catch { $rejected=$true }; Assert-That $rejected 'reject pet + skip conflict'
$rejected=$false; try { $null=Get-SelectedComponents 'darwin-arm64' @('bogus') $manifest } catch { $rejected=$true }; Assert-That $rejected 'reject unknown component'
Assert-That ((Get-ModuleRelPath '@aws-sdk/core') -eq '@aws-sdk/core') 'scoped package key'
Assert-That ((Get-SelectionKey @('pet','core','opencode')) -eq 'core+opencode+pet') 'selection key order'
foreach ($platform in 'darwin-arm64','win32-x64') {
    $selection=@(Get-SelectedComponents $platform @() $manifest -WithWarmCollab)
    Assert-That ((Get-SelectionKey $selection) -eq 'core+warm-collab') 'explicit Warm Collab selection'
    Assert-That ((Get-SelectedComponents $platform @() $manifest) -notcontains 'warm-collab') 'warm disabled by default'
    Assert-That (@(Get-ComponentPlugins $manifest $selection $true).Count -eq 11) 'external link excluded from owned plugins'
    Assert-That (@(Get-ComponentPlugins $manifest $selection).Count -eq 12) 'warm pin selected'
}
Assert-That ((Get-SelectionKey @('warm-collab','pet','core','opencode')) -eq 'core+opencode+pet+warm-collab') 'warm lock order'
# snapshot roundtrip with nested empty dir, symlink, executable bit
$work=Join-Path ([IO.Path]::GetTempPath()) ('dsh-v2-pure-'+[guid]::NewGuid().ToString('N').Substring(0,8))
$null=New-Item -ItemType Directory -Path $work -Force
$fakeHome=Join-Path $work 'home'; $desktop=Join-Path (Join-Path $fakeHome 'profiles') 'desktop'; $null=New-Item -ItemType Directory -Path (Join-Path $desktop 'empty') -Force
Set-Content -LiteralPath (Join-Path $desktop 'a.txt') -Value 'hello' -Encoding UTF8
$bin=Join-Path $desktop 'run.sh'; Set-Content -LiteralPath $bin -Value '#!/bin/sh' -Encoding UTF8
if($script:KitIsMacOS){ & /bin/chmod +x $bin; & /bin/ln -s 'a.txt' (Join-Path $desktop 'link.txt') }
Set-Content (Join-Path $fakeHome 'AGENTS.md') 'ordinary file'
if ($script:KitIsWindows) {
    $external=New-Item -ItemType Directory -Path (Join-Path $work 'external')
    Set-Content (Join-Path $external.FullName 'keep') 'sentinel'
    $null=New-Item -ItemType Junction -Path (Join-Path $desktop 'junction') -Target $external.FullName
}
# The same ASAR reader runs under Desktop and Core without a DSH install.
$asar=Join-Path $work 'sample.asar'
$package=[Text.Encoding]::UTF8.GetBytes('{"version":"0.3.0-rc.2"}')
$json='{"files":{"package.json":{"size":'+$package.Length+',"offset":"3"}}}'
$header=[Text.Encoding]::UTF8.GetBytes($json)
$padding=(4 - ($header.Length % 4)) % 4
$writer=New-Object IO.BinaryWriter([IO.File]::Create($asar))
try {
    $writer.Write([int]4)
    $writer.Write([int](8+$header.Length+$padding))
    $writer.Write([int](4+$header.Length+$padding))
    $writer.Write([int]$header.Length)
    $writer.Write($header)
    $writer.Write([byte[]]::new($padding+3))
    $writer.Write($package)
} finally { $writer.Dispose() }
Assert-That ((Get-AsarVersion $asar) -eq '0.3.0-rc.2') 'ASAR UTF-8 package and offset'
function Assert-Rejected([scriptblock]$Action,[string]$Pattern) {
    try { $null = & $Action } catch {
        if ($_.Exception.Message -match $Pattern) { return }
        throw
    }
    throw "Expected rejection: $Pattern"
}
Assert-Rejected { Assert-That 'created' -eq 'overwritten' 'invalid comparison' } 'Unexpected assertion arguments'
Assert-Rejected { Assert-That ('created' -eq 'overwritten') 'wrong provenance' } 'FAIL: wrong provenance'
$missingLink=[pscustomobject]@{dependencies=[pscustomobject]@{'dsh-warm-collab'='link:../missing'}}
Assert-Rejected { Test-WarmCollabLink $desktop $missingLink $null } 'DSH'
Assert-Rejected { Test-WarmCollabLink $desktop $null ([pscustomobject]@{linkedWarmCollab=$true}) } 'DSH'
$previousProfile=$env:USERPROFILE
try {
    $env:USERPROFILE=$work
    Assert-Rejected { Assert-KitHomeSafe $work.ToUpperInvariant() } 'DSH'
    Assert-Rejected { Assert-KitHomeSafe (Join-Path $work '.') } 'DSH'
    Assert-Rejected { Assert-KitHomeSafe $HOME } 'DSH'
    $null=Assert-KitHomeSafe $fakeHome
} finally { $env:USERPROFILE=$previousProfile }
if ($script:KitIsMacOS) {
    $linkTarget=Join-Path $work 'linked-skill-target'
    $linkedSkill=Join-Path $fakeHome 'skills/anima-prompt'
    $null=New-Item -ItemType Directory -Path $linkTarget -Force
    $null=New-Item -ItemType Directory -Path (Split-Path $linkedSkill -Parent) -Force
    & /bin/ln -s $linkTarget $linkedSkill
    Assert-Rejected { Assert-KitHomeSafe $fakeHome } '链接'
    Remove-Item -LiteralPath $linkedSkill -Force
    Remove-Item -LiteralPath (Split-Path $linkedSkill -Parent) -Force
    Remove-Item -LiteralPath $linkTarget -Force
}

# Exercise Windows limits on all runners, using the real shared archive.
$zip=Join-Path $KitRoot $manifest.payload.file
$packages=@{}
foreach ($module in (Get-ComponentModules $manifest @('core'))) { $packages[$module]=$true }
foreach ($plugin in (Get-ComponentPlugins $manifest @('core'))) { $packages[$plugin.name]=$true }
Assert-WindowsArchiveBudget ('x'*39) $zip $packages $false
$packages['@smithy/core']=$true
Assert-WindowsArchiveBudget ('x'*38) $zip $packages $false
Assert-Rejected { Assert-WindowsArchiveBudget ('x'*39) $zip $packages $false } 'MAX_PATH: 260 > 259'
Assert-Rejected { Assert-WindowsArchiveBudget ('x'*66) $zip $packages $false -Electron } 'MAX_PATH'
Assert-WindowsPathBudget '' ('d'*247) $true
Assert-Rejected { Assert-WindowsPathBudget '' ('d'*248) $true } 'MAX_PATH'
Assert-WindowsTreeBudget ('x'*38) $fakeHome
$extraFile=Join-Path $desktop ('u'*100)
Set-Content -LiteralPath $extraFile 'user file'
Assert-Rejected { Assert-WindowsTreeBudget ('x'*80) $fakeHome } 'MAX_PATH'
Remove-Item -LiteralPath $extraFile
Assert-That (!(Test-Path (Join-Path $fakeHome 'env-kit-backups'))) 'preflight created no backup'
$snap=New-KitSnapshot $fakeHome
Assert-That (Test-KitSnapshot $snap) 'new snapshot validates'
$before=Get-KitTreeManifest $desktop
Remove-Tree $desktop
Restore-KitSnapshot $fakeHome $snap
$after=Get-KitTreeManifest $desktop
Assert-That ((Get-TreeDigest $before) -eq (Get-TreeDigest $after)) 'snapshot restore tree matches (types/modes/hashes/links)'
if($script:KitIsMacOS){ Assert-That (Test-Path -LiteralPath (Join-Path $desktop 'link.txt') -PathType Leaf) 'symlink restored' }
Assert-That ((Get-Content (Join-Path $fakeHome 'AGENTS.md')) -eq 'ordinary file') 'ordinary file restored'
if ($script:KitIsWindows) {
    Assert-That (Test-Path (Join-Path $external.FullName 'keep')) 'junction target unchanged'

}
function Assert-RejectedSnapshot {
    $failed=$false
    try { Restore-KitSnapshot $fakeHome $snap } catch { $failed=$true }
    Assert-That $failed 'tampered backup must not restore'
    Assert-That (!(Test-Path (Join-Path $desktop 'extra'))) 'unexpected file did not reach live'
}
$copy=Join-Path $snap 'files/profiles/desktop'
Set-Content (Join-Path $copy 'extra') 'untracked'
Assert-RejectedSnapshot
Remove-Item (Join-Path $copy 'extra')
Remove-Item (Join-Path $copy 'empty')
Assert-RejectedSnapshot
$null=New-Item -ItemType Directory -Path (Join-Path $copy 'empty')
if ($script:KitIsMacOS) {
    & /bin/chmod -x (Join-Path $copy 'run.sh')
    Assert-RejectedSnapshot
    & /bin/chmod +x (Join-Path $copy 'run.sh')
    Remove-Item (Join-Path $copy 'link.txt')
    & /bin/ln -s 'run.sh' (Join-Path $copy 'link.txt')
    Assert-RejectedSnapshot
    Remove-Item (Join-Path $copy 'link.txt')
    & /bin/ln -s 'a.txt' (Join-Path $copy 'link.txt')
}
Assert-That (Test-KitSnapshot $snap) 'clean fixture before hash test'
# snapshot tamper rejects
$target=Join-Path $snap 'files/profiles/desktop/a.txt'; Add-Content -LiteralPath $target -Value 'x'
$rejected=$false; try { Test-KitSnapshot $snap | Out-Null } catch { $rejected=$true }; Assert-That $rejected 'tampered snapshot rejected'
# Confirm failed rollback puts both the tree and marker back.
if ($script:KitIsWindows -or ($script:KitIsMacOS -and $IsMacOS -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq [Runtime.InteropServices.Architecture]::Arm64)) {
    $fakeHome=Get-CanonicalKitHome $fakeHome
    $origin=New-KitSnapshot $fakeHome
    $marker=Join-Path $fakeHome '.env-kit.json'
    Write-Json $marker @{version=$manifest.version;layout='official-home';originBackup=$origin;originPolicy='first-v2-install'}
    Set-Content (Join-Path $desktop 'new.txt') 'unsaved'
    $bytes=[IO.File]::ReadAllText($marker)
    $rollbackArgs = @('-NoProfile')
    if ($script:KitIsWindows) { $rollbackArgs += @('-ExecutionPolicy', 'Bypass') }
    $report=& $Pwsh @rollbackArgs -File (Join-Path $KitRoot 'scripts/Rollback-DSHKit.ps1') -DshHome $fakeHome -Force -TestFailpoint RollbackAfterTreeBeforeMarker
    Assert-That ($LASTEXITCODE -eq 1 -and ($report -join ' ') -match 'RollbackAfterTreeBeforeMarker') 'rollback reached failure after swap'
    Assert-That ((Get-Content (Join-Path $desktop 'new.txt')) -eq 'unsaved') 'rollback undo restores data'
    Assert-That ([IO.File]::ReadAllText($marker) -ceq $bytes) 'rollback undo restores marker'
    Assert-That (!(Test-Path (Join-Path $fakeHome '.env-kit.lock'))) 'rollback releases lock'
    if ($script:KitIsWindows) {
        Assert-That (Test-IsLink (Join-Path $desktop 'junction')) 'junction restored after rollback failure'
        Assert-That ((Get-Content (Join-Path $external.FullName 'keep')) -eq 'sentinel') 'junction target preserved'
    }
    Write-Output 'PASS: rollback fault injection restored tree and marker.'
}
# Simulate a historical release with a known local fixture digest.
$homePins=Join-Path $work 'pin-test'
$desktopPins=Get-ProfileRel $homePins
$null=New-Item -ItemType Directory -Path (Join-Path $desktopPins 'pinned-packages') -Force
$catalog=Read-Json (Join-Path $KitRoot 'manifest.json')
$plugin=$catalog.plugins | Where-Object name -eq 'dsh-warm-collab'
$prior=$plugin.previousPins[0]
$arc=Join-Path $desktopPins (Get-PinRel $prior)
Set-Content -LiteralPath $arc 'fixture'
$prior.sha256=(Get-FileHash $arc).Hash
$pkg=[pscustomobject]@{dependencies=[pscustomobject]@{'dsh-warm-collab'=$prior.source}}
$owner=[pscustomobject]@{state='kit-created'}
$record=[pscustomobject]@{layout='official-home';payloadSha256=$prior.payloadSha256;installedPlugins=@();pluginProvenance=[pscustomobject]@{'dsh-warm-collab'=$owner}}
function Planned-Pins { @(Get-OldPinActions $homePins $record $catalog $pkg).Count }
Assert-That ((Planned-Pins) -eq 0) 'identical user archive without ownership'
$record.installedPlugins=@($plugin.name)
Assert-That ((Planned-Pins) -eq 1) 'owned historical archive'
$pkg.dependencies.'dsh-warm-collab'='link:../dev'
Assert-That ((Planned-Pins) -eq 0) 'local plugin link'
$pkg.dependencies.'dsh-warm-collab'=$plugin.source
Set-Member $pkg 'devDependencies' ([pscustomobject]@{mine=$prior.source.Replace('./','./extra/../')})
Assert-That ((Planned-Pins) -eq 0) 'another dependency uses the archive'
Undo-KitPin $desktopPins $pkg $prior $null
Assert-Hash $arc $prior.sha256
$pkg.devDependencies=[pscustomobject]@{}
Set-Content -LiteralPath $arc 'personal'
Assert-That ((Planned-Pins) -eq 0) 'modified historical archive'
Undo-KitPin $desktopPins $pkg $prior $null
Assert-That ((Get-Content $arc) -eq 'personal') 'changed bytes survive removal'
$original=Join-Path $homePins 'original'
Move-Item -LiteralPath $arc -Destination $original
Set-Content -LiteralPath $arc 'fixture'
Undo-KitPin $desktopPins $pkg $prior $original
Assert-That ((Get-Content $arc) -eq 'personal') 'restore original bytes'
if (!$script:KitIsWindows) {
    Remove-Item -LiteralPath $arc
    Set-Content -LiteralPath $original 'fixture'
    $null=New-Item -ItemType SymbolicLink -Path $arc -Target $original
    Undo-KitPin $desktopPins $pkg $prior $null
    Assert-That (Test-IsLink $arc) 'archive link survives removal'
    Assert-Hash $original $prior.sha256
}
# A v1.x marker has no plugin maps; a hash-verified previous pin declared in
# the catalog is still owned by the kit (legacy-kit path, e.g. v1.4 -> 2.0.x).
$whale=$catalog.plugins | Where-Object name -eq 'dsh-whale-desktop-integration'
$wprior=$whale.previousPins[0]
$warc=Join-Path $desktopPins (Get-PinRel $wprior)
Set-Content -LiteralPath $warc 'whale-fixture'
$wprior.sha256=(Get-FileHash $warc).Hash
$wpkg=[pscustomobject]@{dependencies=[pscustomobject]@{'dsh-whale-desktop-integration'=$wprior.source}}
$legacyRecord=[pscustomobject]@{layout='official-home';payloadSha256=$wprior.payloadSha256}
Assert-That (@(Get-OldPinActions $homePins $legacyRecord $catalog $wpkg).Count -eq 1) 'v1 legacy marker owns historical whale archive'
Set-Content -LiteralPath $warc 'personal-whale'
Assert-That (@(Get-OldPinActions $homePins $legacyRecord $catalog $wpkg).Count -eq 0) 'changed whale archive is not owned'
Set-Content -LiteralPath $warc 'whale-fixture'
$wprov=[ordered]@{'dsh-whale-desktop-integration'=[pscustomobject]@{state='legacy-kit';originalSpec=$wprior.source}}
Assert-That (@(Get-LegacyPinActions $desktopPins $catalog $wprov).Count -eq 1) 'legacyMac provenance owns historical whale archive'
$wprov['dsh-whale-desktop-integration'].originalSpec='file:./pinned-packages/custom.tgz'
Assert-That (@(Get-LegacyPinActions $desktopPins $catalog $wprov).Count -eq 0) 'changed legacy originalSpec is not removed'
Write-Output 'PASS: pin ownership, shared references, links and original archives.'
# Regression: PS 5.1 AutomationNull must serialize companionState as null, not {}.
$nullComp = if (Test-Member ([pscustomobject]@{version='2.0.4'}) 'companionState') { 'unexpected' } else { $null }
$markerNullPath = Join-Path $work 'marker-null.json'
$markerNull = [ordered]@{components=@('core');desktopPet=$false;companionState=$nullComp}
Write-Json $markerNullPath $markerNull
$markerNullRaw = [IO.File]::ReadAllText($markerNullPath)
Assert-That ($markerNullRaw -match '"companionState"\s*:\s*null') 'companionState serializes as JSON null'
$markerNullRead = Read-Json $markerNullPath
Assert-CompanionState $fakeHome $manifest $markerNullRead
$markerEmptyPath = Join-Path $work 'marker-empty.json'
[IO.File]::WriteAllText($markerEmptyPath, '{"components":["core"],"desktopPet":false,"companionState":{}}', (New-Object Text.UTF8Encoding($false)))
$markerEmptyRead = Read-Json $markerEmptyPath
Assert-Rejected { Assert-CompanionState $fakeHome $manifest $markerEmptyRead } 'companionState 缺少字段：installed'
# Regression: Get-TreeDigest fast-path must match canonical per-entry ConvertTo-Json NDJSON.
function Get-ReferenceTreeDigest($Entries) {
    $j = ($Entries | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n"
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $h = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($j))
        ([BitConverter]::ToString($h)).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose() }
}
Assert-That ((Get-TreeDigest @()) -ceq (Get-ReferenceTreeDigest @())) 'empty tree digest parity'
$digestEntries = @(
    [ordered]@{path='a/b\c.txt';type='file';linkTarget=$null;sha256='0123456789abcdef';mode=$null},
    [ordered]@{path="dir/it's `"quoted`" & <tag>";type='file';linkTarget='C:\foo\bar,baz';sha256='fedcba9876543210';mode='755'},
    [ordered]@{path='中文/文件.txt';type='file';linkTarget=$null;sha256='aaaaaaaaaaaaaaaa';mode=$null}
)
Assert-That ((Get-TreeDigest @($digestEntries[0])) -ceq (Get-ReferenceTreeDigest @($digestEntries[0]))) 'single-entry tree digest parity'
Assert-That ((Get-TreeDigest $digestEntries) -ceq (Get-ReferenceTreeDigest $digestEntries)) 'multi-entry special-char tree digest parity'
$digestRoundtripPath = Join-Path $work 'digest-entries.json'
Write-Json $digestRoundtripPath @{entries=$digestEntries}
$digestRoundtrip = @((Read-Json $digestRoundtripPath).entries)
Assert-That ($digestRoundtrip.Count -eq 3) 'PSCustomObject roundtrip has 3 entries'
Assert-That ((Get-TreeDigest $digestRoundtrip) -ceq (Get-ReferenceTreeDigest $digestRoundtrip)) 'PSCustomObject roundtrip tree digest parity'
if ($script:KitIsWindows) {
    # Regression: Copy-Tree must refuse overwriting nested junctions, and Remove-Tree must spare targets.
    $linkSrc = Join-Path $work 'copy-link-src'
    $linkDst = Join-Path $work 'copy-link-dst'
    $linkTarget = Join-Path $work 'copy-link-target'
    $null = New-Item -ItemType Directory -Path (Join-Path $linkSrc 'sub') -Force
    $null = New-Item -ItemType Directory -Path $linkDst -Force
    $null = New-Item -ItemType Directory -Path $linkTarget -Force
    Set-Content -LiteralPath (Join-Path $linkSrc 'sub\a.txt') -Value 'payload' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $linkTarget 'keep.txt') -Value 'keep-me' -Encoding UTF8
    $null = New-Item -ItemType Junction -Path (Join-Path $linkDst 'sub') -Target $linkTarget
    Assert-Rejected { Copy-Tree $linkSrc $linkDst } '拒绝写入链接'
    Assert-That ((Get-Content -LiteralPath (Join-Path $linkTarget 'keep.txt')) -eq 'keep-me') 'link refusal preserves junction target'
    # Copy-Tree should preserve a nested junction in source and Remove-Tree must not touch its target.
    $srcWithLink = Join-Path $work 'src-with-link'
    $dstWithLink = Join-Path $work 'dst-with-link'
    $null = New-Item -ItemType Directory -Path $srcWithLink -Force
    Set-Content -LiteralPath (Join-Path $srcWithLink 'file.txt') -Value 'hello' -Encoding UTF8
    $null = New-Item -ItemType Junction -Path (Join-Path $srcWithLink 'junc') -Target $linkTarget
    Copy-Tree $srcWithLink $dstWithLink
    Assert-That (Test-IsLink (Join-Path $dstWithLink 'junc')) 'Copy-Tree preserves nested junction'
    Assert-That ((Get-Content -LiteralPath (Join-Path $dstWithLink 'file.txt')) -eq 'hello') 'Copy-Tree copies sibling files'
    Remove-Tree $dstWithLink
    Assert-That (!(Test-Path -LiteralPath $dstWithLink)) 'Remove-Tree removes copied directory'
    Assert-That ((Get-Content -LiteralPath (Join-Path $linkTarget 'keep.txt')) -eq 'keep-me') 'Remove-Tree spares nested junction target'
    # Regression: VerifyFileHashes must reject junction ancestors even when bytes match, and Copy/Remove must handle ReadOnly files.
    $verifyRoot = Join-Path $work 'verify-root'
    $verifyExternal = Join-Path $work 'verify-ext'
    $null = New-Item -ItemType Directory -Path (Join-Path $verifyRoot 'pkg\lib') -Force
    $null = New-Item -ItemType Directory -Path $verifyExternal -Force
    $goodFile = Join-Path $verifyRoot 'pkg\lib\ok.txt'
    $extFile = Join-Path $verifyExternal 'ok.txt'
    Set-Content -LiteralPath $goodFile -Value 'same-bytes' -Encoding UTF8
    Set-Content -LiteralPath $extFile -Value 'same-bytes' -Encoding UTF8
    $goodHash = (Get-FileHash -LiteralPath $goodFile -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-That ($null -eq [DshKitWinFast]::VerifyFileHashes($verifyRoot, $verifyRoot, [string[]]@($goodFile), [string[]]@($goodHash), [string[]]@('pkg/lib/ok.txt'))) 'VerifyFileHashes accepts real matching file'
    $null = New-Item -ItemType Junction -Path (Join-Path $verifyRoot 'pkg\junc') -Target $verifyExternal
    Assert-That ([DshKitWinFast]::VerifyFileHashes($verifyRoot, $verifyRoot, [string[]]@((Join-Path $verifyRoot 'pkg\junc\ok.txt')), [string[]]@($goodHash), [string[]]@('pkg/junc/ok.txt')) -eq 'pkg/junc/ok.txt') 'VerifyFileHashes rejects junction ancestor with matching bytes'
    # ReadOnly file overwrite via Copy-Tree and deletion via Remove-Tree.
    $roSrc = Join-Path $work 'ro-src'
    $roDst = Join-Path $work 'ro-dst'
    $null = New-Item -ItemType Directory -Path $roSrc -Force
    $null = New-Item -ItemType Directory -Path $roDst -Force
    Set-Content -LiteralPath (Join-Path $roSrc 'a.txt') -Value 'new-content' -Encoding UTF8
    $roFile = Join-Path $roDst 'a.txt'
    Set-Content -LiteralPath $roFile -Value 'old-content' -Encoding UTF8
    [IO.File]::SetAttributes($roFile, [IO.FileAttributes]::ReadOnly)
    Copy-Tree $roSrc $roDst
    Assert-That ((Get-Content -LiteralPath $roFile) -eq 'new-content') 'Copy-Tree overwrites ReadOnly regular file safely'
    [IO.File]::SetAttributes($roFile, [IO.FileAttributes]::ReadOnly)
    Remove-Tree $roDst
    Assert-That (!(Test-Path -LiteralPath $roDst)) 'Remove-Tree deletes directory containing ReadOnly file'
    Remove-Tree $verifyRoot
    Assert-That ((Get-Content -LiteralPath $extFile) -eq 'same-bytes') 'Remove-Tree on verifyRoot spares external target'
    # Regression: hard-linked destination file must be rejected without touching the external alias.
    $hlSrc = Join-Path $work 'hl-src'
    $hlDst = Join-Path $work 'hl-dst'
    $hlExt = Join-Path $work 'hl-ext.txt'
    $null = New-Item -ItemType Directory -Path $hlSrc -Force
    $null = New-Item -ItemType Directory -Path $hlDst -Force
    Set-Content -LiteralPath (Join-Path $hlSrc 'target.txt') -Value 'overwrite-attempt' -Encoding UTF8
    Set-Content -LiteralPath $hlExt -Value 'external-sentinel' -Encoding UTF8
    $null = New-Item -ItemType HardLink -Path (Join-Path $hlDst 'target.txt') -Target $hlExt
    Assert-Rejected { Copy-Tree $hlSrc $hlDst } '拒绝写入硬链接'
    Assert-That ((Get-Content -LiteralPath $hlExt) -eq 'external-sentinel') 'hard-link refusal preserves external alias'
    # Regression: Remove-Tree and Copy-Tree must reject unpinned junction ancestors relative to Anchor.
    $ancRoot = Join-Path $work 'anc-root'
    $ancExt = Join-Path $work 'anc-ext'
    $null = New-Item -ItemType Directory -Path $ancRoot -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $ancExt 'pkg') -Force
    Set-Content -LiteralPath (Join-Path $ancExt 'pkg\keep.txt') -Value 'outside-anchor' -Encoding UTF8
    $null = New-Item -ItemType Junction -Path (Join-Path $ancRoot '@scope') -Target $ancExt
    Assert-Rejected { Remove-Tree (Join-Path $ancRoot '@scope\pkg') -Anchor $ancRoot } '拒绝通过链接访问'
    Assert-That ((Get-Content -LiteralPath (Join-Path $ancExt 'pkg\keep.txt')) -eq 'outside-anchor') 'anchor check preserves external tree on Remove-Tree'
    Assert-Rejected { Copy-Tree $hlSrc (Join-Path $ancRoot '@scope\pkg') -ToAnchor $ancRoot } '拒绝通过链接访问'
    Assert-That ((Get-Content -LiteralPath (Join-Path $ancExt 'pkg\keep.txt')) -eq 'outside-anchor') 'anchor check preserves external tree on Copy-Tree'
    # Regression: VerifySingleFileHash & ReadFileBytesNoFollow reject junction ancestors.
    $extHash = (Get-FileHash -LiteralPath (Join-Path $ancExt 'pkg\keep.txt') -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-That (-not [DshKitWinFast]::VerifySingleFileHash($ancRoot, (Join-Path $ancRoot '@scope\pkg\keep.txt'), $extHash)) 'VerifySingleFileHash rejects junction ancestor'
    Assert-Rejected { [DshKitWinFast]::ReadFileBytesNoFollow($ancRoot, (Join-Path $ancRoot '@scope\pkg\keep.txt')) } '拒绝通过链接访问'
    Remove-Tree $ancRoot
    Assert-That ((Get-Content -LiteralPath (Join-Path $ancExt 'pkg\keep.txt')) -eq 'outside-anchor') 'Remove-Tree on ancRoot spares external target'
    # Regression: standalone Copy-Tree file-to-file refuses hard-linked destination and spares alias.
    Assert-Rejected { Copy-Tree (Join-Path $hlSrc 'target.txt') (Join-Path $hlDst 'target.txt') } '拒绝写入硬链接'
    Assert-That ((Get-Content -LiteralPath $hlExt) -eq 'external-sentinel') 'standalone file Copy-Tree preserves hard-link alias'
    # Regression: Copy-Tree -Move and missing destination parent beneath a junction ancestor reject before mutating.
    $mvRoot = Join-Path $work 'mv-root'
    $mvExt = Join-Path $work 'mv-ext'
    $mvSrc = Join-Path $work 'mv-src'
    $null = New-Item -ItemType Directory -Path $mvRoot -Force
    $null = New-Item -ItemType Directory -Path $mvExt -Force
    $null = New-Item -ItemType Directory -Path $mvSrc -Force
    Set-Content -LiteralPath (Join-Path $mvSrc 'item.txt') -Value 'move-attempt' -Encoding UTF8
    $null = New-Item -ItemType Junction -Path (Join-Path $mvRoot 'profiles') -Target $mvExt
    Assert-Rejected { Copy-Tree $mvSrc (Join-Path $mvRoot 'profiles\missing\sub') -ToAnchor $mvRoot } '拒绝通过链接访问'
    Assert-That (!(Test-Path -LiteralPath (Join-Path $mvExt 'missing'))) 'no external dir created beneath junction'
    Assert-Rejected { Copy-Tree $mvSrc (Join-Path $mvRoot 'profiles\moved-dir') -Move -ToAnchor $mvRoot } '拒绝通过链接访问'
    Assert-That ((Test-Path -LiteralPath (Join-Path $mvSrc 'item.txt')) -and !(Test-Path -LiteralPath (Join-Path $mvExt 'moved-dir'))) 'Move rejected without relocating source or touching external target'
    # Regression: VerifyFileHashes and Read-JsonNoFollow enforce anchor above node_modules/profile.
    $null = New-Item -ItemType Directory -Path (Join-Path $mvExt 'desktop\node_modules\pkg') -Force
    $bomFile = Join-Path $mvExt 'desktop\node_modules\pkg\package.json'
    [IO.File]::WriteAllBytes($bomFile, [byte[]](0xEF,0xBB,0xBF) + [Text.Encoding]::UTF8.GetBytes('{"version":"1.0.0"}'))
    $bomHash = (Get-FileHash -LiteralPath $bomFile -Algorithm SHA256).Hash.ToLowerInvariant()
    Assert-That ((Read-JsonNoFollow $mvExt $bomFile).version -eq '1.0.0') 'Read-JsonNoFollow strips UTF-8 BOM'
    Assert-Rejected { Read-JsonNoFollow $mvRoot (Join-Path $mvRoot 'profiles\desktop\node_modules\pkg\package.json') } '拒绝通过链接访问'
    Assert-That ([DshKitWinFast]::VerifyFileHashes($mvRoot, (Join-Path $mvRoot 'profiles\desktop\node_modules'), [string[]]@((Join-Path $mvRoot 'profiles\desktop\node_modules\pkg\package.json')), [string[]]@($bomHash), [string[]]@('pkg/package.json')) -eq 'pkg/package.json') 'VerifyFileHashes rejects junction above node_modules'
    Remove-Tree $mvRoot
    Assert-That ((Test-Path -LiteralPath $bomFile)) 'Remove-Tree on mvRoot spares external profile'
    Write-Output 'PASS: PS 5.1 null serialization, digest parity, and Windows link-safety checks.'
}
Remove-Tree $work
Write-Output 'PASS: v2 selection, module keys, snapshot roundtrip/tamper checks.'
# Do not propagate the expected rollback subprocess failure to CI.
exit 0
