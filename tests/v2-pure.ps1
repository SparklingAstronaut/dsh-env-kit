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
$snap=New-KitSnapshot $fakeHome
Assert-That (Test-KitSnapshot $snap) 'new snapshot validates'
$before=Get-KitTreeManifest $desktop
Remove-Item -LiteralPath $desktop -Recurse -Force
Restore-KitSnapshot $fakeHome $snap
$after=Get-KitTreeManifest $desktop
Assert-That ((Get-TreeDigest $before) -eq (Get-TreeDigest $after)) 'snapshot restore tree matches (types/modes/hashes/links)'
if($script:KitIsMacOS){ Assert-That (Test-Path -LiteralPath (Join-Path $desktop 'link.txt') -PathType Leaf) 'symlink restored' }
# snapshot tamper rejects
$target=Join-Path $snap 'files/profiles/desktop/a.txt'; Add-Content -LiteralPath $target -Value 'x'
$rejected=$false; try { Test-KitSnapshot $snap | Out-Null } catch { $rejected=$true }; Assert-That $rejected 'tampered snapshot rejected'
Remove-Item -LiteralPath $work -Recurse -Force
Write-Output 'PASS: v2 selection, module keys, snapshot roundtrip/tamper checks.'
