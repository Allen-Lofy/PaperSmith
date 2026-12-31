// 检查和比对用的命令行，不弹窗口，不抢焦点。
//   edu-check fonts 记录.json            和 Mac 上 CoreText 量的字宽比
//   edu-check export 工程根 输出目录 第几份 共几份   按 对齐/清单.json 导出 PDF、写回 .wsd
//   edu-check pdf 输入 输出.pdf
//   edu-check shot 输入 输出.png [命令…]   把窗口画成图片；命令用逗号隔开，“=文字”表示打字，“~文字”表示正在组字，“@light”“@dark”选深浅色
//   edu-check start 输入               从进程启动到窗口画完第一遍用多久；配合 /usr/bin/time -l 看内存
//   edu-check speed 输入               量打字、换页、画一页的时间
#include "Drawing.h"
#include "Fonts.h"
#include "MainWindow.h"
#include "PageView.h"
#include "Pdf.h"
#include <QApplication>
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

static int shot(const QString &input, const QString &output, QStringList steps) {
    if (steps.removeAll("@light")) QGuiApplication::styleHints()->setColorScheme(Qt::ColorScheme::Light);
    if (steps.removeAll("@dark")) QGuiApplication::styleHints()->setColorScheme(Qt::ColorScheme::Dark);
    MainWindow window;
    window.setAttribute(Qt::WA_DontShowOnScreen);
    if (!input.isEmpty() && !window.open(input)) return 1;
    window.view()->setProperty("alwaysShowsCaret", true);
    window.show();
    QApplication::processEvents();
    for (const auto &step : steps) {
        if (step.startsWith('=')) window.view()->insert(step.mid(1));
        else if (step.startsWith('~')) { QInputMethodEvent e(step.mid(1), {}); QApplication::sendEvent(window.view(), &e); }
        else window.trigger(step);
    }
    QElapsedTimer wait;
    wait.start();
    while (wait.elapsed() < 500) QApplication::processEvents(QEventLoop::AllEvents, 50);
    return !window.grab().save(output);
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
    return 0;
}

int main(int argc, char **argv) {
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
    else if (what == "shot") code = shot(a.value(2), a.value(3), a.value(4).split(',', Qt::SkipEmptyParts));
    else if (what == "start") code = start(a.value(2));
    else if (what == "speed") code = speed(a.value(2));
    else out << "用法见 tools/check.cpp 开头\n";
    out.flush();
    return code;
}
