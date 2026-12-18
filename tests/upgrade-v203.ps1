# Regression: an isolated v2.0.3 installation upgrades to the candidate whose four
# repacked pins changed bytes but kept their upstream version/filename unchanged.
# Materialize PreviousKit from the released tag, for example:
#   git archive v2.0.3 | tar -x -C /private/tmp/kit203
#   pwsh -NoProfile -File tests/upgrade-v203.ps1 -PreviousKit /private/tmp/kit203 -ElectronArchive <macOS Electron zip>
# Without -ElectronArchive the test covers core + opencode (three repacked pins).
param([Parameter(Mandatory)][string]$PreviousKit,[string]$ElectronArchive,[string]$DshExe,[string]$Pwsh)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/Common.ps1"
if (-not $Pwsh) { $exe = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } elseif ($env:OS -eq 'Windows_NT') { 'pwsh.exe' } else { 'pwsh' }; $Pwsh = Join-Path $PSHOME $exe }
$DshExe=Resolve-DshExe $DshExe
$candidate=Split-Path $PSScriptRoot -Parent
$old=Read-Json (Join-Path $PreviousKit 'manifest.json')
$new=Read-Json (Join-Path $candidate 'manifest.json')
function Check($ok,$msg) { if (!$ok) { throw "FAIL: $msg" } }
Check ($old.version -eq '2.0.3' -and $new.version -eq '2.0.4') 'expected candidate upgrade 2.0.3 -> 2.0.4'
$root=if ($script:KitIsMacOS) { '/private/tmp' } else { [IO.Path]::GetTempPath() }
if ($env:DSH_KIT_TEST_ROOT) { $root=Full-Path $env:DSH_KIT_TEST_ROOT }
$H=Join-Path $root ('k-up203-'+[guid]::NewGuid().ToString('N').Substring(0,8))
$null=New-Item -ItemType Directory -Path $H
function Run-Kit([string]$script,[string[]]$arguments,[int]$expected=0) {
    & $Pwsh -NoProfile -File $script @arguments
    if ($LASTEXITCODE -ne $expected) { throw "FAIL: $script exit $LASTEXITCODE (expected $expected)" }
}
try {
    $base=@('-DshHome',$H,'-DshExe',$DshExe,'-Force')
    $selected=@('-WithOpenCode')
    if ($ElectronArchive) { $selected+=@('-WithPet','-ElectronArchive',$ElectronArchive) }
    Run-Kit (Join-Path $PreviousKit 'scripts/Install-DSHKit.ps1') ($base+$selected)
    $before=Read-Json (Join-Path $H '.env-kit.json')
    Check ($before.version -eq '2.0.3' -and $before.payloadSha256 -eq $old.payload.sha256) 'v2.0.3 baseline installed'
    Check ((@($before.components) -join ',') -eq $(if ($ElectronArchive) { 'core,opencode,pet' } else { 'core,opencode' })) 'v2.0.3 component selection'
    $repacked=@($new.plugins | Where-Object { (Test-Member $_ 'previousSha256') })
    Check ($repacked.Count -eq 4) 'four repacked pins recorded'
    $present=@($repacked | Where-Object { $before.installedPlugins -contains $_.name })
    Check ($present.Count -eq $(if ($ElectronArchive) { 4 } else { 3 })) 'selected repacked pins installed'
    foreach ($p in $present) {
        $pin=Join-Path $H ('profiles/desktop/'+($p.source -replace '^file:\./',''))
        Check ((Get-FileHash -LiteralPath $pin -Algorithm SHA256).Hash -eq $p.previousSha256) "old pin bytes for $($p.name)"
    }
    # A locally modified old pin must be refused before the transaction snapshot;
    # only bytes matching previousSha256 or the new pin may be replaced.
    $victim=$present[0]; $victimPin=Join-Path $H ('profiles/desktop/'+($victim.source -replace '^file:\./',''))
    $original=[IO.File]::ReadAllBytes($victimPin); $markerBefore=[IO.File]::ReadAllText((Join-Path $H '.env-kit.json'))
    try {
        [IO.File]::WriteAllBytes($victimPin,[byte[]]($original+0x00))
        $log=Join-Path $H 'tamper.log'
        & $Pwsh -NoProfile -File (Join-Path $candidate 'scripts/Install-DSHKit.ps1') @($base+$selected) *> $log
        $rc=$LASTEXITCODE
        $text=Get-Content -LiteralPath $log -Raw -Encoding UTF8
        Check ($rc -ne 0 -and $text -match 'Refusing to overwrite an unverified archive') 'tampered pin rejected'
        Check ((Read-Json (Join-Path $H '.env-kit.json')).version -eq '2.0.3') 'rejected upgrade left marker unchanged'
        Check ([IO.File]::ReadAllText((Join-Path $H '.env-kit.json')) -eq $markerBefore) 'rejected upgrade left marker bytes unchanged'
    } finally { [IO.File]::WriteAllBytes($victimPin,$original) }
    # The real upgrade path: same profile, same named pins, different verified bytes.
    Run-Kit (Join-Path $candidate 'scripts/Install-DSHKit.ps1') ($base+$selected)
    $after=Read-Json (Join-Path $H '.env-kit.json')
    Check ($after.version -eq '2.0.4' -and $after.payloadSha256 -eq $new.payload.sha256) 'v2.0.4 marker and payload recorded'
    Check ((@($after.components) -join ',') -eq (@($before.components) -join ',')) 'components retained'
    foreach ($p in $present) {
        $pin=Join-Path $H ('profiles/desktop/'+($p.source -replace '^file:\./',''))
        Check ((Get-FileHash -LiteralPath $pin -Algorithm SHA256).Hash -eq $p.sha256) "new pin bytes for $($p.name)"
        $pkg=Read-Json (Join-Path $H ('profiles/desktop/node_modules/'+$p.name+'/package.json'))
        Check ($pkg.version -eq $p.version) "plugin version unchanged for $($p.name)"
    }
    Run-Kit (Join-Path $candidate 'scripts/Verify-DSHKit.ps1') @('-DshHome',$H)
    Write-Output 'PASS: v2.0.3 verified old pins upgrade to v2.0.4; tampered pin still rejected.'
} finally {
    if(Test-Path -LiteralPath $H){ Remove-Item -LiteralPath $H -Recurse -Force -ErrorAction SilentlyContinue }
}
