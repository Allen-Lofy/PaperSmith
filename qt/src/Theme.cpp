#include "Theme.h"
#include <QFile>
#include <QHash>
#include <QIconEngine>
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

namespace {
/// 要多大就照多大画，小图标才清楚
class Glyph : public QIconEngine {
public:
    explicit Glyph(const QByteArray &svg) : svg(svg) {}
    void paint(QPainter *p, const QRect &rect, QIcon::Mode mode, QIcon::State) override {
        QSvgRenderer renderer(QByteArray(svg).replace("currentColor", Theme::color(mode == QIcon::Disabled ? "inkSoft" : "ink").name().toUtf8()));
        p->setOpacity(p->opacity() * (mode == QIcon::Disabled ? 0.45 : 1));
        renderer.render(p, rect);
    }
    QPixmap pixmap(const QSize &size, QIcon::Mode mode, QIcon::State state) override { return scaledPixmap(size, mode, state, 1); }
    QPixmap scaledPixmap(const QSize &size, QIcon::Mode mode, QIcon::State state, qreal scale) override {
        const QSize dots = (QSizeF(size) * scale).toSize();
        // 切换浅色、深色时图标会重新取，这里不用管颜色变了
        auto &known = drawn[(quint64(dots.width()) << 32) | quint64(dots.height() * 8 + mode)];
        if (known.isNull()) {
            known = QPixmap(dots);
            known.fill(Qt::transparent);
            QPainter p(&known);
            p.setRenderHint(QPainter::Antialiasing);
            paint(&p, QRect({}, dots), mode, state);
        }
        return known;
    }
    QIconEngine *clone() const override { return new Glyph(svg); }
private:
    QByteArray svg;
    QHash<quint64, QPixmap> drawn;
};
}
QIcon Theme::icon(const QString &name) {
    QFile f(":/icons/" + name + ".svg");
    return f.open(QFile::ReadOnly) ? QIcon(new Glyph(f.readAll())) : QIcon();
}

QString Theme::sheet() {
    // @名字 换成颜色
    QString s = R"(
QMainWindow, #bar, QStatusBar { background: @chrome; color: @ink; }
#bar { border-bottom: 1px solid @line; }
QMenuBar { background: @chrome; color: @ink; border: none; padding: 2px 6px; menubar-altkey-navigation: 0; }
QMenuBar::item { padding: 4px 9px; border-radius: 5px; background: transparent; }
QMenuBar::item:selected { background: @hover; }
QStatusBar { border-top: 1px solid @line; color: @inkSoft; font-size: 11px; }
QStatusBar::item { border: none; }
QStatusBar QLabel { color: @inkSoft; font-size: 11px; padding: 0 6px; }
QStatusBar QToolButton { border: none; border-radius: 4px; padding: 1px 3px; color: @inkSoft; font-size: 11px; background: transparent; }
QStatusBar QToolButton:hover { background: @hover; }
QSlider::groove:horizontal { height: 3px; border-radius: 1px; background: @line; }
QSlider::handle:horizontal { width: 10px; height: 10px; margin: -4px 0; border-radius: 5px; background: @inkSoft; }
QSlider::handle:horizontal:hover { background: @accent; }
#tip { color: @accent; font-weight: 600; }
#draftCard { background: white; border: 1px solid @line; border-radius: 6px; }
#draftCard #formTitle { color: #1B2430; }
#draftCard #caption { color: #6A7380; }
#draftCard[doubt="true"] { border: 1px solid #D9952F; background: #FFFAF0; }
#draftCard[done="true"] { background: #F1F2F4; }
#draftCard[on="true"] { border: 2px solid @accentFill; }
#draftCard[on="true"][doubt="true"] { border-color: #C77700; }
#warning { background: @accentSoft; border-bottom: 1px solid @line; }
#bar QToolButton { border: none; border-radius: 5px; padding: 0 6px; color: @ink; font-size: 12px; }
#bar QToolButton:hover { background: @hover; }
#bar QToolButton:pressed, #bar QToolButton:checked { background: @accentSoft; color: @accent; }
#bar QToolButton:disabled { color: @inkSoft; }
#bar QToolButton:focus { border: 1px solid @accent; }
#bar QToolButton[main="true"] { background: @accentFill; color: white; font-weight: 600; padding: 0 10px; }
#bar QToolButton[main="true"]:hover { background: @accentHover; }
#group { background: @hover; border-radius: 7px; }
#bar #group QToolButton { padding: 4px 12px; border-radius: 5px; margin: 2px; color: @inkSoft; }
#bar #group QToolButton:checked { background: @surface; color: @accent; font-weight: 600; }
#line { background: @line; }
#bar #tabs QToolButton { padding: 2px 7px 0; border-radius: 0; border-bottom: 2px solid transparent; color: @ink; font-size: 13px; }
#bar #tabs QToolButton:hover { background: transparent; color: @accent; }
#bar #tabs QToolButton:checked { background: transparent; border-bottom-color: @accent; color: @accent; font-weight: 600; }
#bar #command { background: @hover; color: @inkSoft; border-radius: 6px; padding: 0 8px; font-size: 11px; text-align: left; }
#bar #command:hover { color: @ink; }
#bar #updateNotice { background: @accentSoft; color: @accent; border-radius: 6px; padding: 0 8px; font-size: 11px; font-weight: 600; }
#bar #updateNotice:hover { background: @accentFill; color: white; }
#ribbon { background: @surface; border-bottom: 1px solid @line; }
#ribbonPage, #ribbonRow { background: transparent; }
#groupTitle { color: @inkSoft; font-size: 10px; }
#ribbon QCheckBox { font-size: 11px; spacing: 5px; }
#ribbon QToolButton, QMenu QToolButton { border: none; border-radius: 4px; padding: 1px 3px; color: @ink; font-size: 11px; background: transparent; }
#ribbon QToolButton[look="icon"], #ribbon QToolButton[look="arrow"], QMenu QToolButton[look="icon"] { padding: 0; }
#ribbon QToolButton:hover, QMenu QToolButton:hover { background: @hover; }
#ribbon QToolButton:pressed, #ribbon QToolButton:checked { background: @accentSoft; color: @accent; }
#ribbon QToolButton:disabled { color: @inkSoft; background: transparent; }
#ribbon QToolButton[look="field"] { border: 1px solid @line; font-size: 11px; padding: 0 6px; }
#ribbon #group QToolButton { padding: 2px 9px; margin: 1px; color: @inkSoft; font-size: 11px; }
#ribbon #group QToolButton:checked { background: @surface; color: @accent; font-weight: 600; }
#ribbon #group QToolButton[mode="mode.math"]:checked { color: @mathAid; }
QMenu { background: @surface; color: @ink; border: 1px solid @line; border-radius: 7px; padding: 5px; }
QMenu::item { padding: 5px 22px 5px 24px; border-radius: 5px; }
QMenu::item:selected { background: @accentSoft; color: @accent; }
QMenu::item:disabled { color: @inkSoft; }
QMenu::separator { height: 1px; background: @line; margin: 4px 8px; }
QListView { background: @surface; color: @ink; border: none; outline: none; }
#pane { background: @surface; }
#showing { background: @accentSoft; border-bottom: 1px solid @line; }
#showing QLabel { color: @accent; font-size: 12px; font-weight: 600; }
#showing QToolButton { border: none; border-radius: 5px; padding: 3px 10px; background: @accentFill; color: white; font-size: 12px; font-weight: 600; }
#showing QToolButton:hover { background: @accentHover; }
#guide { color: @inkSoft; font-size: 12px; }
#mathGuide { background: @surface; border: 1px solid @line; border-radius: 9px; }
#mathTitle { color: @ink; font-size: 12px; font-weight: 600; }
#mathRow { border: none; border-radius: 5px; background: transparent; font-size: 12px; }
#mathRow:hover { background: @accentSoft; }
#mathNote { color: @inkSoft; font-size: 11px; }
#mathLink { border: none; background: transparent; color: @inkSoft; font-size: 11px; }
#mathLink:hover { color: @accent; }
#startCard { background: @paper.surface; border: 1px solid @paper.line; border-radius: 8px; }
#startTitle { color: @paper.ink; font-size: 15px; font-weight: 600; }
#startName { color: @paper.ink; font-size: 13px; font-weight: 600; }
#startNote { color: @paper.inkSoft; font-size: 11px; }
#startButton { border: none; border-radius: 5px; padding: 5px 10px; background: @paper.accentSoft; color: @paper.accent; font-size: 12px; font-weight: 600; }
#startButton:hover { background: @paper.accentFill; color: white; }
#startLink { border: none; background: transparent; color: @paper.inkSoft; font-size: 11px; }
#startLink:hover { color: @paper.accent; }
#paneTabs { background: @chrome; border-bottom: 1px solid @line; }
#paneFoot { background: @surface; border-top: 1px solid @line; }
#paneTabs QToolButton, #paneFoot QToolButton { border: none; border-radius: 5px; padding: 3px 5px; color: @ink; font-size: 12px; background: transparent; }
#paneFoot QToolButton { color: @inkSoft; font-size: 11px; padding: 2px 5px; }
#paneTabs QToolButton:hover, #paneFoot QToolButton:hover { background: @hover; }
#paneTabs QToolButton:checked { background: @accentSoft; color: @accent; font-weight: 600; }
#documentBar { background: @chrome; border-bottom: 1px solid @line; }
#documentBar QToolButton { border: none; border-radius: 5px; background: transparent; }
#documentBar QToolButton:hover { background: @hover; }
#documents { background: transparent; }
#documents::tab { background: transparent; color: @ink; padding: 3px 8px; margin: 4px 1px 3px; border-radius: 5px; max-width: 190px; font-size: 12px; }
#documents::tab:selected { background: @surface; font-weight: 600; }
#documents::close-button { image: url(:/icons/close.svg); border-radius: 4px; }
#documents::close-button:hover { background: @hover; }
QScrollArea, QScrollArea > QWidget > QWidget { background: transparent; }
#formGroup { background: transparent; border-bottom: 1px solid @line; }
#formTitle { color: @ink; font-size: 12px; font-weight: 600; }
#fieldName, #label { color: @ink; font-size: 12px; }
#caption { color: @inkSoft; font-size: 11px; }
#notice { color: @redPen; font-size: 11px; }
QCheckBox { color: @ink; font-size: 12px; spacing: 6px; }
QCheckBox:disabled { color: @inkSoft; }
QCheckBox::indicator { width: 13px; height: 13px; border: 1px solid @inkSoft; border-radius: 3px; background: @surface; }
QCheckBox::indicator:checked { background: @accentFill; border-color: @accentFill; image: url(:/icons/check.svg); }
QCheckBox::indicator:disabled { border-color: @line; }
QLineEdit, QDoubleSpinBox, QComboBox, QPlainTextEdit { background: @surface; color: @ink; border: 1px solid @line; border-radius: 4px; padding: 1px 6px; font-size: 12px; selection-background-color: @accentFill; selection-color: white; min-height: 16px; }
QLineEdit:focus, QDoubleSpinBox:focus, QComboBox:focus, QPlainTextEdit:focus { border-color: @accent; }
QLineEdit:disabled, QDoubleSpinBox:disabled, QComboBox:disabled { color: @inkSoft; background: @chrome; }
QDoubleSpinBox, QComboBox { max-height: 18px; }
QDoubleSpinBox::up-button, QDoubleSpinBox::down-button { width: 15px; border: none; background: transparent; }
QDoubleSpinBox::up-arrow { image: url(:/icons/up.svg); width: 8px; height: 8px; }
QDoubleSpinBox::down-arrow { image: url(:/icons/down.svg); width: 8px; height: 8px; }
QComboBox::drop-down { border: none; width: 17px; }
QComboBox::down-arrow { image: url(:/icons/down.svg); width: 9px; height: 9px; }
QComboBox QAbstractItemView { background: @surface; color: @ink; border: 1px solid @line; selection-background-color: @accentSoft; selection-color: @accent; outline: none; }
#segments { background: @hover; border-radius: 6px; }
#segments QToolButton { border: none; border-radius: 4px; margin: 1px; padding: 2px 8px; color: @inkSoft; font-size: 11px; background: transparent; }
#segments QToolButton:checked { background: @surface; color: @accent; font-weight: 600; }
QToolButton[look="button"], #search QToolButton { border: 1px solid @line; border-radius: 4px; padding: 2px 7px; color: @ink; font-size: 11px; background: @surface; }
QToolButton[look="button"]:hover, #search QToolButton:hover { background: @hover; }
QToolButton[look="button"]:pressed, QToolButton[look="button"]:checked, #search QToolButton:checked { background: @accentSoft; color: @accent; border-color: @accent; }
QToolButton[look="button"]:disabled, #search QToolButton:disabled { color: @inkSoft; background: transparent; }
QToolButton[look="button"]:focus, #search QToolButton:focus { border-color: @accent; }
QToolButton[look="button"][main="true"] { background: @accentFill; border-color: @accentFill; color: white; font-weight: 600; }
QToolButton[look="button"][main="true"]:hover { background: @accentHover; }
QToolButton[look="button"][main="true"]:disabled { background: @hover; border-color: @line; color: @inkSoft; }
QToolButton[look="tile"] { border: 1px solid @line; border-radius: 6px; padding: 7px; background: @surface; }
QToolButton[look="tile"]:hover { background: @hover; }
#card { background: @surface; border: 1px solid @line; border-radius: 7px; }
#card:hover { border-color: @inkSoft; }
#card[picked="true"] { border: 1px solid @accent; background: @accentSoft; }
#cardTitle { color: @ink; font-size: 12px; font-weight: 600; }
#sheet { background: @surface; }
#sheetHead { background: @chrome; border-bottom: 1px solid @line; }
#sheetFoot { background: @chrome; border-top: 1px solid @line; }
#sheetTitle { color: @ink; font-size: 14px; font-weight: 600; }
#sheetFoot QToolButton[look="button"] { padding: 5px 14px; }
#sheetSide { background: @chrome; border: none; border-right: 1px solid @line; }
#finder QListWidget { font-size: 12px; }
#finder QListWidget::item { border-radius: 4px; padding: 0 4px; }
#finder QListWidget::item:selected { background: @accentSoft; color: @accent; }
#search, #finder { background: @surface; border: 1px solid @line; border-radius: 9px; }
#search QToolButton { padding: 3px 7px; }
#notes { border: none; color: @accent; font-size: 12px; background: transparent; padding: 0 6px; }
#bankWindow { background: @chrome; }
#rail { background: @chrome; border-right: 1px solid @line; }
#rail QToolButton { border: none; border-radius: 6px; color: @inkSoft; font-size: 11px; padding: 3px 0 2px; background: transparent; }
#rail QToolButton:hover { background: @hover; }
#rail QToolButton:checked { background: @accentSoft; color: @accent; font-weight: 600; }
#bankBar { background: @surface; border-bottom: 1px solid @line; }
#bankFoot { background: @chrome; border-top: 1px solid @line; }
#bankLeft { background: @surface; border-right: 1px solid @line; }
#bankSide { background: @surface; border-left: 1px solid @line; }
#bankTree { background: @surface; border: none; outline: none; show-decoration-selected: 0; selection-background-color: transparent; }
#bankTree::item, #bankTree::item:selected, #bankTree::item:hover, #bankTree::branch { background: transparent; }
#bankFind { padding: 2px 8px; border-radius: 6px; background: @chrome; }
#fileList { background: @chrome; border: none; outline: none; }
#filePicture { border: 1px solid @line; background: @chrome; color: @inkSoft; }
#fileDoubt { background: @accentSoft; border-bottom: 1px solid @line; }
#linkRow { background: @surface; border: 1px solid @line; border-radius: 6px; }
#linkRow:hover { border-color: @inkSoft; }
#linkRow[picked="true"] { background: @accentSoft; border-color: @accentSoft; }
QToolButton[look="link"] { border: none; background: transparent; color: @accent; font-size: 12px; padding: 2px 3px; }
QToolButton[look="link"]:hover { text-decoration: underline; }
QRadioButton { color: @ink; font-size: 12px; spacing: 6px; }
QRadioButton:disabled { color: @inkSoft; }
QRadioButton::indicator { width: 12px; height: 12px; border: 1px solid @inkSoft; border-radius: 7px; background: @surface; }
QRadioButton::indicator:checked { border: 4px solid @accentFill; width: 6px; height: 6px; }
QRadioButton::indicator:disabled { border-color: @line; }
QToolTip { background: @surface; color: @ink; border: 1px solid @line; padding: 3px; }
QProgressBar { background: @hover; border: none; border-radius: 3px; }
QProgressBar::chunk { background: @accentFill; border-radius: 3px; }
QScrollBar:vertical { background: transparent; width: 10px; }
QScrollBar:horizontal { background: transparent; height: 10px; }
QScrollBar::handle { background: @scroll; border-radius: 3px; margin: 2px; min-height: 30px; min-width: 30px; }
QScrollBar::add-line, QScrollBar::sub-line { width: 0; height: 0; }
QScrollBar::add-page, QScrollBar::sub-page { background: transparent; }
)";
    auto thumb = color("inkSoft");
    s.replace("@scroll", QString("rgba(%1,%2,%3,0.45)").arg(thumb.red()).arg(thumb.green()).arg(thumb.blue()));
    s.replace("@accentHover", color("accentFill").lighter(118).name());
    // 名字长的先换，免得 accent 抢了 accentSoft
    auto names = colors().keys();
    std::sort(names.begin(), names.end(), [](const QString &a, const QString &b) { return a.size() > b.size(); });
    // 画在纸上的东西，深色时也用浅色那一套，因为纸总是白的
    for (const auto &n : names) if (paper(n).isValid()) s.replace("@paper." + n, paper(n).name());
    for (const auto &n : names) if (color(n).isValid()) s.replace("@" + n, color(n).name());
    return s;
}
