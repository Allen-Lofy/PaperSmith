#pragma once
#include <QString>
#include <QJsonObject>

/// 给新手看的话：按钮是做什么的、为什么点不了、接着该按什么、还能用什么说法搜到。文字都在 help.json
namespace Help {
/// 点了会怎样，一句话。没写的为空
QString say(const QString &id);
/// 老师可能会用的别的说法，空格隔开
QString words(const QString &id);
/// 为什么现在点不了。没写的为空
QString why(const QString &id, bool isDrawing);
/// 看输出效果时点不了的原因
QString outputWhy();
/// 状态栏里的一句话。tip 是核心给的，见 edu_query 的 tip
QString tip(const QJsonObject &tip);
/// 打数学时的小抄：title，rows 里每行 press 或 key 是怎么按、shows 出来什么、insert 点了插什么，foot 是底下的几句
QJsonObject math();
/// 把 {alt} 换成这台电脑上的叫法
QString filled(QString text);
}
