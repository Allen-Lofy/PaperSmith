#pragma once
#include "Core.h"
class QPrinter;
/// 导出 PDF：按文档的版本隐藏答案等，不带编辑提示。失败时返回空
QByteArray makePdf(const Core &core, const QString &title);
/// 窗口里预览的几面，例如拼版
QByteArray makePdf(const Core &core, const QString &title, int options, int pages, QSizeF size);
/// 送到打印机，一面一页
bool print(const Core &core, QPrinter &printer, int options, int pages, QSizeF size);
