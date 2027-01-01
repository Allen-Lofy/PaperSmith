#pragma once
#include <QJsonObject>
#include <QWidget>

/// 白纸上的开头：几张卡片，点一下就开始。有哪些卡片写在 commands.json 的 start 里
class StartPanel : public QWidget {
    Q_OBJECT
public:
    StartPanel(const QJsonObject &config, QWidget *parent);
signals:
    void triggered(const QString &id);
    /// 以后不要再显示
    void declined();
};
