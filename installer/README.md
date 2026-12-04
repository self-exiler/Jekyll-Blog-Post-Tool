# 安装程序（installer/）

用 **WiX Toolset 5.0.2** 构建的 Windows MSI，同时覆盖两个发行版。

**两个包都不自包含运行时**：MSI 只装应用文件，.NET 与 Windows App Runtime 在**安装时检测**，
缺失时由安装向导给出微软官方下载入口，由用户自行安装后点“重新检测”。

| 产物 | 定义文件 | 内容 | 体积 |
| --- | --- | --- | --- |
| `JekyllPostTool-windows-x64-<版本>.msi` | `JekyllPostTool.wxs` | .NET 版（`src/`），框架依赖发布 + R2R | 约 27 MB |
| `JekyllPostTool_Rust-windows-x64-<版本>.msi` | `JekyllPostTool.Rust.wxs` | Rust 版（`src-rs/`），`jp-app.exe` + 2.5 MB 转发 DLL | 约 3 MB |

两个包均为**按用户安装**（MSI `Scope="perUser"`）：

- 安装位置：`%LOCALAPPDATA%\Programs\JekyllPostTool`（Rust 版为 `JekyllPostTool-rust`）
- **无需管理员权限，全程无 UAC**；卸载同样无需提权（设置→应用 或开始菜单卸载入口）
- 安装向导为中文（`-culture zh-CN`），可勾选“桌面快捷方式”特性（默认不勾选），完成页可勾选“运行”
- 面向 Windows 10 1809+，仅 x64

## 三层单一入口

| 层 | 文件 | 职责 |
| --- | --- | --- |
| 构建层 | `installer/build.ps1` | 唯一构建入口：编译 → 单元测试 → 打两个 MSI → 断言产物不自包含 |
| 版本层 | `installer/bump.ps1` | 唯一版本入口：改源码字段 → 提交 → 打 tag；`-Verify` 供 CI 校验 |
| 编排层 | `.github/workflows/reusable-build.yml` | 唯一工作流定义：`prepare`（版本校验）→ `build`（测试+打包）→ `publish`（发 Release） |

`release.yml` 只是触发器，只写 `if` / `with`；工作流里不允许出现 `dotnet publish` / `cargo build`。
本地与 CI 调的是同一份 `build.ps1`，CI 里没有额外魔法。

## 构建

前置：

- .NET 10 SDK（.NET 版 + 单元测试）
- rustup `stable-x86_64-pc-windows-msvc` + Windows SDK（Rust 版）
- Visual Studio 的“使用 C++ 的桌面开发”工作负载（编译安装期运行时检查 DLL）
- 联网：首次构建 Rust 版会下载 WinAppSDK redist ZIP（约 504 MB，缓存于 `installer/cache/`）
- WiX **不需要单独装**：仓库 `.config/dotnet-tools.json` 钉了 5.0.2，`build.ps1` 会自动
  `dotnet tool restore`，并在缺 `WixToolset.UI.wixext/5.0.2` 时自动 `wix extension add -g`
  （`-ext` 不会自己去 NuGet 拉，干净机器上不补这一步会直接报 WIX0144）。
  本地与 CI 因此用同一个打包器版本，不要用机器上的全局 wix

```powershell
pwsh -File installer\build.ps1                          # 测试 + 两个版本都构建
pwsh -File installer\build.ps1 -Version 1.3.0           # 指定版本号（默认取源码版本）
pwsh -File installer\build.ps1 -Target dotnet           # 只构建 .NET 版
pwsh -File installer\build.ps1 -Target rust             # 只构建 Rust 版
pwsh -File installer\build.ps1 -SkipPublish             # 复用已编译产物，只重打 MSI（调 wxs 用）
pwsh -File installer\build.ps1 -SkipTests               # 跳过单元测试（CI 不要用）
```

产物输出到 `installer/output/`，命名规则为 **程序名-操作系统-cpu架构-版本号**
（静默安装：`msiexec /i <包>.msi /qn`；卸载：`msiexec /x <ProductCode> /qn`）。

中间目录（均已 gitignore）：`installer/cache/`（redist ZIP、解出的转发 DLL、运行时检查 DLL）、
`installer/staging/dotnet`（.NET 版发布目录）、`installer/staging/rust`（Rust 版收割暂存）。

## 安装期运行时检测与引导

`tools/RuntimeCheck.cpp` 编成 `JptRuntimeCheck.dll`，作为 MSI Binary 表里的自定义动作，
由 `RuntimeCheck.wxi` 挂进 UI 序列（`After="CostFinalize"`）和 Execute 序列（`Before="InstallFiles"`）。

| 检测项 | .NET 版 | Rust 版 |
| --- | --- | --- |
| .NET 10 x64 运行时（`Microsoft.NETCore.App`） | 必需 | 不要求 |
| Windows App Runtime（`Microsoft.WindowsAppRuntime.2` 框架包） | ≥ 2.3.1 | ≥ 2.5.1 |

- **只认 x64**：只查 `%ProgramFiles%\dotnet`、`DOTNET_ROOT` 与 64 位注册表视图
  （`InstalledVersions\x64`）。把 x86 安装算进来会让只装了 32 位 .NET 10 的机器被误判为就绪，
  装完应用起不来。
- 检测结果写进 `JPT_DOTNET_MISSING` / `JPT_WINAPPSDK_MISSING` / `JPT_RUNTIME_MISSING`，
  对话框据此显示“缺哪个”和对应的下载按钮；`重新检测` 会重新跑一遍。
- 缺失时**不阻断安装**（用户可以先装应用），但会明确提示“补齐运行时之前应用无法启动”。
  静默安装（`/qn`）没有 UI 序列，检测结论只写进 MSI 日志。
- 检测项必须与发布形态对齐：`build.ps1` 会读发布出的 `runtimeconfig.json`，一旦出现
  `includedFrameworks`（自包含）或安装向导不检测的共享框架，直接构建失败。

## 不自包含是硬约束（别改回去）

`build.ps1` 在打完包前断言发布目录里没有 `hostfxr.dll` / `coreclr.dll` /
`System.Private.CoreLib.dll` / `Microsoft.WindowsAppRuntime.dll` / `Microsoft.UI.Xaml.dll`。
谁把 `SelfContained` 或 `WindowsAppSDKSelfContained` 改回 `true`，或 SDK 默认行为变化把运行时
塞进发布目录，构建当场失败——而不是等用户装完打不开应用才发现。

Rust 版 exe 旁的 `Microsoft.WindowsAppRuntime.dll` 是**转发 DLL**（2.5 MB，`MsixDynamicDependency`
是静态导入，缺它进程在 `main` 之前 `0xC0000135` 退出），不是运行时本体。它由 `build.ps1` 从
redist ZIP 的 Framework MSIX 里解出，版本必须与 `$WinAppSdkVersion` 一致。Rust 暂存目录只允许
这两个文件，混入别的东西会直接报错。

升级 WinAppSDK 时同步三处：`build.ps1` 的 `$WinAppSdkVersion` / `$WinAppSdkRedistUrl` /
`$WinAppSdkRedistSha256`、`JekyllPostTool.Rust.wxs` 的 `JPT_WINAPPSDK_MIN` / `JPT_WINAPPSDK_URL`、
以及 `winui3` crate 探测的运行时版本（见 `src-rs/README.md`）。前两处的一致性由 `build.ps1` 校验。

## 版本与发布

```powershell
pwsh -File installer\bump.ps1 -Version 1.3.0            # 改源码字段 + 提交 + 打 tag v1.3.0
pwsh -File installer\bump.ps1 -Version 1.3.0 -Push      # 再原子推送分支与 tag（触发发布）
pwsh -File installer\bump.ps1 -Version 1.3.0 -NoTag     # 只改文件，不提交
pwsh -File installer\bump.ps1 -PrintVersion             # 打印源码版本并校验各处一致
pwsh -File installer\bump.ps1 -Verify v1.3.0            # 校验 tag 与源码一致（CI 用）
```

版本号只改 `Directory.Build.props`（`Version` / `FileVersion` / `AssemblyVersion`）与
`src-rs/Cargo.toml` 的 `[workspace.package].version`（含 `Cargo.lock` 里本项目的四个 crate）。
`bump.ps1` 写完会回读断言，正则漏改或多改都会当场报错。

发布流水线：

```
推 v* tag ──→ release.yml ──→ reusable-build.yml
                              ├─ prepare  取 tag 版本 → bump.ps1 -Verify
                              ├─ build    dotnet test + cargo test + build.ps1 → upload-artifact
                              └─ publish  download-artifact → 拼运行前提说明 → softprops 发 Release
```

构建与发布是两个 job：构建 job 只上 artifact，`publish` 是唯一写 Release 的地方。
手动 `Run workflow` 默认只出 Actions 产物（`publish` 不勾），需要发 Release 才勾选。

## 其他维护注意

- MSI 升级由 `MajorUpgrade` 处理：`UpgradeCode` 固定、`ProductCode` 每次构建自动生成，
  装新版会替换旧版（同 UpgradeCode 内），降级被拦截。
- **两个 wxs 的 `UpgradeCode` 不可互换、不可再生成**：换了就等于宣告“这是个新软件”，
  老用户的旧安装永远不会被替换，机器上会留下两个并存的产品。
- redist ZIP 有 SHA256 校验：上游换包时构建失败而不是把来路不明的 DLL 打进 MSI。
  确需升级时重新算哈希，并与版本号一起改。
