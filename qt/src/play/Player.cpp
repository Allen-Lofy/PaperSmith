#include "Player.h"
#include "Effects.h"
#include <QCloseEvent>
#include <QFileInfo>
#include <QJsonArray>
#include <QKeyEvent>
#include <QMenu>
#include <QPainter>
#include <QRandomGenerator>
#include <QScreen>
#include <QWindow>
#include <algorithm>
#include <cmath>
#include <limits>

namespace {
QJsonValue setting(const char *name) { return playConfig()["player"][QLatin1String(name)]; }
QColor color(const char *name) { return QColor(setting(name).toString()); }

QJsonObject choose(const char *list) {
    QList<QJsonObject> choices;
    for (const QJsonValue value : playConfig()[QLatin1String(list)].toArray()) {
        const auto id = value["id"].toString();
        if (!id.isEmpty() && id != "random") choices.append(value.toObject());
    }
    return choices.isEmpty() ? QJsonObject() : choices.at(QRandomGenerator::global()->bounded(int(choices.size())));
}

int milliseconds(double seconds) {
    return int(std::min(std::ceil(seconds * 1000), double(std::numeric_limits<int>::max())));
}

/// 有内容的范围，全透明时是空的
QRect inked(const QImage &image) {
    int left = image.width(), right = -1, top = image.height(), bottom = -1;
    for (int y = 0; y < image.height(); ++y) {
        const auto *line = reinterpret_cast<const QRgb *>(image.constScanLine(y));
        int a = 0, b = image.width() - 1;
        while (a <= b && !qAlpha(line[a])) ++a;
        if (a > b) continue;
        while (!qAlpha(line[b])) --b;
        left = std::min(left, a); right = std::max(right, b);
        top = std::min(top, y); bottom = y;
    }
    return {QPoint(left, top), QPoint(right, bottom)};
}

bool automatic(const PlayCue &cue) {
    return cue.trigger == PlayCue::With || cue.trigger == PlayCue::After;
}
}

Player::Player(std::shared_ptr<PlaySource> source, int page)
    : source(std::move(source)), pageCount(this->source ? std::max(0, this->source->pages()) : 0),
      current(pageCount ? std::clamp(page, 0, pageCount - 1) : -1) {
    setWindowTitle("全屏播放");
    setFocusPolicy(Qt::StrongFocus);
    setMouseTracking(true);
    setAttribute(Qt::WA_OpaquePaintEvent);
    clock.start();

    frames.setTimerType(Qt::PreciseTimer);
    frames.setInterval(setting("frameMs").toInt());
    connect(&frames, &QTimer::timeout, this, &Player::frame);
    autoAdvance.setSingleShot(true);
    autoAdvance.setTimerType(Qt::PreciseTimer);
    connect(&autoAdvance, &QTimer::timeout, this, [this] { advance(); });
    preload.setSingleShot(true);
    connect(&preload, &QTimer::timeout, this, &Player::prepare);
    cursorIdle.setSingleShot(true);
    cursorIdle.setInterval(setting("idleMs").toInt());
    connect(&cursorIdle, &QTimer::timeout, this, [this] { cursorHidden = true; refreshCursor(); });
    toolbarIdle.setSingleShot(true);
    toolbarIdle.setInterval(cursorIdle.interval());
    connect(&toolbarIdle, &QTimer::timeout, this, [this] { fadeToolbar(false); });
    scrolling.setDuration(setting("scrollMs").toInt());
    scrolling.setEasingCurve(QEasingCurve::InOutQuad);
    connect(&scrolling, &QVariantAnimation::valueChanged, this, [this](const QVariant &value) { top = value.toDouble(); layoutMedia(); update(); });
    toolbarFade.setDuration(setting("fadeMs").toInt());
    toolbarFade.setStartValue(0.0);
    toolbarFade.setEndValue(0.0);
    connect(&toolbarFade, &QVariantAnimation::valueChanged, this, [this] { refreshCursor(); update(); });
}

void Player::begin(QScreen *screen) {
    if (screen) {
        winId();
        windowHandle()->setScreen(screen);
        setGeometry(screen->geometry());
    }
    showFullScreen();
    setFocus();
}

bool Player::event(QEvent *e) {
    const bool handled = QWidget::event(e);
    if (e->type() == QEvent::DevicePixelRatioChange) geometryChanged();
    return handled;
}

void Player::showEvent(QShowEvent *e) {
    QWidget::showEvent(e);
    if (!started) {
        started = true;
        if (current >= 0) enter(current, false, false);
        else screenState = End;
    }
    cursorIdle.start();
    armAuto();
}

void Player::closeEvent(QCloseEvent *e) {
    if (!closed) {
        closed = true;
        frames.stop();
        autoAdvance.stop();
        preload.stop();
        cursorIdle.stop();
        toolbarIdle.stop();
        toolbarFade.stop();
        if (menu) menu->close();
        removeMedia();
        ink.end();
        emit finished(current);
    }
    QWidget::closeEvent(e);
}

bool Player::isWide(QSizeF size) const {
    if (zoom != Auto || size.isEmpty() || height() <= 0) return zoom == Wide;
    const double wide = width() / size.width(), whole = std::min(wide, height() / size.height());
    return wide > whole * setting("wideFrom").toDouble(1.4);
}

double Player::viewHeight() const { return width() > 0 ? height() * shownPage.size.width() / width() : 0; }
double Player::scrollRoom() const {
    if (!isWide(shownPage.size)) return 0;
    const double end = shownPage.bottom > 0 ? std::min(shownPage.size.height(), shownPage.bottom + setting("scrollMargin").toDouble()) : shownPage.size.height();
    return std::max(0.0, end - viewHeight());
}

void Player::scrollTo(double target, bool animate) {
    target = std::clamp(target, 0.0, scrollRoom());
    scrolling.stop();
    if (animate && std::abs(target - top) > 0.5) {
        scrolling.setStartValue(top);
        scrolling.setEndValue(target);
        scrolling.start();
        return;
    }
    top = target;
    layoutMedia();
    refreshCursor();
    update();
}

bool Player::reveal(const QRectF &box, bool force) {
    const double room = scrollRoom(), view = viewHeight(), margin = setting("scrollMargin").toDouble();
    if (room <= 0) return true;
    // 正在滚时按滚完的地方算
    const double now = scrolling.state() == QAbstractAnimation::Running ? scrolling.endValue().toDouble() : top;
    double target = now;
    if (box.bottom() + margin > now + view) target = std::min(box.bottom() + margin - view * 0.6, box.top() - margin);
    else if (box.top() - margin < now) target = box.top() - margin;
    target = std::clamp(target, 0.0, room);
    const double screenful = view * 0.85;
    if (!force && target > now + screenful) { scrollTo(now + screenful); return false; }
    if (target != now) scrollTo(target);
    return true;
}

void Player::toggleZoom() {
    const bool wide = isWide(shownPage.size);
    zoom = wide ? Whole : Wide;
    top = 0;
    geometryChanged();
    int last = -1;
    for (int i = 0; i < shown.size(); ++i) if (shown.at(i)) last = i;
    if (last >= 0) reveal(shownPage.cues.at(last).box, true);
}

QRectF Player::pageRect(QSizeF size) const {
    if (size.isEmpty() || width() <= 0 || height() <= 0) return {};
    if (isWide(size)) {
        const double scale = width() / size.width(), high = size.height() * scale;
        // 页面比屏幕矮时居中，否则按滚到的地方放
        return {0, high <= height() ? std::floor((height() - high) / 2) : -std::round(top * scale * devicePixelRatioF()) / devicePixelRatioF(), double(width()), high};
    }
    size.scale(this->size(), Qt::KeepAspectRatio);
    // 左上角落在整点上，图一点对一点地画，字不发虚
    return QRectF(std::floor((width() - size.width()) / 2), std::floor((height() - size.height()) / 2), size.width(), size.height());
}

QPointF Player::onPage(QPointF point) const {
    const QRectF place = pageRect(shownPage.size);
    return place.isEmpty() ? QPointF() : (point - place.topLeft()) * (shownPage.size.width() / place.width());
}

Player::Layers &Player::layers(int index) {
    auto found = cache.find(index);
    if (found == cache.end()) {
        Layers data;
        data.page = source->page(index);
        data.images.resize(data.page.cues.size() + 1);
        data.places.resize(data.images.size());
        found = cache.insert(index, std::move(data));
    }
    return found.value();
}

void Player::loadLayer(int index) {
    auto &data = layers(index);
    if (data.loaded >= data.images.size()) return;
    const auto place = pageRect(data.page.size);
    if (place.isEmpty()) {
        data.loaded = data.images.size();
        return;
    }
    // 大屏幕上放大的竖版页很占内存，超过这么多点就画小一点再放大
    const double most = setting("maxPixels").toDouble(16e6);
    double scale = place.width() * devicePixelRatioF() / data.page.size.width();
    scale = std::min(scale, std::sqrt(most / (data.page.size.width() * data.page.size.height())));
    auto rendered = source->render(index, int(data.loaded) - 1, scale);
    rendered.setDevicePixelRatio(1);
    if (!rendered.isNull() && rendered.format() != QImage::Format_ARGB32_Premultiplied
        && rendered.format() != QImage::Format_RGB32)
        rendered = std::move(rendered).convertToFormat(QImage::Format_ARGB32_Premultiplied);
    QRect kept = rendered.rect();
    if (data.loaded > 0 && rendered.format() == QImage::Format_ARGB32_Premultiplied) {
        kept = inked(rendered);
        rendered = kept.isEmpty() ? QImage() : rendered.copy(kept);
    }
    data.places[data.loaded] = QRectF(kept.x() / scale, kept.y() / scale, kept.width() / scale, kept.height() / scale);
    data.images[data.loaded++] = std::move(rendered);
}

void Player::loadThrough(int index, int cue) {
    const auto &data = layers(index);
    while (data.loaded <= cue + 1 && data.loaded < data.images.size()) loadLayer(index);
}

void Player::prepare() {
    if (closed || playing() || screenState != Normal) return;
    for (const int index : {current + 1, current, current - 1}) {
        if (index < 0 || index >= pageCount) continue;
        const auto &data = layers(index);
        if (data.loaded < data.images.size()) {
            loadLayer(index);
            preload.start(0);
            return;
        }
    }
}

void Player::geometryChanged() {
    if (!started || closed || current < 0) return;
    cache.clear();
    scrolling.stop();
    top = std::clamp(top, 0.0, scrollRoom());
    if (!turnFrom.isNull()) {
        turnFrom = {};
        turnTo = {};
        if (screenState == Normal && !groups.isEmpty() && automatic(shownPage.cues.first()) && !shown.first()) {
            startGroup(0);
            return;
        }
    }
    if (!playing()) settle();
    else { layoutMedia(); update(); }
}

void Player::resizeEvent(QResizeEvent *e) {
    QWidget::resizeEvent(e);
    geometryChanged();
}

void Player::buildGroups() {
    groups.clear();
    cues.clear();
    history.clear();
    shown.fill(false, shownPage.cues.size());
    for (int i = 0; i < shownPage.cues.size();) {
        const int first = i;
        double start = 0, end = 0, duration = 0;
        do {
            const auto &cue = shownPage.cues.at(i);
            start = (cue.trigger == PlayCue::After ? end : start) + std::max(0.0, cue.delay);
            end = start + std::max(0.0, cue.length);
            duration = std::max(duration, end);
            cues.append({start, end, cue.effect, cue.option});
            ++i;
        } while (i < shownPage.cues.size() && automatic(shownPage.cues.at(i)));
        groups.append({first, i, duration});
    }
}

void Player::enter(int index, bool revealed, bool animate) {
    autoAdvance.stop();
    preload.stop();
    frames.stop();
    ink.end();
    drawing = false;
    const auto destination = layers(index).page;
    QString effect = destination.turn.effect;
    if (effect == "random") effect = choose("turns")["id"].toString();
    const auto old = animate && !effect.isEmpty() && destination.turn.length > 0 ? snapshot() : QImage();
    removeMedia();

    current = index;
    shownPage = destination;
    scrolling.stop();
    top = 0;
    screenState = Normal;
    activeGroup = -1;
    digits.clear();
    turnFrom = {};
    turnTo = {};
    for (auto it = cache.begin(); it != cache.end();) {
        if (std::abs(it.key() - current) > 1) it = cache.erase(it);
        else ++it;
    }
    buildGroups();
    if (revealed) {
        shown.fill(true);
        for (int i = 0; i < groups.size(); ++i)
            if (!automatic(shownPage.cues.at(groups.at(i).first))) history.append(i);
        // 往回翻时停在页尾
        if (animate) top = scrollRoom();
    }
    if (!old.isNull()) {
        turnTo = snapshot();
        turnFrom = old;
        turnEffect = effect;
        animationStart = clock.elapsed();
        frames.start();
        refreshCursor();
        update();
    } else if (!revealed && !groups.isEmpty() && automatic(shownPage.cues.first())) {
        startGroup(0);
    } else {
        settle();
    }
}

/// 还没出现，外面那一层已经在了
bool Player::ready(int cue) const {
    const int parent = shownPage.cues.at(cue).parent;
    return !shown.at(cue) && (parent < 0 || shown.value(parent));
}

int Player::nextClick() const {
    for (int i = 0; i < groups.size(); ++i) {
        const int first = groups.at(i).first;
        if (ready(first) && shownPage.cues.at(first).trigger == PlayCue::Click) return i;
    }
    return -1;
}

int Player::hitAt(QPointF at) const {
    if (screenState != Normal || playing() || !pageRect(shownPage.size).contains(at)) return -1;
    const QPointF point = onPage(at);
    for (int i = int(groups.size()); i-- > 0;) {
        const int first = groups.at(i).first;
        const auto &cue = shownPage.cues.at(first);
        if (!ready(first) || cue.trigger != PlayCue::Hit) continue;
        if (cue.hits.isEmpty() && cue.box.contains(point)) return i;
        for (const auto &area : cue.hits)
            if (area.contains(point)) return i;
    }
    return -1;
}

void Player::startGroup(int index) {
    const auto &group = groups.at(index);
    if (!automatic(shownPage.cues.at(group.first))) history.append(index);
    if (group.duration <= 0) {
        for (int i = group.first; i < group.end; ++i) shown[i] = true;
        settle();
        return;
    }
    autoAdvance.stop();
    preload.stop();
    for (int i = group.first; i < group.end; ++i) {
        if (shownPage.cues.at(i).effect != "random") continue;
        const auto chosen = choose("effects");
        const auto options = chosen["options"].toArray();
        cues[i].effect = chosen["id"].toString();
        cues[i].option = options.isEmpty() ? 0 : QRandomGenerator::global()->bounded(int(options.size()));
    }
    loadThrough(current, group.end - 1);
    activeGroup = index;
    animationStart = clock.elapsed();
    frames.start();
    layoutMedia();
    refreshCursor();
    update();
}

void Player::advance(QPointF *point) {
    if (closed) return;
    if (screenState == Black || screenState == White) { blank(screenState); return; }
    if (screenState == End) { close(); return; }
    if (playing() && elapsed() >= (turnFrom.isNull() ? groups.at(activeGroup).duration : shownPage.turn.length)) frame();
    if (playing()) {
        const double length = turnFrom.isNull() ? groups.at(activeGroup).duration : shownPage.turn.length;
        animationStart = clock.elapsed() - milliseconds(length);
        frame();
        return;
    }
    int group = point ? hitAt(*point) : -1;
    if (group < 0) group = nextClick();
    if (group >= 0) {
        QRectF box;
        for (int i = groups.at(group).first; i < groups.at(group).end; ++i) box |= shownPage.cues.at(i).box;
        // 点中的本来就看得见，不滚
        if (shownPage.cues.at(groups.at(group).first).trigger == PlayCue::Hit || reveal(box)) startGroup(group);
    }
    // 下面还有没看到的内容，先滚下去
    else if (const double now = scrolling.state() == QAbstractAnimation::Running ? scrolling.endValue().toDouble() : top; scrollRoom() > now + 1) { scrollTo(now + viewHeight() * 0.85); armAuto(); }
    else if (current + 1 < pageCount) enter(current + 1, false, true);
    else {
        screenState = End;
        autoAdvance.stop();
        preload.stop();
        ink.end();
        drawing = false;
        removeMedia();
        refreshCursor();
        update();
    }
}

void Player::back() {
    if (screenState == Black || screenState == White) { blank(screenState); return; }
    if (screenState == End) {
        if (current >= 0) { screenState = Normal; settle(); }
        return;
    }
    if (!history.isEmpty()) {
        const auto &group = groups.at(history.takeLast());
        for (int i = group.first; i < group.end; ++i) shown[i] = false;
        reveal(shownPage.cues.at(group.first).box, true);
        activeGroup = -1;
        turnFrom = {};
        turnTo = {};
        settle();
    } else if (top > 1) {
        scrollTo(top - viewHeight() * 0.85);
    } else if (current > 0) {
        enter(current - 1, true, true);
    }
}

void Player::jump(int index) {
    digits.clear();
    if (index < 0 || index >= pageCount) { update(); return; }
    if (screenState == Black || screenState == White) blank(screenState);
    if (index != current) enter(index, false, true);
    else if (screenState == End) { screenState = Normal; settle(); }
    else update();
}

bool Player::playing() const { return activeGroup >= 0 || !turnFrom.isNull(); }

double Player::elapsed() const {
    const bool covered = screenState == Black || screenState == White;
    return ((covered ? pausedAt : clock.elapsed()) - animationStart) / 1000.0;
}

void Player::frame() {
    const double t = elapsed();
    if (!turnFrom.isNull() && t >= shownPage.turn.length) {
        turnFrom = {};
        turnTo = {};
        if (!groups.isEmpty() && automatic(shownPage.cues.first()) && !shown.first()) startGroup(0);
        else settle();
    } else if (activeGroup >= 0 && t >= groups.at(activeGroup).duration) {
        const auto &group = groups.at(activeGroup);
        for (int i = group.first; i < group.end; ++i) shown[i] = true;
        activeGroup = -1;
        settle();
    } else {
        update();
    }
}

void Player::settle() {
    frames.stop();
    if (screenState == Normal) preload.start(0);
    layoutMedia();
    armAuto();
    refreshCursor();
    update();
}

void Player::armAuto() {
    autoAdvance.stop();
    if (closed || screenState != Normal || playing() || shownPage.turn.wait < 0 || menu || drawing || !digits.isEmpty()) return;
    const double wait = nextClick() >= 0 ? std::max(shownPage.turn.wait, setting("autoStepSeconds").toDouble()) : shownPage.turn.wait;
    autoAdvance.start(milliseconds(wait));
}

void Player::blank(Screen color) {
    if (screenState == color) {
        screenState = unblankTo;
        if (playing()) {
            animationStart += clock.elapsed() - pausedAt;
            frames.start();
        } else if (screenState == Normal) {
            if (!groups.isEmpty() && automatic(shownPage.cues.first()) && !shown.first()) {
                startGroup(0);
                return;
            }
            preload.start(0);
        }
    } else {
        if (screenState != Black && screenState != White) {
            unblankTo = screenState;
            pausedAt = clock.elapsed();
        }
        screenState = color;
        frames.stop();
        preload.stop();
        ink.end();
        drawing = false;
    }
    layoutMedia();
    armAuto();
    refreshCursor();
    update();
}

void Player::drawPage(QPainter &p) {
    const auto place = pageRect(shownPage.size);
    if (current < 0 || place.isEmpty()) return;
    int last = -1;
    for (int i = 0; i < shown.size(); ++i) if (shown.at(i)) last = i;
    if (activeGroup >= 0) last = std::max(last, groups.at(activeGroup).end - 1);
    loadThrough(current, last);
    const auto &data = layers(current);
    const auto &images = data.images;
    const auto &places = data.places;

    p.save();
    p.setClipRect(place, Qt::IntersectClip);
    p.setRenderHint(QPainter::SmoothPixmapTransform, images.first().width() < std::floor(place.width() * devicePixelRatioF()));
    p.translate(place.topLeft());
    const double scale = place.width() / shownPage.size.width();
    p.scale(scale, scale);
    const QRectF stage(QPointF(), shownPage.size);
    p.drawImage(places.first(), images.first(), QRectF(images.first().rect()));
    for (int i = 0; i <= last; ++i) {
        const auto &layer = images.at(i + 1);
        if (shown.at(i)) {
            if (!layer.isNull()) p.drawImage(places.at(i + 1), layer, QRectF(layer.rect()));
        } else if (activeGroup >= 0 && i >= groups.at(activeGroup).first && i < groups.at(activeGroup).end) {
            const auto &motion = cues.at(i);
            const double time = elapsed();
            if (time < motion.start) continue;
            const auto &cue = shownPage.cues.at(i);
            const double t = motion.end <= motion.start ? 1 : (time - motion.start) / (motion.end - motion.start);
            drawCue(p, layer, places.at(i + 1), cue.box, stage, motion.effect, motion.option, eased(t, cue.easesIn, cue.easesOut));
        }
    }
    if (!makeMedia) {
        p.setFont(QFont(p.font().family(), 9));
        p.setPen(color("white"));
        for (const auto &item : shownPage.media) {
            p.fillRect(item.box, color("media"));
            p.drawText(item.box.adjusted(3, 0, -3, 0), Qt::AlignCenter | Qt::TextWordWrap, QFileInfo(item.file).fileName());
        }
    }
    ink.draw(p, current);
    p.restore();
}

QImage Player::snapshot() {
    if (current < 0 || size().isEmpty() || screenState != Normal) return {};
    const double dpr = devicePixelRatioF();
    QImage image((QSizeF(size()) * dpr).toSize(), QImage::Format_RGB32);
    image.setDevicePixelRatio(dpr);
    image.fill(color("black"));
    QPainter p(&image);
    if (turnFrom.isNull()) drawPage(p);
    else drawTurn(p, turnFrom, turnTo, turnEffect, elapsed() / shownPage.turn.length);
    p.end();
    return image;
}

void Player::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.fillRect(rect(), color(screenState == White ? "white" : "black"));
    if (screenState == End) {
        p.setPen(color("white"));
        p.drawText(rect(), Qt::AlignCenter, "放映结束，单击退出");
    } else if (screenState == Normal) {
        if (turnFrom.isNull()) drawPage(p);
        else drawTurn(p, turnFrom, turnTo, turnEffect, elapsed() / shownPage.turn.length);
        if (tool == Ink::Laser && mouseInside && pageRect(shownPage.size).contains(mouse)) {
            const auto settings = playConfig()["ink"];
            p.setRenderHint(QPainter::Antialiasing);
            p.setPen(Qt::NoPen);
            p.setBrush(QColor(settings["laserColor"].toString()));
            const double radius = settings["laserRadius"].toDouble();
            p.drawEllipse(mouse, radius, radius);
        }
    }
    if (!digits.isEmpty() && screenState == Normal) {
        const QRect badge = QFontMetrics(p.font()).boundingRect(digits).adjusted(-8, -6, 8, 6);
        const auto at = QRect(QPoint(width() - badge.width() - 12, 12), badge.size());
        p.fillRect(at, color("toolbar"));
        p.setPen(color("white"));
        p.drawText(at, Qt::AlignCenter, digits);
    }
    if (screenState == Normal || screenState == End) drawToolbar(p);
}

void Player::removeMedia() {
    for (auto &widget : media) delete widget.data();
    media.clear();
    mediaCreated = false;
}

void Player::layoutMedia() {
    const bool visible = started && !closed && screenState == Normal && turnFrom.isNull();
    if (visible && !mediaCreated && makeMedia) {
        mediaCreated = true;
        media.fill(nullptr, shownPage.media.size());
    }
    // 轮到它出现时才打开文件，自己开始的这时开始放
    for (int i = 0; visible && i < media.size(); ++i) {
        const auto &item = shownPage.media.at(i);
        if (media.at(i) || (item.cue >= 0 && !shown.value(item.cue))) continue;
        auto widget = makeMedia(item, this);
        if (widget && widget->parentWidget() != this) widget->setParent(this);
        media[i] = widget;
    }
    const auto place = pageRect(shownPage.size);
    const double scale = place.isEmpty() ? 0 : place.width() / shownPage.size.width();
    for (int i = 0; i < media.size(); ++i) {
        if (auto widget = media.at(i)) {
            const auto box = shownPage.media.at(i).box;
            widget->setGeometry(QRectF(place.topLeft() + box.topLeft() * scale, box.size() * scale).toAlignedRect());
            widget->setAttribute(Qt::WA_TransparentForMouseEvents, tool != Ink::Mouse);
            const int cue = shownPage.media.at(i).cue;
            widget->setVisible(visible && scale > 0 && (cue < 0 || shown.value(cue)));
        }
    }
}

void Player::keyPressEvent(QKeyEvent *e) {
    const int key = e->key();
    if (key == Qt::Key_Z && (e->modifiers() & (Qt::ControlModifier | Qt::MetaModifier))) {
        if (current >= 0) {
            ink.undo(current);
            drawing = false;
            armAuto();
            update();
        }
        return;
    }
    if (key >= Qt::Key_0 && key <= Qt::Key_9 && !(e->modifiers() & (Qt::ControlModifier | Qt::MetaModifier | Qt::AltModifier))) {
        if (digits.size() < std::numeric_limits<int>::digits10 + 1) digits += QChar('0' + key - Qt::Key_0);
        armAuto();
        update();
        return;
    }
    if (!digits.isEmpty()) {
        if (key == Qt::Key_Return || key == Qt::Key_Enter) {
            bool valid;
            const int target = digits.toInt(&valid);
            jump(valid && target > 0 ? target - 1 : -1);
            armAuto();
            return;
        }
        if (key == Qt::Key_Backspace) {
            digits.chop(1);
            armAuto();
            update();
            return;
        }
        digits.clear();
        armAuto();
        update();
    }
    switch (key) {
    case Qt::Key_Space: case Qt::Key_Return: case Qt::Key_Enter:
    case Qt::Key_Right: case Qt::Key_Down: case Qt::Key_PageDown: advance(); break;
    case Qt::Key_Left: case Qt::Key_Up: case Qt::Key_PageUp: case Qt::Key_Backspace: back(); break;
    case Qt::Key_Z: toggleZoom(); break;
    case Qt::Key_Home: jump(0); break;
    case Qt::Key_End: jump(pageCount - 1); break;
    case Qt::Key_B: case Qt::Key_Period: blank(Black); break;
    case Qt::Key_W: case Qt::Key_Comma: blank(White); break;
    case Qt::Key_Escape:
        if (tool != Ink::Mouse) setTool(Ink::Mouse);
        else close();
        break;
    default: QWidget::keyPressEvent(e); break;
    }
}

void Player::mouseActivity(QPointF point, bool moved) {
    mouse = point;
    mouseInside = rect().contains(point.toPoint());
    cursorHidden = false;
    cursorIdle.start();
    if (moved && !drawing && mouseInside && point.x() <= toolRect(Quit).right() + 10 && point.y() >= height() - 54) {
        fadeToolbar(true);
        toolbarIdle.start();
    }
    refreshCursor();
    if (tool == Ink::Laser || toolbarFade.currentValue().toDouble() > 0) update();
}

void Player::refreshCursor() {
    if (!mouseInside || menu) { unsetCursor(); return; }
    if (cursorHidden && tool == Ink::Mouse) { setCursor(Qt::BlankCursor); return; }
    if (toolAt(mouse) >= 0 || (tool == Ink::Mouse && hitAt(mouse) >= 0)) setCursor(Qt::PointingHandCursor);
    else if (tool == Ink::Laser && screenState == Normal && pageRect(shownPage.size).contains(mouse)) setCursor(Qt::BlankCursor);
    else if (tool != Ink::Mouse && screenState == Normal) setCursor(Qt::CrossCursor);
    else unsetCursor();
}

void Player::mousePressEvent(QMouseEvent *e) {
    if (e->button() != Qt::LeftButton) { QWidget::mousePressEvent(e); return; }
    auto at = e->position();
    mouseActivity(at, false);
    const int button = toolAt(at);
    if (button >= 0) command(Command(button));
    else if (screenState != Normal || tool == Ink::Mouse) advance(&at);
    else if (tool != Ink::Laser && turnFrom.isNull() && pageRect(shownPage.size).contains(at)) {
        drawing = true;
        autoAdvance.stop();
        ink.begin(current, tool, onPage(at));
        update();
    }
}

void Player::mouseMoveEvent(QMouseEvent *e) {
    mouseActivity(e->position(), true);
    if (drawing) {
        ink.move(onPage(mouse));
        update();
    }
}

void Player::mouseReleaseEvent(QMouseEvent *e) {
    if (e->button() == Qt::LeftButton && drawing) {
        ink.move(onPage(e->position()));
        ink.end();
        drawing = false;
        armAuto();
        update();
    }
}

void Player::leaveEvent(QEvent *e) {
    mouseInside = false;
    unsetCursor();
    if (tool == Ink::Laser) update();
    QWidget::leaveEvent(e);
}

void Player::wheelEvent(QWheelEvent *e) {
    const QPoint pixel = e->pixelDelta();
    const QPoint angle = e->angleDelta();
    const bool precise = !pixel.isNull();
    auto &remainder = precise ? wheelPixels : wheelAngle;
    const auto delta = precise ? pixel : angle;
    const int step = precise ? std::max(1, setting("wheelPixels").toInt()) : 120;
    // 放大时滚轮就是滚动，到头了再滚不翻页，免得滚过了
    if (screenState == Normal && scrollRoom() > 0) {
        scrollTo(top - (precise ? pixel.y() : angle.y() * 0.5) * shownPage.size.width() / width(), false);
        e->accept();
        return;
    }
    remainder += delta.y() == 0 ? delta.x() : delta.y();
    while (std::abs(remainder) >= step && !closed) {
        if (remainder < 0) { remainder += step; advance(); }
        else { remainder -= step; back(); }
    }
    e->accept();
}

void Player::setTool(Ink::Tool selected) {
    ink.end();
    drawing = false;
    tool = tool == selected ? Ink::Mouse : selected;
    layoutMedia();
    armAuto();
    refreshCursor();
    update();
}

void Player::fadeToolbar(bool show) {
    const double target = show ? 1 : 0;
    if (toolbarFade.endValue().toDouble() == target) return;
    const auto current = toolbarFade.currentValue();
    toolbarFade.stop();
    toolbarFade.setStartValue(current);
    toolbarFade.setEndValue(target);
    toolbarFade.start();
}

QRect Player::toolRect(int button) const {
    return {12 + button * 32, height() - 41, 28, 28};
}

int Player::toolAt(QPointF point) const {
    if (toolbarFade.currentValue().toDouble() < 0.08 || (screenState != Normal && screenState != End)) return -1;
    for (int i = Back; i <= Quit; ++i) if (QRectF(toolRect(i)).contains(point)) return i;
    return -1;
}

void Player::drawToolbar(QPainter &p) {
    const double opacity = toolbarFade.currentValue().toDouble();
    if (opacity <= 0) return;
    const auto line = [](QPainterPath &path, double x, double y, double toX, double toY) {
        path.moveTo(x, y);
        path.lineTo(toX, toY);
    };
    p.save();
    p.setRenderHint(QPainter::Antialiasing);
    p.setOpacity(opacity);
    for (int i = Back; i <= Quit; ++i) {
        p.save();
        p.translate(toolRect(i).topLeft());
        const bool selected = (i == Pen && tool == Ink::Pen) || (i == Highlight && tool == Ink::Highlighter)
                           || (i == Erase && tool == Ink::Eraser) || (i == Laser && tool == Ink::Laser);
        p.setPen(Qt::NoPen);
        p.setBrush(color(selected || (mouseInside && toolAt(mouse) == i) ? "toolbarActive" : "toolbar"));
        p.drawRoundedRect(QRectF(0, 0, 28, 28), 5, 5);
        p.setBrush(Qt::NoBrush);
        p.setPen(QPen(color("white"), 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        QPainterPath glyph;
        switch (i) {
        case Back: case Next: {
            const double a = i == Back ? 10 : 18, b = 28 - a;
            glyph.moveTo(b - (b - a) / 4, 8); glyph.lineTo(a, 14); glyph.lineTo(b - (b - a) / 4, 20);
            line(glyph, a, 14, b + (b - a) / 4, 14);
            break;
        }
        case Pen: case Highlight:
            glyph.moveTo(8, 20); glyph.lineTo(9, 15); glyph.lineTo(17, 7);
            glyph.lineTo(21, 11); glyph.lineTo(13, 19); glyph.closeSubpath();
            if (i == Highlight) line(glyph, 8, 22, 20, 22);
            break;
        case Erase:
            glyph.moveTo(7, 16); glyph.lineTo(16, 7); glyph.lineTo(22, 13);
            glyph.lineTo(15, 20); glyph.lineTo(11, 20); glyph.closeSubpath();
            line(glyph, 11, 12, 17, 18);
            break;
        case Laser:
            glyph.addEllipse(QPointF(14, 14), 2.5, 2.5);
            line(glyph, 14, 7, 14, 9); line(glyph, 14, 19, 14, 21);
            line(glyph, 7, 14, 9, 14); line(glyph, 19, 14, 21, 14);
            break;
        case Clear:
            line(glyph, 7, 9, 21, 9);
            glyph.moveTo(11, 9); glyph.lineTo(11, 7); glyph.lineTo(17, 7); glyph.lineTo(17, 9);
            glyph.moveTo(9, 10); glyph.lineTo(10, 21); glyph.lineTo(18, 21); glyph.lineTo(19, 10);
            break;
        case Quit:
            line(glyph, 9, 9, 19, 19); line(glyph, 19, 9, 9, 19);
            break;
        }
        p.drawPath(glyph);
        p.restore();
    }
    p.restore();
}

void Player::command(Command action) {
    switch (action) {
    case Back: back(); break;
    case Next: advance(); break;
    case Pen: setTool(Ink::Pen); break;
    case Highlight: setTool(Ink::Highlighter); break;
    case Erase: setTool(Ink::Eraser); break;
    case Laser: setTool(Ink::Laser); break;
    case Clear:
        if (current >= 0) {
            ink.clear(current);
            drawing = false;
            armAuto();
            update();
        }
        break;
    case Quit: close(); break;
    }
}

void Player::contextMenuEvent(QContextMenuEvent *e) {
    if (menu) return;
    auto popup = new QMenu(this);
    popup->setAttribute(Qt::WA_DeleteOnClose);
    menu = popup;
    const auto add = [this, popup](const QString &title, Command action, Ink::Tool mode = Ink::Mouse) {
        auto item = popup->addAction(title, this, [this, action] { command(action); });
        if (mode != Ink::Mouse) {
            item->setCheckable(true);
            item->setChecked(tool == mode);
        }
    };
    add("前进", Next);
    add("后退", Back);
    auto pages = popup->addMenu("转到");
    pages->setEnabled(pageCount > 0);
    connect(pages, &QMenu::aboutToShow, this, [this, pages] {
        if (!pages->isEmpty()) return;
        for (int i = 0; i < pageCount; ++i) {
            auto item = pages->addAction(QString("第 %1 页").arg(i + 1), this, [this, i] { jump(i); });
            item->setCheckable(true);
            item->setChecked(i == current);
        }
    });
    popup->addSeparator();
    popup->addAction(isWide(shownPage.size) ? "显示整页" : "放大到屏宽", this, [this] { toggleZoom(); });
    popup->addAction("黑屏", this, [this] { blank(Black); });
    popup->addAction("白屏", this, [this] { blank(White); });
    popup->addSeparator();
    add("画笔", Pen, Ink::Pen);
    add("荧光笔", Highlight, Ink::Highlighter);
    auto colors = popup->addMenu("画笔颜色");
    for (const QJsonValue value : playConfig()["pens"]["colors"].toArray()) {
        const QColor each(value.toString());
        QPixmap sample(14, 14);
        sample.fill(each);
        auto item = colors->addAction(QIcon(sample), each.name().toUpper(), this, [this, each] {
            ink.color = each;
            if (tool != Ink::Pen) setTool(Ink::Pen);
        });
        item->setCheckable(true);
        item->setChecked(each == ink.color);
    }
    add("橡皮", Erase, Ink::Eraser);
    add("清除笔迹", Clear);
    add("激光笔", Laser, Ink::Laser);
    popup->addSeparator();
    add("退出", Quit);
    connect(popup, &QMenu::aboutToHide, this, [this] {
        menu = nullptr;
        armAuto();
        refreshCursor();
        update();
    });
    autoAdvance.stop();
    refreshCursor();
    popup->popup(e->globalPos());
    e->accept();
}
