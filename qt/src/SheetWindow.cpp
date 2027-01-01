#include "SheetWindow.h"
#include "Drawing.h"
#include "FormView.h"
#include "Theme.h"
#include <QHBoxLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QPaintEvent>
#include <QPainter>
#include <QScreen>
#include <QScrollArea>
#include <QScrollBar>
#include <QToolButton>

/// 一面接一面竖着排，只画看得见的
class SheetPages : public QWidget {
public:
    void show(Core *source, const QJsonObject &p) {
        core = source;
        info = p;
        setMinimumHeight(p.isEmpty() ? 0 : int(info["count"].toInt() * step() + 12));
        update();
    }
protected:
    void resizeEvent(QResizeEvent *) override { show(core, info); }
    void paintEvent(QPaintEvent *e) override {
        QPainter p(this);
        p.fillRect(e->rect(), Theme::color("desk"));
        if (!core) return;
        const double k = scale();
        const auto captions = info["captions"].toArray();
        for (int i = 0; i < info["count"].toInt(); ++i) {
            const QRectF page((width() - info["width"].toDouble() * k) / 2, 12 + i * step(), info["width"].toDouble() * k, info["height"].toDouble() * k);
            if (!page.adjusted(0, 0, 0, 26).intersects(e->rect())) continue;
            p.fillRect(page, Qt::white);
            p.save();
            p.setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
            p.setClipRect(page);
            p.translate(page.topLeft());
            p.scale(k, k);
            play(core->page(i, EDU_SHEET), p);
            p.restore();
            p.setPen(Theme::color("line"));
            p.drawRect(page);
            p.setPen(Theme::color("inkSoft"));
            p.drawText(QRectF(0, page.bottom() + 3, width(), 20), Qt::AlignCenter, captions[i].toString());
        }
    }
private:
    double scale() const { return std::min((width() - 28) / std::max(info["width"].toDouble(), 1.0), 1.4); }
    double step() const { return info["height"].toDouble() * scale() + 34; }
    Core *core = nullptr;
    QJsonObject info;
};

SheetWindow::SheetWindow(QWidget *parent) : QDialog(parent) {
    setObjectName("sheet");
    setModal(true);
    auto column = new QVBoxLayout(this);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    auto head = new QWidget;
    head->setObjectName("sheetHead");
    head->setAttribute(Qt::WA_StyledBackground);
    auto top = new QHBoxLayout(head);
    top->setContentsMargins(16, 11, 16, 11);
    title = new QLabel;
    title->setObjectName("sheetTitle");
    note = new QLabel;
    note->setObjectName("caption");
    top->addWidget(title); top->addSpacing(8); top->addWidget(note); top->addStretch();
    column->addWidget(head);

    auto area = [](QWidget *w) {
        auto a = new QScrollArea;
        a->setWidget(w);
        a->setWidgetResizable(true);
        a->setFrameShape(QFrame::NoFrame);
        a->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        return a;
    };
    auto middle = new QHBoxLayout;
    middle->setSpacing(0);
    side = new FormView("sheet");
    main = new FormView("sheet");
    sideArea = area(side); sideArea->setObjectName("sheetSide");
    mainArea = area(main);
    pages = new SheetPages;
    pageArea = area(pages);
    middle->addWidget(sideArea); middle->addWidget(pageArea, 1); middle->addWidget(mainArea, 1);
    column->addLayout(middle, 1);
    auto bar = new QWidget;
    bar->setObjectName("sheetFoot");
    bar->setAttribute(Qt::WA_StyledBackground);
    foot = new QHBoxLayout(bar);
    foot->setContentsMargins(16, 10, 16, 10);
    foot->setSpacing(8);
    column->addWidget(bar);
    for (auto f : {side, main}) connect(f, &FormView::changed, this, [this](const QString &id, const QString &value) { id.contains(':') ? emit asked(id) : emit changed(id, value); });
}

void SheetWindow::refresh(Core *core) {
    shown = core ? QJsonDocument::fromJson(core->query("form.sheet")).object() : QJsonObject();
    if (shown.isEmpty()) { hide(); name.clear(); return; }
    const auto fresh = shown["title"].toString();
    setWindowTitle(fresh);
    title->setText(fresh);
    note->setText(shown["note"].toString());
    const bool hasPages = shown.contains("pages");
    QJsonArray left, right;
    for (const QJsonValue g : shown["groups"].toArray()) (g["isSide"].toBool() ? left : right).append(g);
    if (fresh != name) {
        const auto room = parentWidget() && parentWidget()->screen() ? parentWidget()->screen()->availableSize() : QSize(1200, 800);
        const int width = std::min(shown["width"].toInt(420), room.width() - 40);
        main->setProperty("room", width - 40);
        mainArea->setFixedWidth(hasPages ? 290 : left.isEmpty() ? width : width - 300);
        sideArea->setFixedWidth(hasPages && right.isEmpty() ? std::min(250, width / 2) : 300);
        setFixedWidth(width);
    }
    sideArea->setVisible(!left.isEmpty());
    pageArea->setVisible(hasPages);
    mainArea->setVisible(!hasPages || !right.isEmpty());
    side->update(core, left);
    main->update(core, right);
    pages->show(core, shown["pages"].toObject());

    QString shape;
    const auto buttons = shown["footer"].toArray();
    for (const QJsonValue b : buttons) shape += b["id"].toString() + b["title"].toString() + ";";
    if (shape != footShape) {
        footShape = shape;
        while (auto item = foot->takeAt(0)) { if (item->widget()) { item->widget()->hide(); item->widget()->deleteLater(); } delete item; }
        foot->addStretch();
        for (const QJsonValue b : buttons) foot->addWidget(FormView::button(b.toObject(), [this](const QString &id, bool) { id.contains(':') || id.startsWith("sheet.") ? emit asked(id) : emit changed(id, ""); }));
    }
    for (int i = 0; i < buttons.size(); ++i) foot->itemAt(i + 1)->widget()->setEnabled(buttons[i]["isEnabled"].toBool());
    const bool isNew = fresh != name;
    name = fresh;
    if (!isVisible()) { setAttribute(Qt::WA_DontShowOnScreen, parentWidget()->testAttribute(Qt::WA_DontShowOnScreen)); open(); }
    fit();
    if (isNew) mainArea->verticalScrollBar()->setValue(0);
}
void SheetWindow::fit() {
    // 新加的控件先套上样式，量出来的高度才准
    for (auto w : findChildren<QWidget *>()) w->ensurePolished();
    const int tall = title->parentWidget()->sizeHint().height() + foot->parentWidget()->sizeHint().height();
    int wanted = shown["height"].toInt();
    if (!wanted) { 
        // 没有会换行的字时，按宽度算高度得到的是 -1
        const auto inside = main->layout();
        inside->activate();
        wanted = std::max(inside->totalHeightForWidth(mainArea->width() - 2), inside->totalMinimumSize().height()) + tall + 6;
    }
    const auto screen = parentWidget() ? parentWidget()->screen() : nullptr;
    setFixedHeight(std::clamp(wanted, 150, screen ? screen->availableSize().height() - 80 : 700));
}
void SheetWindow::repaint() { side->repaint(); main->repaint(); }
int SheetWindow::pageCount() const { return shown["pages"]["count"].toInt(); }
QSizeF SheetWindow::pageSize() const { return {shown["pages"]["width"].toDouble(), shown["pages"]["height"].toDouble()}; }
