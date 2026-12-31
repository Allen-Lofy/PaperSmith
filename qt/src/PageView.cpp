#include "PageView.h"
#include "Drawing.h"
#include "Theme.h"
#include <QApplication>
#include <QFile>
#include <QInputMethodEvent>
#include <QJsonDocument>
#include <QJsonObject>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QNativeGestureEvent>
#include <QPainter>
#include <QScrollBar>

static constexpr double gap = 24;

PageView::PageView(QWidget *parent) : QAbstractScrollArea(parent) {
    setFrameShape(NoFrame);
    setFocusPolicy(Qt::StrongFocus);
    setAttribute(Qt::WA_InputMethodEnabled);
    viewport()->setCursor(Qt::IBeamCursor);
    viewport()->setAttribute(Qt::WA_OpaquePaintEvent);
    blink.setInterval(530);
    connect(&blink, &QTimer::timeout, this, [this] { isCaretOn = !isCaretOn; viewport()->update(caretRect().toAlignedRect().adjusted(-3, -3, 3, 3)); });
    QFile f(":/config/input.json");
    if (f.open(QFile::ReadOnly)) holdSeconds = QJsonDocument::fromJson(f.readAll())["spaceHold"].toDouble(holdSeconds);
}

void PageView::setCore(Core *core) {
    doc = core;
    pages.clear();
    space.invalidate();
    lastPage = -1;
    refresh(false);
    verticalScrollBar()->setValue(0);
}

// ---- 位置 ----

QRectF PageView::pageRect(int page) const {
    const double w = state.pageWidth * scale, h = state.pageHeight * scale;
    const double x = std::max((viewport()->width() - w) / 2, gap) - horizontalScrollBar()->value();
    return QRectF(std::round(x), std::round(gap + page * (h + gap)) - verticalScrollBar()->value(), w, h);
}
std::pair<int, QPointF> PageView::locate(QPointF p) const {
    const double step = state.pageHeight * scale + gap;
    const int page = std::clamp(int((p.y() + verticalScrollBar()->value() - gap / 2) / step), 0, std::max(pageCount() - 1, 0));
    return {page, (p - pageRect(page).topLeft()) / scale};
}
QRectF PageView::caretRect() const {
    const auto page = pageRect(state.caretPage);
    const double width = state.isMath ? 1 : 2;
    return QRectF(page.x() + state.caret.x * scale - width / 2, page.y() + state.caret.y * scale, width, state.caret.height * scale);
}
int PageView::currentPage() const { return doc ? locate(QPointF(0, viewport()->height() / 3.0)).first : 0; }
void PageView::showPage(int page) {
    verticalScrollBar()->setValue(int(std::clamp(page, 0, pageCount() - 1) * (state.pageHeight * scale + gap) + gap / 2));
}

void PageView::updateRange() {
    if (!doc) return;
    const auto room = viewport()->size();
    const double w = state.pageWidth * scale + gap * 2, h = pageCount() * (state.pageHeight * scale + gap) + gap;
    horizontalScrollBar()->setRange(0, std::max(0, int(w) - room.width()));
    horizontalScrollBar()->setPageStep(room.width());
    verticalScrollBar()->setRange(0, std::max(0, int(h) - room.height()));
    verticalScrollBar()->setPageStep(room.height());
    verticalScrollBar()->setSingleStep(40);
}

void PageView::setZoom(double zoom, QPointF anchor) {
    if (!doc) return;
    zoom = std::clamp(zoom, 0.3, 4.0);
    const auto [page, place] = locate(anchor);
    scale = zoom;
    updateRange();
    const auto now = pageRect(page).topLeft() + place * scale;
    horizontalScrollBar()->setValue(horizontalScrollBar()->value() + qRound(now.x() - anchor.x()));
    verticalScrollBar()->setValue(verticalScrollBar()->value() + qRound(now.y() - anchor.y()));
    viewport()->update();
    emit changed();
}
void PageView::fit(bool wholePage) {
    if (!doc) return;
    const double byWidth = (viewport()->width() - gap * 2) / state.pageWidth;
    setZoom(wholePage ? std::min(byWidth, (viewport()->height() - gap * 2) / state.pageHeight) : byWidth);
}

void PageView::reveal() {
    const auto r = caretRect().adjusted(-30, -50, 30, 50);
    const auto room = viewport()->rect();
    auto v = verticalScrollBar(), h = horizontalScrollBar();
    if (r.top() < 0) v->setValue(v->value() + int(r.top())); else if (r.bottom() > room.height()) v->setValue(v->value() + int(r.bottom()) - room.height());
    if (r.left() < 0) h->setValue(h->value() + int(r.left())); else if (r.right() > room.width()) h->setValue(h->value() + int(r.right()) - room.width());
}

// ---- 显示 ----

int PageView::options() const { return isOutput ? EDU_OUTPUT : showsHints ? EDU_AID | EDU_MARKS | EDU_GUIDES : 0; }

void PageView::refresh(bool follow) {
    if (!doc) return;
    const auto old = state;
    state = doc->state();
    if (old.pages != state.pages || old.pageWidth != state.pageWidth || old.pageHeight != state.pageHeight || !follow) updateRange();
    // 数学模式不经过输入法：变量直接输入，输入法的中英文状态也原样保留
    setAttribute(Qt::WA_InputMethodEnabled, !state.isMath);
    if (old.isMath != state.isMath) QGuiApplication::inputMethod()->update(Qt::ImEnabled);
    if (follow) reveal();
    restartBlink();
    QGuiApplication::inputMethod()->update(Qt::ImCursorRectangle | Qt::ImSurroundingText | Qt::ImCursorPosition | Qt::ImAnchorPosition);
    viewport()->update();
    emit changed();
}

const QPixmap &PageView::pageImage(int page) {
    auto &c = pages[page];
    // 同一次排版、同样的显示方式只取一次指令
    const qint64 mark = state.revision * 32 + options();
    bool isSame = c.revision == mark;
    if (!isSame) {
        auto fresh = doc->page(page, options());
        isSame = c.drawing && fresh.bytes() == c.drawing.bytes();
        c.drawing = fresh;
        c.revision = mark;
    }
    const double ratio = devicePixelRatioF();
    if (isSame && c.scale == scale * ratio) return c.image;
    c.scale = scale * ratio;
    c.image = QPixmap(QSize(std::ceil(state.pageWidth * c.scale), std::ceil(state.pageHeight * c.scale)));
    c.image.fill(Qt::white);
    QPainter painter(&c.image);
    painter.scale(c.scale, c.scale);
    play(c.drawing, painter);
    painter.end();
    c.image.setDevicePixelRatio(ratio);
    return c.image;
}

void PageView::paintEvent(QPaintEvent *event) {
    QPainter painter(viewport());
    painter.fillRect(event->rect(), Theme::color("desk"));
    if (!doc) return;
    const QRectF seen = viewport()->rect();
    QSet<int> near;
    for (int i = 0; i < pageCount(); ++i) {
        const auto place = pageRect(i);
        if (place.adjusted(0, -place.height() / 2, 0, place.height() / 2).intersects(seen)) near.insert(i);
        if (!place.adjusted(-8, -8, 8, 8).intersects(event->rect())) continue;
        // 淡淡的投影
        painter.setPen(Qt::NoPen);
        painter.setRenderHint(QPainter::Antialiasing);
        for (int k = 4; k > 0; --k) { painter.setBrush(QColor(0, 0, 0, 9)); painter.drawRoundedRect(place.adjusted(-k, -k + 1, k, k + 1), k, k); }
        painter.drawPixmap(place.topLeft(), pageImage(i));
        if (isOutput) continue;
        auto block = [&](const QRectF &r) { return QRectF(place.topLeft() + r.topLeft() * scale, r.size() * scale); };
        auto tint = Theme::paper("accent");
        tint.setAlphaF(0.16);
        for (const auto &r : doc->rects(EDU_SELECTION, i)) painter.fillRect(block(r), tint);
        for (const auto &r : doc->rects(EDU_COMPOSITION, i)) painter.fillRect(block(r), Theme::paper("accent"));
    }
    // 只留眼前几页的画面
    pages.removeIf([&](auto it) { return !near.contains(it.key()); });
    if (!isOutput && isCaretOn && (hasFocus() || property("alwaysShowsCaret").toBool()) && (!state.hasSelection || state.isComposing))
        painter.fillRect(caretRect(), Theme::paper(state.isMath ? "mathAid" : "accent"));
}

void PageView::resizeEvent(QResizeEvent *) { updateRange(); }
void PageView::scrollContentsBy(int, int) {
    viewport()->update();
    const int page = currentPage();
    if (page != lastPage) { lastPage = page; emit pageShown(page); }
}
void PageView::restartBlink() { isCaretOn = true; if (hasFocus()) blink.start(); else blink.stop(); }
void PageView::focusInEvent(QFocusEvent *e) { restartBlink(); viewport()->update(); QAbstractScrollArea::focusInEvent(e); }
void PageView::focusOutEvent(QFocusEvent *e) {
    blink.stop();
    space.invalidate();
    // 正在组的字原样写进去
    if (doc && state.isComposing) QGuiApplication::inputMethod()->commit();
    viewport()->update();
    QAbstractScrollArea::focusOutEvent(e);
}

// ---- 输入 ----

bool PageView::isBlocked() {
    if (isOutput) emit refused(tr("正在看输出效果，关掉以后再编辑"));
    return isOutput;
}
bool PageView::run(const QByteArray &command, bool extend) {
    if (!doc || (isOutput && isBlocked())) return false;
    const bool isDone = doc->command(command, extend);
    if (!isDone && !command.startsWith("move.") && command != "edit.undo" && command != "edit.redo") QApplication::beep();
    refresh(true);
    return isDone;
}
void PageView::insert(const QString &text) {
    if (!doc || isBlocked()) return;
    doc->type(text);
    refresh(true);
}

void PageView::insertTemplate(const QString &markup) {
    if (!doc || isBlocked()) return;
    doc->insert(markup);
    refresh(true);
}

void PageView::finishSpace() {
    if (!space.isValid()) return;
    const bool isHeld = space.elapsed() >= holdSeconds * 1000;
    space.invalidate();
    run(isHeld && !state.isMath ? "mode.math" : "space.tap");
}

void PageView::keyPressEvent(QKeyEvent *event) {
    if (!doc) return;
    if (event->key() == Qt::Key_Space && event->modifiers() == Qt::NoModifier) {
        if (isBlocked()) return;
        if (event->isAutoRepeat() && space.isValid()) return;
        // 前面已有两个空格时按连续空格处理，按住可以一直插
        const auto around = doc->surrounding();
        if (!state.isMath && (event->isAutoRepeat() || QStringView(around.text).left(around.caret).endsWith(QLatin1String("  ")))) return insert(" ");
        if (!event->isAutoRepeat()) space.start();
        return;
    }
    // 按别的键说明空格已经打完
    if (!event->text().isEmpty()) finishSpace();

    static const std::pair<QKeySequence::StandardKey, const char *> moves[] = {
        {QKeySequence::MoveToNextChar, "move.right"}, {QKeySequence::MoveToPreviousChar, "move.left"}, {QKeySequence::MoveToNextWord, "move.wordRight"}, {QKeySequence::MoveToPreviousWord, "move.wordLeft"},
        {QKeySequence::MoveToNextLine, "move.down"}, {QKeySequence::MoveToPreviousLine, "move.up"}, {QKeySequence::MoveToNextPage, "move.pageDown"}, {QKeySequence::MoveToPreviousPage, "move.pageUp"},
        {QKeySequence::MoveToStartOfLine, "move.lineStart"}, {QKeySequence::MoveToEndOfLine, "move.lineEnd"}, {QKeySequence::MoveToStartOfDocument, "move.documentStart"}, {QKeySequence::MoveToEndOfDocument, "move.documentEnd"},
    };
    static const std::pair<QKeySequence::StandardKey, const char *> selects[] = {
        {QKeySequence::SelectNextChar, "move.right"}, {QKeySequence::SelectPreviousChar, "move.left"}, {QKeySequence::SelectNextWord, "move.wordRight"}, {QKeySequence::SelectPreviousWord, "move.wordLeft"},
        {QKeySequence::SelectNextLine, "move.down"}, {QKeySequence::SelectPreviousLine, "move.up"}, {QKeySequence::SelectNextPage, "move.pageDown"}, {QKeySequence::SelectPreviousPage, "move.pageUp"},
        {QKeySequence::SelectStartOfLine, "move.lineStart"}, {QKeySequence::SelectEndOfLine, "move.lineEnd"}, {QKeySequence::SelectStartOfDocument, "move.documentStart"}, {QKeySequence::SelectEndOfDocument, "move.documentEnd"},
    };
    for (const auto &[key, name] : moves) if (event->matches(key)) { run(name); return; }
    for (const auto &[key, name] : selects) if (event->matches(key)) { run(name, true); return; }
    if (event->matches(QKeySequence::DeleteStartOfWord)) { run("delete.wordBackward"); return; }
    if (event->matches(QKeySequence::DeleteEndOfWord)) { run("delete.wordForward"); return; }
    switch (event->key()) {
    case Qt::Key_Backspace: run("delete.backward"); return;
    case Qt::Key_Delete: run("delete.forward"); return;
    case Qt::Key_Return: case Qt::Key_Enter: run(event->modifiers() & Qt::ShiftModifier ? "insert.lineBreak" : "insert.newline"); return;
    case Qt::Key_Tab: run("insert.tab"); return;
    case Qt::Key_Backtab: run("move.previousSlot"); return;
    default: break;
    }
    const auto text = event->text();
    const bool isText = !text.isEmpty() && !(event->modifiers() & (Qt::ControlModifier | Qt::MetaModifier)) && std::all_of(text.begin(), text.end(), [](QChar c) { return c.isPrint(); });
    if (isText) return insert(text);
    QAbstractScrollArea::keyPressEvent(event);
}
void PageView::keyReleaseEvent(QKeyEvent *event) {
    if (event->key() == Qt::Key_Space && !event->isAutoRepeat() && space.isValid()) return finishSpace();
    QAbstractScrollArea::keyReleaseEvent(event);
}

void PageView::inputMethodEvent(QInputMethodEvent *event) {
    if (!doc || isBlocked()) return;
    finishSpace();
    if (!event->commitString().isEmpty() || event->replacementLength() > 0) {
        doc->compose({}, 0);
        // 长按字母选重音等场合，输入法会要求替换已有的字
        for (int i = 0; i < event->replacementLength(); ++i) doc->command("move.left", true);
        doc->type(event->commitString());
    }
    const auto text = event->preeditString();
    int caret = int(text.size());
    for (const auto &a : event->attributes()) if (a.type == QInputMethodEvent::Cursor) caret = a.start;
    doc->compose(text, caret);
    event->accept();
    refresh(true);
}
QVariant PageView::inputMethodQuery(Qt::InputMethodQuery query) const {
    if (!doc) return QAbstractScrollArea::inputMethodQuery(query);
    switch (query) {
    case Qt::ImEnabled: return !state.isMath && !isOutput;
    // 候选窗跟着光标
    case Qt::ImCursorRectangle: return caretRect().translated(viewport()->pos());
    case Qt::ImSurroundingText: return doc->surrounding().text;
    case Qt::ImCursorPosition: return doc->surrounding().caret;
    case Qt::ImAnchorPosition: return doc->surrounding().anchor;
    case Qt::ImCurrentSelection: return doc->selectedText();
    default: return QAbstractScrollArea::inputMethodQuery(query);
    }
}

void PageView::mousePressEvent(QMouseEvent *event) {
    if (!doc || event->button() != Qt::LeftButton || isOutput) return;
    if (state.isComposing) QGuiApplication::inputMethod()->commit();
    const auto [page, p] = locate(event->position());
    // 双击以后很快又在原处点一下，算三击
    const bool isTriple = sinceDouble.isValid() && sinceDouble.elapsed() < QApplication::doubleClickInterval() && (event->position() - doublePoint).manhattanLength() < 6;
    sinceDouble.invalidate();
    doc->click(page, p, isTriple ? EDU_PARAGRAPH_AT : event->modifiers() & Qt::ShiftModifier ? EDU_EXTEND : EDU_PLACE);
    refresh(false);
}
void PageView::mouseDoubleClickEvent(QMouseEvent *event) {
    if (!doc || isOutput) return;
    const auto [page, p] = locate(event->position());
    doc->click(page, p, EDU_WORD_AT);
    sinceDouble.start();
    doublePoint = event->position();
    refresh(false);
}
void PageView::mouseMoveEvent(QMouseEvent *event) {
    if (!doc || !(event->buttons() & Qt::LeftButton) || isOutput || sinceDouble.isValid()) return;
    const auto [page, p] = locate(event->position());
    doc->click(page, p, EDU_EXTEND);
    refresh(true);
}

void PageView::wheelEvent(QWheelEvent *event) {
    if (event->modifiers() & Qt::ControlModifier) return setZoom(scale * std::pow(1.0015, event->angleDelta().y()), event->position());
    QAbstractScrollArea::wheelEvent(event);
}
bool PageView::viewportEvent(QEvent *event) {
    if (event->type() == QEvent::NativeGesture) {
        const auto g = static_cast<QNativeGestureEvent *>(event);
        if (g->gestureType() == Qt::ZoomNativeGesture) { setZoom(scale * (1 + g->value()), g->position()); return true; }
    }
    return QAbstractScrollArea::viewportEvent(event);
}
