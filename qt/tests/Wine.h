#pragma once
#ifdef Q_OS_WIN
#include <windows.h>
#endif

/// 是不是在 Wine 里。Wine 没有 Windows 打开 PDF 用的系统函数，联网组件空等时也会自己断言失败，这几项只能在真的系统上测
inline bool isWine() {
#ifdef Q_OS_WIN
    return GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version");
#else
    return false;
#endif
}
