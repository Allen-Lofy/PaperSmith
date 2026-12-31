#pragma once
#include <QByteArray>
#include <QString>
#include <optional>

/// 分系统的代码都放这里
namespace Platform {
/// faces.json 里用哪一组字体
#ifdef Q_OS_WIN
inline const QString name = "win";
#else
inline const QString name = "mac";
#endif
/// 按 Windows 代码页解码
std::optional<QString> decode(const QByteArray &bytes, int codepage);
}
