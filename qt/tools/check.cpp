// 检查和比对用的命令行，不弹窗口，不抢焦点。
//   edu-check fonts 记录.json            和 Mac 上 CoreText 量的字宽比
//   edu-check export 工程根 输出目录 第几份 共几份   按 对齐/清单.json 导出 PDF、写回 .wsd
//   edu-check pdf 输入 输出.pdf
//   edu-check shot 输入 输出.png [命令…]   把窗口画成图片；命令用逗号隔开，里面本来有的逗号写成“\,”，“=文字”表示打字，“+文字”一个字一个字地打，“~文字”表示正在组字，“#名字”换功能区的页，“^x y x2 y2”在打开着的画布上拖，“%数字”换右侧栏的页，“名字:值”是带值的设置，值写成“@/路径”时取文件里的字，“@double x y”在窗口的这一点双击，“@light”“@dark”选深浅色
//   edu-check play 输入 输出.png [步骤,…]   不全屏地放一遍，画成 1280×800 的图片：next 前进并放完，back 后退，wait 毫秒，hit 第几处，key 字母，pen x y x2 y2，move x y
//   edu-check start 输入               从进程启动到窗口画完第一遍用多久；配合 /usr/bin/time -l 看内存
//   edu-check bank 题库文件夹 输出文件夹   把每道题画出来，每十道一张；再当作改题打开、什么都不改地取回来，看和原来一不一样
//   edu-check demo 文件夹              用 bank/tests/示例题库.json 造一个题库
//   edu-check bankshot 题库 输出.png [步骤…]   把题库窗口画成图片：page 0–4 换页（题库、资料、入库、组卷、设置），mode 0–1 换看法，go 种类 编号，select 第几道，search 字，answers，act 动作，tab 0–1，hit 第几条，output 第几种搭配，edit 或 variant 打开改题窗口，export 文件 出一份，collect 文件 收进来，paper 卷名 组这份；资料页：folder 路径，file 第几个，look 字，bring 文件 打开加文件的窗口；入库页：intake 卷子 结果文件夹（edu-check read 存的），recognize 卷子 结果.json（真的联网认，密钥从 EDU_AI_KEY 拿），help solve 或 redraw 存问答的文件夹（真的联网写解析、重绘），leaf 第几页，draft 第几道，do 动作
//   edu-check read 卷子 输出文件夹 从第几页 到第几页 [low|high|max] [once 只认一遍]   真的发给 DeepSeek 识别，每页存一份草稿和裁出的配图；密钥从环境变量 EDU_AI_KEY 拿，不落盘
//   edu-check sort 题目.json [known|new] [空]   真的发给 DeepSeek 归章节，和题目里写的 want 比；[空] 是题库里一个章节也没有，再后面是学科。密钥同上
//   edu-check aisheet 图.png  AI 服务窗口的样子
//   edu-check script 脚本 输出.json [输出.png]     构造脚本变成题库里的图形，出错时写的是原因
//   edu-check sketchlink                和 GeoSketch 互相粘贴、互相打开。Windows 上会真的写剪贴板和当前用户的注册表，只在 Wine 的临时环境里跑
//   edu-check speed 输入               量打字、换页、画一页的时间
#include "Bank.h"
#include "BankTree.h"
#include "Demo.h"
#include "BankWindow.h"
#include "DocIntake.h"
#include "AiSheet.h"
#include "DraftHelper.h"
#include "FilesPage.h"
#include "QuestionList.h"
#include "QuestionSheet.h"
#include "ReadingPage.h"
#include "ReadingQueue.h"
#include "BankSide.h"
#include "TopicSorter.h"
#include "ScanView.h"
#include <QAbstractButton>
#include "Drawing.h"
#include "Fonts.h"
#include "MainWindow.h"
#include "PaperPane.h"
#include "PageView.h"
#include "MediaBar.h"
#include "Platform.h"
#include "Player.h"
#include "Playing.h"
#include "Pdf.h"
#include "Reading.h"
#include "PdfPages.h"
#include "Ribbon.h"
#include <QCryptographicHash>
#include <QEventLoop>
#include "SheetWindow.h"
#include "Side.h"
#include <QRegularExpression>
#include <QApplication>
#include <QClipboard>
#include <QMimeData>
#include <QSettings>
#include <QTemporaryDir>
#include <QThread>
#ifndef Q_OS_WIN
#include <QUtiMimeConverter>
#endif
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFontDatabase>
#include <QInputMethodEvent>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <QStyleHints>
#include <QTextStream>
#ifndef Q_OS_WIN
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>
#endif

static QTextStream out(stdout);
static QByteArray read(const QString &path) { QFile f(path); return f.open(QFile::ReadOnly) ? f.readAll() : QByteArray(); }

static int bank(const QString &folder, const QString &to) {
    try {
        const Bank bank(folder);
        auto ids = bank.list();
        std::reverse(ids.begin(), ids.end());
        QDir().mkpath(to);
        int bad = 0;
        QImage page;
        QPainter p;
        double y = 0;
        auto flush = [&](int n) { if (p.isActive()) { p.end(); page.copy(0, 0, page.width(), int(y * 2)).save(QString("%1/题目-%2.png").arg(to).arg(n)); } };
        for (qsizetype n = 0; n < ids.size(); ++n) {
            const auto q = bank.question(ids[n]);
            if (n % 10 == 0) { flush(int(n / 10)); page = QImage(1040, 8000, QImage::Format_ARGB32_Premultiplied); page.fill(Qt::white); p.begin(&page); p.setRenderHint(QPainter::Antialiasing); p.scale(2, 2); y = 4; }
            QSizeF size;
            const auto drawing = Core::question(QJsonDocument(bank.sheet(q, {{"number", int(n + 1)}, {"width", 180}, {"answers", QJsonObject{{"place", "each"}}}})).toJson(), &size);
            p.save();
            p.translate(4, y);
            if (drawing) play(drawing, p);
            p.restore();
            y += size.height() + 6;
            // 改题打开，原样取回
            QString error;
            const auto core = Core::paper(QJsonDocument(bank.sheet(q, {{"width", 180}, {"isEditing", true}})).toJson(), &error);
            if (!core) { out << ids[n] << " 打不开：" << error << "\n"; ++bad; continue; }
            const auto got = QJsonDocument::fromJson(core->query("question")).object();
            for (const QJsonValue c : got["changes"].toArray()) {
                QJsonValue old = q["body"];
                for (const QJsonValue key : c["path"].toArray()) old = old.isArray() ? old.toArray().at(key.toString().toInt()) : old[key.toString()];
                QString was = old.toString(), now = c["text"].toString();
                if (c["options"].isArray()) { QStringList a, b; for (const QJsonValue o : old.toArray()) a << o["text"].toString(); for (const QJsonValue o : c["options"].toArray()) b << o.toString().remove(QRegularExpression("!\\[\\]\\([^)]*\\)")); was = a.join(" | "); now = b.join(" | "); }
                if (old.isBool()) was = old.toBool() ? "对" : "错";
                if (c["path"].toArray().last() == "answer" && !old.isString()) continue;
                // 只比公式和文字，不比空格和同一个意思的不同写法
                auto plain = [](QString t) { return t.remove(QRegularExpression("[\\s{}]|\\\\,|\\\\ ")).replace("dfrac", "frac").replace("vv", "vec").replace("$$", ""); };
                if (plain(was) != plain(now)) { out << ids[n] << " " << QJsonDocument(c["path"].toArray()).toJson(QJsonDocument::Compact) << "\n  原 " << was.left(400) << "\n  今 " << now.left(400) << "\n"; ++bad; }
            }
        }
        flush(int((ids.size() + 9) / 10));
        out << ids.size() << " 道，" << bad << " 处不一样\n";
        return 0;
    } catch (const BankError &e) { out << e.text << "\n"; return 1; }
}

static int demo(const QString &folder) {
    try { out << demoBank(folder).size() << " 道题\n"; return 0; } catch (const BankError &e) { out << e.text << "\n"; return 1; }
}
static void settle(int time) { QElapsedTimer wait; wait.start(); while (wait.elapsed() < time) { QApplication::processEvents(QEventLoop::AllEvents, 20); QThread::msleep(2); } }
static int bankShot(const QString &folder, const QString &to, const QStringList &steps) {
    if (steps.contains("@dark")) QGuiApplication::styleHints()->setColorScheme(Qt::ColorScheme::Dark); else QGuiApplication::styleHints()->setColorScheme(Qt::ColorScheme::Light);
    QTemporaryDir own;
    BankWindow::aiFile = own.filePath("AI.json");
    BankWindow w(folder);
    w.move(100, 100); // 躲开屏幕顶上的刘海，不然上面会空一条
    w.setAttribute(Qt::WA_DontShowOnScreen);
    w.show();
    settle(50);
    QPixmap over;
    w.sheetHook = [&](QDialog &s) { s.setAttribute(Qt::WA_DontShowOnScreen); s.show(); settle(200); over = s.grab(); };
    w.materials()->sheetHook = w.sheetHook;
    w.reading()->sheetHook = w.sheetHook;
    for (const auto &step : steps) {
        const auto a = step.section(' ', 0, 0), b = step.section(' ', 1);
        if (a == "page") w.turn(BankWindow::Page(b.toInt()));
        if (a == "mode") for (auto x : w.findChildren<QAbstractButton *>()) if (x->text() == (b == "1" ? "按试卷" : "按知识点")) x->click();
        if (a == "go") w.directory()->go(b.section(' ', 0, 0), b.section(' ', 1).toLongLong());
        if (a == "topic") for (const QJsonValue t : w.data()->topics()) if (t["name"] == b) w.directory()->go("topic", t["id"].toInteger());
        if (a == "select") { Bank::Ids ids; for (const auto &n : b.split(' ')) ids << w.questions()->questions().value(n.toInt()); w.questions()->select(ids); }
        if (a == "search") w.search(b);
        if (a == "press") for (auto x : w.findChildren<QAbstractButton *>()) if (x->text() == b && x->isVisible()) { x->click(); break; }
        if (a == "act") w.act(b);
        if (a == "collect") { QString error; if (auto c = Core::open(read(b), &error)) w.collect(QJsonDocument::fromJson(c->query("questions")).object(), QFileInfo(b).completeBaseName()); else out << error << "\n"; }
        if (a == "folder") w.materials()->directory()->go("folder", b);
        if (a == "file") { Files::Ids ids; const auto all = w.materials()->shown(); for (const auto &n : b.split(' ')) ids << all[n.toInt()]["id"].toInteger(); w.materials()->select(ids); settle(1500); }
        if (a == "look") { while (w.materials()->readNext()) settle(20); w.materials()->search(b); }
        if (a == "bring") w.materials()->add({b}, w.materials()->directory()->path());
        if (a == "intake") {
            // 用存下来的结果，不联网
            const QDir from(b.section(' ', 1));
            const auto page = w.reading();
            page->add({b.section(' ', 0, 0)});
            const auto id = page->job();
            // 文档在本机当场认
            if (DocIntake::handles(b.section(' ', 0, 0))) { for (int k = 0; k < 200 && page->data()->job(id)["waiting"].toInt(); ++k) { QCoreApplication::processEvents(); QThread::msleep(2); } continue; }
            page->reading()->stopAll();
            for (const QJsonValue p : page->data()->pages(id)) {
                const int n = p["page"].toInt();
                QFile f(from.filePath(QString("%1.json").arg(n)));
                if (!f.open(QFile::ReadOnly)) { page->data()->store({id, n}, {}); continue; }
                auto text = QString::fromUtf8(f.readAll());
                static const QRegularExpression name("[0-9a-f]{10}\\.png");
                QMap<QString, QString> keys;
                for (auto i = name.globalMatch(text); i.hasNext();) { const auto k = i.next().captured(); if (!keys.contains(k)) keys[k] = w.data()->addPicture(read(from.filePath(k)))["key"].toString(); }
                for (auto i = keys.begin(); i != keys.end(); ++i) text.replace(i.key(), i.value());
                page->data()->store({id, n}, QJsonDocument::fromJson(text.toUtf8()).array());
            }
            page->showPage(1);
            settle(1500);
        }
        if (a == "help") {
            // help solve|redraw [存问答的文件夹]：真的联网，给现在这份卷子的题写解析或重绘配图
            const auto kind = b.section(' ', 0, 0);
            const QDir to(b.section(' ', 1));
            int n = 0;
            if (b.contains(' ')) DraftHelper::watch = [to, n](const QString &prompt, const QList<QImage> &images, const QString &answer) mutable {
                to.mkpath(".");
                const auto name = QString("%1").arg(++n, 3, 10, QChar('0'));
                QFile f(to.filePath(name + ".txt"));
                if (f.open(QFile::WriteOnly)) f.write((prompt + "\n\n======\n\n" + answer).toUtf8());
                for (int i = 0; i < images.size(); ++i) images[i].save(to.filePath(name + "-" + QString::number(i + 1) + ".png"));
            };
            const auto page = w.reading();
            const auto helper = page->helping();
            helper->setLimit(8);
            helper->setSettings({"deepseek", "https://api.deepseek.com", "deepseek-flash", "low", qEnvironmentVariable("EDU_AI_KEY")});
            Bank::Ids ids;
            for (const QJsonValue d : page->data()->drafts(page->job())) if (d["status"] == "waiting" && (kind == "solve" || !d["layout"]["figures"].toArray().isEmpty())) ids << d["id"].toInteger();
            page->data()->want(ids, kind);
            helper->wake();
            QElapsedTimer clock;
            clock.start();
            auto left = [&] { int k = 0; for (const QJsonValue d : page->data()->drafts(page->job())) { const auto s = d["help"][kind]["status"].toString(); k += s == "waiting" || s == "working"; } return k; };
            while (left() && helper->problem().isEmpty()) settle(200);
            out << kind << "：" << ids.size() << " 道，用了 " << clock.elapsed() / 1000 << " 秒，" << helper->input() << "/" << helper->output() << " 字 " << helper->problem() << "\n";
            DraftHelper::watch = nullptr;
            settle(300);
        }
        if (a == "recognize") {
            // 真的联网认完一整份，密钥从 EDU_AI_KEY 拿，草稿另存一份到 b
            w.reading()->reading()->setSettings({"deepseek", "https://api.deepseek.com", "deepseek-flash", "low", qEnvironmentVariable("EDU_AI_KEY")});
            w.reading()->add({b.section(' ', 0, 0)});
            QElapsedTimer clock;
            clock.start();
            const auto id = w.reading()->job();
            while (w.reading()->data()->job(id)["waiting"].toInt() && w.reading()->reading()->problem().isEmpty()) settle(200);
            const auto job = w.reading()->data()->job(id);
            out << "用了 " << clock.elapsed() / 1000 << " 秒，" << w.reading()->reading()->input() << "/" << w.reading()->reading()->output() << " 字，" << job["drafts"].toInt() << " 道，没认成 " << job["failed"].toInt() << " 页 " << w.reading()->reading()->problem() << "\n";
            QFile f(b.section(' ', 1));
            if (f.open(QFile::WriteOnly)) f.write(QJsonDocument(w.reading()->data()->drafts(id)).toJson());
            settle(500);
        }
        if (a == "leaf") { w.reading()->showPage(b.toInt()); settle(1500); }
        if (a == "draft") { QList<qint64> ids; for (const QJsonValue d : w.reading()->data()->drafts(w.reading()->job())) if (d["page"].toInt() == w.reading()->page()) ids << d["id"].toInteger(); w.reading()->select(ids.value(b.toInt())); }
        if (a == "do") w.reading()->act(b);
        settle(120);
    }
    settle(200);
    auto image = w.grab();
    if (!over.isNull()) { QPainter p(&image); p.fillRect(QRect({}, w.size()), QColor(0, 0, 0, 70)); p.drawPixmap(QPoint((w.width() - over.width() / over.devicePixelRatio()) / 2, (w.height() - over.height() / over.devicePixelRatio()) / 2), over); }
    if (!w.message().isEmpty()) out << "提示：" << w.message() << "\n";
    return !image.save(to);
}

static int fonts(const QString &path) {
    const auto all = QJsonDocument::fromJson(read(path)).object();
    int bad = 0;
    const auto faces = all["faces"].toObject();
    for (auto it = faces.begin(); it != faces.end(); ++it) {
        const auto k = it.key().split('|');
        const auto &f = Fonts::shared().face({k[0], k[1] == "1", k[2] == "1"});
        const auto want = it->toArray();
        if (f.family != want[0].toString() || f.isBold != (want[1] == "1") || f.isItalic != (want[2] == "1"))
            out << "字体不同 " << it.key() << " 要 " << want[0].toString() << want[1].toString() << want[2].toString() << " 得 " << f.family << f.isBold << f.isItalic << "\n", ++bad;
        out << it.key() << " → " << f.font.styleName() << " / " << want[4].toString() << "\n";
    }
    QHash<QString, QPair<int, double>> gaps;
    int n = 0;
    for (const auto &v : all["lines"].toArray()) {
        const auto a = v.toArray();
        const FontKey key{a[1].toString(), a[2].toBool(), a[3].toBool()};
        const double size = a[4].toDouble(), slant = a[5].toDouble(), squeeze = a[6].toDouble();
        const auto &line = Fonts::shared().shape(key, a[0].toString());
        const double w = line.width * size / Fonts::unit * squeeze, gap = std::abs(w - a[7].toDouble());
        const auto r = fontTransform(size, slant, squeeze).map(Fonts::shared().outline(line)).boundingRect();
        double ink = 0;
        if (a[10].toDouble() > 0) ink = std::max({std::abs(r.x() - a[8].toDouble()), std::abs(r.y() - a[9].toDouble()), std::abs(r.width() - a[10].toDouble()), std::abs(r.height() - a[11].toDouble())});
        ++n;
        if (gap > 0.01 || ink > 0.05) {
            auto &g = gaps[a[1].toString() + " " + a[12].toString()];
            if (g.first++ < 4) out << "差 " << gap << " 墨迹 " << ink << " " << a[1].toString() << " " << a[12].toString() << " " << size << " 「" << a[0].toString() << "」 " << a[7].toDouble() << " → " << w << "\n";
            g.second = std::max(g.second, gap);
        }
    }
    for (auto it = gaps.begin(); it != gaps.end(); ++it) out << it.key() << "：" << it->first << " 行不同，最多差 " << it->second << "\n", bad += it->first;
    out << "核对 " << faces.size() << " 种字体、" << n << " 行，不同 " << bad << "\n";
    return bad > 0;
}

static int exportAll(const QString &root, const QString &folder, int part, int parts) {
    const auto list = QJsonDocument::fromJson(read(root + "/对齐/清单.json")).array();
    for (int i = part; i < list.size(); i += parts) {
        const auto item = list[i].toObject();
        const auto name = item["名"].toString(), file = folder + "/" + QString(name).replace("/", "__");
        QString error;
        const auto input = read(root + "/" + item["输入"].toString());
        auto core = Core::open(input, &error);
        if (!core) { out << name << "\t打不开 " << error << "\n"; continue; }
        QFile pdf(file + ".pdf");
        if (!pdf.open(QFile::WriteOnly) || pdf.write(makePdf(*core, name)) <= 0) { out << name << "\t写不出 PDF\n"; continue; }
        const auto back = core->save(EDU_WSD, &error);
        if (back.isEmpty()) { out << name << "\t" << core->outputPages() << " 页\t不能写回\n"; continue; }
        QFile copy(file + ".wsd");
        if (copy.open(QFile::WriteOnly)) copy.write(back);
        out << name << "\t" << core->outputPages() << " 页\t" << (back == input ? "写回相同" : "写回不同") << "\n";
    }
    return 0;
}

/// 在打开着的画布上拖一下，数是图里的磅：起点、终点。只给起点时是点一下
static void dragOnBoard(PageView *view, const QStringList &numbers) {
    QVector<double> n;
    for (const auto &s : numbers) n << s.toDouble();
    const auto f = view->board()["frame"].toArray();
    if (f.size() != 5 || n.size() < 2) return;
    auto at = [&](int i) { return view->pageRect(f[0].toInt()).topLeft() + QPointF(f[1].toDouble() + n[i], f[2].toDouble() + n[i + 1]) * view->zoom(); };
    const auto from = at(0), to = n.size() >= 4 ? at(2) : from;
    auto send = [&](QEvent::Type type, QPointF p, Qt::MouseButton button) {
        QMouseEvent e(type, p, view->viewport()->mapToGlobal(p), button, type == QEvent::MouseButtonRelease ? Qt::NoButton : Qt::LeftButton, Qt::NoModifier);
        QApplication::sendEvent(view->viewport(), &e);
    };
    send(QEvent::MouseButtonPress, from, Qt::LeftButton);
    if (to != from) { send(QEvent::MouseMove, (from + to) / 2, Qt::NoButton); send(QEvent::MouseMove, to, Qt::NoButton); }
    // 第五个数是 1 时不松手，看拖着的样子
    if (n.value(4) != 1) send(QEvent::MouseButtonRelease, to, Qt::LeftButton);
}

static int playShot(const QString &input, const QString &output, const QStringList &steps) {
    QString error;
    std::shared_ptr<Core> core = Core::open(read(input), &error);
    if (!core) { out << error << "\n"; return 1; }
    auto source = std::make_shared<DocumentSource>(core, QFileInfo(input).path());
    Player player(source, 0);
    player.setAttribute(Qt::WA_DontShowOnScreen);
    player.makeMedia = mediaWidget;
    player.resize(1280, 800);
    player.show();
    const auto rest = [](int ms) { QElapsedTimer t; t.start(); do QApplication::processEvents(QEventLoop::AllEvents, 10); while (t.elapsed() < ms); };
    const auto mouse = [&](QEvent::Type type, QPointF at, Qt::MouseButton button) {
        QMouseEvent e(type, at, player.mapToGlobal(at), button, type == QEvent::MouseButtonRelease ? Qt::NoButton : button, {});
        QApplication::sendEvent(&player, &e);
    };
    const auto key = [&](int code) { QKeyEvent e(QEvent::KeyPress, code, {}); QApplication::sendEvent(&player, &e); };
    for (const auto &step : steps) {
        const auto part = step.split(' ');
        const auto n = [&](int i) { return part.value(i).toDouble(); };
        if (part[0] == "next") { key(Qt::Key_Space); rest(1500); }
        else if (part[0] == "back") { key(Qt::Key_Left); rest(1500); }
        else if (part[0] == "wait") rest(int(n(1)));
        else if (part[0] == "key") key(part.value(1).toUpper().at(0).unicode());
        else if (part[0] == "pen" || part[0] == "mark") {
            player.setTool(part[0] == "pen" ? Ink::Pen : Ink::Highlighter);
            mouse(QEvent::MouseButtonPress, {n(1), n(2)}, Qt::LeftButton);
            for (int i = 1; i <= 20; ++i) mouse(QEvent::MouseMove, {n(1) + (n(3) - n(1)) * i / 20, n(2) + (n(4) - n(2)) * i / 20 + 4 * std::sin(i * 0.9)}, Qt::LeftButton);
            mouse(QEvent::MouseButtonRelease, {n(3), n(4)}, Qt::LeftButton);
        } else if (part[0] == "move") mouse(QEvent::MouseMove, {n(1), n(2)}, Qt::NoButton);
        else if (part[0] == "hit") {
            const auto page = source->page(player.page());
            int seen = 0;
            for (const auto &cue : page.cues) if (cue.trigger == PlayCue::Hit && seen++ == int(n(1))) {
                const QRectF place = player.pageRect(page.size);
                mouse(QEvent::MouseButtonPress, place.topLeft() + cue.hits[0].center() * (place.width() / page.size.width()), Qt::LeftButton);
                break;
            }
            rest(1500);
        }
    }
    return !player.grab().save(output);
}

static int shot(const QString &input, const QString &output, QStringList steps) {
    if (steps.removeAll("@light")) QGuiApplication::styleHints()->setColorScheme(Qt::ColorScheme::Light);
    if (steps.removeAll("@dark")) { QGuiApplication::styleHints()->setColorScheme(Qt::ColorScheme::Dark); QApplication::processEvents(); }
    MainWindow window;
    window.setAttribute(Qt::WA_DontShowOnScreen);
    if (!input.isEmpty() && !window.open(input)) return 1;
    window.view()->setProperty("alwaysShowsCaret", true);
    window.show();
    QApplication::processEvents();
    for (const auto &step : steps) {
        if (step.startsWith('=')) window.view()->insert(step.mid(1));
        else if (step.startsWith('+')) for (const auto c : step.mid(1)) window.view()->insert(c);
        else if (step.startsWith('~')) { QInputMethodEvent e(step.mid(1), {}); QApplication::sendEvent(window.view(), &e); }
        else if (step.startsWith('^')) dragOnBoard(window.view(), step.mid(1).split(' '));
        else if (step.startsWith("@bank ")) { static QTemporaryDir own; BankWindow::aiFile = own.filePath("AI.json"); window.bank()->openBank(step.mid(6)); }
        else if (step.startsWith("@pick ")) { Bank::Ids ids; for (const auto &n : step.mid(6).split(' ')) ids << window.bank()->questions()->questions().value(n.toInt()); window.bank()->questions()->select(ids); }
        else if (step.startsWith("@act ")) window.bank()->act(step.mid(5));
        else if (step.startsWith("@paper ")) { for (const QJsonValue p : window.bank()->data()->papers()) if (p["title"] == step.mid(7)) window.bank()->openPaper(p["id"].toInteger()); }
        else if (step.startsWith("@left ")) { for (auto b : window.findChildren<QAbstractButton *>()) if (b->text() == step.mid(6)) { b->click(); break; } window.flush(); window.paper()->check(); }
        else if (step.startsWith("@intake ")) { auto r = window.bank()->reading(); r->sheetHook = [&](QDialog &d) { d.grab().save(output + ".确认.png"); d.accept(); }; r->add({step.mid(8)}); settle(2500); }
        else if (step.startsWith("@sort ")) {
            // 真的联网归章节，密钥从 EDU_AI_KEY 拿
            auto r = window.bank()->reading();
            auto real = Ai::Settings::load(BankWindow::aiFile);
            real.key = qEnvironmentVariable("EDU_AI_KEY");
            r->data()->setDefaults(r->job(), {{"reading", QJsonObject{{"sorts", step.mid(6)}}}});
            r->sortingTopics()->setSettings(real);
            for (int i = 0; i < 300 && (i < 5 || r->sortingTopics()->running()); ++i) settle(200);
        }
        else if (step == "@share" || step.startsWith("@receive ")) {
            auto bank = window.bank();
            const bool isOut = step == "@share";
            bank->sheetHook = [&](QDialog &d) { d.adjustSize(); d.grab().save(output + (isOut ? ".存出.png" : ".导入.png")); };
            if (isOut) bank->act("share"); else if (!bank->openShare(step.mid(9))) qInfo().noquote() << bank->message();
            bank->sheetHook = {};
        }
        else if (step == "@wait") settle(900);
        else if (step.startsWith("@double ")) {
            const auto at = step.mid(8).split(' ');
            const auto port = window.view()->viewport();
            const QPointF p = port->mapFrom(&window, QPointF(at.value(0).toDouble(), at.value(1).toDouble()));
            QMouseEvent e(QEvent::MouseButtonDblClick, p, port->mapToGlobal(p), Qt::LeftButton, Qt::LeftButton, Qt::NoModifier);
            QApplication::sendEvent(port, &e);
        }
        else if (step == "@window") { settle(200); for (auto d : window.findChildren<QDialog *>()) if (d->isVisible()) d->grab().save(output + ".窗口.png"); }
        else if (step.startsWith("@compare ")) { window.paper()->compare(step.mid(9).toInt()); settle(200); for (auto d : window.findChildren<QDialog *>()) if (d->isVisible()) d->grab().save(output + ".比.png"); }
        else if (step.startsWith('#')) window.tools()->show(step.mid(1));
        else if (step.startsWith('%')) window.settings()->turn(step.mid(1).toInt());
        else if (step.contains(':')) { const auto i = step.indexOf(':'); const auto v = step.mid(i + 1); window.change(step.left(i).toUtf8(), v.startsWith("@/") ? QString::fromUtf8(read(v.mid(1))) : v); }
        else window.trigger(step);
        window.flush();
    }
    if (output.endsWith(".wsd") || output.endsWith(".pdf") || output.endsWith(".docx") || output.endsWith(".edudoc")) {
        QString why;
        QFile f(output);
        const auto bytes = output.endsWith(".pdf") ? makePdf(*window.view()->core(), "") : window.view()->core()->save(output.endsWith(".wsd") ? EDU_WSD : output.endsWith(".docx") ? EDU_WORD : EDU_NATIVE, &why);
        if (!why.isEmpty()) out << why << "\n";
        return bytes.isEmpty() || !f.open(QFile::WriteOnly) || f.write(bytes) != bytes.size();
    }
    QElapsedTimer wait;
    wait.start();
    while (wait.elapsed() < 500) QApplication::processEvents(QEventLoop::AllEvents, 50);
    auto image = window.grab();
    // 打开着的窗口盖在上面一起画
    if (auto sheet = window.sheetWindow(); sheet->isVisible()) {
        QPainter p(&image);
        p.fillRect(QRect({}, window.size()), QColor(0, 0, 0, 70));
        const QPoint at((window.width() - sheet->width()) / 2, std::max((window.height() - sheet->height()) / 2, 0));
        p.drawPixmap(at, sheet->grab());
    }
    return !image.save(output);
}

static int start(const QString &input) {
    MainWindow window;
    window.setAttribute(Qt::WA_DontShowOnScreen);
    if (!input.isEmpty() && !window.open(input)) return 1;
    window.show();
    window.grab();
#ifndef Q_OS_WIN
    timespec now, begun;
    clock_gettime(CLOCK_REALTIME, &now);
    kinfo_proc info;
    size_t size = sizeof info;
    int what[] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    sysctl(what, 4, &info, &size, nullptr, 0);
    begun = {info.kp_proc.p_starttime.tv_sec, info.kp_proc.p_starttime.tv_usec * 1000};
    out << "启动到画完 " << (now.tv_sec - begun.tv_sec) * 1000 + (now.tv_nsec - begun.tv_nsec) / 1000000 << " 毫秒\n";
#endif
    return 0;
}

static int speed(const QString &input) {
    QElapsedTimer t;
    t.start();
    QString error;
    auto core = Core::open(read(input), &error);
    if (!core) return 1;
    out << "打开并排版 " << t.nsecsElapsed() / 1e6 << " 毫秒，" << core->state().pages << " 页\n";
    const auto s = core->state();
    QImage image(int(s.pageWidth * 2.5), int(s.pageHeight * 2.5), QImage::Format_ARGB32_Premultiplied);
    auto draw = [&](int page) { image.fill(Qt::white); QPainter p(&image); p.scale(2.5, 2.5); play(core->page(page, EDU_AID | EDU_MARKS | EDU_GUIDES), p); };
    t.restart(); draw(s.caretPage); out << "第一次画一页 " << t.nsecsElapsed() / 1e6 << "\n";
    t.restart(); for (int i = 0; i < 20; ++i) draw(s.caretPage); out << "再画一页 " << t.nsecsElapsed() / 2e7 << "\n";
    core->command("move.documentEnd");
    t.restart(); for (int i = 0; i < 40; ++i) core->type("字"); out << "打一个字 " << t.nsecsElapsed() / 4e7 << "\n";
    // 整个窗口：标尺、导航、右侧栏跟着刷新，纸面重画
    MainWindow window;
    window.setAttribute(Qt::WA_DontShowOnScreen);
    if (!window.open(input)) return 1;
    window.show();
    window.view()->run("move.documentEnd");
    window.flush();
    window.grab();
    t.restart();
    for (int i = 0; i < 40; ++i) { window.view()->insert("字"); QApplication::processEvents(); }
    out << "窗口里连着打一个字 " << t.nsecsElapsed() / 4e7 << "\n";
    double slowest = 0;
    for (int i = 0; i < 10; ++i) { window.view()->insert("字"); t.restart(); window.flush(); slowest = std::max(slowest, t.nsecsElapsed() / 1e6); }
    out << "停下来后刷新面板最多 " << slowest << "\n";
    return 0;
}

// ---- 和 GeoSketch 互通 ----

#ifdef Q_OS_WIN
#include <windows.h>
/// 照 Windows 版 GeoSketch 的写法：先清空，按格式名放一块，末尾带 0
static bool putRaw(const wchar_t *name, const QByteArray &text) {
    if (!OpenClipboard(nullptr)) return false;
    EmptyClipboard();
    // 系统会把内存凑整，后面多出来的不一定是 0
    const auto room = GlobalAlloc(GMEM_MOVEABLE, text.size() + 9);
    auto p = static_cast<char *>(GlobalLock(room));
    memset(p, 'x', text.size() + 9);
    memcpy(p, text.constData(), text.size());
    p[text.size()] = 0;
    GlobalUnlock(room);
    const bool isDone = SetClipboardData(RegisterClipboardFormatW(name), room);
    CloseClipboard();
    return isDone;
}
static QByteArray getRaw(const wchar_t *name) {
    QByteArray out;
    if (!OpenClipboard(nullptr)) return out;
    if (const auto h = GetClipboardData(RegisterClipboardFormatW(name))) { out = QByteArray(static_cast<const char *>(GlobalLock(h)), qsizetype(GlobalSize(h))); GlobalUnlock(h); }
    CloseClipboard();
    return out;
}
#else
namespace QMacMimeRegistry { QList<QUtiMimeConverter *> all(QUtiMimeConverter::HandlerScope); }
#endif

static int sketchLink() {
    Platform::shareClipboardFormats();
    MainWindow window;
    window.setAttribute(Qt::WA_DontShowOnScreen);
    window.run("insert.canvas");
    window.run("draw.rect");
    window.show();
    QApplication::processEvents();
    dragOnBoard(window.view(), {"30", "20", "90", "70"});
    std::unique_ptr<QMimeData> own(window.copied());
    const auto sketch = own->data(Platform::sketchType);
    int bad = 0;
    auto check = [&](const char *what, bool isGood) { out << (isGood ? "对　" : "错　") << what << "\n"; bad += !isGood; };
    check("画布里拷贝出 GeoSketch 图形", sketch.contains("\"objects\""));
#ifdef Q_OS_WIN
    auto board = QApplication::clipboard();
    board->setMimeData(own.release());
    // 画板软件的新旧名字都要通
    QHash<QString, QByteArray> got;
    for (const auto &app : Platform::sketchApps) got[app] = getRaw(qUtf16Printable(app + " Objects"));
    for (const auto &app : Platform::sketchApps) {
        out << app << "：\n";
        check("这边拷贝，那边读得到同样的内容", got[app].contains('\0') && got[app].left(got[app].indexOf('\0')) == sketch);
        check("那边拷贝放得上", putRaw(qUtf16Printable(app + " Objects"), sketch));
        QApplication::processEvents();
        check("那边拷贝，这边认得，末尾多余的去掉", board->mimeData()->data(Platform::sketchType) == sketch);
    }
    window.run("file.new");
    window.run("edit.paste");
    check("粘进来有图", window.view()->core()->state().isModified && window.view()->core()->query("copy.shapes").isEmpty());
    // EduEditer 的格式是二进制的，里面有很多 0，不能截断
    window.run("file.new");
    window.view()->insert("互相复制");
    window.view()->core()->command("edit.selectAll");
    const auto wsd = window.view()->core()->query("copy.wsd");
    board->setMimeData(window.copied());
    check("这边拷贝，EduEditer 读得到同样的内容", !wsd.isEmpty() && getRaw(L"SDE Text").startsWith(wsd));
    check("EduEditer 拷贝放得上", putRaw(L"SDE Text", wsd));
    QApplication::processEvents();
    check("EduEditer 拷贝，这边认得，一字节不少", board->mimeData()->data(Platform::wsdType).startsWith(wsd));
    window.run("file.new");
    window.run("edit.paste");
    window.view()->core()->command("edit.selectAll");
    check("粘进来是原来的字", window.view()->core()->selectedText() == "互相复制");
    // 三种情形：都没装；只有文件关联；有安装记录。本程序冒充画板软件，见 main
    const auto me = QDir::toNativeSeparators(QApplication::applicationFilePath()), folder = QDir::tempPath() + "/互通 测试";
    QDir().mkpath(folder);
    QSettings link("HKEY_CURRENT_USER\\Software\\Classes", QSettings::NativeFormat), records("HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall", QSettings::NativeFormat);
    auto clean = [&] { for (const auto &app : Platform::sketchApps) { link.remove(app + ".Sketch"); records.remove(app); } link.remove(".geosketch"); link.sync(); records.sync(); };
    auto opens = [&](const QString &name) {
        const auto file = folder + "/" + name + ".geosketch";
        QFile::remove(file + ".opened");
        { QFile f(file); if (!f.open(QFile::WriteOnly)) return false; f.write(sketch); }
        if (!Platform::openSketch(file)) return false;
        for (int i = 0; i < 100 && !QFile::exists(file + ".opened"); ++i) QThread::msleep(100);
        return QFile::exists(file + ".opened");
    };
    clean();
    check("没装时说打不开", !opens("没装"));
    for (const auto &app : Platform::sketchApps) {
        out << app << "：\n";
        link.setValue(app + ".Sketch/shell/open/command/.", "\"" + me + "\" \"%1\""); link.setValue(".geosketch/.", app + ".Sketch"); link.sync();
        check("按文件关联打开", opens(app + " 1"));
        clean();
        records.setValue(app + "/DisplayIcon", me); records.sync();
        check("没勾文件关联，按安装记录打开", opens(app + " 2"));
        clean();
    }
#else
    for (const auto &app : Platform::sketchApps) {
        const QString type = "local." + app.toLower() + ".objects";
        out << app << "：\n";
        QUtiMimeConverter *found = nullptr;
        for (auto c : QMacMimeRegistry::all(QUtiMimeConverter::HandlerScopeFlag::Clipboard)) if (c->mimeForUti(type) == Platform::sketchType) found = c;
        check("登记了它的剪贴板类型", found && found->utiForMime(Platform::sketchType) == type);
        check("写出去的就是原文", found && found->convertFromMime(Platform::sketchType, sketch, type).value(0) == sketch);
        check("读进来的就是原文", found && found->convertToMime(Platform::sketchType, {sketch}, type).toByteArray() == sketch);
    }
#endif
    return bad;
}

/// 真的识别几页，一次全发出去
static int readPaper(const QStringList &args) {
    const auto key = qEnvironmentVariable("EDU_AI_KEY");
    if (args.size() < 4 || key.isEmpty()) { qWarning("要给卷子、输出文件夹、起止页和 EDU_AI_KEY"); return 1; }
    const Ai::Settings settings{"deepseek", "https://api.deepseek.com", "deepseek-flash", args.value(4, "low"), key};
    PdfPages pdf(args[0]);
    if (!pdf.error().isEmpty()) { qWarning("%s", qPrintable(pdf.error())); return 1; }
    const QDir folder(args[1]);
    folder.mkpath(".");
    auto save = [&](const QString &name, const QByteArray &data) { QFile f(folder.filePath(name)); if (f.open(QFile::WriteOnly)) f.write(data); };
    QEventLoop loop;
    QObject owner;
    int left = 0;
    qint64 input = 0, output = 0;
    Reading::watch = [&](const QString &step, const QList<QImage> &images, const QString &text) {
        save(step + ".txt", text.toUtf8());
        for (int k = 0; k < images.size(); ++k) images[k].save(folder.filePath(QString("%1%2.png").arg(step).arg(k + 1)));
    };
    for (int n = args[2].toInt(); n <= args[3].toInt() && n <= pdf.count(); ++n) {
        ++left;
        QElapsedTimer clock;
        clock.start();
        auto reading = new Reading(settings, pdf.page(n - 1, 4300), {}, args.value(5) != "once", [&, n](const QByteArray &png) { const auto name = QCryptographicHash::hash(png, QCryptographicHash::Sha1).toHex().left(10) + ".png"; save(name, png); return QString(name); }, [&, n, clock](const Reading::Result &r) {
            input += r.input, output += r.output;
            if (!r.isEmpty && r.error.isEmpty()) save(QString("%1.json").arg(n), QJsonDocument(r.drafts).toJson());
            printf("%d %s %lld 秒 %lld/%lld 字 %s %lld 道\n", n, r.isEmpty ? "没有题" : qPrintable(r.title), clock.elapsed() / 1000, r.input, r.output, qPrintable(r.error), qint64(r.drafts.size()));
            fflush(stdout);
            if (--left == 0) loop.quit();
        }, &owner);
        reading->setObjectName(QString::number(n));
    }
    if (left) loop.exec();
    printf("一共 %lld/%lld\n", input, output);
    return 0;
}

/// 归章节真跑一遍：题目 [{stem, want: [章节名]}]，逐题列出归到哪、和想要的一样不一样。mode 是 known、new；目录为 空 时题库里一个章节也没有
static int sortTopics(const QString &file, const QString &mode, bool isEmpty, const QString &subject) {
    QTemporaryDir dir;
    Bank bank(dir.path());
    Files files(bank);
    Imports imports(bank, files);
    if (!isEmpty) for (const auto &name : QDir(":/bank/outlines").entryList()) bank.addOutline(QJsonDocument::fromJson(read(":/bank/outlines/" + name)).object());
    const auto list = QJsonDocument::fromJson(read(file)).array();
    { QFile f(files.place("卷.png")); if (!f.open(QFile::WriteOnly)) return 1; f.write("卷"); }
    const auto job = imports.start(files.scan()["added"].toArray().first().toInteger(), 1);
    imports.setDefaults(job, {{"subject", subject}, {"reading", QJsonObject{{"sorts", mode}}}});
    QJsonArray drafts;
    for (const QJsonValue q : list) drafts << QJsonObject{{"question", QJsonObject{{"subject", subject}, {"type_id", "solution"}, {"body", QJsonObject{{"kind", "solution"}, {"stem", q["stem"]}}}}}, {"layout", QJsonObject()}};
    imports.store({job, 1}, drafts);
    TopicSorter sorter(bank, imports);
    int asked = 0;
    QElapsedTimer clock;
    clock.start();
    TopicSorter::watch = [&](const QString &prompt, const QString &answer) { ++asked; out << "问 " << prompt.size() << " 字，答 " << answer.size() << " 字，" << clock.elapsed() / 1000.0 << " 秒\n"; };
    { auto real = Ai::Settings::load(QDir(dir.path()).filePath("AI.json")); real.key = qEnvironmentVariable("EDU_AI_KEY"); sorter.setSettings(real); }
    while (clock.elapsed() < 240000 && sorter.problem().isEmpty()) {
        settle(200);
        const auto now = imports.drafts(job);
        if (std::all_of(now.begin(), now.end(), [](const QJsonValue &d) { const auto s = d["help"]["sort"]["status"].toString(); return s == "done" || s == "failed"; })) break;
    }
    if (!sorter.problem().isEmpty()) out << sorter.problem() << "\n";
    const auto paths = topicPaths(bank, {});
    int good = 0, i = 0;
    for (const QJsonValue d : imports.drafts(job)) {
        QStringList got;
        for (const QJsonValue t : d["question"]["knowledge_points"].toArray()) { QStringList p; for (const QJsonValue n : t.toArray()) p << n.toString(); got << (t.isArray() ? "新：" + p.join(" › ") : paths.value(t.toInteger())); }
        const auto want = list.at(i)["want"].toArray();
        const bool isGood = !got.isEmpty() && std::any_of(want.begin(), want.end(), [&](const QJsonValue &w) { return got.first().endsWith(w.toString()); });
        good += isGood;
        if (!isGood || got.size() > 1 || isEmpty) out << (isGood ? "对　" : "不同　") << list.at(i)["stem"].toString().left(36) << "　想要 " << (want.isEmpty() ? "" : want.at(0).toString()) << "　得到 " << got.join("；") << "\n";
        ++i;
    }
    out << QString("第一个对上的 %1/%2，问了 %3 次，%4 秒\n").arg(good).arg(i).arg(asked).arg(clock.elapsed() / 1000.0);
    return 0;
}

int main(int argc, char **argv) {
#ifdef Q_OS_WIN
    // 冒充 GeoSketch：收到画板文件就在旁边留个记号，见 sketchLink
    { QCoreApplication a(argc, argv); if (const auto file = a.arguments().value(1); file.endsWith(".geosketch")) { QFile f(file + ".opened"); return !QFile::exists(file) || !f.open(QFile::WriteOnly); } }
#endif
    // 不上屏幕，也不在程序坞里露面
    if (qEnvironmentVariableIsEmpty("QT_QPA_PLATFORM")) qputenv("QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM", "1");
    QApplication app(argc, argv);
    app.setApplicationName("edu-check");
    app.setStyle("Fusion");
    Core::start();
    const auto a = app.arguments();
    const auto what = a.value(1);
    int code = 2;
    if (what == "fonts") code = fonts(a.value(2));
    else if (what == "export") code = exportAll(a.value(2), a.value(3), a.value(4, "0").toInt(), a.value(5, "1").toInt());
    else if (what == "pdf") { QString e; auto core = Core::open(read(a.value(2)), &e); QFile f(a.value(3)); code = !(core && f.open(QFile::WriteOnly) && f.write(makePdf(*core, "")) > 0); if (!e.isEmpty()) out << e << "\n"; }
    else if (what == "shot") code = shot(a.value(2), a.value(3), a.value(4).split(QRegularExpression("(?<!\\\\),"), Qt::SkipEmptyParts).replaceInStrings("\\,", ","));
    else if (what == "play") code = playShot(a.value(2), a.value(3), a.value(4).split(",", Qt::SkipEmptyParts));
    else if (what == "demo") code = demo(a.value(2));
    else if (what == "bankshot") code = bankShot(a.value(2), a.value(3), a.mid(4));
    else if (what == "bank") code = bank(a.value(2), a.value(3));
    else if (what == "start") code = start(a.value(2));
    else if (what == "read") code = readPaper(a.mid(2));
    else if (what == "aisheet") { QTemporaryDir own; AiSheet sheet(nullptr, own.filePath("AI.json")); sheet.show(); QCoreApplication::processEvents(); code = sheet.grab().save(a.value(2)) ? 0 : 1; }
    else if (what == "script") { const auto got = Core::script(QString::fromUtf8(read(a.value(2)))); QFile f(a.value(3)); code = f.open(QFile::WriteOnly) && f.write(QJsonDocument(got).toJson()) > 0 && !got.contains("errors") ? 0 : 1; if (!code && a.size() > 4) DraftHelper::picture(QJsonDocument(got["figure"].toObject()).toJson()).save(a[4]); }
    else if (what == "sort") code = sortTopics(a.value(2), a.value(3, "known"), a.value(4) == "空", a.value(5, "数学"));
    else if (what == "sketchlink") code = sketchLink();
    else if (what == "speed") code = speed(a.value(2));
    else out << "用法见 tools/check.cpp 开头\n";
    out.flush();
    return code;
}
