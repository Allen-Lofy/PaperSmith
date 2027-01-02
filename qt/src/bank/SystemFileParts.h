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
/// 检查 zip 里所有条目路径是否安全（拒绝 ..、绝对路径、盘符、空字符）
bool checkZipPaths(const QString &zipPath, bool rejectSymlinks, QString *error = nullptr);
/// 解压 zip 到目录（支持 STORE/DEFLATE、中文文件名、CRC 校验，拒绝路径越界和符号链接）
bool extractZip(const QString &zipPath, const QString &destDir, QString *error = nullptr);
}
