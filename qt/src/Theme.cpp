#include "Theme.h"
#include <QFile>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <QStyleHints>
#include <QSvgRenderer>

static const QJsonObject &colors() {
    static const QJsonObject o = [] { QFile f(":/config/theme.json"); return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject(); }();
    return o;
}
bool Theme::isDark() { return QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark; }
QColor Theme::color(const QString &name) { return QColor(colors()[name][isDark() ? 1 : 0].toString()); }
QColor Theme::paper(const QString &name) { return QColor(colors()[name][0].toString()); }

QIcon Theme::icon(const QString &name) {
    QFile f(":/icons/" + name + ".svg");
    if (!f.open(QFile::ReadOnly)) return {};
    const auto svg = f.readAll();
    QIcon out;
    auto add = [&](const QString &ink, QIcon::Mode mode, double opacity) {
        QSvgRenderer renderer(QByteArray(svg).replace("currentColor", color(ink).name().toUtf8()));
        QPixmap image(40, 40);
        image.setDevicePixelRatio(2);
        image.fill(Qt::transparent);
        QPainter p(&image);
        p.setOpacity(opacity);
        renderer.render(&p, QRectF(0, 0, 20, 20));
        p.end();
        out.addPixmap(image, mode);
    };
    add("ink", QIcon::Normal, 1);
    add("inkSoft", QIcon::Disabled, 0.45);
    return out;
}

QString Theme::sheet() {
    // @名字 换成颜色
    QString s = R"(
QMainWindow, #bar, QStatusBar { background: @chrome; color: @ink; }
#bar { border-bottom: 1px solid @line; }
QMenuBar { background: @chrome; color: @ink; border: none; padding: 2px 6px; }
QMenuBar::item { padding: 4px 9px; border-radius: 5px; background: transparent; }
QMenuBar::item:selected { background: @hover; }
QStatusBar { border-top: 1px solid @line; color: @inkSoft; font-size: 12px; }
QStatusBar::item { border: none; }
QStatusBar QLabel { color: @inkSoft; font-size: 12px; padding: 0 8px; }
#name { color: @ink; font-size: 13px; font-weight: 600; }
#bar QToolButton { border: none; border-radius: 6px; padding: 5px 7px; color: @ink; font-size: 13px; }
#bar QToolButton:hover { background: @hover; }
#bar QToolButton:pressed, #bar QToolButton:checked { background: @accentSoft; color: @accent; }
#bar QToolButton:disabled { color: @inkSoft; }
#bar QToolButton:focus { border: 1px solid @accent; }
#bar QToolButton[main="true"] { background: @accentFill; color: white; font-weight: 600; padding: 6px 14px; }
#bar QToolButton[main="true"]:hover { background: @accentHover; }
#group { background: @hover; border-radius: 7px; }
#bar #group QToolButton { padding: 4px 12px; border-radius: 5px; margin: 2px; color: @inkSoft; }
#bar #group QToolButton:checked { background: @surface; color: @accent; font-weight: 600; }
#line { background: @line; }
QListView { background: @surface; border: none; border-right: 1px solid @line; outline: none; }
QScrollBar:vertical { background: transparent; width: 10px; }
QScrollBar:horizontal { background: transparent; height: 10px; }
QScrollBar::handle { background: @inkSoft; border-radius: 3px; margin: 2px; min-height: 30px; min-width: 30px; }
QScrollBar::add-line, QScrollBar::sub-line { width: 0; height: 0; }
QScrollBar::add-page, QScrollBar::sub-page { background: transparent; }
)";
    s.replace("@accentHover", color("accentFill").lighter(118).name());
    // 名字长的先换，免得 accent 抢了 accentSoft
    auto names = colors().keys();
    std::sort(names.begin(), names.end(), [](const QString &a, const QString &b) { return a.size() > b.size(); });
    for (const auto &n : names) if (color(n).isValid()) s.replace("@" + n, color(n).name());
    return s;
}
