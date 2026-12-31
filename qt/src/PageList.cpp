#include "PageList.h"
#include "Drawing.h"
#include "Theme.h"
#include <QPainter>
#include <QStyledItemDelegate>

namespace {
constexpr int thumb = 116, caption = 26;
enum { Image = Qt::UserRole, Revision };

class PageDelegate : public QStyledItemDelegate {
    using QStyledItemDelegate::QStyledItemDelegate;
    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &index) const override { return index.data(Qt::SizeHintRole).toSize(); }
    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &index) const override {
        const bool isOn = option.state & QStyle::State_Selected;
        const QRectF page(option.rect.center().x() - thumb / 2.0, option.rect.y() + 8, thumb, option.rect.height() - caption - 8);
        p->save();
        p->setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
        p->fillRect(page, Qt::white);
        const auto image = index.data(Image).value<QPixmap>();
        if (!image.isNull()) p->drawPixmap(page.toRect(), image);
        p->setPen(QPen(Theme::color(isOn ? "accent" : "line"), isOn ? 2 : 1));
        p->drawRect(page);
        p->setPen(Theme::color(isOn ? "accent" : "inkSoft"));
        auto font = option.font;
        font.setPixelSize(11);
        font.setBold(isOn);
        p->setFont(font);
        p->drawText(QRectF(option.rect.x(), page.bottom(), option.rect.width(), caption), Qt::AlignCenter, QString::number(index.row() + 1));
        p->restore();
    }
};
}

PageList::PageList(QWidget *parent) : QListWidget(parent) {
    setItemDelegate(new PageDelegate(this));
    setFixedWidth(thumb + 44);
    setVerticalScrollMode(ScrollPerPixel);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    setFocusPolicy(Qt::NoFocus);
    later.setSingleShot(true);
    later.setInterval(250);
    connect(&later, &QTimer::timeout, this, &PageList::drawSeen);
}
void PageList::setCore(Core *core) { doc = core; revision = -1; clear(); refresh(); drawSeen(); }

void PageList::refresh() {
    if (!doc) return;
    const auto state = doc->state();
    if (state.revision == revision) return;
    revision = state.revision;
    while (count() > state.pages) delete takeItem(count() - 1);
    const QSize size(thumb + 20, int(thumb * state.pageHeight / state.pageWidth) + caption + 8);
    for (int i = 0; i < state.pages; ++i) {
        if (i == count()) addItem(new QListWidgetItem);
        if (item(i)->sizeHint() != size) item(i)->setSizeHint(size);
    }
    later.start();
}
void PageList::drawSeen() {
    if (!doc || !isVisible()) return;
    const auto state = doc->state();
    const double k = thumb * devicePixelRatioF() / state.pageWidth;
    for (int i = 0; i < count(); ++i) {
        const auto it = item(i);
        if (!visualItemRect(it).intersects(viewport()->rect()) || it->data(Revision).toLongLong() == revision) continue;
        QPixmap image(QSize(qRound(state.pageWidth * k), qRound(state.pageHeight * k)));
        image.fill(Qt::white);
        QPainter p(&image);
        p.scale(k, k);
        play(doc->page(i, 0), p);
        p.end();
        it->setData(Image, image);
        it->setData(Revision, revision);
    }
}
void PageList::mark(int page) {
    if (page == currentRow() || page >= count()) return;
    const QSignalBlocker quiet(this);
    setCurrentRow(page);
}
void PageList::scrollContentsBy(int dx, int dy) { QListWidget::scrollContentsBy(dx, dy); later.start(0); }
void PageList::resizeEvent(QResizeEvent *e) { QListWidget::resizeEvent(e); later.start(0); }
