param([string]$Pwsh)
if (-not $Pwsh) { $exe = if ($env:OS -eq 'Windows_NT') { 'powershell.exe' } else { 'pwsh' }; $Pwsh = Join-Path $PSHOME $exe }
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/Common.ps1"
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json')
function Assert-That($Condition,[string]$Message){ if(-not $Condition){ throw "FAIL: $Message" } }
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
if ($script:KitIsMacOS -and $IsMacOS -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq [Runtime.InteropServices.Architecture]::Arm64) {
    $fakeHome=Get-CanonicalKitHome $fakeHome
    $origin=New-KitSnapshot $fakeHome
    $marker=Join-Path $fakeHome '.env-kit.json'
    Write-Json $marker @{version='2.0.0';layout='official-home';originBackup=$origin;originPolicy='first-v2-install'}
    Set-Content (Join-Path $desktop 'new.txt') 'unsaved'
    $bytes=[IO.File]::ReadAllText($marker)
    $report=& $Pwsh -NoProfile -File (Join-Path $KitRoot 'scripts/Rollback-DSHKit.ps1') -DshHome $fakeHome -Force -TestFailpoint RollbackAfterTreeBeforeMarker
    Assert-That ($LASTEXITCODE -eq 1 -and ($report -join ' ') -match 'RollbackAfterTreeBeforeMarker') 'rollback reached failure after swap'
    Assert-That ((Get-Content (Join-Path $desktop 'new.txt')) -eq 'unsaved') 'rollback undo restores data'
    Assert-That ([IO.File]::ReadAllText($marker) -ceq $bytes) 'rollback undo restores marker'
}
Remove-Tree $work
Write-Output 'PASS: v2 selection, module keys, snapshot roundtrip/tamper checks.'
