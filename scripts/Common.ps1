$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$script:KitRoot = Split-Path $PSScriptRoot -Parent
$script:KitIsWindows = ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSEdition -eq 'Desktop')
$script:KitIsMacOS = -not $script:KitIsWindows -and ([Environment]::OSVersion.Platform -eq [PlatformID]::Unix)

function Read-Json([string]$Path) { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
function Write-Json([string]$Path,$Value) { $text = $Value | ConvertTo-Json -Depth 40; [IO.File]::WriteAllText($Path,$text,(New-Object Text.UTF8Encoding($false))) }
function Read-JsonMap([string]$Path) {
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        Add-Type -AssemblyName System.Web.Extensions
        $s = New-Object Web.Script.Serialization.JavaScriptSerializer
        $s.MaxJsonLength = [int]::MaxValue
        $raw = [IO.File]::ReadAllText($Path)
        return ,$s.DeserializeObject($raw)
    }
    $h = @{}; $o = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
    return $o
}
function Full-Path([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.Path]::IsPathRooted($Path)) { throw '请使用绝对路径。' }
    [IO.Path]::GetFullPath($Path).TrimEnd('\','/')
}
function Test-Member($Object,[string]$Name) { $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name] }
function Set-Member($Object,[string]$Name,$Value) { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force }
function Join-Rel([string]$Base,[string]$Rel) {
    $p = $Base
    foreach ($seg in ($Rel -split '[\\/]+' | Where-Object { $_ })) { $p = Join-Path $p $seg }
    $p
}
function Get-ProfileRel([string]$HomeDir) { Join-Path (Join-Path $HomeDir 'profiles') 'desktop' }
function Get-KitPlatform {
    if ($script:KitIsWindows -and [Environment]::Is64BitOperatingSystem) { return 'win32-x64' }
    if ($script:KitIsMacOS -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq [Runtime.InteropServices.Architecture]::Arm64) { return 'darwin-arm64' }
    throw '仅支持 Windows x64 与 macOS arm64。'
}
function Get-CanonicalKitHome([string]$Path) {
    $full = Full-Path $Path
    if (Test-Path -LiteralPath $full) {
        $item = Get-Item -LiteralPath $full -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "DSH 数据目录不能是链接：$full" }
    }
    if ($script:KitIsMacOS) { return (& /usr/bin/python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1]))' $full).Trim() }
    return $full
}
function Assert-KitHomeSafe([string]$HomeDir) {
    $full = Get-CanonicalKitHome $HomeDir
    $root = [IO.Path]::GetPathRoot($full).TrimEnd('\','/')
    $base = $root.TrimEnd('\','/')
    if (-not $full -or $full -eq $base) { throw '拒绝根目录作为 DSH 数据目录。' }
    if ($script:KitIsWindows) {
        if ($full.Length -gt 100) { throw 'DSH 数据目录路径太长，Windows 可能放不下插件文件。' }
        if ($full.Length -gt 66) { throw 'DSH 数据目录路径过长（需为备份/恢复预留 Windows MAX_PATH 预算）；请使用更短路径。' }
    } elseif ($full -eq $HOME -or $full -eq (Join-Path $HOME '.dsh')) { if ($full -eq $HOME) { throw '拒绝家目录作为 DSH 数据目录。' } }
    return $full
}
function Resolve-DshExe([string]$DshExe) {
    if ($DshExe) { $p = Full-Path $DshExe; if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "找不到 DSH 程序：$p" }; return $p }
    $leaf = if ($script:KitIsMacOS) { 'DeepSeek Harness' } else { 'DeepSeek Harness.exe' }
    $candidates = New-Object Collections.Generic.List[string]
    if ($script:KitIsMacOS) {
        $candidates.Add((Join-Path '/Applications' (Join-Path 'DeepSeek Harness.app' (Join-Path 'Contents' (Join-Path 'MacOS' 'DeepSeek Harness')))))
        $candidates.Add((Join-Path $HOME (Join-Path 'Applications' (Join-Path 'DeepSeek Harness.app' (Join-Path 'Contents' (Join-Path 'MacOS' 'DeepSeek Harness'))))))
    } else {
        foreach ($key in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*') {
            foreach ($entry in @(Get-ItemProperty -Path $key -ErrorAction SilentlyContinue)) {
                if (-not (Test-Member $entry 'DisplayName') -or $entry.DisplayName -notlike 'DeepSeek Harness*') { continue }
                if ((Test-Member $entry 'InstallLocation') -and $entry.InstallLocation) { $candidates.Add((Join-Path $entry.InstallLocation.Trim('"') $leaf)) }
            }
        }
        if ($env:LOCALAPPDATA) { $candidates.Add((Join-Path (Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') 'DeepSeek Harness') $leaf)) }
        if ($env:ProgramFiles) { $candidates.Add((Join-Path (Join-Path $env:ProgramFiles 'DeepSeek Harness') $leaf)) }
    }
    foreach ($candidate in $candidates) { if (Test-Path -LiteralPath $candidate -PathType Leaf) { return (Full-Path $candidate) } }
    throw '没有找到已安装的 DeepSeek Harness；如果装在特殊位置，请加 -DshExe <完整路径>。'
}
function Resolve-DshHome([string]$DshHome) {
    if ($DshHome) { return (Get-CanonicalKitHome $DshHome) }
    if ($env:DSH_HOME -and $env:DSH_HOME.Trim()) { return (Get-CanonicalKitHome $env:DSH_HOME.Trim()) }
    $base = if ($script:KitIsWindows) { $env:USERPROFILE } else { $HOME }
    Full-Path (Join-Path $base '.dsh')
}
function Get-HostVersion([string]$DshExe) {
    if ($script:KitIsMacOS) {
        $macos = Split-Path $DshExe -Parent
        $contents = Split-Path $macos -Parent
        $plist = Join-Path $contents 'Info.plist'
        if (-not (Test-Path -LiteralPath $plist -PathType Leaf)) { throw "找不到 DSH 版本文件：$plist" }
        $v = (& /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' $plist 2>$null | Select-Object -First 1)
        if (-not $v) { throw '无法读取 DSH 版本。' }
        return $v.Trim()
    }
    $asar = Join-Path (Join-Path (Split-Path $DshExe -Parent) 'resources') 'app.asar'
    if (-not (Test-Path -LiteralPath $asar -PathType Leaf)) { throw "找不到 $asar" }
    $reader = New-Object IO.BinaryReader([IO.File]::OpenRead($asar))
    try {
        $null = $reader.ReadUInt32(); $headerSize = $reader.ReadUInt32(); $null = $reader.ReadUInt32(); $jsonSize = $reader.ReadUInt32()
        $json = [Text.Encoding]::UTF8.GetString($reader.ReadBytes($jsonSize))
        Add-Type -AssemblyName System.Web.Extensions
        $serializer = New-Object Web.Script.Serialization.JavaScriptSerializer
        $serializer.MaxJsonLength = [int]::MaxValue; $serializer.RecursionLimit = 500
        $entry = $serializer.DeserializeObject($json)['files']['package.json']
        $null = $reader.BaseStream.Seek((8 + [long]$headerSize + [long]$entry['offset']), [IO.SeekOrigin]::Begin)
        $package = [Text.Encoding]::UTF8.GetString($reader.ReadBytes([int]$entry['size'])) | ConvertFrom-Json
        return $package.version
    } finally { $reader.Dispose() }
}
function Assert-Host([string]$DshExe,$Manifest) {
    $version = Get-HostVersion $DshExe
    if ($version -ne $Manifest.hostVersion) { throw "本套件对应官方 DSH $($Manifest.hostVersion)，你安装的是 $version。请安装对应版本后再试。" }
}
function Assert-KitNotRunning([string]$DshHome) {
    $homeNorm = $DshHome.Replace('\','/').TrimEnd('/')
    if ($script:KitIsMacOS) {
        $ps = & /bin/ps -axo pid=,command=
        $matches = @($ps | Where-Object { $_.Trim() -and $_ -notmatch 'ps -axo' -and ($_ -like "*$DshHome/companions/whale-desktop*" -or ($_ -match '/DeepSeek Harness\.app/Contents/MacOS/DeepSeek Harness' -and $_ -notmatch 'Helper' -and $_ -notmatch '--type=')) })
        if ($matches.Count) { throw "请先完全退出 DeepSeek Harness 及鲸鱼桌宠（或使用 -Force 仅在隔离测试中覆盖）。运行进程数：$($matches.Count)" }
    } else {
        $matches = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and ($_.ExecutablePath -eq $DshHome -or $_.CommandLine -like "*$DshHome\companions\whale-desktop*") })
        $dsh = @(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue)
        if ($matches.Count -or $dsh.Count) { throw '请先完全退出 DeepSeek Harness 及鲸鱼桌宠（或仅在隔离测试中使用 -Force）。' }
    }
}
function Assert-Hash([string]$Path,[string]$Expected) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "缺少文件：$Path" }
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Expected.ToLowerInvariant()) { throw "文件校验不一致：$Path" }
}
function Get-ComponentPlugins($Manifest,[string[]]$Components) { @($Manifest.plugins | Where-Object { $Components -contains $_.component }) }
function Get-ComponentModules($Manifest,[string[]]$Components) {
    $set = New-Object 'Collections.Generic.HashSet[string]'
    foreach ($c in $Manifest.components) { if ($Components -contains $c.id) { foreach ($m in @($c.modules)) { $null = $set.Add($m) } } }
    @($set | Sort-Object)
}
function Get-ModuleRelPath([string]$Name) { if ($Name.StartsWith('@')) { $a=$Name.Split('/'); if ($a.Length -ne 2) { throw "非法 scoped 包名：$Name" }; return (Join-Path $a[0] $a[1]) }; if ($Name -match '/') { throw "非法包名：$Name" }; return $Name }
function Get-SelectionKey([string[]]$Components) { $order = @('core','opencode','pet','win-voice-notify','win-local-llm'); @($order | Where-Object { $Components -contains $_ }) -join '+' }
function Get-SelectedComponents([string]$PlatformId,[string[]]$Components,$Manifest,[switch]$WithOpenCode,[switch]$WithPet,[switch]$WithVoiceNotify,[switch]$WithLocalLlm,[switch]$WithWindowsExtras,[switch]$SkipDesktopPet) {
    $ids = @('core')
    foreach ($c in @($Components)) { foreach ($x in @($c -split ',')) { if ($x.Trim()) { $ids += $x.Trim().ToLowerInvariant() } } }
    if ($WithOpenCode) { $ids += 'opencode' }; if ($WithPet) { $ids += 'pet' }; if ($WithVoiceNotify) { $ids += 'win-voice-notify' }; if ($WithLocalLlm) { $ids += 'win-local-llm' }
    if ($WithWindowsExtras) { $ids += 'win-voice-notify'; $ids += 'win-local-llm' }
    if ($SkipDesktopPet -and ($ids -contains 'pet')) { throw '-SkipDesktopPet 与 pet 组件请求冲突；v2 中 pet 默认不安装，省略 -WithPet/-Components pet 即可。' }
    $valid = @($Manifest.components | ForEach-Object { $_.id })
    foreach ($id in $ids) { if ($valid -notcontains $id) { throw "未知组件：$id" }; $meta = $Manifest.components | Where-Object { $_.id -eq $id }; if (@($meta.platforms) -notcontains $PlatformId) { throw "组件 $id 不支持当前平台 $PlatformId" } }
    @($Manifest.components | Where-Object { $ids -contains $_.id } | ForEach-Object { $_.id })
}
function Expand-SafeZip([string]$Archive,[string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression; Add-Type -AssemblyName System.IO.Compression.FileSystem
    $root = (Full-Path $Destination) + [IO.Path]::DirectorySeparatorChar
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -match '(^|[\\/])\.\.([\\/]|$)|:|^[\\/]') { throw '压缩包内有不安全的路径。' }
            $target = [IO.Path]::GetFullPath((Join-Path $Destination $entry.FullName))
            if (-not $target.StartsWith($root,[StringComparison]::Ordinal)) { throw '压缩包路径越界。' }
            $mode = ($entry.ExternalAttributes -shr 16) -band 0xF000
            if ($mode -eq 0xA000) { throw '压缩包内不允许链接。' }
        }
        [IO.Compression.ZipFileExtensions]::ExtractToDirectory($zip,$Destination)
    } finally { $zip.Dispose() }
}
function Expand-TrustedElectronArchive([string]$Archive,[string]$Destination,[string]$PlatformId) {
    $null = New-Item -ItemType Directory -Path $Destination -Force
    if ($PlatformId -eq 'darwin-arm64') {
        if (-not $script:KitIsMacOS) { throw 'darwin-arm64 Electron 只能在 macOS 解压。' }
        & /usr/bin/ditto -x -k $Archive $Destination
        if ($LASTEXITCODE -ne 0) { throw 'Electron 官方归档解压失败。' }
        $exe = Join-Path $Destination 'Electron.app/Contents/MacOS/Electron'
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Electron 可执行文件缺失。' }
        & /bin/chmod +x $exe
    } else {
        Expand-SafeZip $Archive $Destination
        if (-not (Test-Path -LiteralPath (Join-Path $Destination 'electron.exe') -PathType Leaf)) { throw 'Electron 可执行文件缺失。' }
    }
}
function Copy-Tree([string]$From,[string]$To,[switch]$Move) {
    if ($script:KitIsWindows) {
        $opts = @('/E','/XJ','/R:1','/W:1','/NFL','/NDL','/NJH','/NJS','/NP'); if ($Move) { $opts += '/MOVE' }
        & robocopy $From $To @opts | Out-Null; if ($LASTEXITCODE -ge 8) { throw "复制失败：$From" }; $global:LASTEXITCODE = 0
    } else {
        $parent = Split-Path $To -Parent; if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
        if (Test-Path -LiteralPath $To) { & /bin/cp -a "$From/." "$To/"; if ($LASTEXITCODE -ne 0) { throw "复制失败：$From" }; if ($Move) { Remove-Tree $From } }
        elseif ($Move) { & /bin/mv -- $From $To; if ($LASTEXITCODE -ne 0) { throw "移动失败：$From" } }
        else { & /bin/cp -a -- $From $To; if ($LASTEXITCODE -ne 0) { throw "复制失败：$From" } }
    }
}
function Remove-Tree([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path) -and -not (Test-IsLink $Path)) { return }
    if ($script:KitIsWindows) { & cmd /c rd /s /q "`"$Path`""; if (Test-Path -LiteralPath $Path) { throw "无法删除：$Path" }; $global:LASTEXITCODE = 0 }
    else { & /bin/rm -rf -- $Path; if ($LASTEXITCODE -ne 0) { throw "无法删除：$Path" } }
}
function Test-IsLink([string]$Path) { if (-not (Test-Path -LiteralPath $Path)) { return $false }; $i = Get-Item -LiteralPath $Path -Force; return [bool]($i.Attributes -band [IO.FileAttributes]::ReparsePoint -or ($i.LinkType)) }
function Replace-Tree([string]$From,[string]$To) { Remove-Tree $To; Copy-Tree $From $To -Move }
function Get-KitTreeManifest([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path) -and -not (Test-IsLink $Path)) { return @() }
    if (Test-IsLink $Path) { $i=Get-Item -LiteralPath $Path -Force; return @([ordered]@{path='.';type='symlink';linkTarget=$i.LinkTarget;sha256=$null;mode=$null}) }
    $leafItem=Get-Item -LiteralPath $Path -Force
    if (-not $leafItem.PSIsContainer) { $h=(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant(); $m=$null; if($script:KitIsMacOS){$m=(& /usr/bin/stat -f '%Lp' -- $Path).Trim()}; return @([ordered]@{path='';type='file';linkTarget=$null;sha256=$h;mode=$m}) }
    $result = New-Object Collections.Generic.List[object]
    $base = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('\','/')
    foreach ($item in @(Get-ChildItem -LiteralPath $base -Recurse -Force)) {
        $rel = if ($item.FullName.StartsWith($base + [IO.Path]::DirectorySeparatorChar)) { $item.FullName.Substring($base.Length+1).Replace('\','/') } else { $item.Name }; $type='file'; $hash=$null; $target=$null; $mode=$null
        if (Test-IsLink $item.FullName) { $type='symlink'; $target=$item.LinkTarget }
        elseif ($item.PSIsContainer) { $type='dir' }
        else { $hash=(Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
        if ($script:KitIsMacOS) { $mode=(& /usr/bin/stat -f '%Lp' -- $item.FullName).Trim() }
        $result.Add([ordered]@{path=$rel;type=$type;linkTarget=$target;sha256=$hash;mode=$mode})
    }
    return @($result | Sort-Object { $_.path })
}
function Get-TreeDigest($Entries) { $j = ($Entries | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join "`n"; $sha=[Security.Cryptography.SHA256]::Create(); $h=$sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($j)); ([BitConverter]::ToString($h)).Replace('-','').ToLowerInvariant() }
function New-KitSnapshot([string]$DshHome) {
    $root = Join-Path $DshHome 'env-kit-backups'; $stamp = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,12); $dir = Join-Path $root $stamp
    $null = New-Item -ItemType Directory -Path $dir -Force
    $files = Join-Path $dir 'files'
    $targets = @((Join-Path (Join-Path 'profiles' 'desktop') ''),'AGENTS.md', (Join-Path (Join-Path 'skills' 'anima-prompt') ''),(Join-Path (Join-Path 'skills' 'qwen-prompt') ''),(Join-Path (Join-Path 'skills' 'story') ''), (Join-Path (Join-Path 'companions' 'whale-desktop') ''))
    $targetRels = @('profiles/desktop','AGENTS.md','skills/anima-prompt','skills/qwen-prompt','skills/story','companions/whale-desktop')
    $state = [ordered]@{format=1;id=$stamp;targets=[ordered]@{};parents=[ordered]@{};entries=[ordered]@{};markerKind='absent';markerSha256=$null}
    foreach ($p in 'profiles','skills','companions') { $state.parents[$p] = Test-Path -LiteralPath (Join-Path $DshHome $p) }
    for ($i=0; $i -lt $targetRels.Count; $i++) {
        $rel=$targetRels[$i]; $src=Join-Rel $DshHome $rel; $exists=(Test-Path -LiteralPath $src) -or (Test-IsLink $src); $state.targets[$rel]=[ordered]@{existed=[bool]$exists}
        if ($exists) { $dst=Join-Path $files $rel; $par=Split-Path $dst -Parent; $null=New-Item -ItemType Directory -Path $par -Force; Copy-Tree $src $dst; $entries=@(Get-KitTreeManifest $src); $state.entries[$rel]=$entries; $state.targets[$rel]['digest']=(Get-TreeDigest $entries) }
    }
    $marker = Join-Path $DshHome '.env-kit.json'
    if (Test-Path -LiteralPath $marker -PathType Leaf) { $bytes=[IO.File]::ReadAllBytes($marker); [IO.File]::WriteAllBytes((Join-Path $dir 'marker.bin'),$bytes); $old=$null; try{$old=([Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json)}catch{}; $state.markerKind=$(if($old -and $old.version -eq '2.0.0'){'v2'}else{'official-v1'}); $state.markerSha256=(Get-FileHash -LiteralPath $marker -Algorithm SHA256).Hash.ToLowerInvariant() }
    $json=$state|ConvertTo-Json -Depth 20; [IO.File]::WriteAllText((Join-Path $dir 'snapshot.json'),$json,(New-Object Text.UTF8Encoding($false))); return $dir
}
function Test-KitSnapshot([string]$Path) {
    $full=Full-Path $Path; if (-not (Test-Path -LiteralPath (Join-Path $full 'snapshot.json') -PathType Leaf)) { throw "快照损坏：$full" }
    $s=Read-Json (Join-Path $full 'snapshot.json')
    if ($s.markerKind -eq 'absent') { if (Test-Path -LiteralPath (Join-Path $full 'marker.bin')) { throw '快照 marker 状态不一致。' } } else { $mb=Join-Path $full 'marker.bin'; if (-not (Test-Path -LiteralPath $mb -PathType Leaf)) { throw '快照缺少 marker.bin。' }; if ((Get-FileHash -LiteralPath $mb -Algorithm SHA256).Hash.ToLowerInvariant() -ne $s.markerSha256) { throw '快照 marker.bin 校验失败。' } }
    foreach ($prop in $s.entries.PSObject.Properties) { $rel=$prop.Name; $entries=@($prop.Value); $digest=Get-TreeDigest $entries; if ($s.targets.$rel.digest -and $s.targets.$rel.digest -ne $digest) { throw "快照树校验失败：$rel" }; foreach ($e in $entries) { if ($e.type -eq 'file') { $fp=Join-Path (Join-Path $full 'files') $rel; if($e.path){$fp=Join-Path $fp $e.path}; if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { throw "快照文件缺失：$rel/$($e.path)" }; if ((Get-FileHash -LiteralPath $fp -Algorithm SHA256).Hash.ToLowerInvariant() -ne $e.sha256) { throw "快照文件损坏：$rel/$($e.path)" } } }; if ($s.targets.$rel.digest -ne $digest) { throw "快照摘要缺失/不一致：$rel" } }
    return $true
}
function Restore-KitSnapshot([string]$DshHome,[string]$Path) {
    $null=Test-KitSnapshot $Path; $s=Read-Json (Join-Path $Path 'snapshot.json'); $aside=Join-Path (Join-Path $Path 'current-after') ([guid]::NewGuid().ToString('N').Substring(0,8)); $null=New-Item -ItemType Directory -Path $aside -Force
    $rels=@('profiles/desktop','AGENTS.md','skills/anima-prompt','skills/qwen-prompt','skills/story','companions/whale-desktop')
    foreach ($rel in $rels) { $live=Join-Rel $DshHome $rel; if ((Test-Path -LiteralPath $live) -or (Test-IsLink $live)) { $ap=Join-Path $aside $rel; $null=New-Item -ItemType Directory -Path (Split-Path $ap -Parent) -Force; Copy-Tree $live $ap -Move } }
    foreach ($rel in $rels) { if ($s.targets.$rel.existed) { $src=Join-Path (Join-Path $Path 'files') $rel; $live=Join-Rel $DshHome $rel; $par=Split-Path $live -Parent; $null=New-Item -ItemType Directory -Path $par -Force; Copy-Tree $src $live } }
    if ($script:KitIsMacOS) { foreach ($p in 'profiles','skills','companions') { $pd=Join-Path $DshHome $p; if (-not $s.parents.$p -and (Test-Path -LiteralPath $pd) -and -not (Get-ChildItem -LiteralPath $pd -Force | Select-Object -First 1)) { Remove-Item -LiteralPath $pd -Force } } }
}
function Remove-RetiredKitPlugins([string]$ProfileDir,$Manifest) {
    if (-not (Test-Member $Manifest 'retiredPlugins')) { return $false }
    $packagePath=Join-Path $ProfileDir 'package.json'; if (-not (Test-Path -LiteralPath $packagePath)) { return $false }
    $changed=$false; $package=Read-Json $packagePath; $modules=Join-Path $ProfileDir 'node_modules'
    foreach ($rule in @($Manifest.retiredPlugins)) {
        $name=$rule.name
        if ((Test-Member $package 'dependencies') -and (Test-Member $package.dependencies $name)) { $package.dependencies.PSObject.Properties.Remove($name); $changed=$true }
        $bundles=@($package.dsh.profile.bundles); if ($bundles -contains $name) { Set-Member $package.dsh.profile 'bundles' @($bundles | Where-Object { $_ -ne $name }); $changed=$true }
        $dir=Join-Path $modules $name; if ((Test-Path -LiteralPath $dir) -or (Test-IsLink $dir)) { Remove-Tree $dir; $changed=$true }
        if ((Test-Member $rule 'lastSource') -and $rule.lastSource) { $pin=Join-Rel $ProfileDir ($rule.lastSource -replace '^file:\./',''); if (Test-Path -LiteralPath $pin) { Remove-Item -LiteralPath $pin -Force; $changed=$true } }
    }
    if ($changed) { Write-Json $packagePath $package }
    $lock=Join-Path $ProfileDir 'pnpm-lock.yaml'
    if (Test-Path -LiteralPath $lock) {
        $text=[IO.File]::ReadAllText($lock); $orig=$text
        $names=@($Manifest.retiredPlugins | ForEach-Object { $_.name })
        $lines=$text -split "`r?`n"; $out=New-Object Collections.Generic.List[string]; $removedAny=$false; $i=0
        while($i -lt $lines.Length){ $line=$lines[$i]; $trim=$line.TrimStart(' '); $indent=$line.Length-$trim.Length; $isHeader=$false; foreach($n in $names){ if($trim.StartsWith($n+':') -or $trim.StartsWith($n+'@')){$isHeader=$true;break} }
            if($isHeader){ $removedAny=$true; $i++; while($i -lt $lines.Length -and $lines[$i].Trim().Length -gt 0 -and ($lines[$i].Length-$lines[$i].TrimStart(' ').Length) -gt $indent){$i++}; continue }
            $out.Add($line); $i++ }
        if($removedAny){ $tail=if($text.EndsWith("`n")){"`n"}else{""}; $text=($out -join "`n")+$tail }
        if ($text -ne $orig) { [IO.File]::WriteAllText($lock,$text,(New-Object Text.UTF8Encoding($false))); $changed=$true }
    }
    $speech=Join-Path $ProfileDir 'cordis.patch.yml'
    if (Test-Path -LiteralPath $speech) {
        $t=[IO.File]::ReadAllText($speech); if ($t -match '(?m)^- id:\s*["'']?speech-to-text["'']?\s*$') { $lines=$t -split "`r?`n"; $out=New-Object Collections.Generic.List[string]; $skip=$false; foreach($l in $lines){ if($skip){ if($l -match '^- '){$skip=$false}else{continue} }; if($l -match '^- id:\s*["'']?speech-to-text["'']?\s*$'){$skip=$true;continue}; $out.Add($l) }; [IO.File]::WriteAllText($speech,(($out -join "`n").TrimEnd("`r","`n")+"`n"),(New-Object Text.UTF8Encoding($false))) }
    }
    return $changed
}
function Reset-PackageManagerState([string]$DshHome) {
    $nm=Join-Path (Get-ProfileRel $DshHome) 'node_modules'
    foreach ($n in '.modules.yaml','.pnpm-workspace-state-v1.json','.package-map.json','.pnpm','.bin') { $p=Join-Path $nm $n; if ((Test-Path -LiteralPath $p) -or (Test-IsLink $p)) { Remove-Tree $p } }
}
function Test-KitInstalled([string]$DshHome,$Manifest,[string[]]$Components) {
    $profileDir=Get-ProfileRel $DshHome; $packagePath=Join-Path $profileDir 'package.json'
    if (-not (Test-Path -LiteralPath $packagePath -PathType Leaf)) { throw "缺少 profile：$packagePath" }
    $package=Read-Json $packagePath; $pf=Read-JsonMap (Join-Path $KitRoot 'payload-files.json')
    $plugins=@(Get-ComponentPlugins $Manifest $Components)
    foreach ($p in $plugins) {
        $n=$p.name
        if (-not (Test-Member $package.dependencies $n) -or $package.dependencies.$n -ne $p.source) { throw "插件声明不一致：$n" }
        $installedPath=Join-Path (Join-Path (Join-Path $profileDir 'node_modules') $n) 'package.json'
        if (-not (Test-Path -LiteralPath $installedPath -PathType Leaf) -or (Read-Json $installedPath).version -ne $p.version) { throw "插件未正确安装：$n" }
        Assert-Hash (Join-Rel $profileDir ($p.source -replace '^file:\./','')) $p.sha256
        $prefix='profiles/desktop/node_modules/'+$n+'/'
        foreach ($key in $pf.Keys) {
            if (-not $key.StartsWith($prefix)) { continue }
            $rel=$key.Substring($prefix.Length)
            if ($rel.StartsWith('node_modules/') -or $rel.Contains('/node_modules/')) { continue }
            $live=Join-Path (Join-Path (Join-Path $profileDir 'node_modules') $n) $rel
            if (-not (Test-Path -LiteralPath $live -PathType Leaf) -or (Get-FileHash -LiteralPath $live -Algorithm SHA256).Hash.ToLowerInvariant() -ne $pf[$key]) { throw "插件文件损坏：$n/$rel" }
        }
    }
    $bundles=@($package.dsh.profile.bundles)
    foreach ($b in @($Manifest.officialBundles)) { if ($bundles -notcontains $b) { throw "缺少官方 bundle：$b" } }
    foreach ($p in $plugins) { if ($bundles -notcontains $p.name) { throw "插件未启用：$($p.name)" } }
    foreach ($r in @($Manifest.retiredPlugins)) {
        $n=$r.name
        if ((Test-Member $package.dependencies $n) -or ($bundles -contains $n) -or (Test-Path -LiteralPath (Join-Path (Join-Path $profileDir 'node_modules') $n)) -or (Test-Path -LiteralPath (Join-Rel $profileDir ($r.lastSource -replace '^file:\./','')))) { throw "已退役插件仍有残留：$n" }
    }
    return $true
}
