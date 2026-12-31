#pragma once
#include <QColor>
#include <QIcon>
#include <QString>

/// 配色，来自 theme.json，每个颜色有浅色、深色两个值
namespace Theme {
bool isDark();
QColor color(const QString &name);
/// 纸面上总用浅色那一套
QColor paper(const QString &name);
QIcon icon(const QString &name);
/// 整个窗口的样式表
QString sheet();
}
