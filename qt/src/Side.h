#pragma once
#include "Core.h"
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QListWidget>
#include <QTimer>
#include <QWidget>
class FormView;
class PageList;
class QButtonGroup;
class QHBoxLayout;
class QStackedWidget;

/// 上面一排页签、下面一叠内容，左右两栏都用它
class TabPane : public QWidget {
    Q_OBJECT
public:
    explicit TabPane(int width, QWidget *parent = nullptr);
    void add(const QString &name, QWidget *page);
    int current() const;
    void turn(int page);
signals:
    void turned(int page);
private:
    QHBoxLayout *strip;
    QButtonGroup *names;
    QStackedWidget *stack;
};

/// 左侧的导航：标题和试题，下面三个圆点选显示哪几类试题
class OutlineList : public QWidget {
    Q_OBJECT
public:
    explicit OutlineList(QWidget *parent = nullptr);
    void show(const QJsonObject &outline);
signals:
    void picked(int paragraph);
    void toggled(int category);
private:
    QListWidget *list;
    QHBoxLayout *filters;
    QJsonObject shown;
};

/// 右侧栏：段落、整卷、模板三页设置，和常用公式的收藏
class SidePane : public TabPane {
    Q_OBJECT
public:
    explicit SidePane(QWidget *parent = nullptr);
    enum Page { Paragraph, Document, Template, Favorites };
    /// 按现在的光标更新正在看的那一页
    void refresh(Core *core);
    void repaint();
signals:
    void changed(const QString &form, const QString &id, const QString &value);
    void insertion(const QString &markup);
private:
    void fillFavorites();
    FormView *forms[3];
    QWidget *favorites;
};
