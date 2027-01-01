#pragma once
#include <QWidget>
#include <functional>

/// 打数学时浮在右下角的小抄：按什么、出来什么，点一行就插一个。内容写在 help.json 的 math 里
class MathGuide : public QWidget {
    Q_OBJECT
public:
    /// key 给出命令现在的按键
    MathGuide(const std::function<QString(const QString &)> &key, QWidget *parent);
    /// 放到 room 的右下角，挡着光标就挪到右上角。放不下时返回 false
    bool place(const QRect &room, const QRect &caret);
signals:
    /// 插一段公式
    void insertion(const QString &markup);
    /// 以后不要再显示
    void declined();
};
