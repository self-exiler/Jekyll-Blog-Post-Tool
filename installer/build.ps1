#Requires -Version 7.0
<#
.SYNOPSIS
    构建 Jekyll Post Tool 的两个 Windows 安装包（WiX 5 MSI）。

.DESCRIPTION
    这是唯一的构建入口：本地与 GitHub Actions 都只调用本脚本，YAML 里不允许复述
    dotnet publish / cargo build / wix build。

    两个发行版都不自包含运行时，运行时在**安装时检测 + 引导用户下载**：

      .NET 版  框架依赖发布（--self-contained false / WindowsAppSDKSelfContained=false）。
               MSI 只装应用文件；.NET 10 x64 运行时由安装向导检测，缺失时给官方下载按钮。
      Rust 版  未打包 WinUI 3 应用。exe 旁只带 Microsoft.WindowsAppRuntime.dll（2.5 MB
               的转发 DLL，winui3 的 MsixDynamicDependency 是静态导入，缺它进程在 main
               之前就 0xC0000135 退出），**不是**运行时本体；Windows App Runtime 框架包
               同样由安装向导检测，缺失时给官方下载按钮。

    每个 Build-* 结束前都会断言产物确实不是自包含（Assert-FrameworkDependent）。
    谁把 SelfContained 改回 true、或 SDK 默认行为变化把运行时塞进发布目录，这里当场炸掉，
    而不是等用户装完打不开应用才发现。

.PARAMETER Version
    安装包版本（三段数字，如 1.3.0）。省略时取 bump.ps1 -PrintVersion（即源码里的版本）。

.PARAMETER Target
    all（默认）/ dotnet / rust。

.PARAMETER SkipPublish
    复用已有编译产物，只重新打 MSI（调试 wxs 用）。

.PARAMETER SkipTests
    跳过单元测试。CI 不允许用它——流水线要拦住坏提交。

.PARAMETER WixPath
    指定 WiX 5 可执行文件。默认用仓库 .config/dotnet-tools.json 里钉住的 5.0.2
    （dotnet tool restore），保证本地与 CI 的打包器版本完全一致。

.EXAMPLE
    pwsh -File installer\build.ps1                     # 两个版本都构建
    pwsh -File installer\build.ps1 -Version 1.3.0      # 指定版本号
    pwsh -File installer\build.ps1 -Target rust -SkipTests
#>
param(
    [string]$Version,
    [ValidateSet("all", "dotnet", "rust")]
    [string]$Target = "all",
    [switch]$SkipPublish,
    [switch]$SkipTests,
    [string]$WixPath
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$stageRoot = Join-Path $PSScriptRoot "staging"
$cacheDir = Join-Path $PSScriptRoot "cache"
$outputDir = Join-Path $PSScriptRoot "output"

# Rust 版依赖的 Windows App Runtime 版本。改这里必须同步：
#   - installer/JekyllPostTool.Rust.wxs 的 JPT_WINAPPSDK_MIN / JPT_WINAPPSDK_URL
#   - src-rs 里 winui3 的 PackageDependency::initialize() 探测的主版本（见 src-rs/README.md）
# build.ps1 会校验前两项，漏改直接失败。
$WinAppSdkVersion = "2.5.1"
$WinAppSdkRedistUrl = "https://aka.ms/windowsappsdk/2.5/2.5.1/Microsoft.WindowsAppRuntime.Redist.2.5.zip"
# 固定 redist ZIP 的校验和：上游换包（或镜像被投毒）时当场失败，而不是把来路不明的 DLL 打进 MSI
$WinAppSdkRedistSha256 = "3C6D3B4D80A194BB4F9A9A91E00F074B7D539929AB53FB7DDE3EF9D8A21DDBB4"

$WixVersion = "5.0.2"
$WixUiExtensionId = "WixToolset.UI.wixext"
$WixUiExtension = "$WixUiExtensionId/$WixVersion"

# ---------------------------------------------------------------- 通用工具

function ConvertTo-NumericVersion([string]$Text) {
    # '2.5.1' / '2.3.1-preview' -> '2.5.1.0' / '2.3.1.0'
    $numeric = ($Text -split '-')[0]
    $parts = @($numeric.Split('.') | ForEach-Object { [int]$_ })
    while ($parts.Count -lt 4) { $parts += 0 }
    ($parts[0..3] -join '.')
}

function Resolve-Version {
    if (-not $Version) {
        $Version = (& (Join-Path $PSScriptRoot "bump.ps1") -PrintVersion).Trim()
    }
    if ($Version -cnotmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$') {
        throw "安装包版本必须是三段数字（如 1.3.0），收到：$Version"
    }
    # MSI ProductVersion 的硬约束：前两段 <= 255，第三段 <= 65535
    $parsed = [version]$Version
    if ($parsed.Major -gt 255 -or $parsed.Minor -gt 255 -or $parsed.Build -gt 65535) {
        throw "版本 $Version 超出 MSI ProductVersion 上限（255.255.65535）"
    }
    return $Version
}

# ---------------------------------------------------------------- WiX

function Resolve-Wix {
    if ($WixPath) {
        if (-not (Test-Path $WixPath)) { throw "指定的 WiX 不存在：$WixPath" }
        $actual = (& $WixPath --version 2>$null | Select-Object -First 1)
        if ($actual -notmatch "^$([regex]::Escape($WixVersion))") {
            throw "指定的 WiX 是 $actual，需要 $WixVersion"
        }
        return @($WixPath)
    }

    $manifest = Join-Path $repoRoot ".config/dotnet-tools.json"
    if (Test-Path $manifest) {
        # 仓库内钉版本：本地与 CI 用同一个 WiX，不受机器上全局 wix 版本影响
        Write-Host "== 还原仓库固定的 WiX $WixVersion ==" -ForegroundColor Cyan
        & dotnet tool restore | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "dotnet tool restore 失败（退出码 $LASTEXITCODE）" }
        $actual = (& dotnet wix --version 2>$null | Select-Object -First 1)
        if ($actual -match "^$([regex]::Escape($WixVersion))") { return @("dotnet", "wix") }
        throw "dotnet tool manifest 提供的 WiX 应为 $WixVersion，实际：$actual"
    }

    $cmd = Get-Command wix -ErrorAction SilentlyContinue
    if ($cmd) {
        $actual = (& $cmd.Source --version 2>$null | Select-Object -First 1)
        if ($actual -match "^$([regex]::Escape($WixVersion))") { return @($cmd.Source) }
        throw "PATH 上的 WiX 是 $actual，需要 $WixVersion。请在仓库根执行 dotnet tool restore。"
    }
    throw "未找到 WiX $WixVersion。仓库根的 .config/dotnet-tools.json 已钉版本，执行 dotnet tool restore 即可。"
}

function Invoke-Wix([string[]]$WixArgs) {
    $exe = $script:wixCli[0]
    $launcher = @()
    if ($script:wixCli.Count -gt 1) { $launcher = @($script:wixCli[1..($script:wixCli.Count - 1)]) }
    $all = $launcher + $WixArgs
    & $exe @all
}

function Ensure-WixUiExtension {
    # -ext 只认"已安装"的扩展，不会自动从 NuGet 拉：干净机器（CI）直接 build 会报
    # WIX0144 The extension ... could not be found。本地往往被旧版全局 wix 装过而侥幸通过，
    # 所以这里显式补齐，且必须是与 $WixVersion 配套的那一版。
    $list = (Invoke-Wix @("extension", "list", "-g") | Out-String)
    if ($list -match "WixToolset\.UI\.wixext\s+$([regex]::Escape($WixVersion))") { return }

    Write-Host "== 安装 WiX UI 扩展 $WixVersion ==" -ForegroundColor Cyan
    Invoke-Wix @("extension", "add", "-g", $WixUiExtension)
    if ($LASTEXITCODE -ne 0) { throw "WiX UI 扩展安装失败：$WixUiExtension" }
}

# ---------------------------------------------------------------- 安装期运行时检查 DLL

function Find-VcVars {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path $vswhere)) {
        throw "未找到 vswhere。请安装 Visual Studio C++ 生成工具（安装期运行时检查 DLL 要编译）。"
    }
    $vcvars = & $vswhere -latest -products "*" `
        -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
        -find "VC\Auxiliary\Build\vcvars64.bat" | Select-Object -First 1
    if (-not $vcvars) {
        throw "未找到 vcvars64.bat。请安装 Visual Studio 的[使用 C++ 的桌面开发]工作负载。"
    }
    return $vcvars
}

function Build-RuntimeCheck {
    $source = Join-Path $PSScriptRoot "tools\RuntimeCheck.cpp"
    $objDir = Join-Path $cacheDir "runtime-check"
    $dll = Join-Path $objDir "JptRuntimeCheck.dll"
    if ((Test-Path $dll) -and (Get-Item $dll).LastWriteTimeUtc -ge (Get-Item $source).LastWriteTimeUtc) {
        return $dll
    }

    New-Item -ItemType Directory -Force -Path $objDir | Out-Null
    $vcvars = Find-VcVars
    Write-Host "== 编译安装期运行时检查 DLL ==" -ForegroundColor Cyan
    Push-Location $objDir
    try {
        # /utf-8：源码是 UTF-8（无 BOM），不加这个 MSVC 会按系统代码页解析中文，
        #        字符串字面量里的引号被吞掉，报一堆“常量中有换行符”。
        # /std:c++17：std::size 需要 C++17，MSVC 默认还是 C++14。
        # advapi32：RegOpenKeyExW / RegQueryValueExW（.NET 安装位置探测）
        $command = "call `"$vcvars`" >nul && cl /nologo /LD /O2 /EHsc /std:c++17 /utf-8 /DUNICODE /D_UNICODE `"$source`" /link /OUT:`"$dll`" msi.lib shell32.lib advapi32.lib"
        cmd.exe /d /c $command
        if ($LASTEXITCODE -ne 0) { throw "运行时检查 DLL 编译失败（退出码 $LASTEXITCODE）" }
    }
    finally {
        Pop-Location
    }
    if (-not (Test-Path $dll)) { throw "运行时检查 DLL 未生成：$dll" }
    return $dll
}

# ---------------------------------------------------------------- Rust 版：WinAppSDK 转发 DLL

function Get-WinAppSdkFrameworkDll {
    New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
    $dll = Join-Path $cacheDir "Microsoft.WindowsAppRuntime-$WinAppSdkVersion.dll"
    if (Test-Path $dll) { return $dll }

    $zip = Join-Path $cacheDir "winappsdk-redist-$WinAppSdkVersion.zip"
    if (-not (Test-Path $zip)) {
        Write-Host "下载 WinAppSDK $WinAppSdkVersion redist（约 504 MB，仅首次）..." -ForegroundColor Yellow
        curl.exe -sSL --fail -o $zip $WinAppSdkRedistUrl
        if ($LASTEXITCODE -ne 0) {
            Remove-Item $zip -ErrorAction SilentlyContinue
            throw "redist 下载失败：$WinAppSdkRedistUrl"
        }
    }

    $actual = (Get-FileHash $zip -Algorithm SHA256).Hash
    if ($actual -ne $WinAppSdkRedistSha256) {
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        throw ("redist ZIP 校验和不符，已删除缓存。`n  期望：$WinAppSdkRedistSha256`n  实际：$actual`n" +
               "若确实要升级 WinAppSDK，请重新计算校验和并同时更新 build.ps1 的 `$WinAppSdkVersion / URL / SHA256。")
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $msixPath = Join-Path $cacheDir "framework-x64.msix"
    $archive = [System.IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $entry = $archive.GetEntry("MSIX/win10-x64/Microsoft.WindowsAppRuntime.2.msix")
        if (-not $entry) { throw "redist ZIP 里未找到 Microsoft.WindowsAppRuntime.2.msix" }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $msixPath, $true)
    }
    finally {
        $archive.Dispose()
    }

    $msix = [System.IO.Compression.ZipFile]::OpenRead($msixPath)
    try {
        $entry = $msix.GetEntry("Microsoft.WindowsAppRuntime.dll")
        if (-not $entry) { throw "Framework MSIX 里未找到 Microsoft.WindowsAppRuntime.dll" }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dll, $true)
    }
    finally {
        $msix.Dispose()
        Remove-Item $msixPath -ErrorAction SilentlyContinue
    }
    return $dll
}

# ---------------------------------------------------------------- 断言：不自包含 + 检测项对齐

function Assert-FrameworkDependent {
    param([string]$Stage, [string]$ExeName)

    $exe = Join-Path $Stage $ExeName
    if (-not (Test-Path $exe)) {
        throw "未找到发布产物 $exe（去掉 -SkipPublish 重新构建？）"
    }

    # 自包含发布的特征文件。命中任意一个就说明运行时被塞进了安装包。
    $embedded = @(
        "hostfxr.dll", "hostpolicy.dll", "coreclr.dll", "System.Private.CoreLib.dll",
        "Microsoft.WindowsAppRuntime.dll", "Microsoft.UI.Xaml.dll"
    )
    $hits = @($embedded | Where-Object { Test-Path (Join-Path $Stage $_) })
    if ($hits.Count -gt 0) {
        throw ("发布目录看起来是自包含的（含 $($hits -join ', ')）：$Stage`n" +
               "安装包不允许携带 .NET / Windows App Runtime 运行时，请检查 --self-contained 与 WindowsAppSDKSelfContained。")
    }

    $configPath = Join-Path $Stage ([IO.Path]::GetFileNameWithoutExtension($ExeName) + ".runtimeconfig.json")
    if (-not (Test-Path $configPath)) { throw "未找到 $configPath" }
    $options = (Get-Content $configPath -Raw | ConvertFrom-Json).runtimeOptions

    if ($null -ne $options.includedFrameworks) {
        throw "runtimeconfig.json 含 includedFrameworks，说明是自包含发布：$configPath"
    }
    $frameworks = @()
    if ($options.framework) { $frameworks = @($options.framework | ForEach-Object { $_.name }) }
    if ($frameworks.Count -eq 0) { throw "runtimeconfig.json 没有 framework 节点，无法判定依赖：$configPath" }

    # 安装向导只检测 Microsoft.NETCore.App（见 installer/tools/RuntimeCheck.cpp）。
    # 一旦发布开始依赖别的共享框架，必须同步补检测逻辑，否则会出现"检查通过但应用起不来"。
    $unchecked = @($frameworks | Where-Object { $_ -ne "Microsoft.NETCore.App" })
    if ($unchecked.Count -gt 0) {
        throw "发布依赖了安装向导未检测的框架：$($unchecked -join ', ')。请同步更新 installer/tools/RuntimeCheck.cpp。"
    }
    Write-Host "  框架依赖：$($frameworks -join ', ')（运行时由安装向导检测）" -ForegroundColor DarkGray
}

function Assert-WinAppSdkMinimum {
    param(
        [string]$WxsPath,
        [string]$ExpectedMinimum,
        [string]$Source
    )
    $text = Get-Content $WxsPath -Raw
    $match = [regex]::Match($text, 'Id="JPT_WINAPPSDK_MIN"\s+Value="([^"]+)"')
    if (-not $match.Success) { throw "$WxsPath 里没有 JPT_WINAPPSDK_MIN" }
    $declared = ConvertTo-NumericVersion $match.Groups[1].Value
    $expected = ConvertTo-NumericVersion $ExpectedMinimum
    if ($declared -ne $expected) {
        throw "$WxsPath 要求 Windows App Runtime $declared，但 $Source 实际需要 $expected。请同步安装包里的检测下限。"
    }
}

# ---------------------------------------------------------------- 编译 + 打包

function Invoke-Tests {
    Write-Host "== 单元测试（.NET）==" -ForegroundColor Cyan
    & dotnet test (Join-Path $repoRoot "JekyllPostTool.slnx") -c Release --nologo -v minimal
    if ($LASTEXITCODE -ne 0) { throw "dotnet test 失败（退出码 $LASTEXITCODE）" }

    if ($Target -in @("all", "rust")) {
        Write-Host "== 单元测试（Rust）==" -ForegroundColor Cyan
        Push-Location (Join-Path $repoRoot "src-rs")
        try {
            & cargo test --locked --quiet
            if ($LASTEXITCODE -ne 0) { throw "cargo test 失败（退出码 $LASTEXITCODE）" }
        }
        finally { Pop-Location }
    }
}

function Build-Dotnet {
    param([string]$RuntimeCheckDll)

    $project = Join-Path $repoRoot "src\JekyllPostTool.App\JekyllPostTool.App.csproj"
    $wxs = Join-Path $PSScriptRoot "JekyllPostTool.wxs"
    $stage = Join-Path $stageRoot "dotnet"
    $exeName = "JekyllPostTool.App.exe"

    if (-not $SkipPublish) {
        Write-Host "== 发布 .NET 应用（Release，框架依赖 + R2R）==" -ForegroundColor Cyan
        Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        # 参数显式写死，不读 .pubxml：隐式默认会漂移成自包含或漏掉 R2R
        & dotnet publish $project -c Release -r win-x64 --self-contained false `
            -p:Platform=x64 `
            -p:WindowsAppSDKSelfContained=false `
            -p:PublishReadyToRun=true `
            -p:PublishTrimmed=false `
            -p:Version=$Version -p:FileVersion=$Version -p:AssemblyVersion="$Version.0" `
            -o $stage --nologo -v minimal
        if ($LASTEXITCODE -ne 0) { throw "dotnet publish 失败（退出码 $LASTEXITCODE）" }
    }

    Assert-FrameworkDependent -Stage $stage -ExeName $exeName

    $projectXml = [xml](Get-Content $project -Raw)
    $winAppSdk = @($projectXml.Project.ItemGroup.PackageReference |
        Where-Object { $_.Include -eq "Microsoft.WindowsAppSDK" })[0]
    if (-not $winAppSdk) { throw "csproj 里没有 Microsoft.WindowsAppSDK 引用，无法校验安装期检测下限" }
    Assert-WinAppSdkMinimum -WxsPath $wxs -ExpectedMinimum $winAppSdk.Version -Source "csproj 的 WindowsAppSDK 包版本"

    $out = Join-Path $outputDir "JekyllPostTool-windows-x64-$Version.msi"
    Write-Host "== 编译 .NET 版 MSI ==" -ForegroundColor Cyan
    Invoke-Wix @(
        "build", $wxs, "-arch", "x64",
        "-ext", $WixUiExtensionId, "-culture", "zh-CN",
        "-d", "Version=$Version", "-d", "PublishDir=$stage", "-d", "RuntimeCheckDll=$RuntimeCheckDll",
        "-o", $out
    )
    if ($LASTEXITCODE -ne 0) { throw "wix build（.NET 版）失败" }
    Write-Host "已生成：$out" -ForegroundColor Green
}

function Build-Rust {
    param([string]$RuntimeCheckDll)

    if ([int]($WinAppSdkVersion.Split('.')[0]) -ne 2) {
        throw "RuntimeCheck.cpp 里的包族名是 Microsoft.WindowsAppRuntime.2；WinAppSDK 大版本变了要同步修改检测逻辑（$WinAppSdkVersion）"
    }

    $cargo = Get-Command cargo -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
    if (-not $cargo) {
        $candidate = "$env:USERPROFILE\.cargo\bin\cargo.exe"
        if (Test-Path $candidate) { $cargo = $candidate }
        else { throw "未找到 cargo。请先安装 rustup（stable-x86_64-pc-windows-msvc）" }
    }

    if (-not $SkipPublish) {
        Write-Host "== 编译 Rust 应用（Release，--locked）==" -ForegroundColor Cyan
        Push-Location (Join-Path $repoRoot "src-rs")
        try {
            & $cargo build --release --locked --bin jp-app
            if ($LASTEXITCODE -ne 0) { throw "cargo build 失败（退出码 $LASTEXITCODE）" }
        }
        finally { Pop-Location }
    }
    $appExe = Join-Path $repoRoot "src-rs\target\release\jp-app.exe"
    if (-not (Test-Path $appExe)) {
        throw "未找到 $appExe（去掉 -SkipPublish 重新构建？）"
    }

    Write-Host "== 准备 Windows App Runtime $WinAppSdkVersion 转发 DLL ==" -ForegroundColor Cyan
    $frameworkDll = Get-WinAppSdkFrameworkDll
    $wxs = Join-Path $PSScriptRoot "JekyllPostTool.Rust.wxs"
    Assert-WinAppSdkMinimum -WxsPath $wxs -ExpectedMinimum $WinAppSdkVersion -Source "build.ps1 的 WinAppSDK redist 版本"

    # 暂存收割目录：jp-app.exe + 转发 DLL。运行时本体不在这里，靠安装时检测。
    $stage = Join-Path $stageRoot "rust"
    Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    Copy-Item $appExe (Join-Path $stage "jp-app.exe")
    Copy-Item $frameworkDll (Join-Path $stage "Microsoft.WindowsAppRuntime.dll")

    $unexpected = @(Get-ChildItem $stage -File |
        Where-Object { $_.Name -notin @("jp-app.exe", "Microsoft.WindowsAppRuntime.dll") })
    if ($unexpected.Count -gt 0) {
        throw "Rust 暂存目录混入了意外文件：$($unexpected.Name -join ', ')。安装包只允许 exe + 转发 DLL。"
    }

    $out = Join-Path $outputDir "JekyllPostTool_Rust-windows-x64-$Version.msi"
    Write-Host "== 编译 Rust 版 MSI ==" -ForegroundColor Cyan
    Invoke-Wix @(
        "build", $wxs, "-arch", "x64",
        "-ext", $WixUiExtensionId, "-culture", "zh-CN",
        "-d", "Version=$Version", "-d", "RustStage=$stage", "-d", "RuntimeCheckDll=$RuntimeCheckDll",
        "-o", $out
    )
    if ($LASTEXITCODE -ne 0) { throw "wix build（Rust 版）失败" }
    Write-Host "已生成：$out" -ForegroundColor Green
}

# ---------------------------------------------------------------- main

$Version = Resolve-Version
Write-Host "版本：$Version" -ForegroundColor Cyan

$script:wixCli = Resolve-Wix
New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
Ensure-WixUiExtension

if (-not $SkipTests) { Invoke-Tests }

$runtimeCheckDll = Build-RuntimeCheck

if ($Target -in @("all", "dotnet")) { Build-Dotnet -RuntimeCheckDll $runtimeCheckDll }
if ($Target -in @("all", "rust")) { Build-Rust -RuntimeCheckDll $runtimeCheckDll }
