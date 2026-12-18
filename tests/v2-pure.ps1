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
    $report=& $Pwsh -NoProfile -File (Join-Path $KitRoot 'scripts/Rollback-DSHKit.ps1') -DshHome $fakeHome -Force -TestFailpoint RollbackAfterTreeBeforeMarker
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
Remove-Tree $work
Write-Output 'PASS: v2 selection, module keys, snapshot roundtrip/tamper checks.'
# Do not propagate the expected rollback subprocess failure to CI.
exit 0
