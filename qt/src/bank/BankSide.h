#pragma once
#include "Bank.h"
#include <QWidget>
class QVBoxLayout;
class QStringListModel;

/// 右边一栏：选中的题挂在哪些章节、出现在哪些卷、属性。选了好几道时一起改
class BankSide : public QWidget {
    Q_OBJECT
public:
    explicit BankSide(QWidget *parent = nullptr);
    /// paper 是正在组的卷；sources 是题从哪些资料来，见 Files::sourcesOf
    void show(const Bank *bank, const Bank::Ids &ids, const QString &subject, const QJsonArray &sources = {});
signals:
    void topicChanged(qint64 topic, bool isOn);
    void topicWanted(const QString &path);
    void tagChanged(const QString &tag, bool isOn);
    void fieldsChanged(const QJsonObject &fields);
    /// 只对一道题：来源等不能成批改的
    void detailsChanged(const QJsonObject &fields);
    void went(const QString &kind, qint64 id);
    /// edit、variant、add、take、remove、restore、purge
    void asked(const QString &what);
private:
    void head(const QString &text);
    void row(const QString &text, const QString &note, const QString &kind, qint64 id);
    QWidget *field(const QString &name, QWidget *value);
    QWidget *stars(int level);
    QVBoxLayout *body;
    const Bank *bank = nullptr;
};
/// 章节的完整写法，如“必修第一册 › 函数的概念与性质 › 函数的奇偶性”，按编号找
QHash<qint64, QString> topicPaths(const Bank &bank, const QString &subject);
