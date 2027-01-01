#pragma once
#include <QJsonObject>
#include <QString>

/// 全文搜索用的文字：题干、选项、答案、解析都在内，去掉公式命令，一个汉字一个词。
/// SQLite 自带的分词不会切中文，一整串汉字会当成一个词，所以存和搜都先这样切开
QString searchText(const QJsonValue &body);
/// 用户输入的搜索词变成 FTS5 的查询：空格分开的都要有；末尾是字母、数字时按前缀找。没有能搜的返回空
QString searchQuery(const QString &input);

/// 查重用的指纹，只看题干、选项和小问，不看答案、解析
struct Print {
    /// 去掉空白、标点宽窄差别后的全部内容
    QString exact;
    /// 再把数字换成同一个记号
    QString shape;
    /// shape 每 6 个字一段取的 64 个最小值，两题相同的比例约等于内容重合的比例
    QByteArray sketch;
};
Print fingerprint(const QJsonObject &body);
/// 两个 sketch 有多像，0 到 1
double likeness(const QByteArray &a, const QByteArray &b);
