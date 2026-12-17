param([string]$DshExe,[string]$Pwsh)
if (-not $Pwsh) { $exe = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } elseif ($env:OS -eq 'Windows_NT') { 'pwsh.exe' } else { 'pwsh' }; $Pwsh = Join-Path $PSHOME $exe }
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/Common.ps1"
if(-not $DshExe){ $DshExe=Resolve-DshExe $null }
function Assert-That($Condition,[string]$Message){ if ($args.Count) { throw "Unexpected assertion arguments: $args" }; if(-not $Condition){ throw "FAIL: $Message" } }
function Run-Script([string]$Script,[string[]]$Arguments,[int]$Expected=0){ & $Pwsh -NoProfile -File (Join-Path $KitRoot ('scripts/'+$Script)) @Arguments; $ec=$LASTEXITCODE; if($ec -ne $Expected){ throw "FAIL: $Script exit=$ec expected=$Expected" } }
function Add-UserPlugin([string]$H,[string]$Name,[hashtable]$Fields){ $prof=Join-Path (Join-Path $H 'profiles') 'desktop'; $dir=Join-Path (Join-Path $prof 'node_modules') $Name; $null=New-Item -ItemType Directory -Path $dir -Force; $obj=[ordered]@{name=$Name;version='1.0.0'}; foreach($k in $Fields.Keys){$obj[$k]=$Fields[$k]}; Set-Content -LiteralPath (Join-Path $dir 'package.json') -Value ($obj|ConvertTo-Json -Depth 10) -Encoding UTF8; $p=Read-Json (Join-Path $prof 'package.json'); Set-Member $p.dependencies $Name '1.0.0'; Write-Json (Join-Path $prof 'package.json') $p }
function Set-Undici([string]$H,[string]$Version){ $prof=Join-Path (Join-Path $H 'profiles') 'desktop'; $dir=Join-Path (Join-Path $prof 'node_modules') 'undici'; $null=New-Item -ItemType Directory -Path $dir -Force; Set-Content -LiteralPath (Join-Path $dir 'package.json') -Value ('{"name":"undici","version":"'+$Version+'"}') -Encoding UTF8; Set-Content -LiteralPath (Join-Path $dir 'user-marker.txt') -Value 'original' -Encoding UTF8 }
$root = if($script:KitIsMacOS){'/private/tmp'}else{Join-Path ([IO.Path]::GetTempPath()) ''}
$fixturePrefix='dsh-v2-prov-'
if ($script:KitIsWindows) {
    if ($env:DSH_KIT_TEST_ROOT) { $root=Full-Path $env:DSH_KIT_TEST_ROOT }
    $fixturePrefix='k-'
}
$homes=@()
try {
  Assert-DependencyRanges @(@{from='test';name='valid';version='1.3.0';range='^1.2.3'}) $DshExe
  foreach ($case in @('2.0.0 ^1.2.3','0.3.0 ^0.2.1','1.2.3-beta 1.2.3','1.0.0 invalid')) {
    $v,$r=$case.Split(' ')
    $blocked=$false
    try { Assert-DependencyRanges @(@{from='test';name='bad';version=$v;range=$r}) $DshExe 2>$null } catch { $blocked=$true }
    Assert-That $blocked "rejected $case"
  }
  # A: overwritten module restored when original version satisfies external requirement
  $H=Join-Path $root ($fixturePrefix+[guid]::NewGuid().ToString('N').Substring(0,8)); $homes+=$H; $null=New-Item -ItemType Directory -Path $H -Force
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force')
  Add-UserPlugin $H 'dsh-opencode-go' @{}
  $pin=Join-Path $H 'profiles/desktop/pinned-packages'
  $spec=((Read-Json (Join-Path $KitRoot 'manifest.json')).plugins | Where-Object { $_.name -eq 'dsh-opencode-go' }).source
  $pin=Join-Path $pin ($spec.Split('/')[-1])
  Set-Content $pin 'old pin'
  Set-Undici $H '9.0.0'; Add-UserPlugin $H 'my-user-plugin' @{dependencies=@{undici='^9'}}
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithOpenCode')
  $m=Read-Json (Join-Path $H '.env-kit.json'); Assert-That ($m.moduleProvenance.undici.state -eq 'overwritten') 'undici provenance overwritten'
  Run-Script 'Uninstall-DSHKit.ps1' @('-Components','opencode','-DshHome',$H,'-Force')
  Assert-That (((Read-Json (Join-Rel $H 'profiles/desktop/node_modules/undici/package.json')).version -eq '9.0.0')) 'original undici restored'
  Assert-That (Test-Path -LiteralPath (Join-Rel $H 'profiles/desktop/node_modules/undici/user-marker.txt')) 'original undici file restored'
  Assert-That ((Get-Content $pin) -eq 'old pin') 'original pin restored'
  Assert-That ((Read-Json (Join-Path $H 'profiles/desktop/node_modules/dsh-opencode-go/package.json')).version -eq '1.0.0') 'original plugin restored'
  # B: semver conflict refuses uninstall without changes
  $H=Join-Path $root ($fixturePrefix+[guid]::NewGuid().ToString('N').Substring(0,8)); $homes+=$H; $null=New-Item -ItemType Directory -Path $H -Force
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force')
  Set-Undici $H '10.0.0'; Add-UserPlugin $H 'my-user-plugin' @{dependencies=@{undici='^9'}}
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithOpenCode')
  $backupCount=@(Get-ChildItem (Join-Path $H 'env-kit-backups')).Count
  $before=Get-TreeDigest @(Get-KitTreeManifest (Join-Path (Join-Path $H 'profiles') 'desktop'))
  Run-Script 'Uninstall-DSHKit.ps1' @('-Components','opencode','-DshHome',$H,'-Force') 1
  Assert-That (@(Get-ChildItem (Join-Path $H 'env-kit-backups')).Count -eq $backupCount) 'conflict refused before mutation'
  $after=Get-TreeDigest @(Get-KitTreeManifest (Join-Path (Join-Path $H 'profiles') 'desktop'))
  Assert-That ($before -eq $after) 'semver conflict leaves tree unchanged'
  # C: created module retained for external dependencies and peerDependencies; scoped user sibling preserved
  $H=Join-Path $root ($fixturePrefix+[guid]::NewGuid().ToString('N').Substring(0,8)); $homes+=$H; $null=New-Item -ItemType Directory -Path $H -Force
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithOpenCode')
  Add-UserPlugin $H 'my-user-plugin' @{dependencies=@{undici='^7.30.0'}}
  Add-UserPlugin $H 'peer-user' @{peerDependencies=@{undici='^7.30.0'}}
  Add-UserPlugin $H 'nested' @{dependencies=@{child='^1'};peerDependencies=@{absent='*'};peerDependenciesMeta=@{absent=@{optional=$true}}}
  $nested=Join-Path $H 'profiles/desktop/node_modules/nested/node_modules'
  foreach ($n in 'child','sibling') {
    $dir=New-Item -ItemType Directory -Path (Join-Path $nested $n) -Force
    $pkg=@{name=$n;version='1.0.0'}
    if ($n -eq 'child') { $pkg.dependencies=@{sibling='^1'} }
    Write-Json (Join-Path $dir.FullName 'package.json') $pkg
  }
  Add-UserPlugin $H 'optional-user' @{optionalDependencies=@{undici='^99'}}
  Run-Script 'Uninstall-DSHKit.ps1' @('-Components','opencode','-DshHome',$H,'-Force') 1
  Add-UserPlugin $H 'optional-user' @{optionalDependencies=@{undici='^7'}}
  $scoped=Join-Path (Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'node_modules') '@opencode/my-user-tool'; $null=New-Item -ItemType Directory -Path $scoped -Force; Set-Content -LiteralPath (Join-Path $scoped 'package.json') -Value '{"name":"@opencode/my-user-tool","version":"1.0.0"}' -Encoding UTF8
  Run-Script 'Uninstall-DSHKit.ps1' @('-Components','opencode','-DshHome',$H,'-Force')
  $nm=Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'node_modules'
  Assert-That (Test-Path -LiteralPath (Join-Path $nm 'undici')) 'created module kept for external closure'
  Assert-That (Test-Path -LiteralPath (Join-Path $nm '@opencode/my-user-tool')) 'scoped user sibling kept'
  Assert-That (-not (Test-Path -LiteralPath (Join-Path $nm '@opencode/ai'))) 'kit scoped module removed'
  $m=Read-Json (Join-Path $H '.env-kit.json'); Assert-That (-not $m.moduleProvenance.PSObject.Properties['undici']) 'retained module demoted from kit ownership'
  # An existing linked plugin can predate the first kit installation.
  $H=Join-Path $root ($fixturePrefix+[guid]::NewGuid().ToString('N').Substring(0,8))
  $homes+=$H
  $profileDir=Get-ProfileRel $H
  $nm=Join-Path $profileDir 'node_modules'
  $null=New-Item -ItemType Directory -Path $nm -Force
  $source=Join-Path $H 'dev-plugin'
  $null=New-Item -ItemType Directory -Path $source
  Write-Json (Join-Path $source 'package.json') @{name='dsh-warm-collab';version='0.1.0'}
  $link=Join-Path $nm 'dsh-warm-collab'
  if ($script:KitIsWindows) { $null=New-Item -ItemType Junction -Path $link -Target $source }
  else { & /bin/ln -s '../../../dev-plugin' $link }
  $packagePath=Join-Path $profileDir 'package.json'
  Write-Json $packagePath @{name='dsh-profile-desktop';private=$true;dependencies=@{'dsh-warm-collab'='link:../../dev-plugin'};dsh=@{profile=@{bundles=@('dsh-warm-collab')}}}
  $statePath=Join-Path $H 'warm-collab-state.json'
  Write-Json $statePath @{version=1;sessions=@{a=$false}}
  $before=(Get-FileHash -LiteralPath $packagePath).Hash
  foreach ($step in 'install','upgrade','uninstall','deselect','rollback') {
    switch ($step) {
      'install' { Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithOpenCode') }
      'upgrade' {
        Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithWarmCollab')
        Run-Script 'Verify-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe)
        $linked=Read-Json (Join-Path $H '.env-kit.json')
        Assert-That ($linked.linkedWarmCollab -and $linked.components -contains 'warm-collab') 'linked selection'
        Assert-That ($linked.installedPlugins -notcontains 'dsh-warm-collab') 'external owner'
      }
      'deselect' { Run-Script 'Uninstall-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-Components','warm-collab') }
      'uninstall' { Run-Script 'Uninstall-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-Components','opencode') }
      'rollback' { Run-Script 'Rollback-DSHKit.ps1' @('-DshHome',$H,'-Force') }
    }
    Assert-That (!(Get-ChildItem (Join-Path $profileDir 'pinned-packages') -Filter 'dsh-warm-collab*.tgz' -ErrorAction SilentlyContinue)) 'no duplicate pin'
    $pkg=Read-Json $packagePath
    Assert-That ((Test-IsLink $link) -and (Test-Path (Join-Path $link 'package.json'))) "$step retained link"
    Assert-That ($pkg.dependencies.'dsh-warm-collab' -eq 'link:../../dev-plugin') "$step retained spec"
    Assert-That ($pkg.dsh.profile.bundles -contains 'dsh-warm-collab') "$step retained bundle"
    Assert-That ((Read-Json $statePath).sessions.a -eq $false) "$step retained session choice"
  }
  Assert-That ((Get-FileHash -LiteralPath $packagePath).Hash -eq $before) 'rollback restored pre-kit profile'
  Write-Output 'PASS: pre-kit linked plugin survived install, component removal and rollback.'
  Write-Output 'PASS: v2 module provenance/semver conflict/external closure/scoped sibling checks.'
} finally { foreach($x in $homes){ if(Test-Path -LiteralPath $x){ Remove-Tree $x } } }
