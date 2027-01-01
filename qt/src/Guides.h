#pragma once
#include <QDialog>
#include <QJsonObject>

/// 软件里带的说明，和 docs 里的是同一份文件
namespace Guides {
/// 说明的全文，按这台电脑的按键叫法写好。没有这一份时为空
QString text(const QString &name);
/// 够说明用的那几种写法：标题、段落、列表、表格、**粗体**、`按键`。精简版 Qt 里没有现成的
QString html(const QString &markdown);
/// 开一个窗口看，不挡着编辑。已经开着就换内容
void show(QWidget *parent, const QString &name);
}

/// 示例题：白纸上的“看看示例卷”和新题库里放的是同一份，内容在 samples.json
namespace Samples {
QJsonObject all();
/// 排成一份卷，交给核心的写法
QJsonObject sheet();
/// 存进题库的写法
QList<QJsonObject> questions(const QString &subject);
}
