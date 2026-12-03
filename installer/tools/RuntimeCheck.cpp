// Jekyll Post Tool MSI 运行时检查自定义动作。
//
// 安装包不携带 .NET / Windows App Runtime 运行时本体，因此安装前必须确认目标机已具备：
//   - .NET 10 x64 运行时（仅 .NET 版需要，JPT_DOTNET_MAJOR=10；Rust 版为 0）
//   - Windows App Runtime 2.x（版本不低于 wxs 传入的 JPT_WINAPPSDK_MIN）
//
// 结论写入 MSI 属性，供 RuntimeCheckDlg 决定显示哪些提示与下载按钮：
//   JPT_DOTNET_MISSING=1 / JPT_WINAPPSDK_MISSING=1 / JPT_RUNTIME_MISSING=1
//
// 三个导出动作，全部 immediate + Impersonate（按用户安装，不提权）：
//   CheckRuntime            检测并写属性
//   OpenDotnetDownload      用 ShellExecute 打开 .NET 官方下载页（不依赖 WixShellExec）
//   OpenWinAppSdkDownload   同上，打开 Windows App Runtime 下载页
//
// 注意：本 DLL 只负责"检测 + 引导"，不代装运行时、不改目标机任何状态。

#include <windows.h>
#include <appmodel.h>
#include <msi.h>
#include <msiquery.h>
#include <shellapi.h>

#include <cstdlib>
#include <cwchar>
#include <string>
#include <vector>

namespace {

std::wstring GetProperty(MSIHANDLE install, const wchar_t* name) {
    DWORD length = 0;
    if (MsiGetPropertyW(install, name, nullptr, &length) != ERROR_MORE_DATA) {
        return {};
    }

    std::wstring value(length, L'\0');
    if (MsiGetPropertyW(install, name, value.data(), &length) != ERROR_SUCCESS) {
        return {};
    }
    value.resize(length);
    return value;
}

void SetProperty(MSIHANDLE install, const wchar_t* name, const wchar_t* value) {
    MsiSetPropertyW(install, name, value);
}

void Log(MSIHANDLE install, const std::wstring& message) {
    MSIHANDLE record = MsiCreateRecord(1);
    if (!record) {
        return;
    }
    MsiRecordSetStringW(record, 1, message.c_str());
    MsiProcessMessage(install, INSTALLMESSAGE_INFO, record);
    MsiCloseHandle(record);
}

bool IsDirectory(const wchar_t* path) {
    const DWORD attributes = GetFileAttributesW(path);
    return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY);
}

bool IsFile(const wchar_t* path) {
    const DWORD attributes = GetFileAttributesW(path);
    return attributes != INVALID_FILE_ATTRIBUTES && !(attributes & FILE_ATTRIBUTE_DIRECTORY);
}

// 在 <root>\shared\Microsoft.NETCore.App 下找主版本匹配、且确实带 System.Runtime.dll 的目录。
// found 回填目录名（即完整版本号），用于写日志。
bool ProbeDotNetRoot(const std::wstring& root, int major, std::wstring& found) {
    const std::wstring shared = root + L"\\shared\\Microsoft.NETCore.App";
    if (!IsDirectory(shared.c_str())) {
        return false;
    }

    WIN32_FIND_DATAW data{};
    HANDLE find = FindFirstFileW((shared + L"\\*").c_str(), &data);
    if (find == INVALID_HANDLE_VALUE) {
        return false;
    }
    bool ok = false;
    do {
        if (!(data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) {
            continue;
        }
        if (_wtoi(data.cFileName) != major) {
            continue;
        }
        const std::wstring runtime = shared + L"\\" + data.cFileName + L"\\System.Runtime.dll";
        if (IsFile(runtime.c_str())) {
            found = data.cFileName;
            ok = true;
            break;
        }
    } while (FindNextFileW(find, &data));
    FindClose(find);
    return ok;
}

// .NET 运行时只在 x64 目录里找：安装包是 x64 的，x86 运行时救不了 64 位进程。
// 把 ProgramFiles(x86) / KEY_WOW64_32KEY 算进来会让"只装了 x86 版 .NET 10"的机器被判为
// 已就绪，装完应用照样起不来——所以这里严格只看 64 位位置与 64 位注册表视图。
bool HasDotNetRuntime(int major, std::wstring& found) {
    if (major <= 0) {
        return true;
    }

    std::vector<std::wstring> roots;
    wchar_t buffer[MAX_PATH];
    if (GetEnvironmentVariableW(L"ProgramFiles", buffer, MAX_PATH)) {
        roots.emplace_back(std::wstring(buffer) + L"\\dotnet");
    }
    if (GetEnvironmentVariableW(L"DOTNET_ROOT", buffer, MAX_PATH)) {
        roots.emplace_back(buffer);
    }

    HKEY key = nullptr;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\dotnet\\Setup\\InstalledVersions\\x64", 0,
                      KEY_READ | KEY_WOW64_64KEY, &key) == ERROR_SUCCESS) {
        wchar_t location[MAX_PATH];
        DWORD size = sizeof(location);
        DWORD type = 0;
        if (RegQueryValueExW(key, L"InstallLocation", nullptr, &type,
                             reinterpret_cast<LPBYTE>(location), &size) == ERROR_SUCCESS &&
            type == REG_SZ) {
            roots.emplace_back(location);
        }
        RegCloseKey(key);
    }

    for (const std::wstring& root : roots) {
        if (ProbeDotNetRoot(root, major, found)) {
            return true;
        }
    }

    // 自定义安装目录时目录可能不在默认位置；注册表的 sharedfx 值名就是版本号。
    if (RegOpenKeyExW(
            HKEY_LOCAL_MACHINE,
            L"SOFTWARE\\dotnet\\Setup\\InstalledVersions\\x64\\sharedfx\\Microsoft.NETCore.App",
            0, KEY_READ | KEY_WOW64_64KEY, &key) == ERROR_SUCCESS) {
        bool ok = false;
        for (DWORD index = 0;; ++index) {
            wchar_t name[64];
            DWORD name_length = static_cast<DWORD>(std::size(name));
            const LONG result =
                RegEnumValueW(key, index, name, &name_length, nullptr, nullptr, nullptr, nullptr);
            if (result == ERROR_NO_MORE_ITEMS) {
                break;
            }
            if (result != ERROR_SUCCESS) {
                continue;
            }
            if (_wtoi(name) == major) {
                found = name;
                ok = true;
                break;
            }
        }
        RegCloseKey(key);
        if (ok) {
            return true;
        }
    }

    return false;
}

bool ParseVersion(const std::wstring& text, UINT64& version) {
    unsigned int major = 0;
    unsigned int minor = 0;
    unsigned int build = 0;
    unsigned int revision = 0;
    const int count = swscanf_s(text.c_str(), L"%u.%u.%u.%u", &major, &minor, &build,
                                &revision);
    if (count < 3) {
        return false;
    }
    version = (static_cast<UINT64>(major) << 48) | (static_cast<UINT64>(minor) << 32) |
              (static_cast<UINT64>(build) << 16) | revision;
    return true;
}

// 框架包族名固定为 Microsoft.WindowsAppRuntime.2；WinAppSDK 大版本变化时这里必须同步，
// build.ps1 会在构建前拦一道（$WinAppSdkVersion 的大版本不是 2 就报错）。
bool HasWindowsAppRuntime(UINT64 minimum, std::wstring& found) {
    constexpr wchar_t kFamily[] = L"Microsoft.WindowsAppRuntime.2_8wekyb3d8bbwe";

    UINT32 count = 0;
    UINT32 buffer_length = 0;
    LONG result =
        GetPackagesByPackageFamily(kFamily, &count, nullptr, &buffer_length, nullptr);
    if (result != ERROR_INSUFFICIENT_BUFFER || count == 0) {
        return false;
    }

    std::vector<wchar_t> buffer(buffer_length);
    std::vector<PWSTR> names(count);
    result = GetPackagesByPackageFamily(kFamily, &count, names.data(), &buffer_length,
                                        buffer.data());
    if (result != ERROR_SUCCESS) {
        return false;
    }

    bool ok = false;
    for (UINT32 index = 0; index < count; ++index) {
        const std::wstring full_name(names[index]);
        // Name_Version_Arch_ResourceId_PublisherId
        const size_t first = full_name.find(L'_');
        const size_t second = first == std::wstring::npos ? std::wstring::npos
                                                          : full_name.find(L'_', first + 1);
        const size_t third = second == std::wstring::npos ? std::wstring::npos
                                                          : full_name.find(L'_', second + 1);
        if (first == std::wstring::npos || second == std::wstring::npos ||
            third == std::wstring::npos) {
            continue;
        }
        if (full_name.substr(second + 1, third - second - 1) != L"x64") {
            continue;
        }
        const std::wstring version_text = full_name.substr(first + 1, second - first - 1);
        UINT64 version = 0;
        if (ParseVersion(version_text, version) && version >= minimum) {
            found = version_text;
            ok = true;
            break;
        }
    }
    return ok;
}

UINT OpenDownload(MSIHANDLE install, const wchar_t* property) {
    const std::wstring url = GetProperty(install, property);
    if (url.empty()) {
        Log(install, L"下载地址为空，无法打开浏览器。");
        return ERROR_SUCCESS;
    }
    const HINSTANCE result =
        ShellExecuteW(nullptr, L"open", url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    if (reinterpret_cast<INT_PTR>(result) <= 32) {
        Log(install, L"打开下载页面失败：" + url);
    }
    return ERROR_SUCCESS;
}

}  // namespace

extern "C" __declspec(dllexport) UINT __stdcall CheckRuntime(MSIHANDLE install) {
    int dotnet_major = _wtoi(GetProperty(install, L"JPT_DOTNET_MAJOR").c_str());
    if (dotnet_major < 0) {
        dotnet_major = 0;
    }

    UINT64 winappsdk_minimum = 0;
    if (!ParseVersion(GetProperty(install, L"JPT_WINAPPSDK_MIN"), winappsdk_minimum)) {
        winappsdk_minimum = 0;
    }

    std::wstring dotnet_found;
    std::wstring winappsdk_found;
    const bool dotnet_ok = HasDotNetRuntime(dotnet_major, dotnet_found);
    const bool winappsdk_ok =
        winappsdk_minimum == 0 || HasWindowsAppRuntime(winappsdk_minimum, winappsdk_found);

    SetProperty(install, L"JPT_DOTNET_MISSING", dotnet_ok ? L"0" : L"1");
    SetProperty(install, L"JPT_WINAPPSDK_MISSING", winappsdk_ok ? L"0" : L"1");
    SetProperty(install, L"JPT_RUNTIME_MISSING",
                (dotnet_ok && winappsdk_ok) ? L"0" : L"1");

    if (dotnet_major == 0) {
        Log(install, L"运行时检查：本产品不要求 .NET。");
    } else if (dotnet_ok) {
        Log(install, L"运行时检查：已找到 .NET " + std::to_wstring(dotnet_major) + L" x64（" +
                         dotnet_found + L"）。");
    } else {
        Log(install, L"运行时检查：未检测到 .NET " + std::to_wstring(dotnet_major) +
                         L" x64 运行时。");
    }

    if (winappsdk_minimum == 0) {
        Log(install, L"运行时检查：本产品不要求 Windows App Runtime。");
    } else if (winappsdk_ok) {
        Log(install, L"运行时检查：已找到 Windows App Runtime（" + winappsdk_found + L"）。");
    } else {
        Log(install, L"运行时检查：未检测到满足最低版本 " +
                         GetProperty(install, L"JPT_WINAPPSDK_MIN") +
                         L" 的 Windows App Runtime x64 框架包。");
    }

    return ERROR_SUCCESS;
}

extern "C" __declspec(dllexport) UINT __stdcall OpenDotnetDownload(MSIHANDLE install) {
    return OpenDownload(install, L"JPT_DOTNET_URL");
}

extern "C" __declspec(dllexport) UINT __stdcall OpenWinAppSdkDownload(MSIHANDLE install) {
    return OpenDownload(install, L"JPT_WINAPPSDK_URL");
}
