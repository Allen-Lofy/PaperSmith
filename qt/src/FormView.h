#pragma once
#include "Core.h"
#include <QHash>
#include <QJsonObject>
#include <QWidget>
#include <functional>
class QBoxLayout;
class QVBoxLayout;

/// 把核心给的一页表单画出来，改了什么原样交回去。每一行是什么意思这里不管，行的种类见 core 的 Forms/Form.swift
class FormView : public QWidget {
    Q_OBJECT
public:
    /// form 是 edu_query 里的名字，如 paragraph、sheet
    explicit FormView(const QByteArray &form, QWidget *parent = nullptr);
    /// 按 groups 更新。行有增减时只拆变了的那几行，正在输入的框不动，光标不会丢
    void update(Core *core, const QJsonArray &groups);
    /// 换了深浅色，图标和小图重画
    void repaint();

    /// 一排按钮，窗口底部也用。command 是交给界面去做的
    static QWidget *button(const QJsonObject &b, std::function<void(const QString &id, bool isMain)> press);
signals:
    void changed(const QString &id, const QString &value);
private:
    /// 一行的控件，set 换上新数值。shape 一样的行可以接着用
    struct Row { QString shape; std::function<void(const QJsonObject &)> set; QWidget *widget = nullptr; };
    struct Group { QString shape; QWidget *box; QVBoxLayout *inside; QVector<Row> rows; };
    static QString shape(const QJsonObject &row);
    Group build(const QJsonObject &group);
    void fill(Group &made, const QJsonObject &group);
    QWidget *row(const QJsonObject &o, Row &out);
    QWidget *titled(const QString &title, QWidget *field, const QString &help = {});
    QPixmap picture(const QJsonObject &p) const;

    QByteArray form;
    Core *core = nullptr;
    QVector<Group> made;
    QVBoxLayout *column;
};
