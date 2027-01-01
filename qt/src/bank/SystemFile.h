#pragma once
#include <QImage>
#include <QObject>
#include <QString>
#include <functional>

/// 靠系统看文件：第一页的样子、里面的文字、用别的软件打开。Mac 用 QuickLook 和 PDFKit，Windows 用资源管理器的缩略图和 Windows 搜索的读字组件
namespace SystemFile {
/// 第一页的样子，长边不超过 pixels。在后台取，取到了在 owner 的线程里回调；系统没有这种文件的样子时给空图。owner 没了就不回调
void thumbnail(const QString &file, int pixels, QObject *owner, std::function<void(const QImage &)> done);
/// 里面的文字，搜索用。会花时间，在后台线程里调。最多取 limit 个字；读不出（扫描件、不认识的格式、坏文件）返回空。
/// 两边都自己认 .txt、.md、.pptx。Mac 另有 .pdf、.rtf、.doc；Windows 上别的靠系统装的读字组件
QString text(const QString &file, qsizetype limit = 200000);
/// 用系统默认的软件打开；打不开返回 false
bool open(const QString &file);
/// 在访达、资源管理器里指出这个文件
bool reveal(const QString &file);
}
