param([string]$DshExe,[string]$Pwsh)
if (-not $Pwsh) { $exe = if ($env:OS -eq 'Windows_NT') { 'powershell.exe' } else { 'pwsh' }; $Pwsh = Join-Path $PSHOME $exe }
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/Common.ps1"
if(-not $DshExe){ $DshExe=Resolve-DshExe $null }
function Assert-That($Condition,[string]$Message){ if(-not $Condition){ throw "FAIL: $Message" } }
function Run-Script([string]$Script,[string[]]$Arguments,[int]$Expected=0){ & $Pwsh -NoProfile -File (Join-Path $KitRoot ('scripts/'+$Script)) @Arguments; $ec=$LASTEXITCODE; if($ec -ne $Expected){ throw "FAIL: $Script exit=$ec expected=$Expected" } }
function Add-UserPlugin([string]$H,[string]$Name,[hashtable]$Fields){ $prof=Join-Path (Join-Path $H 'profiles') 'desktop'; $dir=Join-Path (Join-Path $prof 'node_modules') $Name; $null=New-Item -ItemType Directory -Path $dir -Force; $obj=[ordered]@{name=$Name;version='1.0.0'}; foreach($k in $Fields.Keys){$obj[$k]=$Fields[$k]}; Set-Content -LiteralPath (Join-Path $dir 'package.json') -Value ($obj|ConvertTo-Json -Depth 10) -Encoding UTF8; $p=Read-Json (Join-Path $prof 'package.json'); Set-Member $p.dependencies $Name '1.0.0'; Write-Json (Join-Path $prof 'package.json') $p }
function Set-Undici([string]$H,[string]$Version){ $prof=Join-Path (Join-Path $H 'profiles') 'desktop'; $dir=Join-Path (Join-Path $prof 'node_modules') 'undici'; $null=New-Item -ItemType Directory -Path $dir -Force; Set-Content -LiteralPath (Join-Path $dir 'package.json') -Value ('{"name":"undici","version":"'+$Version+'"}') -Encoding UTF8; Set-Content -LiteralPath (Join-Path $dir 'user-marker.txt') -Value 'original' -Encoding UTF8 }
$root = if($script:KitIsMacOS){'/private/tmp'}else{Join-Path ([IO.Path]::GetTempPath()) ''}
$homes=@()
try {
  # A: overwritten module restored when original version satisfies external requirement
  $H=Join-Path $root ('dsh-v2-prov-'+[guid]::NewGuid().ToString('N').Substring(0,8)); $homes+=$H; $null=New-Item -ItemType Directory -Path $H -Force
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force')
  Set-Undici $H '9.0.0'; Add-UserPlugin $H 'my-user-plugin' @{dependencies=@{undici='^9'}}
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithOpenCode')
  $m=Read-Json (Join-Path $H '.env-kit.json'); Assert-That $m.moduleProvenance.undici.state -eq 'overwritten' 'undici provenance overwritten'
  Run-Script 'Uninstall-DSHKit.ps1' @('-Components','opencode','-DshHome',$H,'-Force')
  Assert-That (((Read-Json (Join-Rel $H 'profiles/desktop/node_modules/undici/package.json')).version -eq '9.0.0')) 'original undici restored'
  Assert-That (Test-Path -LiteralPath (Join-Rel $H 'profiles/desktop/node_modules/undici/user-marker.txt')) 'original undici file restored'
  # B: semver conflict refuses uninstall without changes
  $H=Join-Path $root ('dsh-v2-prov-'+[guid]::NewGuid().ToString('N').Substring(0,8)); $homes+=$H; $null=New-Item -ItemType Directory -Path $H -Force
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force')
  Set-Undici $H '8.0.0'; Add-UserPlugin $H 'my-user-plugin' @{dependencies=@{undici='^9'}}
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithOpenCode')
  $before=Get-TreeDigest @(Get-KitTreeManifest (Join-Path (Join-Path $H 'profiles') 'desktop'))
  Run-Script 'Uninstall-DSHKit.ps1' @('-Components','opencode','-DshHome',$H,'-Force') 1
  $after=Get-TreeDigest @(Get-KitTreeManifest (Join-Path (Join-Path $H 'profiles') 'desktop'))
  Assert-That ($before -eq $after) 'semver conflict leaves tree unchanged'
  # C: created module retained for external dependencies and peerDependencies; scoped user sibling preserved
  $H=Join-Path $root ('dsh-v2-prov-'+[guid]::NewGuid().ToString('N').Substring(0,8)); $homes+=$H; $null=New-Item -ItemType Directory -Path $H -Force
  Run-Script 'Install-DSHKit.ps1' @('-DshHome',$H,'-DshExe',$DshExe,'-Force','-WithOpenCode')
  Add-UserPlugin $H 'my-user-plugin' @{dependencies=@{undici='^7.30.0'}}
  Add-UserPlugin $H 'peer-user' @{peerDependencies=@{undici='^7.30.0'}}
  $scoped=Join-Path (Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'node_modules') '@opencode/my-user-tool'; $null=New-Item -ItemType Directory -Path $scoped -Force; Set-Content -LiteralPath (Join-Path $scoped 'package.json') -Value '{"name":"@opencode/my-user-tool","version":"1.0.0"}' -Encoding UTF8
  Run-Script 'Uninstall-DSHKit.ps1' @('-Components','opencode','-DshHome',$H,'-Force')
  $nm=Join-Path (Join-Path (Join-Path $H 'profiles') 'desktop') 'node_modules'
  Assert-That (Test-Path -LiteralPath (Join-Path $nm 'undici')) 'created module kept for external closure'
  Assert-That (Test-Path -LiteralPath (Join-Path $nm '@opencode/my-user-tool')) 'scoped user sibling kept'
  Assert-That (-not (Test-Path -LiteralPath (Join-Path $nm '@opencode/ai'))) 'kit scoped module removed'
  $m=Read-Json (Join-Path $H '.env-kit.json'); Assert-That (-not $m.moduleProvenance.PSObject.Properties['undici']) 'retained module demoted from kit ownership'
  Write-Output 'PASS: v2 module provenance/semver conflict/external closure/scoped sibling checks.'
} finally { foreach($x in $homes){ if(Test-Path -LiteralPath $x){ Remove-Item -LiteralPath $x -Recurse -Force -ErrorAction SilentlyContinue } } }
