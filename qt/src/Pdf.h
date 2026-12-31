#pragma once
#include "Core.h"
/// 导出 PDF：按文档的版本隐藏答案等，不带编辑提示。失败时返回空
QByteArray makePdf(const Core &core, const QString &title);
