#pragma once
#include "Bank.h"
#include "Theme.h"
#include <QHBoxLayout>
#include <QJsonDocument>
#include <QLabel>
#include <QScrollArea>
#include <QToolButton>

/// 题库界面各处共用的小零件
namespace Parts {
inline QLabel *label(const QString &text, const char *look = "label") { auto l = new QLabel(text); l->setObjectName(look); l->setWordWrap(true); return l; }
/// 标题里有题目文字时不当作网页标记
inline QToolButton *button(const QString &text, bool isMain = false, bool isWide = false) {
    auto b = new QToolButton;
    b->setText(text);
    b->setProperty("look", "button");
    b->setProperty("main", isMain);
    if (isWide) { b->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed); b->setFixedHeight(30); }
    return b;
}
inline QToolButton *link(const QString &text) { auto b = new QToolButton; b->setText(text); b->setProperty("look", "link"); b->setCursor(Qt::PointingHandCursor); return b; }
/// 只有一个能按下的一排
QWidget *segments(const QStringList &titles, int on, std::function<void(int)> pick);
QWidget *panel(const char *name);
inline QVBoxLayout *column(QWidget *in, int margin = 0, int gap = 0) { auto c = in ? new QVBoxLayout(in) : new QVBoxLayout; c->setContentsMargins(margin, margin, margin, margin); c->setSpacing(gap); return c; }
inline QHBoxLayout *row(QWidget *in = nullptr, int gap = 6) { auto r = in ? new QHBoxLayout(in) : new QHBoxLayout; r->setContentsMargins(0, 0, 0, 0); r->setSpacing(gap); return r; }
/// 能上下滚的一栏
QScrollArea *scroller(QWidget *body);
inline QByteArray text(const QJsonObject &o) { return QJsonDocument(o).toJson(QJsonDocument::Compact); }
/// 清空一栏，里面的零件等这次点击处理完再删
void empty(QLayout *layout);
/// 试卷的日期写成“2024 年 11 月”
QString date(const QString &text);
/// 题库里记的时间（UTC）换成本地的：今天、昨天、12 月 3 日；hasTime 时写全，带几点几分
QString day(const QString &stamp, bool hasTime = false);
extern const char *questionMime;
QByteArray packed(const Bank::Ids &ids);
Bank::Ids unpacked(const QByteArray &bytes);
/// 点一下跳到别处的一行，可以带一个去掉的叉
class LinkRow : public QWidget {
public:
    std::function<void()> go, cut;
    LinkRow(const QString &text, const QString &note, bool isOn);
    void canCut(std::function<void()> f) { cut = f; close->show(); }
protected:
    void mouseReleaseEvent(QMouseEvent *e) override;
private:
    QToolButton *close;
};
/// 照卷面画一道题，只看不改。width 是屏幕上多宽
QWidget *sample(const Bank &bank, const QJsonObject &question, int width, int number = 0, bool hasAnswers = false);
/// 照核心要的样子（Bank::sheet 给的）画一道题
QWidget *picture(const QByteArray &sheet);
/// 三档提示的说法和颜色
QString levelName(const QString &level);
QColor levelColor(const QString &level);
}
