#pragma once
#include <QByteArray>
#include <QString>
#include <optional>
class QWidget;

/// 分系统的代码都放这里
namespace Platform {
/// faces.json 里用哪一组字体
#ifdef Q_OS_WIN
inline const QString name = "win";
#else
inline const QString name = "mac";
#endif
/// 把标题栏并进窗口最上面一条。并了返回左边要给窗口按钮留多宽，没并返回 0。显示窗口之前调
int joinTitleBar(QWidget *window);
/// 剪贴板里 GeoSketch 图形的名字，两个系统各自换成 GeoSketch 用的格式。程序启动时登记一次
inline const QString sketchType = "application/x-geosketch";
inline const QString rtfType = "text/rtf";
/// EduEditer 复制的文字
inline const QString wsdType = "application/x-eduediter-text";
/// 剪贴板上的内容最多收多大
inline constexpr qint64 clipboardLimit = 24 << 20;
void shareClipboardFormats();
/// 用 GeoSketch 打开画板文件，没有装时返回 false
bool openSketch(const QString &file);
/// 按 Windows 代码页解码
std::optional<QString> decode(const QByteArray &bytes, int codepage);
}
