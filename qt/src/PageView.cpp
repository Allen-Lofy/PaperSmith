#include "PageView.h"
#include "Drawing.h"
#include "Theme.h"
#include "WordList.h"
#include <QApplication>
#include <QFile>
#include <QInputMethodEvent>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QKeyEvent>
#include <QLineEdit>
#include <QMenu>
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
    viewport()->setMouseTracking(true);
    viewport()->setAttribute(Qt::WA_OpaquePaintEvent);
    words = new WordList(viewport());
    connect(words, &WordList::picked, this, [this](const QString &what) { set("words", what); });
    wordDelay.setSingleShot(true);
    connect(&wordDelay, &QTimer::timeout, this, [this] { words->update(doc); placeWords(); });
    blink.setInterval(530);
    connect(&blink, &QTimer::timeout, this, [this] { isCaretOn = !isCaretOn; viewport()->update(caretRect().toAlignedRect().adjusted(-3, -3, 3, 3)); });
    QFile f(":/config/input.json");
    if (!f.open(QFile::ReadOnly)) return;
    const auto feel = QJsonDocument::fromJson(f.readAll());
    holdSeconds = feel["spaceHold"].toDouble(holdSeconds);
    comboSeconds = feel["spaceCombo"].toDouble(comboSeconds);
    tapSeconds = feel["optionTap"].toDouble(tapSeconds);
}

void PageView::setCore(Core *core) {
    if (field) closeField(true);
    doc = core;
    if (doc) doc->set("draw.zoom", QString::number(scale));
    pages.clear();
    isOnBoard = isFraming = false;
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
    // 触控板、滚轮每一格走多远。两个方向要一样，横向不设就是默认的 1，几乎推不动
    for (auto bar : {verticalScrollBar(), horizontalScrollBar()}) bar->setSingleStep(40);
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
    doc->set("draw.zoom", QString::number(scale));
    showField();
    viewport()->update();
    emit moved();
    emit changed();
}
void PageView::fit(bool wholePage) {
    if (!doc) return;
    const double byWidth = (viewport()->width() - gap * 2) / state.pageWidth;
    setZoom(wholePage ? std::min(byWidth, (viewport()->height() - gap * 2) / state.pageHeight) : byWidth);
}

void PageView::reveal(QSize keeping) {
    auto r = caretRect().adjusted(-30, -50, 30, 50);
    // 画图时看整个画布，放不下就看上半边
    if (const auto f = canvas["frame"].toArray(); isDrawing() && f.size() == 5) {
        r = QRectF(pageRect(f[0].toInt()).topLeft() + QPointF(f[1].toDouble(), f[2].toDouble()) * scale, QSizeF(f[3].toDouble(), f[4].toDouble()) * scale).adjusted(-20, -20, 20, 20);
        r.setSize(r.size().boundedTo(viewport()->size()));
    }
    // 被查找面板挡住时，滚到面板下面
    if (!keeping.isEmpty() && r.right() > viewport()->width() - keeping.width() && r.top() < keeping.height()) r.setTop(r.top() - keeping.height());
    const auto room = viewport()->rect();
    auto v = verticalScrollBar(), h = horizontalScrollBar();
    if (r.top() < 0) v->setValue(v->value() + int(r.top())); else if (r.bottom() > room.height()) v->setValue(v->value() + int(r.bottom()) - room.height());
    if (r.left() < 0) h->setValue(h->value() + int(r.left())); else if (r.right() > room.width()) h->setValue(h->value() + int(r.right()) - room.width());
}

// ---- 显示 ----

int PageView::options() const { return isOutput ? int(EDU_OUTPUT) : hints; }

void PageView::refresh(bool follow) {
    if (!doc) return;
    const auto old = state;
    state = doc->state();
    if (old.pages != state.pages || old.pageWidth != state.pageWidth || old.pageHeight != state.pageHeight || !follow) updateRange();
    const bool wasDrawing = isDrawing();
    canvas = QJsonDocument::fromJson(doc->query("drawing")).object();
    // 数学模式、画图不经过输入法：变量直接输入，输入法的中英文状态也原样保留
    setAttribute(Qt::WA_InputMethodEnabled, !state.isMath && !isDrawing());
    if (old.isMath != state.isMath || wasDrawing != isDrawing()) QGuiApplication::inputMethod()->update(Qt::ImEnabled);
    if (follow && (!isDrawing() || !wasDrawing)) reveal();
    showField();
    findWords();
    restartBlink();
    QGuiApplication::inputMethod()->update(Qt::ImCursorRectangle | Qt::ImSurroundingText | Qt::ImCursorPosition | Qt::ImAnchorPosition);
    viewport()->update();
    emit changed();
}

// ---- 助记符 ----

/// 每次刷新后看有没有候选。设了延迟时到点再取，这中间删掉的就不会冒出来
void PageView::findWords() {
    const auto now = doc && !isOutput ? QJsonDocument::fromJson(doc->query("words")).object() : QJsonObject();
    if (now.isEmpty()) { wordDelay.stop(); words->hide(); return; }
    const int delay = now["delay"].toInt();
    if (delay > 0 && !words->isVisible()) return wordDelay.start(delay);
    words->update(doc);
    placeWords();
}
/// 放在光标下面，下面放不下时放到上面
void PageView::placeWords() {
    if (words->isHidden()) return;
    const auto caret = caretRect();
    const int below = int(caret.bottom()) + 6, above = int(caret.top()) - 6 - words->height();
    const bool fits = below + words->height() <= viewport()->height() || above < 0;
    words->move(std::clamp(int(caret.x()) - 8, 0, std::max(0, viewport()->width() - words->width())), fits ? below : above);
    words->raise();
}
/// 列表开着时先归它用的键。没完全打对时，空格、回车还是原来的意思
bool PageView::pressWords(QKeyEvent *event) {
    if (words->isHidden() || (event->modifiers() & ~Qt::KeypadModifier)) return false;
    const char *what = nullptr;
    switch (event->key()) {
    case Qt::Key_Up: what = "up"; break;
    case Qt::Key_Down: what = "down"; break;
    case Qt::Key_Left: what = "left"; break;
    case Qt::Key_Right: what = "right"; break;
    case Qt::Key_PageUp: what = "pageUp"; break;
    case Qt::Key_PageDown: what = "pageDown"; break;
    case Qt::Key_Tab: what = "tab"; break;
    case Qt::Key_Escape: what = "close"; break;
    case Qt::Key_Space: what = event->isAutoRepeat() ? nullptr : "space"; break;
    case Qt::Key_Return: case Qt::Key_Enter: what = "return"; break;
    default: break;
    }
    if (!what || !doc->set("words", what)) return false;
    // 按住空格不放也只算这一次
    if (event->key() == Qt::Key_Space) isCombo = true;
    refresh(true);
    return true;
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
        // 淡淡的投影，往外一圈比一圈淡。只画四条边，不铺满整张纸：每打一个字都要重画，铺满很慢
        painter.setRenderHint(QPainter::Antialiasing, false);
        for (int k = 0; k <= 4; ++k) {
            const QColor shade(0, 0, 0, 9 * std::min(4, 5 - k));
            const auto r = place.adjusted(-k, 1 - k, k, 1 + k);
            painter.fillRect(QRectF(r.left() + k, r.top(), r.width() - 2 * k, 1), shade);
            painter.fillRect(QRectF(r.left() + k, r.bottom() - 1, r.width() - 2 * k, 1), shade);
            painter.fillRect(QRectF(r.left(), r.top() + k, 1, r.height() - 2 * k), shade);
            painter.fillRect(QRectF(r.right() - 1, r.top() + k, 1, r.height() - 2 * k), shade);
        }
        painter.setRenderHint(QPainter::Antialiasing);
        painter.drawPixmap(place.topLeft(), pageImage(i));
        if (isOutput) continue;
        auto block = [&](const QRectF &r) { return QRectF(place.topLeft() + r.topLeft() * scale, r.size() * scale); };
        auto tint = Theme::paper("accent");
        tint.setAlphaF(0.16);
        // 纸是画好的一张图，底色盖在上面，用相乘才不会遮住字
        painter.setCompositionMode(QPainter::CompositionMode_Multiply);
        for (const auto &r : doc->rects(EDU_FOUND, i)) painter.fillRect(block(r), Theme::paper("found"));
        painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
        for (const auto &r : doc->rects(EDU_SELECTION, i)) painter.fillRect(block(r), tint);
        for (const auto &r : doc->rects(EDU_COMPOSITION, i)) painter.fillRect(block(r), Theme::paper("accent"));
    }
    if (isDrawing() || canvas["hasGrid"].toBool()) for (int i = 0; i < pageCount() && !isOutput; ++i) {
        const auto place = pageRect(i);
        if (!place.intersects(event->rect())) continue;
        painter.save();
        painter.setClipRect(place, Qt::IntersectClip);
        painter.translate(place.topLeft());
        painter.scale(scale, scale);
        if (canvas["hasGrid"].toBool()) {
            painter.setCompositionMode(QPainter::CompositionMode_Multiply);
            play(doc->page(i, EDU_GRID), painter);
            painter.setCompositionMode(QPainter::CompositionMode_SourceOver);
        }
        if (isDrawing()) play(doc->page(i, EDU_BOARD), painter);
        painter.restore();
    }
    if (isFraming) {
        painter.setPen(QPen(Theme::paper("accent"), 1, Qt::DashLine));
        painter.setBrush(Qt::NoBrush);
        painter.drawRect(QRectF(frameStart, frameEnd).normalized());
    }
    if (columnX >= 0) painter.fillRect(QRectF(columnX - 0.5, 0, 1, viewport()->height()), Theme::color("accent"));
    // 只留眼前几页的画面
    pages.removeIf([&](auto it) { return !near.contains(it.key()); });
    if (!isOutput && !isDrawing() && isCaretOn && (hasFocus() || property("alwaysShowsCaret").toBool()) && (!state.hasSelection || state.isComposing))
        painter.fillRect(caretRect(), Theme::paper(state.isMath ? "mathAid" : "accent"));
}

void PageView::resizeEvent(QResizeEvent *) { updateRange(); showField(); emit moved(); }
void PageView::scrollContentsBy(int, int) {
    showField();
    placeWords();
    viewport()->update();
    emit moved();
    const int page = currentPage();
    if (page != lastPage) { lastPage = page; emit pageShown(page); }
}
void PageView::restartBlink() { isCaretOn = true; if (hasFocus()) blink.start(); else blink.stop(); }
void PageView::focusInEvent(QFocusEvent *e) { restartBlink(); viewport()->update(); QAbstractScrollArea::focusInEvent(e); }
void PageView::focusOutEvent(QFocusEvent *e) {
    blink.stop();
    space.invalidate();
    alt.invalidate();
    isCombo = isLetterCombo = false;
    if (doc) doc->set("words", "close");
    findWords();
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
bool PageView::runAnyway(const QByteArray &command) {
    if (!doc) return false;
    const bool isDone = doc->command(command);
    refresh(false);
    return isDone;
}
void PageView::set(const QByteArray &name, const QString &value) {
    if (!doc || isBlocked()) return;
    if (!doc->set(name, value)) QApplication::beep();
    refresh(true);
}
bool PageView::setQuietly(const QByteArray &name, const QString &value) {
    if (!doc) return false;
    const bool isDone = doc->set(name, value);
    refresh(false);
    return isDone;
}
void PageView::insert(const QString &text) {
    if (!doc || isBlocked()) return;
    doc->type(text);
    refresh(true);
}

void PageView::insertTemplate(const QString &markup) {
    if (!doc || isBlocked()) return;
    // 正在改图里的字：把写法插进输入框，光标停在第一个空位
    if (field) {
        auto text = markup;
        text.remove('$');
        const int slot = int(text.indexOf("\\slot")), at = field->cursorPosition();
        field->insert(text.remove("\\slot"));
        if (slot >= 0) field->setCursorPosition(at + slot);
        return field->setFocus();
    }
    doc->insert(markup);
    refresh(true);
}

void PageView::finishSpace() {
    if (!space.isValid()) return;
    const bool isHeld = space.elapsed() >= holdSeconds * 1000;
    space.invalidate();
    run(isHeld && !state.isMath ? "mode.math" : "space.tap");
}

/// 左边那个 Alt。右边的留给打特殊字符
static bool isLeftAlt(const QKeyEvent *event) {
    if (event->key() != Qt::Key_Alt) return false;
#ifdef Q_OS_MACOS
    return event->nativeVirtualKey() != 61;
#else
    return !(event->nativeScanCode() & 0x100);
#endif
}

bool PageView::event(QEvent *event) {
    // 每个键都先到这里，包括被快捷键用掉的：Alt 和别的键一起按就不算单按
    if (event->type() == QEvent::ShortcutOverride && static_cast<QKeyEvent *>(event)->key() != Qt::Key_Alt) alt.invalidate();
    return QAbstractScrollArea::event(event);
}

void PageView::keyPressEvent(QKeyEvent *event) {
    if (!doc) return;
    if (event->key() == Qt::Key_Alt) {
        if (event->isAutoRepeat()) return;
        if (isLeftAlt(event) && !(event->modifiers() & ~Qt::AltModifier) && !state.isComposing && !isDrawing() && !isBlocked()) alt.start(); else alt.invalidate();
        return;
    }
    alt.invalidate();
    if (isDrawing() && !isOutput && pressBoardKey(event)) return;
    if (pressWords(event)) return;
    if (isCombo && event->key() == Qt::Key_Space && event->isAutoRepeat()) return;
    if (event->key() == Qt::Key_Space) isCombo = isLetterCombo = false;
    if (event->key() == Qt::Key_Space && event->modifiers() == Qt::NoModifier) {
        if (isBlocked()) return;
        if (event->isAutoRepeat() && space.isValid()) return;
        // 前面已有两个空格时按连续空格处理，按住可以一直插
        const auto around = doc->surrounding();
        if (!state.isMath && (event->isAutoRepeat() || QStringView(around.text).left(around.caret).endsWith(QLatin1String("  ")))) return insert(" ");
        if (!event->isAutoRepeat()) space.start();
        return;
    }
    // 按着空格又按字母是组合键；按住的时间要够，免得抢了快速打字
    if ((isLetterCombo || (space.isValid() && space.elapsed() >= comboSeconds * 1000)) && event->modifiers() == Qt::NoModifier && event->key() >= Qt::Key_A && event->key() <= Qt::Key_Z) { space.invalidate(); isCombo = isLetterCombo = true; emit spaceKey(QChar(event->key()).toLower()); return; }
    if (space.isValid() && event->key() == Qt::Key_Tab) { space.invalidate(); insert("\t"); return; }
    if (space.isValid() && event->key() == Qt::Key_Return) { space.invalidate(); run("question.next"); return; }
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
    case Qt::Key_Escape: emit escaped(); return;
    case Qt::Key_Backtab: run("move.previousSlot"); return;
    default: break;
    }
    const auto text = event->text();
    const bool isText = !text.isEmpty() && !(event->modifiers() & (Qt::ControlModifier | Qt::MetaModifier)) && std::all_of(text.begin(), text.end(), [](QChar c) { return c.isPrint(); });
    if (isText) return insert(text);
    QAbstractScrollArea::keyPressEvent(event);
}
void PageView::keyReleaseEvent(QKeyEvent *event) {
    if (event->key() == Qt::Key_Space && !event->isAutoRepeat()) isCombo = isLetterCombo = false;
    if (event->key() == Qt::Key_Space && !event->isAutoRepeat() && space.isValid()) return finishSpace();
    if (event->key() == Qt::Key_Alt && !event->isAutoRepeat() && alt.isValid()) {
        // 单独按放左 Alt，常规和数学互换
        const bool isTap = alt.elapsed() < tapSeconds * 1000;
        alt.invalidate();
        if (isTap) run("mode.toggle");
        return;
    }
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
    case Qt::ImEnabled: return !state.isMath && !isOutput && !isDrawing();
    // 候选窗跟着光标
    case Qt::ImCursorRectangle: return caretRect().translated(viewport()->pos());
    case Qt::ImSurroundingText: return doc->surrounding().text;
    case Qt::ImCursorPosition: return doc->surrounding().caret;
    case Qt::ImAnchorPosition: return doc->surrounding().anchor;
    case Qt::ImCurrentSelection: return doc->selectedText();
    default: return QAbstractScrollArea::inputMethodQuery(query);
    }
}

// ---- 鼠标 ----

/// 点下去离竖线多近算点中，按屏幕算
static constexpr double slack = 3;
static QString numbers(std::initializer_list<double> list) { QStringList out; for (double v : list) out << QString::number(v, 'g', 12); return out.join(' '); }

QJsonObject PageView::spot(QPointF at) const {
    if (!doc) return {};
    const auto [page, p] = locate(at);
    return QJsonDocument::fromJson(doc->query(("spot " + numbers({double(page), p.x(), p.y(), slack / scale})).toUtf8())).object();
}
bool PageView::isPainting() const { return doc && doc->commandState("edit.formatPainter") & EDU_ON; }

// ---- 画布 ----

QString PageView::touch(QPointF at, Qt::KeyboardModifiers keys, int clicks) const {
    const auto [page, p] = locate(at);
    return numbers({double(page), p.x(), p.y(), gap / scale, double((keys & Qt::ShiftModifier ? 1 : 0) | (keys & Qt::ControlModifier ? 2 : 0)), double(clicks)});
}
/// 点在图上或正在画图。返回 false 时照正文处理
bool PageView::pressBoard(QPointF at, Qt::KeyboardModifiers keys, int clicks) {
    if (field) closeField(true);
    const bool wasDrawing = isDrawing();
    isOnBoard = doc->set("draw.press", touch(at, keys, clicks));
    if (isOnBoard || wasDrawing) refresh(false);
    if (isOnBoard) { setFocus(); emit acted(); }
    return isOnBoard;
}
bool PageView::pressBoardKey(QKeyEvent *event) {
    static const QHash<int, QString> names{{Qt::Key_Escape, "escape"}, {Qt::Key_Return, "return"}, {Qt::Key_Enter, "return"}, {Qt::Key_Backspace, "delete"}, {Qt::Key_Delete, "delete"}, {Qt::Key_Space, "space"},
                                           {Qt::Key_Left, "left"}, {Qt::Key_Right, "right"}, {Qt::Key_Up, "up"}, {Qt::Key_Down, "down"}};
    if (event->modifiers() & (Qt::ControlModifier | Qt::MetaModifier)) return false;
    const auto name = names.value(event->key());
    if (!name.isEmpty()) {
        doc->set("draw.key", (event->modifiers() & Qt::AltModifier ? "alt-" : "") + name);
        refresh(false);
        emit acted();
        return true;
    }
    if (event->text().isEmpty() || !event->text()[0].isPrint()) return true;
    // 刚放下的标注接着打字是改它，别的字母是快捷键
    if (doc->set("draw.key", "text-" + event->text())) refresh(false);
    else emit boardKey((event->modifiers() & Qt::ShiftModifier ? "shift+" : "") + QString(QChar(event->key())).toLower());
    return true;
}

/// 核心说要改图里的字，就在那里放一个输入框
void PageView::showField() {
    const auto o = doc && !isOutput ? QJsonDocument::fromJson(doc->query("field")).object() : QJsonObject();
    if (o.isEmpty()) { if (field) closeField(false); return; }
    const bool isNew = !field;
    if (isNew) {
        field = new QLineEdit(o["text"].toString(), viewport());
        field->setObjectName("figureText");
        field->setPlaceholderText("如 x^2+1、点 $A$");
        field->setToolTip("公式直接写；文字和公式混排时，公式两边加 $。回车写完，Esc 不写了");
        field->installEventFilter(this);
        connect(field, &QLineEdit::returnPressed, this, [this] { closeField(true); });
        connect(field, &QLineEdit::textChanged, this, [this] { showField(); });
    }
    auto font = this->font();
    font.setPixelSize(std::clamp(int(o["size"].toDouble() * scale), 12, 40));
    field->setFont(font);
    const int width = std::clamp(field->fontMetrics().horizontalAdvance(field->text().isEmpty() ? field->placeholderText() : field->text()) + 24, 120, std::max(viewport()->width() - 20, 120)), height = field->fontMetrics().height() + 10;
    const auto middle = pageRect(o["page"].toInt()).topLeft() + QPointF(o["x"].toDouble(), o["y"].toDouble()) * scale;
    field->setGeometry(std::clamp(int(middle.x() - width / 2.0), 4, std::max(viewport()->width() - width - 4, 4)), int(middle.y() - height / 2.0), width, height);
    if (isNew) { field->show(); field->selectAll(); field->setFocus(); }
}
void PageView::closeField(bool keeps) {
    const auto done = std::exchange(field, nullptr);
    if (!done) return;
    done->removeEventFilter(this);
    const bool hadFocus = done->hasFocus();
    if (doc) { if (keeps) doc->set("draw.field", done->text()); else doc->set("draw.cancel", {}); }
    done->hide();
    done->deleteLater();
    if (hadFocus) setFocus();
    refresh(false);
    emit acted();
}
bool PageView::eventFilter(QObject *object, QEvent *event) {
    if (field && object == field) {
        if (event->type() == QEvent::KeyPress && static_cast<QKeyEvent *>(event)->key() == Qt::Key_Escape) { closeField(false); return true; }
        // 点了别处就算写完；打开菜单、切到别的程序时留着
        if (event->type() == QEvent::FocusOut) {
            const auto why = static_cast<QFocusEvent *>(event)->reason();
            if (why == Qt::MouseFocusReason || why == Qt::TabFocusReason || why == Qt::BacktabFocusReason) QMetaObject::invokeMethod(this, [this] { closeField(true); }, Qt::QueuedConnection);
        }
    }
    return QAbstractScrollArea::eventFilter(object, event);
}

void PageView::mousePressEvent(QMouseEvent *event) {
    alt.invalidate();
    if (!doc || event->button() != Qt::LeftButton || isOutput) return;
    if (state.isComposing) QGuiApplication::inputMethod()->commit();
    const auto [page, p] = locate(event->position());
    // 双击以后很快又在原处点一下，算三击
    const bool isTriple = sinceDouble.isValid() && sinceDouble.elapsed() < QApplication::doubleClickInterval() && (event->position() - doublePoint).manhattanLength() < 6;
    sinceDouble.invalidate();
    // ⌘⇧（Windows 是 Ctrl+Shift）在页面上拖出一个浮动画布
    if (!isDrawing() && event->modifiers() == (Qt::ControlModifier | Qt::ShiftModifier)) { isFraming = true; frameStart = frameEnd = event->position(); return; }
    if (!isPainting() && pressBoard(event->position(), event->modifiers(), 1)) return;
    // ⌘ 单击（Windows 是 Ctrl）目录里的一条，跳到那个标题
    if (!isDrawing() && !isPainting() && event->modifiers() == Qt::ControlModifier) { doc->click(page, p, EDU_FOLLOW); return refresh(true); }
    const auto under = spot(event->position());
    isDragging = true;
    isPickingLines = under["inMargin"].toBool();
    if (!isPickingLines && !isTriple && event->modifiers() == Qt::NoModifier && !isPainting()) {
        if (const auto answers = under["answers"].toArray(); !answers.isEmpty()) { isDragging = false; return showAnswers(event->position(), answers); }
        if (under.contains("column")) { columnStart = event->position(); columnX = event->position().x(); return viewport()->update(); }
    }
    const bool isExtending = event->modifiers() & Qt::ShiftModifier;
    doc->click(page, p, isPickingLines ? isTriple ? EDU_QUESTION_AT : EDU_LINE_AT : isTriple ? EDU_PARAGRAPH_AT : isExtending ? EDU_EXTEND : EDU_PLACE);
    refresh(false);
}
void PageView::mouseDoubleClickEvent(QMouseEvent *event) {
    if (!doc || isOutput || event->button() != Qt::LeftButton) return;
    if (isPainting()) return run("painter.stop"), void();
    if (pressBoard(event->position(), event->modifiers(), 2)) return;
    const auto [page, p] = locate(event->position());
    const auto under = spot(event->position());
    if (under.contains("label")) {
        isDragging = false;
        doc->click(page, p, EDU_PLACE);
        refresh(false);
        run("style.ornament");
        return emit acted();
    }
    // 左侧空白处双击选整段
    isPickingLines = under["inMargin"].toBool();
    doc->click(page, p, isPickingLines ? EDU_PARAGRAPH_AT : EDU_WORD_AT);
    sinceDouble.start();
    doublePoint = event->position();
    refresh(false);
}
void PageView::mouseMoveEvent(QMouseEvent *event) {
    if (!doc || isOutput) return;
    if (isFraming) { frameEnd = event->position(); return viewport()->update(); }
    if (isOnBoard) { if (doc->set("draw.drag", touch(event->position(), event->modifiers()))) viewport()->update(); return; }
    if (isDrawing() && !(event->buttons() & Qt::LeftButton)) {
        static const QHash<QByteArray, Qt::CursorShape> shapes{{"cross", Qt::CrossCursor}, {"size", Qt::SizeFDiagCursor}, {"point", Qt::PointingHandCursor}, {"move", Qt::SizeAllCursor}, {"hand", Qt::OpenHandCursor}};
        const auto at = touch(event->position(), event->modifiers());
        if (doc->set("draw.hover", at)) viewport()->update();
        return viewport()->setCursor(shapes.value(doc->query("cursor " + at.toUtf8()), Qt::ArrowCursor));
    }
    if (!(event->buttons() & Qt::LeftButton)) {
        const auto under = spot(event->position());
        const bool isLabel = under.contains("label") && !isPainting();
        viewport()->setToolTip(isLabel ? "双击改题号标签：换样式、改字、换颜色" : QString());
        if (isLabel) return viewport()->setCursor(Qt::PointingHandCursor);
        return viewport()->setCursor(under.contains("column") ? Qt::SplitHCursor : under["inMargin"].toBool() ? Qt::ArrowCursor : under.contains("answers") ? Qt::PointingHandCursor : isPainting() ? Qt::CrossCursor : Qt::IBeamCursor);
    }
    if (columnX >= 0) { columnX = event->position().x(); return viewport()->update(); }
    if (!isDragging || (sinceDouble.isValid() && (event->position() - doublePoint).manhattanLength() < 6)) return;
    const auto [page, p] = locate(event->position());
    doc->click(page, p, isPickingLines ? EDU_LINES : EDU_EXTEND);
    refresh(true);
}
void PageView::mouseReleaseEvent(QMouseEvent *event) {
    if (!doc || event->button() != Qt::LeftButton) return;
    if (std::exchange(isFraming, false)) {
        const auto r = QRectF(frameStart, event->position()).normalized();
        const auto [page, p] = locate(r.topLeft());
        // 只是点了一下，按扩选处理
        if (r.width() < 6 && r.height() < 6) { doc->click(page, p, EDU_EXTEND); return refresh(false); }
        doc->set("draw.canvas", numbers({double(page), p.x(), p.y(), r.width() / scale, r.height() / scale}));
        refresh(false);
        return emit acted();
    }
    if (std::exchange(isOnBoard, false)) {
        doc->set("draw.release", touch(event->position(), event->modifiers()));
        refresh(false);
        return emit acted();
    }
    const bool wasDragging = std::exchange(isDragging, false);
    if (columnX >= 0) {
        const double moved = event->position().x() - columnStart.x();
        columnX = -1;
        const auto [page, p] = locate(columnStart);
        if (std::abs(moved) > 1) setQuietly("column.move", numbers({double(page), p.x(), p.y(), slack / scale, moved / scale}));
        return viewport()->update();
    }
    // 拿着格式刷时，选完松开就刷
    if (wasDragging && isPainting()) { doc->command("painter.apply"); refresh(false); }
}
/// 字母可以多选，对错和字母可以互换
void PageView::showAnswers(QPointF at, const QJsonArray &answers) {
    auto menu = new QMenu(this);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    const auto [page, p] = locate(at);
    for (int i = 0; i < answers.size(); ++i) {
        const auto title = answers[i]["title"].toString();
        if (title.isEmpty()) { menu->addSeparator(); continue; }
        auto a = menu->addAction(title, this, [this, value = numbers({double(page), p.x(), p.y(), double(i)})] { setQuietly("answer", value); });
        a->setCheckable(true);
        a->setChecked(answers[i]["isOn"].toBool());
    }
    menu->popup(viewport()->mapToGlobal(at.toPoint()));
}
void PageView::contextMenuEvent(QContextMenuEvent *event) {
    if (!doc || isOutput) return;
    if (isPainting()) { run("painter.stop"); return; }
    if (isDrawing()) {
        const bool isDone = doc->set("draw.menu", touch(event->pos(), event->modifiers()));
        refresh(false);
        if (!isDone) emit menuAsked(event->globalPos());
        return;
    }
    // 点在选区外面时，光标先移过去
    const auto [page, p] = locate(event->pos());
    const auto selected = doc->rects(EDU_SELECTION, page);
    if (std::none_of(selected.begin(), selected.end(), [p = p](const QRectF &r) { return r.contains(p); })) { doc->click(page, p, EDU_PLACE); refresh(false); }
    emit menuAsked(event->globalPos());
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
