#pragma once
#include "Bank.h"
#include <QDialog>
class QCheckBox;
class QComboBox;
class QLabel;
class QLineEdit;

/// 收进题库前核对一遍：收哪几道、是什么题型、要不要连同试卷一起记下来
class CollectSheet : public QDialog {
    Q_OBJECT
public:
    /// harvest 是核心的 questions 查询给的；name 是文档名
    CollectSheet(Bank &bank, const QJsonObject &harvest, const QString &name, const QString &subject, QWidget *parent);
    bool save();
    /// 新存的和沿用的题，按卷里的次序；收成的卷，没收成卷时是 0
    const Bank::Ids &questions() const { return ids; }
    qint64 paper() const { return made; }
    int added() const { return fresh; }
private:
    struct Row { QJsonObject question; QCheckBox *use; QComboBox *kind; QCheckBox *reuse; };
    void count();
    Bank &bank;
    QString subject;
    QList<Row> rows;
    Bank::Ids ids;
    qint64 made = 0;
    int fresh = 0;
    QCheckBox *asPaper;
    QLineEdit *title, *held, *topic, *grade;
    QLabel *message;
    class QToolButton *saver;
};
