param([string]$DshExe,[string]$PreviousKit,[string]$ReleasedKit)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../scripts/Common.ps1"
$runner = (Get-Process -Id $PID).Path
$DshExe=Resolve-DshExe $DshExe
$manifest=Read-Json (Join-Path $KitRoot 'manifest.json')
$warm=$manifest.plugins | Where-Object { $_.component -eq 'warm-collab' }
$root=if ($script:KitIsMacOS) { '/private/tmp' } elseif ($env:DSH_KIT_TEST_ROOT) { Full-Path $env:DSH_KIT_TEST_ROOT } else { [IO.Path]::GetTempPath() }
function Check($ok,$message) { if ($args.Count -or !$ok) { throw "FAIL: $message" } }
function Invoke-Kit($kit,$action,[string[]]$options=@(),[int]$expected=0) {
    $params=@('-DshHome',$H,'-DshExe',$DshExe)
    if ($action -ne 'Verify') { $params+='-Force' }
    & $runner -NoProfile -File (Join-Path $kit "scripts/$action-DSHKit.ps1") @params @options
    if ($LASTEXITCODE -ne $expected) { throw "FAIL: $action expected $expected got $LASTEXITCODE" }
}
function Check-Warm([bool]$installed) {
    $m=Read-Json $marker
    $p=Read-Json (Join-Path $profileDir 'package.json')
    Check (($m.components -contains 'warm-collab') -eq $installed) 'component'
    Check (($m.installedPlugins -contains $warm.name) -eq $installed) 'owner'
    Check ((Test-Member $p.dependencies $warm.name) -eq $installed) 'dependency'
    Check (($p.dsh.profile.bundles -contains $warm.name) -eq $installed) 'bundle'
    Check ((Test-Path -LiteralPath $dir) -eq $installed) 'module'
    Check ((Test-Path -LiteralPath $pin) -eq $installed) 'archive'
    Check ($m.lockState -eq 'matched') 'lock state'
    Check (((Get-Content (Join-Path $profileDir 'pnpm-lock.yaml') -Raw) -match 'dsh-warm-collab') -eq $installed) 'lock content'
    if ($installed) {
        Assert-Hash $pin $warm.sha256
        Check ($p.dependencies.'dsh-warm-collab' -eq $warm.source) 'pinned spec'
        Check ((Get-Content (Join-Path $dir 'cordis.patch.yml') -Raw) -match 'id: warm-collab') 'patch'
        Check (!(Test-Path (Join-Path $dir 'eval'))) 'no eval corpus'
    }
    Invoke-Kit $KitRoot Verify
}
foreach ($mode in 'fresh','upgrade') {
    $H=Join-Path $root ('w-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $null=New-Item -ItemType Directory -Path $H
    try {
        $profileDir=Get-ProfileRel $H
        $marker=Join-Path $H '.env-kit.json'
        $dir=Join-Path $profileDir 'node_modules/dsh-warm-collab'
        $pin=Join-Path $profileDir ($warm.source -replace '^file:\./','')
        $state=Join-Path $H 'warm-collab-state.json'
        Write-Json $state @{version=1;sessions=@{a=$false}}
        $hash=(Get-FileHash $state).Hash
        if ($mode -eq 'upgrade') {
            $old=if ($PreviousKit) { $PreviousKit } else { $KitRoot }
            Invoke-Kit $old Install
            Check-Warm $false
            $origin=(Read-Json $marker).originBackup
        }
        Invoke-Kit $KitRoot Install @('-WithWarmCollab')
        Check-Warm $true
        if ($mode -eq 'upgrade') { Check ((Read-Json $marker).originBackup -eq $origin) 'preserved origin' }
        $before=(Get-FileHash $marker).Hash
        Invoke-Kit $KitRoot Install @('-Components','warm-collab')
        Check ((Get-FileHash $marker).Hash -eq $before) 'idempotent'
        if ($mode -eq 'fresh') {
            Invoke-Kit $KitRoot Install @('-WithOpenCode')
            Check-Warm $true
            Invoke-Kit $KitRoot Uninstall @('-Components','warm-collab','-TestFailpoint','AfterMarkerWrite') 1
            Check-Warm $true
            Invoke-Kit $KitRoot Uninstall @('-Components','warm-collab')
            Check-Warm $false
            Check ((Read-Json $marker).components -contains 'opencode') 'sibling retained'
            Invoke-Kit $KitRoot Install @('-WithWarmCollab')
            Check-Warm $true
        }
        Invoke-Kit $KitRoot Rollback
        Check (!(Test-Path $marker) -and !(Test-Path $profileDir)) 'rollback'
        Check ((Get-FileHash $state).Hash -eq $hash) 'preserved session state'
        Write-Output "PASS: Warm Collab $mode"
    } finally { Remove-Tree $H }
}

# Use the extracted public releases to exercise their actual marker formats.
$cases=@()
if ($PreviousKit -and (Read-Json (Join-Path $PreviousKit 'manifest.json')).version -eq '2.0.0') {
    $cases+='direct'
    if ($ReleasedKit) { $cases+=@('repair','removed','uninstall') }
}
foreach ($mode in $cases) {
    $H=Join-Path $root ('pins-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $null=New-Item -ItemType Directory -Path $H
    try {
        $profileDir=Get-ProfileRel $H
        $marker=Join-Path $H '.env-kit.json'
        $dir=Join-Path $profileDir 'node_modules/dsh-warm-collab'
        $pin=Join-Path $profileDir (Get-PinRel $warm)
        $prior=$warm.previousPins[0]
        $oldPin=Join-Path $profileDir (Get-PinRel $prior)
        $mine=Join-Path $profileDir 'pinned-packages/dsh-warm-collab-personal.tgz'
        Invoke-Kit $PreviousKit Install @('-WithWarmCollab')
        Assert-Hash $oldPin $prior.sha256
        Copy-Item -LiteralPath $oldPin -Destination $mine
        if ($mode -ne 'direct') {
            Invoke-Kit $ReleasedKit Install
            if ($mode -eq 'removed') { Invoke-Kit $ReleasedKit Uninstall @('-Components','warm-collab') }
            Assert-Hash $oldPin $prior.sha256
        }
        if ($mode -in 'direct','repair') {
            $before=(Get-FileHash $marker).Hash
            Invoke-Kit $KitRoot Install @('-TestFailpoint','AfterMarkerWrite') 1
            Assert-Hash $marker $before
            Assert-Hash $oldPin $prior.sha256
        }
        if ($mode -eq 'uninstall') {
            $saved=[IO.File]::ReadAllBytes($marker)
            foreach ($field in 'payloadSha256','platform','version') {
                $bad=Read-Json $marker
                $bad.$field='mismatch'
                try {
                    Write-Json $marker $bad
                    $before=(Get-FileHash $marker).Hash
                    Invoke-Kit $KitRoot Uninstall @('-Components','warm-collab') 1
                    Assert-Hash $marker $before
                    Assert-Hash $oldPin $prior.sha256
                    Assert-Hash $pin $warm.sha256
                } finally { [IO.File]::WriteAllBytes($marker,$saved) }
            }
            Invoke-Kit $KitRoot Uninstall @('-Components','warm-collab')
            Check ((Read-Json $marker).version -eq $manifest.version) 'patch uninstall updates marker version'
        }
        else { Invoke-Kit $KitRoot Install }
        Check (!(Test-Path $oldPin)) "obsolete pin removed ($mode)"
        Assert-Hash $mine $prior.sha256
        if ($mode -in 'direct','repair') {
            Check-Warm $true
            Invoke-Kit $KitRoot Uninstall @('-Components','warm-collab')
        }
        Check-Warm $false
        Assert-Hash $mine $prior.sha256
        Copy-Item -LiteralPath $mine -Destination $oldPin
        Invoke-Kit $KitRoot Install
        Assert-Hash $oldPin $prior.sha256
        Write-Output "PASS: obsolete archive $mode"
    } finally { Remove-Tree $H }
}
