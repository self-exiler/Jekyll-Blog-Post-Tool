# JekyllPostTool

面向 [Chirpy (Jekyll)](https://github.com/cotes2020/jekyll-theme-chirpy) 博客作者的 Windows 桌面工具：通过 GUI 表单快速生成与编辑博文文件名及 front matter，支持 markdown 正文编辑、图片插入与 AI 关键字提取，并管理作者信息。

## 功能概览

- **项目管理**：选择博客项目根目录，记忆项目路径；可在资源管理器或 VS Code 中打开项目
- **作者管理**：对 `_data/authors.yml` 进行增删改查，按项目隔离
- **博文头信息**：表单填写 front matter（title/date/时间时区/categories/tags/authors/description），实时预览文件名与最终 YAML；支持新建/打开/保存
- **博文正文**：独立页面编辑 markdown 正文，可从外部文件导入（追加或替换）
- **图片插入**：多选本地图片复制到 `assets/img/{slug}/`，markdown 引用插入到正文**光标处**；未保存的博文也可用（slug 由标题生成，中文保留）
- **AI 关键字提取**：配置 OpenAI 兼容 API 后，一键将正文提炼为 tags（替换式）
- **文件名生成**：按 Chirpy 约定 `YYYY-MM-DD-TITLE.md`，中文保留、英文小写、符号压缩；重名时可选自动加序号或覆盖
- **外部修改检测**：打开与保存基于同一次读盘的内容哈希，磁盘文件被外部修改时保存前会提示
- **未知字段保留**：保存时原样写回未识别的 front matter 字段（round-trip）

## 技术栈

| 层     | 技术                                                                 |
| ------ | -------------------------------------------------------------------- |
| UI     | WinUI 3（Windows App SDK 2.3），采用 [WinUI Gallery](https://github.com/microsoft/WinUI-Gallery) 的导航和页面样式 |
| 框架   | .NET 10，CommunityToolkit.Mvvm（MVVM 源生成器）                      |
| YAML   | YamlDotNet                                                           |
| 组合根 | 手写对象装配（`App.xaml.cs`，全部单例，无 DI 容器）                |
| 架构   | Clean Architecture（Domain → Application → Infrastructure → App） |
| 测试   | xUnit（Domain / Application / Infrastructure 三层共 160+ 用例）      |

## 项目结构

```
JekyllPostTool.slnx                 
Directory.Build.props                   # 全局构建属性：Release 下 DebugType=embedded（不产出 .pdb）
docs/
├── SRS.md                              # 软件需求说明书
├── 设计方案.md
├── 界面原型设计.md     
├── glossary.md
├── 单元测试报告.md
└── adr/                                # 12 篇架构决策记录（技术选型、front matter、文件名规则等）

src/
├── JekyllPostTool.Domain/              # 领域层（无外部依赖）
│   ├── Posts/
│   │   ├── Post.cs                     #   博文实体 + 文件名构造/解析（BuildFileName / TryExtractSlug）
│   │   ├── FrontMatter.cs              #   front matter 值对象（已知字段 + 未知字段保序字典）
│   │   ├── PostValueObjects.cs         #   Slug / Category / Tag 值对象
│   │   ├── SlugGenerator.cs            #   标题 → 文件名 slug（中文保留、英文小写、符号压缩）
│   │   ├── MarkdownSplitter.cs         #   markdown 全文切分为 YAML 段与正文段
│   │   ├── BodyInsertion.cs            #   正文指定位置/末尾插入文本的纯函数
│   │   ├── PostContentHash.cs          #   SHA-256 内容哈希（外部修改检测基线）
│   │   └── IPostRepository.cs          #   博文仓储接口 + PostRead（单次读盘快照）
│   ├── Authors/
│   │   ├── Author.cs                   #   作者实体
│   │   └── IAuthorRepository.cs        #   作者仓储接口
│   ├── Projects/
│   │   └── BlogProject.cs              #   博客项目（_posts/ 与 authors.yml 路径派生）
│   └── Common/
│       └── ValidationError.cs          #   字段级校验错误
├── JekyllPostTool.Application/         # 应用层（依赖 Domain）
│   ├── Posts/
│   │   ├── PostSaveUseCase.cs          #   保存/加载用例：校验→文件名→冲突重试→外部修改检测→改名删旧
│   │   ├── PostFormState.cs            #   表单 ↔ front matter 双向映射（唯一权威）
│   │   ├── FrontMatterValidator.cs     #   SRS 字段校验
│   │   ├── FilenameConflictResolver.cs #   文件名冲突检测与候选序号
│   │   ├── PostOperationResult.cs      #   保存结果（Saved/ValidationFailed/Conflict/ModifiedExternally）
│   │   └── TimeZoneFormatter.cs        #   时区偏移 ±hh:mm 格式化/解析/候选列表
│   ├── Authors/
│   │   └── AuthorCrudUseCase.cs        #   作者增删改（读全量→修改→回写）
│   ├── Projects/
│   │   └── DefaultProjectSettingService.cs  # 默认项目路径持久化（settings.json）
│   ├── Ai/
│   │   ├── AiSettings.cs               #   OpenAI 兼容 API 配置
│   │   └── AiSettingsService.cs        #   配置读写（ai.json）
│   └── JsonFileStore.cs                #   通用 JSON 文件 I/O
├── JekyllPostTool.Infrastructure/      # 基础设施层（YamlDotNet）
│   ├── FileSystem/
│   │   ├── FilePostRepository.cs       #   博文仓储：原子写（临时文件+Move）、UTF-8 无 BOM
│   │   ├── YamlAuthorRepository.cs     #   authors.yml 仓储（路径经解析器动态获取）
│   │   └── ImageInserter.cs            #   图片复制到 assets/img/{slug}/ 并生成 markdown 引用
│   ├── Yaml/
│   │   ├── YamlFrontMatterParser.cs    #   YAML → FrontMatter（未知字段转保序字典）
│   │   └── YamlFrontMatterSerializer.cs#   FrontMatter → YAML（未知字段 round-trip）
│   ├── Posts/
│   │   └── PostFileFormat.cs           #   博文文件格式唯一权威（切分/组装/LF 归一）
│   └── Ai/
│       └── OpenAiService.cs            #   Chat Completions 关键字提取
└── JekyllPostTool.App/                 # 表示层（WinUI 3）
    ├── App.xaml / App.xaml.cs          #   入口 + 手写组合根 + 全局异常日志
    ├── MainWindow.xaml(.cs)            #   主窗口（Mica、标题栏、DPI 感知尺寸）
    ├── MainPage.xaml(.cs)              #   NavigationView 导航外壳
    ├── Pages/                          #   五个导航页（xaml + code-behind）
    │   ├── ProjectPage                 #     项目路径选择/打开
    │   ├── AuthorsPage                 #     作者列表与编辑
    │   ├── PostPage                    #     博文头信息表单 + 实时预览（自适应宽窄布局）
    │   ├── PostBodyPage                #     正文编辑/导入/插图
    │   └── AdvancedPage                #     AI 设置
    ├── ViewModels/
    │   ├── PostPageViewModel.cs        #   博文编辑核心（字段/作者/预览防抖）
    │   ├── PostPageViewModel.Posts.cs  #   partial：新建/打开/保存/加载
    │   ├── PostPageViewModel.Body.cs   #   partial：导入正文/插入图片/AI 关键字
    │   ├── AuthorsPageViewModel.cs     #   作者页 VM
    │   ├── ProjectPageViewModel.cs     #   项目页 VM
    │   ├── AdvancedPageViewModel.cs    #   高级功能页 VM
    │   └── AuthorOption.cs             #   作者多选选项（复选框绑定）
    ├── Services/
    │   ├── ProjectContext.cs           #   可观察的当前项目上下文（全应用共享）
    │   ├── WinUIDialogService.cs       #   ContentDialog 封装（含冲突处理选项对话框）
    │   └── WinUIFilePickerService.cs   #   文件/文件夹选择器封装
    ├── Properties/PublishProfiles/FolderProfile.pubxml  # Release 发布配置（自包含）
    ├── app.manifest
    └── Assets/                          #   图标与启动画面资源
src-rs/                                 # Rust / windows-rs 平行实现（同分层、同语义）
├── Cargo.toml                          # workspace：jp-domain / jp-application / jp-infrastructure / jp-app
└── README.md                           # 架构说明、与 .NET 版的差异清单、已知风险（已编译并实机跑通）

Assets/                                 # 图标资源的svg原型
└── build_icons.py                      # 图标生成脚本

tests/
├── JekyllPostTool.Domain.Tests/        #   Post / SlugGenerator / MarkdownSplitter / 值对象
├── JekyllPostTool.Application.Tests/   #   PostSaveUseCase / PostFormState / 校验 / 冲突 / AI 设置等
└── JekyllPostTool.Infrastructure.Tests/#   仓储 / YAML 序列化 / OpenAI 服务

installer/
├── JekyllPostTool.wxs                  # WiX v5 定义：.NET 版 MSI（按用户安装，框架依赖）
├── JekyllPostTool.Rust.wxs             # WiX v5 定义：Rust 版 MSI（exe + 转发 DLL，不含运行时）
├── RuntimeCheck.wxi                    # 共用的安装期运行时检查对话框
├── tools/RuntimeCheck.cpp              # 检测 .NET 10 x64 / Windows App Runtime，缺失时引导下载
├── build.ps1                           # 唯一构建入口：编译 + 测试 + 打两个 MSI
├── bump.ps1                            # 唯一版本入口：改源码字段 + 打 tag / -Verify / -PrintVersion
└── README.md                           # 打包与维护说明
```

## 另一种架构：Rust（`src-rs/`）

同一套分层用 Rust + windows-rs 重写了一遍：业务层逐条对齐 .NET 实现（校验、文件名、YAML、冲突处理、
外部修改检测都不改行为），表示层用 Rust 代码构建 WinUI 3 页面，与 .NET 版共用
[`Gallery.xaml`](src/JekyllPostTool.App/Styles/Gallery.xaml) 样式字典。`async` 命令换成「工作线程执行 + `DispatcherQueue` 回投 UI 线程」。
WinUI 投影取自 `winui3`（官方 `windows` crate 的元数据不含 `Microsoft.UI.Xaml`）。

- 与 .NET 版的差异清单、已知风险（含运行期实测出的几个坑）见 [`src-rs/README.md`](src-rs/README.md)；
- 已接入 `installer/` 与 GitHub Release 管线：Rust 版打包为
  `JekyllPostTool_Rust-windows-x64-<版本>.msi`（安装期检测 Windows App Runtime，缺失时引导下载），
  与 .NET 版并列发布。

## 开发环境

- **OS**：Windows 10 1809+ / Windows 11（x64）
- **SDK**：[.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)
- **运行时**：开发与安装包运行都依赖系统装的 .NET 10 x64 运行时
  （[下载](https://aka.ms/dotnet/10.0/dotnet-runtime-win-x64.exe)）与 Windows App Runtime 2.3+
  （[下载](https://aka.ms/windowsappsdk/2.3/latest/windowsappruntimeinstall-x64.exe)）。
  安装包不自包含运行时，安装向导会检测这两项并给下载按钮。
- **IDE**：Visual Studio 2022 或 VS Code / Rider
- **Rust**（仅 `src-rs/` 需要）：rustup `stable-x86_64-pc-windows-msvc`

## 构建与运行

```powershell
# 构建解决方案
dotnet build JekyllPostTool.slnx

# 运行应用（Debug，非打包模式）
dotnet run --project src/JekyllPostTool.App/JekyllPostTool.App.csproj

# 运行全部单元测试
dotnet test JekyllPostTool.slnx
```

## 打包与分发

用 **WiX Toolset 5.0.2**（版本钉在 `.config/dotnet-tools.json`）打成按用户安装的 MSI，两个版本并行发布：

| 版本 | 产物 | 运行时处理 |
| --- | --- | --- |
| .NET | `JekyllPostTool-windows-x64-<版本>.msi`（约 27 MB） | 框架依赖发布，**不携带**运行时；安装期检测 .NET 10 x64 + Windows App Runtime 2.3.1+ |
| Rust | `JekyllPostTool_Rust-windows-x64-<版本>.msi`（约 3 MB） | 只带 exe + 转发 DLL，**不携带**运行时；安装期检测 Windows App Runtime 2.5.1+ |

- 安装位置：`%LOCALAPPDATA%\Programs\JekyllPostTool`（Rust 版为 `JekyllPostTool-rust`）
- **无需管理员权限、全程无 UAC**，面向 Windows 10 1809+ x64
- 缺失运行时时安装向导会列出缺哪一项，并提供微软官方下载按钮与“重新检测”，不代装机、不提权
- 推 `v*` tag 时 GitHub Actions 编译两个 MSI 并挂到 Release（`installer/build.ps1` 本地同样可跑）
- 版本号只有一个入口：`installer/bump.ps1`，CI 只用 `-Verify` 校验 tag 与源码一致

```powershell
# 前置：.NET 10 SDK / rustup（stable-msvc）/ VS C++ 生成工具（编译安装期检测 DLL）
# WiX 不用单独装：build.ps1 会按仓库固定版本 dotnet tool restore
pwsh -File installer\build.ps1                           # 测试 + 两个版本都构建
pwsh -File installer\build.ps1 -Version 1.3.0            # 指定版本号
pwsh -File installer\build.ps1 -Target rust              # 只构建 Rust 版
pwsh -File installer\build.ps1 -SkipPublish              # 复用已编译产物，只重打 MSI
```

细节（三层入口、运行时检测逻辑、不自包含断言、发布流水线）见 [installer/README.md](installer/README.md)。

## 使用指南

### 首次使用

1. 启动应用，左侧导航选择「项目」
2. 点击「选择项目路径」，指定博客项目根目录
3. 可选：点击「资源管理器」或「VS Code」在对应程序中打开项目

### 管理作者

1. 切换到「作者」页，点击「新增作者」，填写 id（必填唯一）、name（必填）、twitter、url
2. 选中列表中的作者可编辑或删除

### 新建博文

1. 切换到「博文头信息」页，点击「新建博文」
2. 填写 title、date、categories（主分类 + 子分类，最多 2 个）、tags（空格分隔）、authors、description
3. 右侧实时预览文件名与最终落盘的 front matter
4. 切换到「博文正文」页编辑正文，或「导入正文」从外部 markdown 文件导入
5. 需要配图时：输入 alt（可选）→「插入图片」→ 多选图片，引用插入到光标处
6. 可「AI 提取关键字」将正文提炼为 tags（需先在「高级功能」页配置 API）
7. 回到「博文头信息」页保存；文件重名时选择自动加序号或覆盖

### 编辑已有博文

1. 「打开已有博文」选择 `_posts/` 下的 .md 文件（仅限当前项目目录）
2. 表单填充现有 front matter，正文载入「博文正文」页
3. 保存时仅重写 front matter 段，正文保留磁盘最新内容（外部编辑器的修改不会被覆盖）
4. 若磁盘文件在打开后被外部修改，保存前会提示确认

## 配置与数据文件

| 文件     | 路径                                       | 说明                                     |
| -------- | ------------------------------------------ | ---------------------------------------- |
| 项目路径 | `%APPDATA%\JekyllPostTool\settings.json` | 记忆上次选择的项目                       |
| AI 配置  | `%APPDATA%\JekyllPostTool\ai.json`       | OpenAI 兼容 API 的 Base URL / Key / 模型 |
| 崩溃日志 | `%APPDATA%\JekyllPostTool\crash.log`     | 未处理异常记录（含文件名与行号）         |
| 作者数据 | `<项目>\_data\authors.yml`               | 博客项目内，按项目隔离                   |

## 约定

- 文件名：`YYYY-MM-DD-TITLE.md`（Chirpy 约定），slug 生成中文保留、英文小写
- 文件编码：UTF-8 无 BOM，换行符 LF
- front matter date 格式：`YYYY-MM-DD HH:MM:SS +/-TT:TT`（兼容解析 `+TTTT` 与纯日期）
- 保存以磁盘正文为准：只重写 front matter，正文段原样保留
- 未知 front matter 字段按原顺序 round-trip 保留

## 文档

- [软件需求说明书 (SRS)](docs/SRS.md)
- [设计方案](docs/设计方案.md)
- [界面原型设计](docs/界面原型设计.md)
- [架构决策记录 (ADR)](docs/adr/)（技术选型、front matter 策略、文件名规则等 12 项决策）
- [术语表](docs/glossary.md)
