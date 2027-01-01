#pragma once
#include "SystemFile.h"

/// SystemFile 里两个系统共用的几步，只给 SystemFile_mac、SystemFile_win 用
namespace SystemFile {
void truncateToLimit(QString &text, qsizetype limit);
/// 认 BOM、UTF-8 和中文旧编码
QString readPlainText(const QString &file, qsizetype limit);
/// 课件里的字，照页的次序
QString readPptxText(const QString &file, qsizetype limit);
/// 软件自己认识的图片，直接读；不是图片返回空图
QImage picture(const QString &file, int pixels);
/// GB 18030（含 GBK、GB 2312）转成文字，不合规的返回空。由各个系统给
QString decodeChinese(const char *data, size_t len);
}
