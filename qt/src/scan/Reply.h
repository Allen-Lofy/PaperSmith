#pragma once
#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QRectF>
#include <QString>

/// 把模型的回答变成题目。模型偶尔不照规矩写，这里都改正过来
namespace Reply {
struct Figure {
    /// 在题目里的位置：["figures", i]、["options", i, "figure"]、["parts", i, "figures", k]
    QJsonArray path;
    /// 发出去的图上画着编号的那块，0 是没说
    int mark = 0;
    /// 没有编号时模型说的大概位置：第几张图（1 起），按那张图宽高的千分之几
    int image = 0;
    QRectF box;
    QString caption;
    /// 图在文字的哪一边：right、left、above、below，没说是空的
    QString side;
};
struct Question {
    QString number, section, unsure;
    /// 接着前面没写完的那道
    bool goesOn = false;
    /// 第几行到第几行，没给是 0
    int first = 0, last = 0;
    QString type;
    /// 合 type 的题目内容，还没有配图
    QJsonObject body;
    QList<Figure> figures;
    /// 给老师看的话，如“题干里没认出空，先当解答题”
    QStringList notes;
};
struct Sheet {
    /// paper 有题，sheet 答题纸，other 别的
    QString kind;
    /// 卷头上的名字，如“高一数学（上）周末作业 No.01”
    QString title;
    QList<Question> questions;
    /// 读不懂时的中文原因
    QString error;
};
Sheet read(const QString &text);
/// 回答里的 JSON 对象，连同围栏、写错的反斜杠一起处理。读不懂时是空的，error 是中文原因
QJsonObject object(const QString &text, QString *error = nullptr);

/// 下面几个单独给出来，编辑器里粘贴公式也用得上
QString fixEscapes(const QString &json);
QString fixMath(const QString &text);
}
