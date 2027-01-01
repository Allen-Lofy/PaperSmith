#pragma once
#include "Core.h"
#include <QJsonObject>
#include <QWidget>
class QLabel;
class QLineEdit;
class QListWidget;
class QToolButton;

/// 查找和替换，浮在编辑区右上角，边找边改不挡正文。找什么、换什么都由核心算
class SearchBar : public QWidget {
    Q_OBJECT
public:
    explicit SearchBar(QWidget *parent);
    /// 按核心里的状态更新
    void refresh(Core *core);
    /// 打开并把光标放进去。替换时多一行
    void begin(bool replacing);
    void place();
    bool showsReplace = false;
signals:
    void changed(const QByteArray &name, const QString &value);
    void triggered(const QString &id);
protected:
    void keyPressEvent(QKeyEvent *) override;
    bool eventFilter(QObject *, QEvent *) override;
private:
    void send(const char *key, const QJsonValue &value);
    void showPresets();
    Core *shown = nullptr;
    QJsonObject data;
    QLineEdit *pattern, *replacement;
    QWidget *second;
    QVector<QPair<QToolButton *, QByteArray>> options;
    QToolButton *scope, *more, *all;
    QLabel *summary;
    QListWidget *list;
};
