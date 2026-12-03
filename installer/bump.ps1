#Requires -Version 7.0
[CmdletBinding(DefaultParameterSetName = 'Bump')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Bump')]
    [string]$Version,
    [Parameter(Mandatory, ParameterSetName = 'Verify')]
    [string]$Verify,
    [Parameter(Mandatory, ParameterSetName = 'Print')]
    [switch]$PrintVersion,
    [Parameter(ParameterSetName = 'Bump')]
    [switch]$NoTag,
    [Parameter(ParameterSetName = 'Bump')]
    [switch]$Push
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$props = 'Directory.Build.props'
$manifest = 'src-rs/Cargo.toml'
$lock = 'src-rs/Cargo.lock'
$targets = @(
    @{ Path = $props; Pattern = '(?<=<Version>)\d+\.\d+\.\d+(?=</Version>)' }
    @{ Path = $props; Pattern = '(?<=<FileVersion>)\d+\.\d+\.\d+(?=</FileVersion>)' }
    @{ Path = $props; Pattern = '(?<=<AssemblyVersion>)\d+\.\d+\.\d+(?=\.0</AssemblyVersion>)' }
    @{ Path = $manifest; Pattern = '(?ms)(?<=\[workspace\.package\]\r?\nversion = ")\d+\.\d+\.\d+(?=")' }
)
foreach ($crate in 'jp-app', 'jp-application', 'jp-domain', 'jp-infrastructure') {
    $targets += @{ Path = $lock; Pattern = '(?m)(?<=^name = "' + $crate + '"\r?\nversion = ")\d+\.\d+\.\d+(?=")' }
}

function Invoke-Git {
    git -C $repo @args
    if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') 失败（$LASTEXITCODE）" }
}

function Get-VersionMatches {
    foreach ($target in $targets) {
        $text = [IO.File]::ReadAllText((Join-Path $repo $target.Path))
        $matches = [regex]::Matches($text, $target.Pattern)
        if ($matches.Count -ne 1) { throw "无法唯一定位 $($target.Path) 的版本字段：$($target.Pattern)" }
        $matches[0].Value
    }
}

if ($PrintVersion -or $Verify) {
    $versions = @(Get-VersionMatches | Select-Object -Unique)
    if ($versions.Count -ne 1) { throw "源码版本不一致：$($versions -join ', ')。请使用 bump.ps1 同步。" }
    if ($Verify -and ($Verify -creplace '^v', '') -cne $versions[0]) {
        throw "版本 $Verify 与源码版本 $($versions[0]) 不一致。请使用 bump.ps1 更新版本。"
    }
    return $versions[0]
}

if ($Version -cnotmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') {
    throw '版本号须为三段数字（如 1.3.0）。'
}
# MSI ProductVersion 的硬约束：前两段 <= 255，第三段 <= 65535
$parsedVersion = [version]$Version
if ($parsedVersion.Major -gt 255 -or $parsedVersion.Minor -gt 255 -or
    $parsedVersion.Build -gt 65535) {
    throw 'MSI 版本范围为 255.255.65535。'
}
if ($Push -and $NoTag) { throw '-Push 不能与 -NoTag 同时使用。' }

$tag = "v$Version"
if (-not $NoTag) {
    if (Invoke-Git status --porcelain) { throw '请先提交工作区修改，或使用 -NoTag 只更新版本文件。' }
    if (Invoke-Git tag --list $tag) { throw "标签 $tag 已存在。" }
    if ($Push) { $branch = Invoke-Git symbolic-ref --short HEAD }
}

# 校验所有字段后再修改；只替换本项目 crate 的版本，不改外部依赖。
$null = @(Get-VersionMatches)
$paths = @($props, $manifest, $lock)
foreach ($path in $paths) {
    $fullPath = Join-Path $repo $path
    $original = [IO.File]::ReadAllText($fullPath)
    $updated = $original
    foreach ($target in $targets | Where-Object Path -eq $path) {
        $updated = [regex]::Replace($updated, $target.Pattern, $Version)
    }
    if ($updated -cne $original) { [IO.File]::WriteAllText($fullPath, $updated) }
}

# 写完再读一遍：正则漏改、多改（把依赖版本也改了）都在这里当场暴露
$after = @(Get-VersionMatches | Select-Object -Unique)
if ($after.Count -ne 1 -or $after[0] -cne $Version) {
    throw "版本写入后校验失败：期望 $Version，实际 $($after -join ', ')。请检查脚本顶部的目标字段表。"
}

if (-not $NoTag) {
    if (Invoke-Git status --porcelain -- @paths) {
        Invoke-Git add -- @paths
        Invoke-Git commit -m "发布 $tag"
    }
    Invoke-Git tag -a $tag -m "JekyllPostTool $tag"
    if ($Push) { Invoke-Git push --atomic origin "HEAD:refs/heads/$branch" "refs/tags/$tag" }
}

Write-Output "版本已同步为 $Version"
