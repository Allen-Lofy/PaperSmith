#include "Effects.h"
#include "Player.h"
#include <QApplication>
#include <QContextMenuEvent>
#include <QDebug>
#include <QDir>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QKeyEvent>
#include <QMenu>
#include <QPainter>
#include <QPointer>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>
#include <functional>
#include <source_location>
#include <stdexcept>

namespace {
void check(bool ok, const QString &message, std::source_location where = std::source_location::current()) {
    if (!ok) throw std::runtime_error(QString("第 %1 行，%2").arg(where.line()).arg(message).toStdString());
}

bool until(const std::function<bool()> &ready, int timeout = 650) {
    if (ready()) return true;
    QEventLoop loop;
    QTimer limit, checks;
    limit.setSingleShot(true);
    checks.setInterval(3);
    QObject::connect(&limit, &QTimer::timeout, &loop, &QEventLoop::quit);
    QObject::connect(&checks, &QTimer::timeout, &loop, [&] { if (ready()) loop.quit(); });
    limit.start(timeout);
    checks.start();
    loop.exec();
    return ready();
}

void key(Player &w, int k, Qt::KeyboardModifiers modifiers = Qt::NoModifier) {
    QKeyEvent press(QEvent::KeyPress, k, modifiers);
    QApplication::sendEvent(&w, &press);
    QKeyEvent release(QEvent::KeyRelease, k, modifiers);
    QApplication::sendEvent(&w, &release);
}

void mouse(Player &w, QEvent::Type type, QPointF at, Qt::MouseButton button, Qt::MouseButtons buttons) {
    QMouseEvent event(type, at, w.mapToGlobal(at), button, buttons, Qt::NoModifier);
    QApplication::sendEvent(&w, &event);
}

void click(Player &w, QPointF at = QPointF(192, 85)) {
    mouse(w, QEvent::MouseButtonPress, at, Qt::LeftButton, Qt::LeftButton);
    mouse(w, QEvent::MouseButtonRelease, at, Qt::LeftButton, Qt::NoButton);
}

void move(Player &w, QPointF at, Qt::MouseButtons buttons = Qt::NoButton) {
    mouse(w, QEvent::MouseMove, at, Qt::NoButton, buttons);
}

void wheel(Player &w, QPoint pixel, QPoint angle) {
    QWheelEvent event(QPointF(100, 80), w.mapToGlobal(QPoint(100, 80)), pixel, angle,
                      Qt::NoButton, Qt::NoModifier, Qt::ScrollUpdate, false);
    QApplication::sendEvent(&w, &event);
}

QColor pixel(Player &w, QPointF at) {
    const auto frame = w.grab().toImage();
    return frame.pixelColor((at * frame.devicePixelRatio()).toPoint());
}

void isPixel(Player &w, QPointF at, const QColor &expected, const QString &rule) {
    const auto actual = pixel(w, at);
    check(actual.rgba() == expected.rgba(), rule + QString("，期望 %1，实得 %2").arg(expected.name(), actual.name()));
}

QMenu *context(Player &w) {
    QContextMenuEvent event(QContextMenuEvent::Mouse, QPoint(130, 75), w.mapToGlobal(QPoint(130, 75)));
    QApplication::sendEvent(&w, &event);
    auto popup = qobject_cast<QMenu *>(QApplication::activePopupWidget());
    check(popup, "右键菜单没有打开");
    return popup;
}

QAction *action(QMenu *menu, const QString &title) {
    for (auto item : menu->actions()) if (item->text() == title) return item;
    throw std::runtime_error(QString("菜单缺少 %1").arg(title).toStdString());
}

void select(Player &w, const QString &title) {
    auto popup = context(w);
    auto item = action(popup, title);
    popup->close();
    item->trigger();
    QCoreApplication::processEvents();
}

const QColor paper("#F3EEE2"), pageTwo("#CDDFF0"), pageThree("#DCEACD");
const QList<QColor> accents{QColor("#A31D32"), QColor("#2E6E4C"), QColor("#30429A"),
                            QColor("#88318C"), QColor("#BD7112"), QColor("#167576"),
                            QColor("#D03975"), QColor("#443D31")};

struct Example : PlaySource {
    struct Call { int page, cue; double scale; };
    QList<PlayPage> content;
    mutable QList<Call> calls;
    Example(int count = 3) {
        for (int i = 0; i < count; ++i) content.append({QSizeF(200, 100), {}, {}, {}});
    }
    int pages() const override { return int(content.size()); }
    PlayPage page(int index) const override { return content.at(index); }
    QColor base(int index) const {
        if (index == 0) return paper;
        if (index == 1) return pageTwo;
        if (index == 2) return pageThree;
        return QColor::fromHsv((index * 32) % 360, 60, 231);
    }
    QImage render(int index, int cue, double scale) const override {
        calls.append({index, cue, scale});
        const auto &info = content.at(index);
        QImage layer((info.size * scale).toSize(), QImage::Format_ARGB32_Premultiplied);
        layer.fill(cue < 0 ? base(index) : Qt::transparent);
        if (cue >= 0) {
            QPainter p(&layer);
            p.scale(scale, scale);
            p.fillRect(info.cues.at(cue).box, accents.at(cue % accents.size()));
        }
        return layer;
    }
    int count(int page, int cue = -1) const {
        return int(std::ranges::count_if(calls, [=](const auto &call) { return call.page == page && call.cue == cue; }));
    }
};

PlayCue makeCue(int column, PlayCue::Trigger trigger, double delay = 0, double length = 0,
                const QString &effect = "appear") {
    return {QRectF(8 + column * 23, 12, 16, 15), {}, effect, 0, trigger, delay, length, false, false};
}

QPointF at(int column) { return {16.0 + column * 23, 44}; }
const QPointF background(100, 96);

void show(Player &w, QSize size = {200, 150}) {
    w.resize(size);
    w.show();
    QCoreApplication::processEvents();
}

void progression() {
    auto doc = std::make_shared<Example>();
    auto hit = makeCue(5, PlayCue::Hit);
    hit.hits = {QRectF(135, 48, 18, 18)};
    doc->content[0].cues = {makeCue(0, PlayCue::With), makeCue(1, PlayCue::After, 0.045),
                            makeCue(2, PlayCue::Click, 0, 0.14, "fade"),
                            makeCue(3, PlayCue::With, 0.065), makeCue(4, PlayCue::After, 0.04),
                            hit, makeCue(6, PlayCue::After), makeCue(7, PlayCue::Click)};
    doc->content[1].cues = {makeCue(0, PlayCue::Click)};
    Player w(doc, 0);
    show(w);
    isPixel(w, {100, 8}, Qt::black, "保持页面宽高比，上下为黑边");
    isPixel(w, at(0), accents[0], "页首同时自动出现");
    isPixel(w, at(1), paper, "页首随后等待延迟");
    check(until([&] { return pixel(w, at(1)) == accents[1]; }), "页首随后自动出现");

    key(w, Qt::Key_Space);
    isPixel(w, at(3), paper, "同时项遵守自身延迟");
    check(until([&] { return pixel(w, at(3)) == accents[3]; }), "同时项按前项起点安排");
    isPixel(w, at(4), paper, "随后项等待前项结束和延迟");
    click(w);
    for (const int i : {2, 3, 4}) isPixel(w, at(i), accents[i], "连点完成当前组");
    isPixel(w, at(7), paper, "连点没有触发下一组");

    move(w, at(5));
    check(w.cursor().shape() != Qt::PointingHandCursor, "自定义命中区覆盖默认范围");
    const QPointF target(144, 80);
    move(w, target);
    check(w.cursor().shape() == Qt::PointingHandCursor, "命中区域悬停为手形");
    click(w, target);
    isPixel(w, at(5), accents[5], "点击命中出现");
    isPixel(w, at(6), accents[6], "命中带出随后项");
    key(w, Qt::Key_Return);
    isPixel(w, at(7), accents[7], "下一点击组");
    key(w, Qt::Key_Left);
    isPixel(w, at(7), paper, "后退先收回最后一步");
    key(w, Qt::Key_Up);
    isPixel(w, at(5), paper, "后退按实际顺序收回命中");
    check(w.cursor().shape() == Qt::PointingHandCursor, "收回命中后恢复手形");
    key(w, Qt::Key_PageUp);
    isPixel(w, at(2), paper, "整组撤回");
    isPixel(w, at(4), paper, "整组随后项也撤回");
    isPixel(w, at(1), accents[1], "自动组继续保留");

    key(w, Qt::Key_Right);
    key(w, Qt::Key_Down);
    click(w, at(5));
    isPixel(w, at(7), accents[7], "点在自定义命中区外照常推进");
    isPixel(w, at(5), paper, "未触发的命中不阻止翻页");
    key(w, Qt::Key_PageDown);
    isPixel(w, background, pageTwo, "点击组放完翻页");
    key(w, Qt::Key_Backspace);
    for (int i = 0; i < 8; ++i) isPixel(w, at(i), accents[i], "倒退到上一页显示全部内容");
    key(w, Qt::Key_Left);
    isPixel(w, at(7), paper, "倒退到上一页后仍可收回");
}

void navigation() {
    auto doc = std::make_shared<Example>(12);
    doc->content[0].cues = {makeCue(0, PlayCue::Click), makeCue(1, PlayCue::Click)};
    auto fallbackHit = makeCue(0, PlayCue::Hit);
    doc->content[3].cues = {fallbackHit, makeCue(1, PlayCue::Hit)};
    Player w(doc, 0);
    int finished = -2, exits = 0;
    QObject::connect(&w, &Player::finished, &w, [&](int page) { finished = page; ++exits; });
    show(w);
    const int threshold = playConfig()["player"]["wheelPixels"].toInt();
    for (int i = 0; i < 2; ++i) wheel(w, {0, -threshold / 3}, {});
    isPixel(w, at(0), paper, "触控板小增量尚未达一格");
    wheel(w, {0, -threshold}, {});
    isPixel(w, at(0), accents[0], "触控板小增量累计推进");
    isPixel(w, at(1), paper, "未达到第二格");
    wheel(w, {}, {0, -120});
    isPixel(w, at(1), accents[1], "滚轮一格前进一步");
    wheel(w, {}, {0, 240});
    isPixel(w, at(0), paper, "滚轮两格后退两步");

    key(w, Qt::Key_1); key(w, Qt::Key_2); key(w, Qt::Key_Enter);
    isPixel(w, background, doc->base(11), "多位数字和回车从第一页跳到第十二页");
    key(w, Qt::Key_Home);
    isPixel(w, background, paper, "跳到第一页");
    key(w, Qt::Key_9); key(w, Qt::Key_9); key(w, Qt::Key_Return);
    isPixel(w, background, paper, "越界页码保持原页");
    key(w, Qt::Key_2); key(w, Qt::Key_0); key(w, Qt::Key_Backspace); key(w, Qt::Key_Return);
    isPixel(w, background, pageTwo, "退格修改页码");

    auto popup = context(w);
    auto pages = action(popup, "转到")->menu();
    pages->popup(popup->geometry().topRight());
    auto fourth = action(pages, "第 4 页");
    pages->close();
    popup->close();
    fourth->trigger();
    isPixel(w, background, doc->base(3), "页码列表跳页");
    click(w, at(1));
    click(w, at(0));
    isPixel(w, at(0), accents[0], "空命中列表使用内容范围");
    key(w, Qt::Key_Left);
    isPixel(w, at(0), doc->base(3), "倒序撤回实际最后命中的项目");
    isPixel(w, at(1), accents[1], "保留先命中的项目");

    key(w, Qt::Key_B);
    isPixel(w, background, Qt::black, "黑屏");
    key(w, Qt::Key_Period);
    isPixel(w, background, doc->base(3), "句点恢复黑屏");
    key(w, Qt::Key_Comma);
    isPixel(w, background, Qt::white, "逗号白屏");
    key(w, Qt::Key_W);
    isPixel(w, background, doc->base(3), "恢复白屏");
    key(w, Qt::Key_End);
    isPixel(w, background, doc->base(11), "跳到最后一页");
    key(w, Qt::Key_Space);
    isPixel(w, QPoint(5, 5), Qt::black, "最后一页后为黑色结束画面");
    auto end = w.grab().toImage();
    bool text = false;
    for (int y = end.height() / 3; y < end.height() * 2 / 3 && !text; ++y)
        for (int x = 0; x < end.width(); ++x) if (end.pixelColor(x, y).red() > 150) { text = true; break; }
    check(text, "结束画面有提示");
    key(w, Qt::Key_Left);
    isPixel(w, background, doc->base(11), "结束画面可以返回最后一页");
    key(w, Qt::Key_Right);
    click(w);
    check(exits == 1 && finished == 11 && !w.isVisible(), "结束画面再前进退出并报告最后页");
}

void automaticPlayback() {
    auto doc = std::make_shared<Example>();
    doc->content[0].turn.wait = 0.035;
    doc->content[0].cues = {makeCue(0, PlayCue::Click), makeCue(1, PlayCue::Click),
                            makeCue(2, PlayCue::Hit)};
    doc->content[1].turn = {"fade", 0.12, -1};
    doc->content[1].cues = {makeCue(0, PlayCue::With), makeCue(1, PlayCue::Click)};
    doc->content[0].media.append({QRectF(24, 48, 52, 22), "讲解.mp4"});
    doc->content[1].media.append({QRectF(20, 45, 42, 20), "答案.mp4"});
    Player w(doc, 0);
    QPointer<QWidget> first, second;
    int created = 0;
    w.makeMedia = [&](const PlayMedia &item, QWidget *parent) {
        auto widget = new QWidget(parent);
        ++created;
        if (item.file == "讲解.mp4") first = widget;
        else second = widget;
        return widget;
    };
    show(w);
    check(first && first->isVisible() && first->geometry() == QRect(24, 73, 52, 22), "影音按页面坐标放置");
    key(w, Qt::Key_B);
    check(first && !first->isVisible(), "黑屏隐藏影音");
    check(!until([&] { return pixel(w, at(0)) != Qt::black; }, 65), "黑屏期间保持遮罩");
    key(w, Qt::Key_B);
    check(first->isVisible(), "恢复黑屏显示原影音控件");
    check(!until([&] { return pixel(w, at(0)) != paper; }, 145), "自动点击间隔至少 0.3 秒");
    check(until([&] { return pixel(w, at(0)) == accents[0]; }), "自动推进首个点击");
    isPixel(w, at(1), paper, "自动推进只处理一组");
    check(until([&] { return pixel(w, at(1)) == accents[1]; }), "自动推进第二个点击");
    isPixel(w, at(2), paper, "自动不触发命中组");
    check(until([&] { return first.isNull(); }), "翻页删除旧影音控件");
    check(!second && created == 1, "换页期间没有新影音控件");
    key(w, Qt::Key_Space);
    check(second && second->isVisible() && created == 2, "连点完成换页后显示新影音控件");
    isPixel(w, at(0), accents[0], "换页后自动放页首组");
    isPixel(w, at(1), pageTwo, "连点完成切换未推进点击组");
    w.resize(400, 150);
    check(second->geometry() == QRect(80, 67, 63, 31), "改大小重排影音");
    key(w, Qt::Key_Escape);
    check(second.isNull(), "退出删除影音控件");

    Player placeholder(doc, 0);
    show(placeholder);
    isPixel(placeholder, {26, 75}, QColor(playConfig()["player"]["media"].toString()), "缺少影音工厂时绘制灰色占位");
}

void caching() {
    auto doc = std::make_shared<Example>(20);
    doc->content[1].cues = {makeCue(0, PlayCue::Click)};
    Player w(doc, 0);
    show(w);
    check(until([&] { return doc->count(1, 0) == 1; }), "空闲时预取下一页和图层");
    check(doc->count(2) == 0, "预取止于相邻页");
    key(w, Qt::Key_Right);
    isPixel(w, background, pageTwo, "翻页复用预取");
    check(doc->count(1) == 1, "切换没有重渲染已经预取的底图");
    key(w, Qt::Key_Right);
    isPixel(w, at(0), accents[0], "复用已渲染的动画层");
    key(w, Qt::Key_Right);
    check(until([&] { return doc->count(3) == 1; }), "页面移动后准备再下一页");
    key(w, Qt::Key_Home);
    isPixel(w, background, paper, "跳回已淘汰页");
    check(doc->count(0) == 2, "远离后淘汰页面底图");
    w.resize(300, 200);
    isPixel(w, {150, 12}, Qt::black, "改大小后按比例重排页面");
    check(doc->count(0) == 3, "改大小后重取底图");
    const auto it = std::find_if(doc->calls.crbegin(), doc->calls.crend(), [](const auto &call) { return call.page == 0; });
    check(it != doc->calls.crend() && std::abs(it->scale - 1.5 * w.devicePixelRatioF()) < 0.001, "像素比例包含设备像素比");
}

void drawing() {
    auto doc = std::make_shared<Example>();
    Player w(doc, 0);
    show(w, {300, 200});
    select(w, "画笔");
    const QPointF a(70, 66), b(120, 78), c(170, 66);
    mouse(w, QEvent::MouseButtonPress, a, Qt::LeftButton, Qt::LeftButton);
    move(w, b, Qt::LeftButton);
    mouse(w, QEvent::MouseButtonRelease, c, Qt::LeftButton, Qt::NoButton);
    check(pixel(w, {120, 75}) != paper, "画笔绘制二次曲线");
    isPixel(w, {120, 78}, paper, "平滑路线经过控制点附近");
    isPixel(w, {180, 90}, paper, "画笔未推进");
    key(w, Qt::Key_Right);
    isPixel(w, {120, 75}, pageTwo, "键盘翻页且不带入其他页笔迹");
    key(w, Qt::Key_Left);
    check(pixel(w, {120, 75}) != paper, "返回后保留原页笔迹");
    w.resize(400, 200);
    check(pixel(w, {160, 67}) != paper, "改大小时笔迹随页面缩放");

    select(w, "橡皮");
    click(w, {160, 67});
    isPixel(w, {94, 55}, paper, "橡皮碰到中段时移除整笔");
    key(w, Qt::Key_Z, Qt::ControlModifier);
    check(pixel(w, {94, 55}) != paper, "撤销橡皮恢复整笔");
    select(w, "清除笔迹");
    isPixel(w, {94, 55}, paper, "清除本页");
    key(w, Qt::Key_Z, Qt::MetaModifier);
    check(pixel(w, {94, 55}) != paper, "撤销清除");
    key(w, Qt::Key_Z, Qt::ControlModifier);
    isPixel(w, {94, 55}, paper, "撤销新画的一笔");

    select(w, "荧光笔");
    mouse(w, QEvent::MouseButtonPress, {90, 83}, Qt::LeftButton, Qt::LeftButton);
    move(w, {120, 83}, Qt::LeftButton);
    mouse(w, QEvent::MouseButtonRelease, {175, 83}, Qt::LeftButton, Qt::NoButton);
    const auto highlight = pixel(w, {120, 83});
    check(highlight.red() <= paper.red() && highlight.blue() > 10 && highlight.blue() < paper.blue(), "荧光笔为半透明相乘");
    select(w, "激光笔");
    move(w, {210, 80});
    isPixel(w, {210, 80}, QColor(playConfig()["ink"]["laserColor"].toString()), "激光点跟随鼠标");
    move(w, {240, 80});
    isPixel(w, {210, 80}, paper, "激光笔不留痕迹");
    key(w, Qt::Key_Escape);
    check(w.isVisible(), "画笔模式第一次退出切回普通鼠标");
    move(w, {20, 178});
    check(until([&] { return w.cursor().shape() == Qt::PointingHandCursor; }), "左下工具条淡入可交互");
    click(w, {92, 172});
    move(w, {200, 95});
    check(w.cursor().shape() == Qt::CrossCursor, "工具条可以选择画笔");
    const int idle = playConfig()["player"]["idleMs"].toInt();
    check(until([&] { return pixel(w, {20, 165}) == paper; }, idle + 450), "工具条闲置后淡出");
    check(w.cursor().shape() == Qt::CrossCursor, "画笔模式不会隐藏光标");
    key(w, Qt::Key_Escape);
    move(w, {200, 90});
    check(until([&] { return w.cursor().shape() == Qt::BlankCursor; }, idle + 300), "普通鼠标闲置后隐藏");
    move(w, {208, 90});
    check(w.cursor().shape() == Qt::ArrowCursor, "移动恢复光标");
    key(w, Qt::Key_Escape);
    check(!w.isVisible(), "普通鼠标模式退出播放");
}

QImage solid(QSize size, const QColor &color, double dpr = 1) {
    QImage result((QSizeF(size) * dpr).toSize(), QImage::Format_ARGB32_Premultiplied);
    result.setDevicePixelRatio(dpr);
    result.fill(color);
    return result;
}

struct EffectInputs {
    QRectF stage, box;
    QImage from, to, layer;
};

EffectInputs inputs(QSize size, double dpr = 1) {
    const QRectF stage{QPointF(), QSizeF(size)};
    const QRectF box(stage.width() * 0.22, stage.height() * 0.22, stage.width() * 0.56, stage.height() * 0.56);
    EffectInputs data{stage, box, solid(size, QColor("#263856"), dpr),
                      solid(size, QColor("#21DB97"), dpr), solid(size, Qt::transparent, dpr)};
    QPainter p(&data.layer);
    p.fillRect(box, QColor("#F4B75D"));
    p.end();
    return data;
}

void paintEffect(QImage &canvas, const EffectInputs &data, bool turn, const QString &id, int option, double t) {
    QPainter p(&canvas);
    if (turn) drawTurn(p, data.from, data.to, id, t);
    else drawCue(p, data.layer, data.stage, data.box, data.stage, id, option, t);
}

void inspectMotion(bool turn) {
    const QSize size(120, 80);
    auto data = inputs(size);
    data.from.fill(QColor("#260056"));
    const auto empty = solid(size, Qt::transparent);
    const QJsonArray entries = playConfig()[turn ? "turns" : "effects"].toArray();
    for (const QJsonValue entry : entries) {
        const auto id = entry["id"].toString();
        const int options = std::max(1, int(entry["options"].toArray().size()));
        for (int option = 0; option < options; ++option) {
            const QString label = QString("%1（%2，方向 %3）").arg(entry["title"].toString(), id).arg(option);
            auto canvas = empty.copy();
            paintEffect(canvas, data, turn, id, option, 0);
            check(canvas == (turn ? data.from : id == "appear" ? data.layer : empty), label + " 起点逐像素一致");
            canvas.fill(Qt::transparent);
            paintEffect(canvas, data, turn, id, option, 1);
            check(canvas == (turn ? data.to : data.layer), label + " 终点逐像素一致");

            QImage previous = empty.copy();
            qint64 lastTotal = 0;
            const bool moves = turn ? id == "news" : QStringList{"fly", "peek", "fadeSpin", "fadeZoom", "rise"}.contains(id);
            for (double t : {0.001, 0.1, 0.2, 0.35, 0.4, 0.55, 0.7, 0.85, 0.999, 1.0}) {
                canvas.fill(Qt::transparent);
                paintEffect(canvas, data, turn, id, option, t);
                qint64 sum = 0;
                const bool monotone = id != "flash" && id != "random";
                for (int y = 0; y < size.height(); ++y) {
                    const auto row = reinterpret_cast<const QRgb *>(canvas.constScanLine(y));
                    const auto last = reinterpret_cast<const QRgb *>(previous.constScanLine(y));
                    for (int x = 0; x < size.width(); ++x) {
                        const int current = turn ? qGreen(row[x]) : qAlpha(row[x]);
                        sum += current;
                        if (monotone && !moves && current + 1 < (turn ? qGreen(last[x]) : qAlpha(last[x])))
                            check(false, label + QString(" 在进度 %1 处露出像素减少，坐标 %2,%3").arg(t).arg(x).arg(y));
                    }
                }
                if (monotone && moves)
                    check(sum + 0.01 * size.width() * size.height() * 255 >= lastTotal,
                          label + QString(" 在进度 %1 处可见总量减少").arg(t));
                lastTotal = sum;
                previous = canvas.copy();
            }
            if (id == "flash") {
                for (double t : {0.2, 0.5, 0.8}) {
                    canvas.fill(Qt::transparent);
                    paintEffect(canvas, data, false, id, option, t);
                    check(canvas == (t == 0.5 ? empty : data.layer), "闪烁一次依次出现、消失、再出现");
                }
            }
            auto reference = empty.copy();
            paintEffect(reference, data, turn, id, option, 0.4);
            canvas.fill(Qt::transparent);
            paintEffect(canvas, data, turn, id, option, 0.4);
            check(canvas == reference, label + " 相同进度可重复绘制");
        }
    }
    check(eased(0, true, true) == 0 && eased(1, true, true) == 1
          && eased(0.3, true, false) < 0.3 && eased(0.3, false, true) > 0.3
          && eased(0.3, false, false) == 0.3, "缓入、缓出和线性进度");
}

QStringList measure(bool turn) {
    const QSize size(1920, 1080);
    auto data = inputs(size, 2);
    auto canvas = solid(size, Qt::black, 2);
    if (turn) {
        data.from = std::move(data.from).convertToFormat(QImage::Format_RGB32);
        data.to = std::move(data.to).convertToFormat(QImage::Format_RGB32);
        canvas = std::move(canvas).convertToFormat(QImage::Format_RGB32);
    }
    QStringList slow;
    for (const QJsonValue entry : playConfig()[turn ? "turns" : "effects"].toArray()) {
        const auto id = entry["id"].toString();
        const int options = std::max(1, int(entry["options"].toArray().size()));
        double worst = 0;
        for (int option = 0; option < options; ++option) {
            for (double t : {0.23, 0.47, 0.71}) {
                canvas.fill(Qt::black);
                QElapsedTimer timer;
                timer.start();
                paintEffect(canvas, data, turn, id, option, t);
                worst = std::max(worst, timer.nsecsElapsed() / 1e6);
            }
        }
        const auto title = QString("%1 %2（%3）%4 毫秒").arg(turn ? "换页" : "入场", entry["title"].toString(), id).arg(worst, 0, 'f', 2);
        qInfo().noquote() << title;
        if (worst > 33) slow.append(title);
    }
    return slow;
}

void previews(bool turn, const QString &directory) {
    const QJsonArray entries = playConfig()[turn ? "turns" : "effects"].toArray();
    constexpr int columns = 5, width = 200, height = 112, caption = 27, gap = 10;
    const int rows = (int(entries.size()) + columns - 1) / columns;
    QImage sheet(QSize(columns * (width + gap) + gap, rows * (height + caption + gap) + gap), QImage::Format_RGB32);
    sheet.fill(QColor("#202535"));
    QPainter out(&sheet);
    auto font = out.font();
    font.setPixelSize(13);
    out.setFont(font);
    for (int i = 0; i < entries.size(); ++i) {
        auto data = inputs({width, height});
        {
            QPainter first(&data.from), second(&data.to), cue(&data.layer);
            first.setPen(QPen(QColor("#8095C3"), 2));
            for (int j = 16; j < height; j += 16) first.drawLine(12, j, width - 12, j);
            second.setPen(QPen(QColor("#10473E"), 2));
            for (int j = 20; j < width; j += 20) second.drawLine(j, 8, j, height - 8);
            cue.setPen(QPen(QColor("#854D19"), 2));
            for (int j = 1; j < 5; ++j) {
                const double y = data.box.top() + j * data.box.height() / 5;
                cue.drawLine(QPointF(data.box.left() + 8, y), QPointF(data.box.right() - 8, y));
            }
        }
        auto card = turn ? solid({width, height}, Qt::black) : data.from.copy();
        const QJsonValue entry = entries.at(i);
        paintEffect(card, data, turn, entry["id"].toString(), 0, 0.4);
        const QPoint top(gap + (i % columns) * (width + gap), gap + (i / columns) * (height + caption + gap));
        out.drawImage(top, card);
        out.setPen(QColor("#F1F4FF"));
        out.drawText(QRect(top + QPoint(0, height), QSize(width, caption)), Qt::AlignCenter, entry["title"].toString());
    }
    out.end();
    check(sheet.save(QDir(directory).filePath(turn ? "turns.png" : "effects.png")), "保存效果预览图");
}
}

int main(int argc, char **argv) {
    QApplication app(argc, argv);
    app.setQuitOnLastWindowClosed(false);
    // Windows 版没有控制台，-o 文件 把结果写到文件里
    static QFile log;
    if (argc > 2 && QByteArray(argv[1]) == "-o") {
        log.setFileName(QString::fromLocal8Bit(argv[2]));
        if (log.open(QFile::WriteOnly)) qInstallMessageHandler([](QtMsgType, const QMessageLogContext &, const QString &text) { log.write(text.toUtf8() + '\n'); log.flush(); });
    }
    QElapsedTimer timer;
    timer.start();
    int failures = 0;
    const auto run = [&](const QString &name, const std::function<void()> &test) {
        try {
            test();
            qInfo().noquote() << "通过" << name;
        } catch (const std::exception &failure) {
            ++failures;
            qCritical().noquote() << "失败" << name << QString::fromUtf8(failure.what());
        }
    };
    run("放映推进、撤回和命中", progression);
    run("跳页、滚轮、遮罩和结束", navigation);
    run("自动推进、换页和影音", automaticPlayback);
    run("相邻缓存、缩放和设备像素比", caching);
    run("笔迹、工具条和光标", drawing);
    run("入场效果像素与进度", [] { inspectMotion(false); });
    run("换页效果像素与进度", [] { inspectMotion(true); });
    run("两倍像素效果耗时", [] {
        const auto cue = measure(false);
        const auto turn = measure(true);
        check(cue.isEmpty() && turn.isEmpty(), QString("单帧超过 33 毫秒\n%1").arg((cue + turn).join('\n')));
    });
    run("效果预览拼图", [] {
        const auto directory = QFileInfo(QCoreApplication::applicationFilePath()).absolutePath();
        previews(false, directory);
        previews(true, directory);
    });
    qInfo().noquote() << QString("总耗时 %1 毫秒，%2 组失败").arg(timer.elapsed()).arg(failures);
    return failures != 0 || timer.elapsed() >= 20000;
}
