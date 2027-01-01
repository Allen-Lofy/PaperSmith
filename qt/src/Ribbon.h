#pragma once
#include "Core.h"
#include <QHash>
#include <QJsonObject>
#include <QWidget>
#include <functional>
class QBoxLayout;
class QAbstractButton;
class QButtonGroup;
class QHBoxLayout;
class QMenu;
class QStackedWidget;
class QToolButton;

/// 功能区。有哪些页签、按钮全部来自 ribbon.json，这里只负责把几种条目画出来
class Ribbon : public QWidget {
    Q_OBJECT
public:
    /// 命令现在的样子，位的含义同 edu.h 的 EDU_KNOWN 等
    using State = std::function<int(const QString &id)>;
    /// 命令的快捷键，写在提示里
    using Key = std::function<QString(const QString &id)>;
    /// home 是排在最前面的“常用”页，写法和 ribbon.json 里的一页一样，空的就没有
    Ribbon(State state, Key key, const QJsonObject &home = {}, QWidget *parent = nullptr);

    /// 页签条，放在窗口顶上的工具栏里
    QWidget *tabs() const { return strip; }
    void show(const QString &tab);
    /// 一个命令现在为什么点不了，写在提示里
    std::function<QString(const QString &id)> why;
    /// 收起、放出一页。正看着的收起来时翻到后面那页
    void setShown(const QString &tab, bool isShown);
    /// 按现在的光标、选区更新按钮。只管正在看的这一页
    void refresh(Core *core);
    /// 换了深浅色，图标和公式小图重画
    void repaintIcons();
    /// 在表格页上打开选行列的格子。isSmall 时各列用默认宽度，不占满整行
    void askTable(bool isSmall);
signals:
    /// 换了一页，要重新 refresh
    void turned();
    void triggered(const QString &id);
    /// 带值的设置，见 edu.h 的 edu_set
    void picked(const QString &name, const QString &value);
    void insertion(const QString &markup);
private:
    struct Item { QAbstractButton *button; QString id; };
    struct Tab { QString id; QWidget *page; QVector<Item> items; };
    enum Look { Large, Small, Icon };

    /// 鼠标停上去的提示：名字、快捷键，下面一句是做什么的
    void explain(QAbstractButton *button, const QString &title, const QString &id);
    QHash<QAbstractButton *, QString> notes;
    QWidget *group(const QJsonObject &group, Tab &tab);
    void add(const QJsonObject &item, QBoxLayout *row, Tab &tab);
    QWidget *command(const QJsonObject &item, Look look, Tab &tab);
    QWidget *gallery(const QVector<QPair<QString, QString>> &entries, int rows);
    QWidget *widget(const QString &name, const QJsonObject &item, Tab &tab);
    QWidget *fonts(const QJsonObject &item, Tab &tab);
    QWidget *modes(Tab &tab);
    QWidget *brush();
    QToolButton *field(int width, const QString &tip);
    QToolButton *choice(const QString &title, const QString &icon, QMenu *menu);
    QMenu *menu(const QJsonArray &entries);
    QMenu *swatches(const QStringList &colors, const QString &none, std::function<void(QString)> pick);
    bool isKnown(const QString &id) const { return state(id) & EDU_KNOWN; }
    bool hasKnown(const QJsonObject &item, const QSet<QString> &except = {}) const;

    State state;
    Key key;
    QJsonObject fontConfig, drawConfig;
    QWidget *strip;
    QButtonGroup *names;
    QStackedWidget *stack;
    QVector<Tab> all;
    QHash<QToolButton *, QString> icons, snippets;
    QToolButton *family = nullptr, *size = nullptr, *grid = nullptr;
    QVector<QPair<QToolButton *, QString>> colors, inks;
    /// 画笔的粗细、线型、箭头
    QToolButton *thick = nullptr, *dash = nullptr, *arrows = nullptr;
    QMenu *gridMenu = nullptr;
    bool isSmallTable = false;
    QString lineColor;
    double lineWidth = 0;
};
