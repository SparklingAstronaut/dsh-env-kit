# A previous-kit profile must lose the retired voice plugins without losing unrelated plugins or settings.
. "$PSScriptRoot\..\scripts\Common.ps1"
function Assert-That($Condition,[string]$Message) { if ($args.Count) { throw "Unexpected assertion arguments: $args" }; if (-not $Condition) { throw "FAIL: $Message" } }
function Remove-Tree([string]$Path) {
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force }
}
function Sub-Path([string]$Base,[string[]]$Parts) {
    $path = $Base
    foreach ($part in $Parts) { $path = Join-Path $path $part }
    $path
}

$utf8 = New-Object Text.UTF8Encoding($false)
$work = Join-Path ([IO.Path]::GetTempPath()) ('dsh-voice-migration-' + [guid]::NewGuid().ToString('N').Substring(0,8))
$profile = Join-Path (Join-Path $work 'profiles') 'desktop'
$null = New-Item -ItemType Directory -Path (Sub-Path $profile @('node_modules','dsh-gemini-voice')) -Force
$null = New-Item -ItemType Directory -Path (Sub-Path $profile @('node_modules','dsh-voice-router')) -Force
$null = New-Item -ItemType Directory -Path (Sub-Path $profile @('node_modules','my-other-plugin')) -Force
$null = New-Item -ItemType Directory -Path (Sub-Path $profile @('pinned-packages')) -Force

try {
    [IO.File]::WriteAllText((Sub-Path $profile @('node_modules','dsh-gemini-voice','package.json')), '{"name":"dsh-gemini-voice","version":"0.3.7"}', $utf8)
    [IO.File]::WriteAllText((Sub-Path $profile @('node_modules','dsh-voice-router','package.json')), '{"name":"dsh-voice-router","version":"0.1.2"}', $utf8)
    [IO.File]::WriteAllText((Sub-Path $profile @('node_modules','my-other-plugin','package.json')), '{"name":"my-other-plugin","version":"9.9.9"}', $utf8)
    [IO.File]::WriteAllText((Sub-Path $profile @('pinned-packages','dsh-gemini-voice-0.3.7.tgz')), 'old-gemini-archive', $utf8)
    [IO.File]::WriteAllText((Sub-Path $profile @('pinned-packages','dsh-voice-router-0.1.2-kit-1.0.2.tgz')), 'old-router-archive', $utf8)
    [IO.File]::WriteAllText((Sub-Path $profile @('pinned-packages','keep-me.tgz')), 'keep-this-archive', $utf8)
    $packageText = @'
{
  "name": "dsh-profile-desktop",
  "private": true,
  "dependencies": {
    "my-other-plugin": "9.9.9",
    "dsh-gemini-voice": "file:./pinned-packages/dsh-gemini-voice-0.3.7.tgz",
    "dsh-voice-router": "file:./pinned-packages/dsh-voice-router-0.1.2-kit-1.0.2.tgz"
  },
  "dsh": {
    "profile": {
      "bundles": ["@deepseek-ai/dsh-base", "my-other-plugin", "dsh-gemini-voice", "dsh-voice-router"]
    }
  }
}
'@
    [IO.File]::WriteAllText((Join-Path $profile 'package.json'), $packageText, $utf8)
    $lockText = @'
lockfileVersion: '9.0'
importers:
  .:
    dependencies:
      dsh-gemini-voice:
        specifier: file:./pinned-packages/dsh-gemini-voice-0.3.7.tgz
        version: file:pinned-packages/dsh-gemini-voice-0.3.7.tgz
      my-other-plugin:
        specifier: 9.9.9
        version: 9.9.9
packages:
  dsh-gemini-voice@file:pinned-packages/dsh-gemini-voice-0.3.7.tgz:
    version: 0.3.7
  dsh-voice-router@file:pinned-packages/dsh-voice-router-0.1.2-kit-1.0.2.tgz: {}
snapshots:
  dsh-gemini-voice@file:pinned-packages/dsh-gemini-voice-0.3.7.tgz:
    dependencies:
      ws: 8.23.2
'@
    [IO.File]::WriteAllText((Join-Path $profile 'pnpm-lock.yaml'), $lockText, $utf8)
    $settingsText = @'
- id: locale
  config:
    preference: en
- id: speech-to-text
  name: "@deepseek-ai/dsh-experimental-speech-to-text"
  config:
    defaultProvider: auto-router
    language: auto
- id: agent-default-model
  config:
    model: mine
'@
    [IO.File]::WriteAllText((Join-Path $profile 'cordis.patch.yml'), $settingsText, $utf8)

    $manifest = Read-Json (Join-Path $PSScriptRoot '..\manifest.json')
    $changed = Remove-RetiredKitPlugins $profile $manifest
    Assert-That ($changed -eq $true) 'retired plugins were detected'
    $package = Read-Json (Join-Path $profile 'package.json')
    Assert-That (-not (Test-Member $package.dependencies 'dsh-gemini-voice')) 'Gemini voice dependency removed'
    Assert-That (-not (Test-Member $package.dependencies 'dsh-voice-router')) 'voice router dependency removed'
    Assert-That ($package.dependencies.'my-other-plugin' -eq '9.9.9') 'unrelated dependency kept'
    Assert-That (@($package.dsh.profile.bundles) -notcontains 'dsh-gemini-voice') 'Gemini voice bundle disabled'
    Assert-That (@($package.dsh.profile.bundles) -notcontains 'dsh-voice-router') 'voice router bundle disabled'
    Assert-That (@($package.dsh.profile.bundles) -contains 'my-other-plugin') 'unrelated bundle kept'
    Assert-That (-not (Test-Path -LiteralPath (Sub-Path $profile @('node_modules','dsh-gemini-voice')))) 'Gemini voice files removed'
    Assert-That (-not (Test-Path -LiteralPath (Sub-Path $profile @('node_modules','dsh-voice-router')))) 'voice router files removed'
    Assert-That (Test-Path -LiteralPath (Sub-Path $profile @('node_modules','my-other-plugin','package.json'))) 'unrelated plugin files kept'
    Assert-That (-not (Test-Path -LiteralPath (Sub-Path $profile @('pinned-packages','dsh-gemini-voice-0.3.7.tgz')))) 'Gemini voice pin removed'
    Assert-That (-not (Test-Path -LiteralPath (Sub-Path $profile @('pinned-packages','dsh-voice-router-0.1.2-kit-1.0.2.tgz')))) 'voice router pin removed'
    Assert-That (Test-Path -LiteralPath (Sub-Path $profile @('pinned-packages','keep-me.tgz'))) 'unrelated pin kept'
    $lock = [IO.File]::ReadAllText((Join-Path $profile 'pnpm-lock.yaml'))
    Assert-That (-not $lock.Contains('dsh-gemini-voice')) 'Gemini voice lock entries removed'
    Assert-That (-not $lock.Contains('dsh-voice-router')) 'voice router lock entries removed'
    Assert-That ($lock.Contains('my-other-plugin')) 'unrelated lock entries kept'
    $settings = [IO.File]::ReadAllText((Join-Path $profile 'cordis.patch.yml'))
    Assert-That ($settings -notmatch '(?m)^- id: speech-to-text\s*$') 'stale speech selection removed'
    Assert-That ($settings -match '(?m)^- id: locale\s*$' -and $settings.Contains('preference: en')) 'unrelated settings kept'
    Assert-That ($settings.Contains('- id: agent-default-model')) 'later settings kept'
    $changedAgain = Remove-RetiredKitPlugins $profile $manifest
    Assert-That ($changedAgain -eq $false) 'second migration is a no-op'
    Assert-That ([IO.File]::ReadAllText((Join-Path $profile 'cordis.patch.yml')) -eq $settings) 'no-op leaves settings untouched'
    Write-Output 'PASS: retired voice plugins migrate without touching unrelated profile data.'
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
