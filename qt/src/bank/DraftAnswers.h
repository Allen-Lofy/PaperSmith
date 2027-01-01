#pragma once
#include <QJsonObject>
#include <QJsonArray>

namespace DraftAnswers {
QJsonObject question(const QJsonObject &body, const QJsonArray &pictures, const QJsonArray &path = {});
QString normalize(QString text);
struct Reply {
    QJsonObject fields;
    QStringList answers;
    bool differs = false;
    /// 它自己说的疑问：图看不清、条件矛盾
    QString unsure;
    QString error;
};
Reply read(const QJsonObject &reply, const QJsonObject &body, const QJsonObject &type);
/// 只留答案，不带解析
QJsonObject answersOnly(const QJsonObject &fields);
}
