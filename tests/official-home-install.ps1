param([string]$DshExe,[string]$ElectronArchive,[string]$Pwsh)
if (-not $Pwsh) { $exe = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } elseif ($env:OS -eq 'Windows_NT') { 'pwsh.exe' } else { 'pwsh' }; $Pwsh = Join-Path $PSHOME $exe }
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/Common.ps1"
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json')
if(-not $DshExe){ $DshExe=Resolve-DshExe $null }
function Assert-That($Condition,[string]$Message){ if ($args.Count) { throw "Unexpected assertion arguments: $args" }; if(-not $Condition){ throw "FAIL: $Message" } }
function Run-Script([string]$Script,[string[]]$Arguments,[int]$Expected=0){ & $Pwsh -NoProfile -File (Join-Path $KitRoot ('scripts/'+$Script)) @Arguments; $ec=$LASTEXITCODE; if($ec -ne $Expected){ throw "FAIL: $Script exit=$ec expected=$Expected" } }
$root = if($script:KitIsMacOS){'/private/tmp'}else{Join-Path ([IO.Path]::GetTempPath()) ''}
$fixturePrefix='dsh-v2-lifecycl-'
if ($script:KitIsWindows) {
    if ($env:DSH_KIT_TEST_ROOT) { $root=Full-Path $env:DSH_KIT_TEST_ROOT }
    $fixturePrefix='k-'
}
$H=Join-Path $root ($fixturePrefix+[guid]::NewGuid().ToString('N').Substring(0,8))
$null=New-Item -ItemType Directory -Path $H -Force
try {
  $base=@('-DshHome',$H,'-DshExe',$DshExe,'-Force')
  Run-Script 'Install-DSHKit.ps1' $base
  Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H)
  $p=Read-Json (Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'package.json')
  $m=Read-Json (Join-Path $H '.env-kit.json')
  Assert-That (($m.components -join ',') -eq 'core') 'fresh core marker'
  Assert-That (@($p.dependencies.PSObject.Properties).Count -eq 11) 'core deps 11'
  Assert-That (-not (Test-Path (Join-Path (Join-Path $H 'companions') 'whale-desktop'))) 'no pet by default'
  Assert-That (-not (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'node_modules') 'undici'))) 'no opencode-only dep in core'
  Assert-That ($m.lockState -eq 'matched') 'core matched lock'
  $before=(Read-Json (Join-Path $H '.env-kit.json')).installedUtc
  Run-Script 'Install-DSHKit.ps1' $base
  Assert-That ((Read-Json (Join-Path $H '.env-kit.json')).installedUtc -eq $before) 'repeat install is no-op'
  Run-Script 'Install-DSHKit.ps1' ($base + @('-WithOpenCode'))
  Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H)
  $m=Read-Json (Join-Path $H '.env-kit.json'); $p=Read-Json (Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'package.json')
  Assert-That (($m.components -join ',') -eq 'core,opencode') 'opencode added'
  Assert-That ($p.dependencies.'dsh-opencode-go') 'opencode pinned dep'
  Assert-That ($m.lockState -eq 'matched') 'opencode matched lock'
  if($ElectronArchive){
    $comp=Join-Path $H 'companions/whale-desktop'
    $null=New-Item -ItemType Directory -Path $comp -Force
    Set-Content (Join-Path $comp 'original.txt') 'user copy'
    Set-Content (Join-Path $comp 'position.json') '{"x":1}'
    Run-Script 'Install-DSHKit.ps1' ($base + @('-WithPet','-ElectronArchive',$ElectronArchive))
    Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H)
    $m=Read-Json (Join-Path $H '.env-kit.json')
    Assert-That (($m.components -join ',') -eq 'core,opencode,pet') 'pet added'
    $el=Join-Path (Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $H 'companions') 'whale-desktop') 'node_modules') 'electron') 'dist') 'Electron.app/Contents/MacOS/Electron'
    if ($script:KitIsWindows) { $el=Join-Path $comp 'node_modules/electron/dist/electron.exe' }
    Assert-That (Test-Path -LiteralPath $el -PathType Leaf) 'electron installed'
    if ($script:KitIsMacOS) {
      & /bin/chmod -x $el
      Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H) 1
      & /bin/chmod +x $el
    }
    $markerPath=Join-Path $H '.env-kit.json'
    $savedMarker=[IO.File]::ReadAllBytes($markerPath)
    foreach ($case in 'missing','null','installed','sourceDigest','provenance','desktopPet','originalBackup') {
      $bad=Read-Json $markerPath
      switch ($case) {
        'missing' { $bad.PSObject.Properties.Remove('companionState') }
        'null' { $bad.companionState=$null }
        'installed' { $bad.companionState.installed=$false }
        'sourceDigest' { $bad.companionState.sourceDigest='invalid' }
        'provenance' { $bad.companionState.provenance='unknown' }
        'desktopPet' { $bad.desktopPet=$false }
        'originalBackup' { $bad.companionState.originalBackup=$null }
      }
      try {
        Write-Json $markerPath $bad
        Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H) 1
        if ($case -eq 'null') { Run-Script 'Install-DSHKit.ps1' $base 1 }
      } finally { [IO.File]::WriteAllBytes($markerPath,$savedMarker) }
    }
    Write-Output 'PASS: Verify rejects inconsistent companion state and ambiguous ownership'
    $original=$m.companionState.originalBackup
    Move-Item -LiteralPath $original -Destination "$original-away"
    Run-Script 'Uninstall-DSHKit.ps1' @('-Components','pet','-DshHome',$H,'-Force') 1
    Assert-That (Test-Path (Join-Path $comp 'node_modules/electron')) 'missing backup leaves pet intact'
    Move-Item -LiteralPath "$original-away" -Destination $original
    Set-Content (Join-Path $comp 'position.json') '{"x":2}'
    Run-Script 'Uninstall-DSHKit.ps1' @('-Components','pet','-DshHome',$H,'-Force')
    Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H)
    Assert-That ((Get-Content (Join-Path $comp 'original.txt')) -eq 'user copy') 'original restored'
    Assert-That ((Read-Json (Join-Path $comp 'position.json')).x -eq 1) 'original runtime restored'
    $state=(Read-Json (Join-Path $H '.env-kit.json')).companionState
    $saved=Join-Path $state.lastRuntimeBackup 'files/companions/whale-desktop/position.json'
    $bytes=[IO.File]::ReadAllBytes($saved)
    Set-Content $saved '{}'
    Run-Script 'Install-DSHKit.ps1' ($base + @('-WithPet','-ElectronArchive',$ElectronArchive)) 1
    Assert-That (Test-Path (Join-Path $comp 'original.txt')) 'corrupt runtime blocked'
    [IO.File]::WriteAllBytes($saved,$bytes)
    Run-Script 'Install-DSHKit.ps1' ($base + @('-WithPet','-ElectronArchive',$ElectronArchive))
    Assert-That ((Read-Json (Join-Path $comp 'position.json')).x -eq 2) 'runtime survived reinstall'
  }
  # A v2.0.0 marker is a v2-format marker: upgrading it must keep its optional
  # components and origin metadata instead of falling through to the v1 branch.
  Run-Script 'Install-DSHKit.ps1' ($base + @('-WithWarmCollab'))
  $beforeUpgrade=Read-Json (Join-Path $H '.env-kit.json')
  $beforeComponents=@($beforeUpgrade.components | Sort-Object) -join ','
  $beforeOrigin=$beforeUpgrade.originPolicy
  $beforeOriginBackup=$beforeUpgrade.originBackup
  $beforeUpgrade.version='2.0.0'
  Write-Json (Join-Path $H '.env-kit.json') $beforeUpgrade
  Run-Script 'Install-DSHKit.ps1' $base
  Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H)
  $afterUpgrade=Read-Json (Join-Path $H '.env-kit.json')
  Assert-That ((@($afterUpgrade.components | Sort-Object) -join ',') -eq $beforeComponents) 'v2.0.0 marker upgrade retains selected components'
  Assert-That ($afterUpgrade.originPolicy -eq $beforeOrigin) 'v2.0.0 marker upgrade keeps originPolicy'
  Assert-That ($afterUpgrade.originBackup -eq $beforeOriginBackup) 'v2.0.0 marker upgrade keeps originBackup'
  Assert-That ($afterUpgrade.components -contains 'warm-collab') 'warm-collab retained after v2.0.0 marker upgrade'
  $warmPkg=Join-Path (Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'node_modules/dsh-warm-collab') 'package.json'
  Assert-That ((Read-Json $warmPkg).version -eq '0.1.1') 'upgraded warm-collab is 0.1.1'
  Run-Script 'Rollback-DSHKit.ps1' @('-DshHome',$H,'-Force')
  Assert-That (-not (Test-Path -LiteralPath (Join-Path (Join-Path $H 'profiles') 'desktop'))) 'rollback removes profile'
  Assert-That (-not (Test-Path -LiteralPath (Join-Path $H '.env-kit.json'))) 'rollback removes marker'
  if($script:KitIsMacOS){ Assert-That (-not (Test-Path -LiteralPath (Join-Path $H 'profiles'))) 'fresh rollback removes empty profiles parent'; Assert-That (-not (Test-Path -LiteralPath (Join-Path $H 'skills'))) 'fresh rollback removes skills parent'; Assert-That (-not (Test-Path -LiteralPath (Join-Path $H 'companions'))) 'fresh rollback removes companions parent' }
  Write-Output 'PASS: v2 install incremental verify uninstall rollback lifecycle.'
} finally { if(Test-Path -LiteralPath $H){ Remove-Item -LiteralPath $H -Recurse -Force -ErrorAction SilentlyContinue } }
