#include "QuestionList.h"
#include "Drawing.h"
#include "Clipboard.h"
#include "Parts.h"
#include <QApplication>
#include <QDrag>
#include <QMimeData>
#include <QMouseEvent>
#include <QPainter>
#include <QScrollBar>

/// 题目按 180 毫米宽排，四周和各题之间留的空，像素
static constexpr double contentWidth = 180 * 72 / 25.4, side = 26, edge = 22, pad = 9, chipHeight = 24, gap = 4;

QuestionList::QuestionList(QWidget *parent) : QAbstractScrollArea(parent) {
    setFrameShape(NoFrame);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    setFocusPolicy(Qt::StrongFocus);
    viewport()->setMouseTracking(true);
    verticalScrollBar()->setSingleStep(40);
}
double QuestionList::zoom() const { return std::clamp((viewport()->width() - 48 - 2 * side) / contentWidth, 0.9, 1.5); }
QRectF QuestionList::sheet() const {
    const double w = contentWidth * zoom() + 2 * side;
    return {std::max(24.0, (viewport()->width() - w) / 2), 20.0 - verticalScrollBar()->value(), w, tops.isEmpty() ? 200 : tops.last() + edge};
}
void QuestionList::setQuestions(const Bank::Ids &list) {
    const auto keep = on;
    ids = list;
    rows = QVector<Row>(ids.size());
    on.clear();
    for (auto id : ids) if (keep.contains(id)) on << id;
    last = -1;
    arrange();
    verticalScrollBar()->setValue(0);
    viewport()->update();
    if (on != keep) emit selected();
}
void QuestionList::reload() { for (auto &r : rows) r.isReady = false; viewport()->update(); }
void QuestionList::reload(const Bank::Ids &some) { for (auto id : some) if (const auto i = ids.indexOf(id); i >= 0) rows[i].isReady = false; viewport()->update(); }

void QuestionList::arrange() {
    tops.resize(rows.size() + 1);
    double y = edge;
    for (qsizetype i = 0; i < rows.size(); ++i) { tops[i] = y; y += rows[i].height + gap; }
    tops[rows.size()] = y;
    verticalScrollBar()->setPageStep(viewport()->height());
    verticalScrollBar()->setRange(0, std::max(0, int(y + edge + 40 - viewport()->height())));
}
void QuestionList::prepare(int i) {
    auto &r = rows[i];
    r.drawing = draw(ids[i], i + 1, &r.size);
    r.chips = chips ? chips(ids[i]) : QVector<Chip>();
    r.isReady = true;
    const double k = zoom(), width = contentWidth * k - 2 * pad;
    auto font = this->font();
    font.setPixelSize(12);
    const QFontMetricsF metrics(font);
    r.places.clear();
    double x = 0, y = pad + r.size.height() * k + 6;
    for (const auto &c : std::as_const(r.chips)) {
        const double w = metrics.horizontalAdvance(c.text) + 4;
        if (x > 0 && x + w > width) { x = 0; y += chipHeight; }
        r.places << QRectF(x + pad + 20, y, std::min(w, width - 20), 18);
        x += w + 18;
    }
    r.height = (r.chips.isEmpty() ? pad + r.size.height() * k : y + 18) + pad;
}
int QuestionList::rowAt(double y) const {
    if (rows.isEmpty()) return -1;
    const auto i = std::upper_bound(tops.begin(), tops.end(), y) - tops.begin() - 1;
    return std::clamp(int(i), 0, int(rows.size()) - 1);
}
void QuestionList::fill() {
    if (rows.isEmpty()) return;
    const auto bar = verticalScrollBar();
    const int first = rowAt(bar->value() - 20);
    const double offset = bar->value() - tops[first];
    bool isMoved = false;
    double y = -offset;
    for (int i = first; i < rows.size() && y < viewport()->height(); ++i) {
        if (!rows[i].isReady) { const double old = rows[i].height; prepare(i); isMoved = isMoved || old != rows[i].height; }
        y += rows[i].height + gap;
    }
    if (!isMoved) return;
    // 还没排的按排过的平均高度估
    double sum = 0;
    int n = 0;
    for (const auto &r : std::as_const(rows)) if (r.isReady) { sum += r.height; ++n; }
    for (auto &r : rows) if (!r.isReady) r.height = sum / n;
    const QSignalBlocker quiet(bar);
    arrange();
    bar->setValue(int(tops[first] + std::min(offset, rows[first].height)));
}
void QuestionList::resizeEvent(QResizeEvent *e) {
    if (e->oldSize().width() != e->size().width()) for (auto &r : rows) r.isReady = false;
    arrange();
}

void QuestionList::paintEvent(QPaintEvent *) {
    fill();
    QPainter p(viewport());
    p.setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
    p.fillRect(viewport()->rect(), Theme::color("desk"));
    auto font = this->font();
    if (rows.isEmpty()) {
        font.setPixelSize(13);
        p.setFont(font);
        p.setPen(Theme::color("inkSoft"));
        p.drawText(viewport()->rect().adjusted(40, 40, -40, -40), Qt::AlignCenter | Qt::TextWordWrap, note);
        return;
    }
    font.setPixelSize(12);
    p.setFont(font);
    const auto paper = sheet();
    p.fillRect(paper, Qt::white);
    p.setPen(Theme::color("line"));
    p.drawRect(paper);
    const double k = zoom();
    const auto accent = Theme::paper("accent");
    for (int i = rowAt(verticalScrollBar()->value() - 20); i < rows.size(); ++i) {
        const double y = paper.top() + tops[i];
        if (y > viewport()->height()) break;
        const auto &r = rows[i];
        const QRectF box(paper.left() + side - pad, y, paper.width() - 2 * (side - pad), r.height);
        if (on.contains(ids[i])) {
            auto soft = accent;
            soft.setAlphaF(0.07);
            p.setBrush(soft);
            p.setPen(QPen(QColor(accent.red(), accent.green(), accent.blue(), 120), 1));
            p.drawRoundedRect(box, 7, 7);
        }
        p.save();
        p.translate(box.left() + pad, y + pad);
        p.scale(k, k);
        if (r.drawing) play(r.drawing, p);
        p.restore();
        for (int c = 0; c < r.chips.size(); ++c) {
            const auto at = r.places[c].translated(box.topLeft());
            p.setPen(r.chips[c].color.isValid() ? r.chips[c].color : Theme::paper("inkSoft"));
            p.drawText(at, Qt::AlignVCenter | Qt::AlignLeft, r.chips[c].text);
            if (r.chips[c].id) { p.setPen(Theme::paper("line")); p.drawLine(at.bottomLeft(), at.bottomRight()); }
        }
    }
}

QMimeData *QuestionList::copied(const Bank &bank, bool answers) const {
    QJsonArray items;
    for (auto id : selection()) items << QJsonObject{{"question_id", id}};
    if (items.isEmpty()) return nullptr;
    const QJsonObject paper{{"title", ""}, {"sections", QJsonArray{QJsonObject{{"title", ""}, {"items", items}}}}};
    QString error;
    auto core = Core::paper(Parts::text(bank.sheet(paper, {{"place", answers ? "each" : "none"}, {"subtitle", ""}, {"scores", false}}, false)), &error);
    if (!core) throw BankError{error};
    core->command("edit.selectAll");
    return new Clipboard::QuestionMimeData(std::move(core));
}
Bank::Ids QuestionList::selection() const { Bank::Ids out; for (auto id : ids) if (on.contains(id)) out << id; return out; }
void QuestionList::select(const Bank::Ids &list, bool reveals) {
    on = QSet<qint64>(list.begin(), list.end());
    if (!list.isEmpty()) {
        last = int(ids.indexOf(list.last()));
        if (last >= 0 && reveals) {
            if (!rows[last].isReady) { prepare(last); arrange(); }
            const auto bar = verticalScrollBar();
            const int top = int(tops[last]), bottom = int(tops[last] + rows[last].height + 40);
            if (top < bar->value() || bottom - top > viewport()->height()) bar->setValue(top - 12); else if (bottom > bar->value() + viewport()->height()) bar->setValue(bottom - viewport()->height());
        }
    }
    viewport()->update();
    emit selected();
}
void QuestionList::pick(int row, Qt::KeyboardModifiers keys) {
    if (row < 0 || row >= ids.size()) return;
    auto now = selection();
    const auto id = ids[row];
    if (keys & Qt::ShiftModifier && last >= 0) { now.clear(); for (int i = std::min(last, row); i <= std::max(last, row); ++i) now << ids[i]; const int from = last; select(now, false); last = from; return; }
    if (keys & Qt::ControlModifier) { if (!now.removeOne(id)) now << id; select(now, false); last = row; return; }
    select({id});
}
const QuestionList::Chip *QuestionList::chipAt(QPointF at, qint64 *id) const {
    const auto paper = sheet();
    const int i = rowAt(at.y() - paper.top());
    if (i < 0 || !rows[i].isReady) return nullptr;
    const QPointF in = at - QPointF(paper.left() + side - pad, paper.top() + tops[i]);
    for (int c = 0; c < rows[i].chips.size(); ++c) if (rows[i].chips[c].id && rows[i].places[c].contains(in)) { if (id) *id = ids[i]; return &rows[i].chips[c]; }
    return nullptr;
}
void QuestionList::mousePressEvent(QMouseEvent *e) {
    const auto paper = sheet();
    const int row = rowAt(e->position().y() - paper.top());
    canDrag = picksLater = false;
    if (row < 0) return;
    const bool isInside = paper.contains(e->position()) && e->position().y() - paper.top() < tops[row] + rows[row].height;
    if (e->button() == Qt::RightButton) { if (isInside && !on.contains(ids[row])) pick(row, {}); return; }
    if (e->button() != Qt::LeftButton) return;
    qint64 id = 0;
    if (const auto c = chipAt(e->position(), &id)) { const auto kind = c->kind; const auto to = c->id; select({id}, false); emit chipClicked(kind, to); return; }
    if (!isInside) { select({}, false); return; }
    pressed = e->pos();
    canDrag = true;
    // 选了好几道时按下可能是要拖，放开再决定
    if (on.contains(ids[row]) && on.size() > 1 && !e->modifiers()) picksLater = true; else pick(row, e->modifiers());
}
void QuestionList::mouseMoveEvent(QMouseEvent *e) {
    viewport()->setCursor(chipAt(e->position()) ? Qt::PointingHandCursor : Qt::ArrowCursor);
    if (!canDrag || !(e->buttons() & Qt::LeftButton) || (e->pos() - pressed).manhattanLength() < QApplication::startDragDistance()) return;
    canDrag = picksLater = false;
    auto data = new QMimeData;
    const auto ids = selection();
    data->setData(Parts::questionMime, Parts::packed(ids));
    QDrag drag(this);
    drag.setMimeData(data);
    QPixmap image(QSize(96, 28) * devicePixelRatioF());
    image.setDevicePixelRatio(devicePixelRatioF());
    image.fill(Theme::color("accentFill"));
    QPainter p(&image);
    p.setPen(Qt::white);
    p.drawText(QRect(0, 0, 96, 28), Qt::AlignCenter, QString("%1 道题").arg(ids.size()));
    p.end();
    drag.setPixmap(image);
    drag.exec(Qt::CopyAction);
}
void QuestionList::mouseReleaseEvent(QMouseEvent *e) { if (picksLater) pick(rowAt(e->position().y() - sheet().top()), {}); canDrag = picksLater = false; }
void QuestionList::mouseDoubleClickEvent(QMouseEvent *e) { if (const int i = rowAt(e->position().y() - sheet().top()); i >= 0 && !chipAt(e->position())) emit opened(ids[i]); }
void QuestionList::contextMenuEvent(QContextMenuEvent *e) { if (!on.isEmpty()) emit menuAsked(e->globalPos()); }
void QuestionList::keyPressEvent(QKeyEvent *e) {
    if (e->matches(QKeySequence::Copy)) { if (!on.isEmpty()) emit copyAsked(); return; }
    if (e->matches(QKeySequence::SelectAll)) return select(ids, false);
    switch (e->key()) {
    case Qt::Key_Down: return pick(std::min(last + 1, int(ids.size()) - 1), e->modifiers() & Qt::ShiftModifier);
    case Qt::Key_Up: return pick(std::max(last - 1, 0), e->modifiers() & Qt::ShiftModifier);
    case Qt::Key_Return: case Qt::Key_Enter: if (e->modifiers() & Qt::ControlModifier) { if (!on.isEmpty()) emit putAsked(); } else if (on.size() == 1) emit opened(*on.begin()); return;
    case Qt::Key_Delete: case Qt::Key_Backspace: if (!on.isEmpty()) emit deleteAsked(); return;
    default: QAbstractScrollArea::keyPressEvent(e);
    }
}
