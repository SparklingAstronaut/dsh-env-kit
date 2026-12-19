# Run once with default options and once with -ExplicitPet:
# pwsh -File tests/upgrade-v14.ps1 -PreviousKit <1.4.0-dir> -Candidate <2.0.4-dir> -ElectronArchive <native-zip>
# Windows: use the extracted official 1.4.0 release and matching Windows Electron.
# macOS: replay the actual published profile, omitting unsupported Windows extras.
param([Parameter(Mandatory)][string]$PreviousKit,
      [Parameter(Mandatory)][string]$ElectronArchive,
      [string]$Candidate,
      [string]$DshExe,[switch]$ExplicitPet,[string]$IntermediateKit,[switch]$CheckReadoption)
$ErrorActionPreference='Stop'
if (-not $Candidate) { $Candidate = Split-Path $PSScriptRoot -Parent }
. (Join-Path $Candidate 'scripts/Common.ps1')
$runner=(Get-Process -Id $PID).Path
$legacyRunner=$runner
if ($script:KitIsWindows -and $PSVersionTable.PSEdition -ne 'Desktop') { $legacyRunner = 'powershell.exe' }
$DshExe=Resolve-DshExe $DshExe
function Check($ok,$msg) { if (!$ok) { throw "FAIL: $msg" } }
$old=Read-Json (Join-Path $PreviousKit 'manifest.json')
$new=Read-Json (Join-Path $Candidate 'manifest.json')
Check ($old.version -eq '1.4.0' -and $new.version -eq '2.0.4') 'expected 1.4.0 -> 2.0.4'
$zip=Join-Path $PreviousKit $old.payload.file
Assert-Hash $zip 'a93da5477fe238b1a761adb5c51503fbb75d1eb6a2193759665f07ddfc167d88'
Assert-Hash $zip $old.payload.sha256
$root=if ($script:KitIsWindows) { [IO.Path]::GetTempPath() } else { '/private/tmp' }
if ($env:DSH_KIT_TEST_ROOT) { $root=Full-Path $env:DSH_KIT_TEST_ROOT }
$H=Join-Path $root ('u14-'+[guid]::NewGuid().ToString('N').Substring(0,8))
$null=New-Item -ItemType Directory -Path $H
function Run-Kit($kit,$action,[string[]]$options=@()) {
    $params=@('-DshHome',$H,'-DshExe',$DshExe)
    if ($action -ne 'Verify') { $params+='-Force' }
    $exe = if ($kit -eq $PreviousKit) { $legacyRunner } else { $runner }
    $cliArgs = @('-NoProfile')
    if ($script:KitIsWindows) { $cliArgs += @('-ExecutionPolicy', 'Bypass') }
    & $exe @cliArgs -File (Join-Path $kit "scripts/$action-DSHKit.ps1") @params @options
    if ($LASTEXITCODE -ne 0) { throw "FAIL: $action exit $LASTEXITCODE" }
}
try {
    $desktop=Get-ProfileRel $H
    $marker=Join-Path $H '.env-kit.json'
    $package=Join-Path $desktop 'package.json'
    $comp=Join-Path $H 'companions/whale-desktop'
    if ($script:KitIsWindows) {
        Run-Kit $PreviousKit Install @('-ElectronArchive',$ElectronArchive)
        Run-Kit $PreviousKit Verify
    } else {
        Write-Output 'macOS replay of 1.4.0 payload (Windows installer not executed)'
        Expand-SafeZip $zip $H
        Assert-Hash $ElectronArchive $new.companion.electron.'darwin-arm64'.sha256
        Expand-TrustedElectronArchive $ElectronArchive (Join-Path $comp 'node_modules/electron/dist') 'darwin-arm64'
        $pkg=Read-Json $package
        $win=@('dsh-local-llm-controller','dsh-voice-notify')
        foreach ($name in $win) {
            Remove-Item -LiteralPath (Join-Path $desktop ($pkg.dependencies.$name -replace '^file:./',''))
            Remove-Tree (Join-Path $desktop "node_modules/$name")
            $pkg.dependencies.PSObject.Properties.Remove($name)
        }
        $pkg.dsh.profile.bundles=@($pkg.dsh.profile.bundles | Where-Object { $_ -notin $win })
        Write-Json $package $pkg
        Write-Json $marker @{version=$old.version;payloadSha256=$old.payload.sha256;layout='official-home';dshExe=$DshExe;desktopPet=$true;hadProfile=$false;installedUtc=[datetime]::UtcNow.ToString('o');backup=(Join-Path $H 'env-kit-backups/legacy')}
    }
    $name='dsh-whale-desktop-integration'
    $prior=$old.plugins | Where-Object name -eq $name
    $next=$new.plugins | Where-Object name -eq $name
    $archive=Join-Path $desktop (Get-PinRel $prior)
    $current=Join-Path $desktop (Get-PinRel $next)
    Check ((Read-Json $package).dependencies.$name -ceq $prior.source) 'original spec'
    Assert-Hash $archive '04710081fa2c72f09359cca57ddce3605b4bc8a78dd9e061933102ed5fa17eb4'
    $position=Join-Path $comp 'position.json'
    Set-Content -LiteralPath $position -Value '{"x":413}'
    $user=Join-Path $desktop 'pinned-packages/user.tgz'
    Copy-Item -LiteralPath $archive -Destination $user
    $before=(Get-FileHash $marker).Hash
    $tree=Get-TreeDigest @(Get-KitTreeManifest $desktop)
    $params=@('-ElectronArchive',$ElectronArchive)
    if ($IntermediateKit) {
        Run-Kit $IntermediateKit Install $params
        $broken=Read-Json $marker
        Check ($broken.version -eq '2.0.1' -and $broken.components -contains 'pet' -and !$broken.companionState) 'published migration defect reproduced'
        $verifyLog=Join-Path $H 'verify-orphan.log'
        $verifyArgs=@('-NoProfile')
        if ($script:KitIsWindows) { $verifyArgs += @('-ExecutionPolicy', 'Bypass') }
        & $runner @verifyArgs -File (Join-Path $Candidate 'scripts/Verify-DSHKit.ps1') -DshHome $H -DshExe $DshExe *> $verifyLog
        $verifyCode=$LASTEXITCODE
        $verifyText=if (Test-Path -LiteralPath $verifyLog) { Get-Content -LiteralPath $verifyLog -Raw -Encoding UTF8 } else { '' }
        Check ($verifyCode -eq 1 -and $verifyText -match '缺少 companionState') 'candidate rejects orphaned pet'
        Write-Output 'PASS: candidate detects missing companionState after released 2.0.1'
    }
    if ($ExplicitPet) { $params+='-WithPet' }
    Run-Kit $Candidate Install $params
    $m=Read-Json $marker
    Check ($m.version -eq '2.0.4' -and $m.originPolicy -eq 'pre-v2-upgrade') 'upgrade policy'
    Check ($m.components -contains 'pet') 'retained pet'
    if ($script:KitIsWindows) {
        Check ($m.components -contains 'win-voice-notify' -and $m.components -contains 'win-local-llm') 'Windows extras'
    }
    Check (!(Test-Path -LiteralPath $archive)) 'legacy archive removed'
    Check ((Read-Json $package).dependencies.$name -ceq $next.source) 'updated pin'
    Assert-Hash $current $next.sha256
    Assert-Hash $user $prior.sha256
    Check ((Read-Json $position).x -eq 413) 'pet position'
    Write-Output 'PASS: real 1.4.0 pin replaced, user archive and position preserved'
    $owned=$m.companionState -and $m.companionState.installed -and $m.companionState.provenance -eq 'legacy-kit'
    if (!$owned) { Write-Warning 'Missing legacy pet provenance; exercising uninstall and rollback' }
    Run-Kit $Candidate Verify
    $repeat=Join-Path $comp 'user-data/repeat.txt'
    $null=New-Item -ItemType Directory -Force -Path (Split-Path $repeat -Parent)
    Set-Content $repeat 'retained'
    Run-Kit $Candidate Install @('-WithPet','-ElectronArchive',(Join-Path $H 'unused.zip'))
    Check ((Get-Content $repeat) -eq 'retained') 'repeat preserves runtime without re-extracting Electron'
    Check ((Read-Json $marker).originBackup -eq $m.originBackup) 'stable origin'
    $uninstallError=$null
    try {
        Run-Kit $Candidate Uninstall @('-Components','pet')
        Run-Kit $Candidate Verify
        Check (!(Test-Path -LiteralPath $comp)) 'pet removed'
        Assert-Hash $user $prior.sha256
        if ($CheckReadoption) {
            $null=New-Item -ItemType Directory -Path $comp -Force
            $personal=Join-Path $comp 'personal.txt'
            Set-Content $personal 'user-owned'
            Run-Kit $Candidate Install @('-WithPet','-ElectronArchive',$ElectronArchive)
            Check ((Read-Json $marker).companionState.provenance -eq 'preexisting') 'new user pet is not legacy-owned'
            Run-Kit $Candidate Uninstall @('-Components','pet')
            Check ((Get-Content $personal) -eq 'user-owned') 'new user pet restored'
            Write-Output 'PASS: user pet installed after legacy uninstall preserved'
        }
    } catch { $uninstallError=$_ }
    Run-Kit $Candidate Rollback
    Check ((Get-FileHash $marker).Hash -eq $before) 'original marker bytes'
    Check ((Get-TreeDigest @(Get-KitTreeManifest $desktop)) -eq $tree) 'original desktop tree'
    Assert-Hash $archive $prior.sha256
    Check ((Read-Json $position).x -eq 413) 'original position'
    Write-Output 'PASS: original desktop tree, marker and position restored'
    if ($uninstallError) { throw $uninstallError }
    Check $owned 'legacy pet provenance'
    Write-Output 'PASS: upgrade, verify, repeat, uninstall and rollback'
} finally { Remove-Tree $H }
