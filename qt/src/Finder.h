#pragma once
#include <QWidget>
class QLineEdit;
class QListWidget;

/// 按名字找命令：打几个字，回车执行
class Finder : public QWidget {
    Q_OBJECT
public:
    /// say 是一句说明，words 是别的说法，why 是现在点不了的原因，能点的为空。isCommon 的在还没打字时列出来
    struct Entry { QString id, title, detail, say, words, why; bool isCommon = false; };
    explicit Finder(QWidget *parent);
    void begin(const QVector<Entry> &entries);
signals:
    void chosen(const QString &id);
protected:
    bool eventFilter(QObject *, QEvent *) override;
private:
    void filter(const QString &text);
    void finish();
    QVector<Entry> all;
    QLineEdit *field;
    QListWidget *list;
};
