#include "MainWindow.h"
#include "AiSheet.h"
#include "BankWindow.h"
#include "Clipboard.h"
#include "PaperPane.h"
#include "ExportCheckDialog.h"
#include "QuestionSolver.h"
#include "PageList.h"
#include "PageView.h"
#include "Media.h"
#include "Pdf.h"
#include "Player.h"
#include "Playing.h"
#include "Platform.h"
#include "Ribbon.h"
#include "Theme.h"
#include "Finder.h"
#include "Help.h"
#include "Ruler.h"
#include "SearchBar.h"
#include "SheetWindow.h"
#include "Side.h"
#include "StartPanel.h"
#include "MathGuide.h"
#include "Guides.h"
#include "Storage.h"
#include "UpdateSheet.h"
#include <QActionGroup>
#include <QButtonGroup>
#include <QStackedWidget>
#include <QBuffer>
#include <QDesktopServices>
#include <QPrintDialog>
#include <QPrinter>
#include <QPushButton>
#include <QScrollBar>
#include <QTabBar>
#include <QUuid>
#include <QApplication>
#include <QClipboard>
#include <QCloseEvent>
#include <QDateTime>
#include <QDir>
#include <QFileDialog>
#include <QHBoxLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QMenu>
#include <QMenuBar>
#include <QMessageBox>
#include <QMimeData>
#include <QSaveFile>
#include <QScreen>
#include <QStandardPaths>
#include <QStatusBar>
#include <QStyleHints>
#include <QSlider>
#include <QToolButton>
#include <QWindow>
#include <cmath>

static QJsonObject read(const char *name) { QFile f(QString(":/config/%1.json").arg(name)); return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject(); }

/// keymap.json 里的键位写成 cmd+opt+x
static QKeySequence shortcut(const QString &id) {
    static const QJsonObject keys = read("keymap");
    // 按着空格的组合键由编辑区自己认
    if (keys[id].toString().startsWith("space+")) return {};
    return QKeySequence(keys[id].toString().replace("cmd", "Ctrl").replace("opt", "Alt"));
}
/// 只在画布里用的单键，如 f、shift+g。不能登记成窗口的快捷键，否则正文里打不了这个字母
static bool isBoardKey(const QString &id) { const auto keys = shortcut(id); return id.startsWith("draw.") && !keys.isEmpty() && !(keys[0].keyboardModifiers() & ~Qt::ShiftModifier); }

static bool put(QWidget *owner, const QString &file, const QByteArray &bytes, const QString &problem);

MainWindow::MainWindow() {
    QFile f(":/commands.json");
    if (f.open(QFile::ReadOnly)) commands = QJsonDocument::fromJson(f.readAll()).object();
    doubleControl = qint64(read("input")["doubleControl"].toDouble(0.4) * 1000);
    setAcceptDrops(true);
    resize(1360, 860);
    openSketch = Platform::openSketch;
    watch.setInterval(1000);
    connect(&watch, &QTimer::timeout, this, &MainWindow::readSketches);
    // 哪些命令能用要问核心，所以先有一份空白文档
    const auto blank = Core::blank();
    core = blank.get();
    build();
    core = nullptr;
    style();
    later.setSingleShot(true);
    later.setInterval(60);
    connect(&later, &QTimer::timeout, this, &MainWindow::syncPanes);
    draft.setSingleShot(true);
    draft.setInterval(2000);
    connect(&draft, &QTimer::timeout, this, &MainWindow::keepDrafts);
    qApp->installEventFilter(this);
    run("file.new");
}
MainWindow::~MainWindow() { delete player; delete library; qApp->removeEventFilter(this); pages->setCore(nullptr); list->setCore(nullptr); }

// ---- 搭界面 ----

namespace {
/// 标题栏并进来以后，空白处照样能拖动窗口，双击放大
class TopBar : public QWidget {
protected:
    void mousePressEvent(QMouseEvent *e) override {
        if (Platform::name == "mac" && e->button() == Qt::LeftButton && window()->windowHandle()) window()->windowHandle()->startSystemMove();
    }
    void mouseDoubleClickEvent(QMouseEvent *) override {
        if (Platform::name != "mac") return;
        if (window()->isMaximized()) window()->showNormal(); else window()->showMaximized();
    }
};
}

void MainWindow::build() {
    const auto all = commands["commands"].toObject();
    for (auto it = all.begin(); it != all.end(); ++it) {
        const auto o = it->toObject();
        auto a = new QAction(o["title"].toString(), this);
        // commands.json 里没写键位的，用键位表里的
        a->setShortcut(o.contains("key") ? QKeySequence(o["key"].toString()) : shortcut(it.key()));
        if (o.contains("isOn")) { a->setCheckable(true); a->setChecked(o["isOn"].toBool()); }
        a->setToolTip(a->text().remove("…") + (a->shortcut().isEmpty() ? "" : "　" + a->shortcut().toString(QKeySequence::NativeText)) + (Help::say(it.key()).isEmpty() ? "" : "\n" + Help::say(it.key())));
        connect(a, &QAction::triggered, this, [this, id = it.key()] { run(id); });
        actions[it.key()] = a;
        addAction(a);
    }
    addCommands();
    for (const auto &v : commands["menus"].toArray()) {
        const auto m = v.toObject();
        auto menu = menuBar()->addMenu(m["title"].toString());
        if (m["templates"].toBool()) addTemplates(menu);
        for (const auto &id : m["items"].toArray()) id == "-" ? menu->addSeparator() : (menu->addAction(actions[id.toString()]), nullptr);
        // 打开时才查哪些亮着
        connect(menu, &QMenu::aboutToShow, this, [this, menu] {
            if (isEditing()) for (auto a : menu->actions()) if (const auto id = a->data().toString(); !id.isEmpty()) { const int s = stateOf(id); a->setChecked(s & EDU_ON); a->setEnabled(s & EDU_ENABLED); }
        });
        connect(menu, &QMenu::aboutToHide, this, [this, menu] { if (isEditing()) for (auto a : menu->actions()) if (!a->data().isNull()) a->setEnabled(true); });
    }

    auto body = new QWidget;
    auto column = new QVBoxLayout(body);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    auto bar = new TopBar;
    bar->setObjectName("bar");
    bar->setAttribute(Qt::WA_StyledBackground);
    bar->setFixedHeight(38);
    auto row = new QHBoxLayout(bar);
    row->setContentsMargins(8, 0, 8, 0);
    row->setSpacing(1);
    // 左边让开系统的窗口按钮，全屏时不用让
    lead = new QWidget;
    lead->setFixedWidth(Platform::joinTitleBar(this));
    row->addWidget(lead);
    auto button = [&](const QString &id) {
        auto b = new QToolButton;
        b->setDefaultAction(actions[id]);
        b->setFocusPolicy(Qt::TabFocus);
        b->setProperty("main", all[id]["isMain"].toBool());
        b->setToolButtonStyle(all[id]["icon"].isUndefined() ? Qt::ToolButtonTextOnly : Qt::ToolButtonIconOnly);
        b->setIconSize({15, 15});
        b->setFixedHeight(24);
        if (b->toolButtonStyle() == Qt::ToolButtonIconOnly) b->setFixedWidth(27);
        return b;
    };
    ribbon = new Ribbon([this](const QString &id) { return stateOf(id); },
                        [this](const QString &id) { const auto a = actions.value(id); return (isBoardKey(id) ? shortcut(id) : a ? a->shortcut() : QKeySequence()).toString(QKeySequence::NativeText); }, commands["home"].toObject());
    ribbon->why = [this](const QString &id) { return why(id); };
    connect(ribbon, &Ribbon::turned, this, [this] { ribbon->refresh(core); });
    connect(ribbon, &Ribbon::triggered, this, &MainWindow::trigger);
    connect(ribbon, &Ribbon::picked, this, [this](const QString &name, const QString &value) { pages->set(name.toUtf8(), value); });
    connect(ribbon, &Ribbon::insertion, this, [this](const QString &markup) { pages->insertTemplate(markup); });
    for (const auto &v : commands["toolbar"].toArray()) {
        const auto id = v.toString();
        const int before = row->count();
        if (id == "|") {
            auto line = new QWidget;
            line->setObjectName("line");
            line->setAttribute(Qt::WA_StyledBackground);
            line->setFixedSize(1, 16);
            row->addSpacing(6); row->addWidget(line); row->addSpacing(6);
        } else if (id == "tabs") row->addWidget(ribbon->tabs());
        else if (id == "<>") row->addStretch();
        else if (id == "command") {
            find = new QToolButton;
            find->setObjectName("command");
            find->setText("搜索命令　" + actions["app.search"]->shortcut().toString(QKeySequence::NativeText));
            find->setIconSize({11, 11});
            find->setToolButtonStyle(Qt::ToolButtonTextBesideIcon);
            find->setFocusPolicy(Qt::TabFocus);
            find->setFixedSize(148, 24);
            connect(find, &QToolButton::clicked, this, [this] { run("app.search"); });
            row->addSpacing(5);
            row->addWidget(find);
            updateButton = new QToolButton;
            updateButton->setObjectName("updateNotice");
            updateButton->setFocusPolicy(Qt::NoFocus);
            updateButton->setFixedHeight(24);
            updateButton->hide();
            connect(updateButton, &QToolButton::clicked, this, &MainWindow::showUpdateSheet);
            row->addSpacing(5);
            row->addWidget(updateButton);
        } else row->addWidget(button(id));
        // 题库的几页上只留不靠文档的
        if (id != "<>" && !commands["anywhere"].toArray().contains(id) && id != "command") for (int i = before; i < row->count(); ++i) if (auto w = row->itemAt(i)->widget()) editing << w;
    }
    column->addWidget(bar);
    auto wide = new QHBoxLayout;
    wide->setSpacing(0);
    auto strip = new QWidget;
    strip->setObjectName("rail");
    strip->setAttribute(Qt::WA_StyledBackground);
    strip->setFixedWidth(50);
    auto stripColumn = new QVBoxLayout(strip);
    stripColumn->setContentsMargins(3, 6, 4, 6);
    stripColumn->setSpacing(4);
    rail = new QButtonGroup(this);
    for (const QJsonValue v : commands["rail"].toArray()) {
        const auto id = v.toString();
        if (id == "<>") { stripColumn->addStretch(); continue; }
        auto b = new QToolButton;
        b->setText(all[id]["title"].toString());
        b->setToolTip(actions[id]->toolTip());
        b->setObjectName(id);
        b->setCheckable(true);
        b->setToolButtonStyle(Qt::ToolButtonTextUnderIcon);
        b->setIconSize({16, 16});
        b->setFixedSize(43, 40);
        b->setFocusPolicy(Qt::TabFocus);
        connect(b, &QToolButton::clicked, this, [this, id] { go(id); });
        rail->addButton(b);
        stripColumn->addWidget(b);
    }
    rail->buttons().first()->setChecked(true);
    wide->addWidget(strip);
    works = new QStackedWidget;
    auto desk = new QWidget;
    auto deskColumn = new QVBoxLayout(desk);
    deskColumn->setContentsMargins(0, 0, 0, 0);
    deskColumn->setSpacing(0);
    deskColumn->addWidget(ribbon);
    works->addWidget(desk);
    wide->addWidget(works, 1);
    tabs = new QTabBar;
    tabs->setObjectName("documents");
    tabs->setTabsClosable(true);
    tabs->setExpanding(false);
    tabs->setDrawBase(false);
    tabs->setFocusPolicy(Qt::NoFocus);
    // 太长的名字在 sync 里截短；让它自己截的话，只开一份时也会截
    tabs->setElideMode(Qt::ElideNone);
    // 默认至少留出两个滚动按钮的宽，只开一份时加号会离得很远
    tabs->setMinimumWidth(40);
    connect(tabs, &QTabBar::currentChanged, this, [this](int i) { if (i >= 0 && i != index) turnTo(i); });
    connect(tabs, &QTabBar::tabCloseRequested, this, [this](int i) { shut(i); });
    auto documents = new QWidget;
    documents->setObjectName("documentBar");
    documents->setAttribute(Qt::WA_StyledBackground);
    documents->setFixedHeight(31);
    auto documentRow = new QHBoxLayout(documents);
    documentRow->setContentsMargins(6, 0, 6, 0);
    documentRow->setSpacing(2);
    documentRow->addWidget(tabs);
    fresh = new QToolButton;
    fresh->setToolTip("新建文档");
    fresh->setIconSize({12, 12});
    fresh->setFixedSize(23, 23);
    fresh->setFocusPolicy(Qt::NoFocus);
    connect(fresh, &QToolButton::clicked, this, [this] { run("file.new"); });
    documentRow->addWidget(fresh);
    documentRow->addStretch(1);

    auto middle = new QHBoxLayout;
    middle->setSpacing(0);
    list = new PageList;
    pages = new PageView;
    outline = new OutlineList;
    left = new TabPane(216);
    left->add("导航", outline);
    left->add("页面", list);
    composer = new PaperPane;
    left->add("组卷", composer); // 第 2 页，从题库回来时自动翻到
    // 上次用的题库，第一次要用时才打开
    composer->bank = [this] { return bank()->data(); };
    composer->name = [this] { return now().name; };
    composer->harvest = [this] { return QJsonDocument::fromJson(core->query("questions")).object(); };
    connect(composer, &PaperPane::picked, this, [this](int paragraph) { change("outline.go", QString::number(paragraph)); pages->reveal(); pages->setFocus(); });
    // 看着输出效果时先回到编辑，不然改不了
    auto arrange = [this](const char *what, const QString &value) { if (pages->isOutput) setOutput(false); change(what, value); flush(); };
    connect(composer, &PaperPane::moved, this, [arrange](int from, int to) { arrange("questions.move", QString("%1 %2").arg(from).arg(to)); });
    connect(composer, &PaperPane::removed, this, [arrange](int n) { arrange("questions.remove", QString::number(n)); });
    connect(composer, &PaperPane::scored, this, [arrange](const QList<int> &list, double score) { QString text = QString::number(score); for (int n : list) text += QString(" %1").arg(n); arrange("questions.score", text); });
    connect(composer, &PaperPane::swapped, this, [this, arrange](int n, qint64 id) { arrange("questions.replace", QString("%1\n%2").arg(n).arg(bank()->sheetOf({id}))); });
    connect(composer, &PaperPane::settled, this, [arrange](int n, const QString &source) { arrange("questions.settle", QString("%1\n%2").arg(n).arg(source)); });
    connect(composer, &PaperPane::said, this, [this](const QString &text) { say(text); });
    connect(composer, &PaperPane::wanted, this, [this] { run("bank.open"); });
    right = new SidePane;
    across = new Ruler(Qt::Horizontal, pages);
    down = new Ruler(Qt::Vertical, pages);
    corner = new TabKind(pages);
    auto paper = new QGridLayout;
    paper->setSpacing(0);
    showing = new QWidget;
    showing->setObjectName("showing");
    showing->setAttribute(Qt::WA_StyledBackground);
    auto showingRow = new QHBoxLayout(showing);
    showingRow->setContentsMargins(12, 4, 8, 4);
    showingRow->setSpacing(6);
    showingText = new QLabel;
    showingRow->addWidget(showingText);
    showingRow->addStretch();
    for (const auto &[name, id] : {std::pair<QString, QString>{"回到编辑", "view.output"}, {"导出 PDF", "file.pdf"}}) {
        auto b = new QToolButton;
        b->setText(name);
        b->setFocusPolicy(Qt::NoFocus);
        connect(b, &QToolButton::clicked, this, [this, id = id] { trigger(id); });
        showingRow->addWidget(b);
    }
    showing->hide();
    paper->addWidget(documents, 0, 0, 1, 2);
    paper->addWidget(showing, 1, 0, 1, 2);
    paper->addWidget(corner, 2, 0);
    paper->addWidget(across, 2, 1);
    paper->addWidget(down, 3, 0);
    paper->addWidget(pages, 3, 1);
    middle->addWidget(left);
    middle->addLayout(paper, 1);
    middle->addWidget(right);
    search = new SearchBar(pages);
    sheet = new SheetWindow(this);
    finder = new Finder(body);
    deskColumn->addLayout(middle, 1);
    column->addLayout(wide, 1);
    setCentralWidget(body);

    place = new QLabel;
    hint = new QLabel;
    mode = new QLabel;
    notes = new QToolButton;
    notes->setObjectName("notes");
    connect(notes, &QToolButton::clicked, this, [this] {
        auto menu = new QMenu(this);
        menu->setAttribute(Qt::WA_DeleteOnClose);
        menu->addSection("和原文件不同的地方");
        for (const QJsonValue n : QJsonDocument::fromJson(core->query("status"))["notes"].toArray()) menu->addAction(n.toString())->setEnabled(false);
        menu->popup(notes->mapToGlobal(QPoint(0, -menu->sizeHint().height())));
    });
    statusBar()->setSizeGripEnabled(false);
    statusBar()->addWidget(place);
    statusBar()->addWidget(notes);
    tip = new QLabel;
    tip->setObjectName("tip");
    quiet.setSingleShot(true);
    connect(&quiet, &QTimer::timeout, this, [this] { tip->clear(); sync(); });
    statusBar()->addWidget(tip);
    exportNote = new QToolButton;
    exportNote->setObjectName("notes");
    exportNote->setCursor(Qt::PointingHandCursor);
    exportNote->setToolTip("点开查看提醒列表");
    exportNote->hide();
    connect(exportNote, &QToolButton::clicked, this, &MainWindow::showExportNotices);
    statusBar()->addWidget(exportNote);
    guide = new QLabel;
    guide->setObjectName("guide");
    statusBar()->addWidget(guide);
    solver = new QuestionSolver(this);
    working = new QToolButton;
    working->setObjectName("notes");
    working->setToolTip("点一下就不写了");
    working->hide();
    statusBar()->addWidget(working);
    connect(working, &QToolButton::clicked, this, [this] { solver->stop(); say("停下了，没有改动"); });
    connect(solver, &QuestionSolver::changed, this, [this] { working->setText(solver->progress() + "…　停下"); working->setVisible(solver->running()); });
    connect(solver, &QuestionSolver::finished, this, [this](Core *from, const QString &text, bool isDone) {
        if (from == core) { if (isDone) pages->refresh(false); settle(); }
        say(text, 15000);
    });
    statusBar()->addPermanentWidget(hint);
    statusBar()->addPermanentWidget(mode);
    // 缩放放在右下角，滑块每走一格放大的倍数相同
    auto scale = new QWidget;
    scale->setSizePolicy(QSizePolicy::Fixed, QSizePolicy::Preferred);
    auto scaleRow = new QHBoxLayout(scale);
    scaleRow->setContentsMargins(4, 0, 8, 0);
    scaleRow->setSpacing(4);
    slider = new QSlider(Qt::Horizontal);
    slider->setRange(int(std::log2(0.3) * 100), 200);
    slider->setFixedWidth(96);
    slider->setFocusPolicy(Qt::NoFocus);
    slider->setAccessibleName("缩放");
    connect(slider, &QSlider::valueChanged, this, [this](int v) { pages->setZoom(std::pow(2, v / 100.0)); });
    zoom = new QToolButton;
    zoom->setFixedWidth(40);
    zoom->setToolTip("适合宽度");
    zoom->setFocusPolicy(Qt::NoFocus);
    connect(zoom, &QToolButton::clicked, this, [this] { run("view.fitWidth"); });
    auto step = [&](const QString &id) {
        auto b = button(id);
        b->setIconSize({11, 11});
        b->setFixedSize(18, 18);
        b->setFocusPolicy(Qt::NoFocus);
        scaleRow->addWidget(b);
    };
    step("view.zoomOut");
    scaleRow->addWidget(slider);
    step("view.zoomIn");
    scaleRow->addWidget(zoom);
    statusBar()->addPermanentWidget(scale);
    statusBar()->setFixedHeight(25);
    connect(pages, &PageView::changed, this, &MainWindow::sync);
    connect(pages, &PageView::pageShown, this, &MainWindow::sync);
    connect(pages, &PageView::refused, this, [this](const QString &text) { say(text); });
    connect(pages, &PageView::moved, this, [this] { across->refresh(); down->refresh(); });
    connect(pages, &PageView::menuAsked, this, &MainWindow::showMenu);
    connect(pages, &PageView::spaceKey, this, [this](QChar key) {
        if (const auto id = commands["spaceKeys"][QString(key)].toString(); !id.isEmpty()) return run(id);
        const auto keys = read("keymap");
        for (auto it = keys.begin(); it != keys.end(); ++it) if (it->toString() == "space+" + QString(key) && actions.contains(it.key())) return run(it.key());
    });
    connect(pages, &PageView::boardKey, this, [this](const QString &key) {
        const auto keys = read("keymap");
        for (auto it = keys.begin(); it != keys.end(); ++it) if (isBoardKey(it.key()) && it->toString() == key) return run(it.key());
    });
    connect(pages, &PageView::acted, this, &MainWindow::settle);
    connect(pages, &PageView::escaped, this, [this] {
        if (pages->isOutput && !search->isVisible()) { setOutput(false); return settle(); }
        run(stateOf("painter.stop") & EDU_ENABLED ? "painter.stop" : "search.close");
    });
    connect(list, &PageList::currentRowChanged, pages, [this](int row) { if (row >= 0) pages->showPage(row); });
    connect(left, &TabPane::turned, this, &MainWindow::syncPanes);
    connect(right, &TabPane::turned, this, &MainWindow::syncPanes);
    connect(outline, &OutlineList::picked, this, [this](int paragraph) { change("outline.go", QString::number(paragraph)); pages->reveal(); pages->setFocus(); });
    connect(outline, &OutlineList::toggled, this, [this](int category) { change("outline.toggle", QString::number(category)); });
    connect(right, &SidePane::changed, this, [this](const QString &form, const QString &id, const QString &value) { change(("form." + form + "." + id).toUtf8(), value); });
    connect(right, &SidePane::insertion, this, [this](const QString &markup) { pages->insertTemplate(markup); pages->setFocus(); });
    for (auto r : {across, down}) connect(r, &Ruler::changed, this, &MainWindow::change);
    connect(corner, &TabKind::changed, this, &MainWindow::change);
    connect(corner, &TabKind::more, this, [this] { run("layout.tabs"); });
    connect(search, &SearchBar::changed, this, [this](const QByteArray &name, const QString &value) { change(name, value); if (name == "search.show") pages->reveal(search->size()); });
    connect(search, &SearchBar::triggered, this, &MainWindow::run);
    connect(sheet, &SheetWindow::changed, this, [this](const QString &id, const QString &value) { change(("form.sheet." + id).toUtf8(), value); });
    connect(sheet, &SheetWindow::asked, this, &MainWindow::ask);
    connect(sheet, &SheetWindow::closed, this, [this] { run("sheet.close"); });
    start = new StartPanel(commands["start"].toObject(), pages);
    start->hide();
    connect(start, &StartPanel::triggered, this, &MainWindow::trigger);
    connect(start, &StartPanel::declined, this, [this] { actions["view.start"]->setChecked(false); run("view.start"); say("已收起。要再显示，点菜单“显示 › 白纸上的开头提示”", 8000); });
    mathGuide = new MathGuide([this](const QString &id) { const auto a = actions.value(id); return (a ? a->shortcut() : shortcut(id)).toString(QKeySequence::NativeText); }, pages);
    connect(mathGuide, &MathGuide::insertion, this, [this](const QString &markup) { pages->insertTemplate(markup); pages->setFocus(); });
    connect(mathGuide, &MathGuide::declined, this, [this] { actions["view.mathGuide"]->setChecked(false); run("view.mathGuide"); say("已收起。要再显示，点菜单“显示 › 打数学时的小抄”", 8000); });
    connect(pages, &PageView::moved, this, [this] { syncStart(); syncMathGuide(); });
    QFile switches(Storage::path("界面.json"));
    if (Storage::isOn() && switches.open(QFile::ReadOnly)) {
        const auto old = QJsonDocument::fromJson(switches.readAll()).object();
        for (const QJsonValue id : commands["kept"].toArray()) if (old[id.toString()].isBool()) actions[id.toString()]->setChecked(old[id.toString()].toBool());
    }
    showKept();
    connect(finder, &Finder::chosen, this, [this](const QString &id) {
        pages->setFocus();
        if (const auto reason = why(id); !reason.isEmpty()) say(reason); else if (!id.isEmpty()) trigger(id);
    });
    updateClient = new Updater(this);
    if (const auto a = actions.value("app.autoUpdate")) a->setChecked(updateClient->autoCheck());
    updateTimer.setSingleShot(true);
    connect(&updateTimer, &QTimer::timeout, this, [this] { updateClient->checkAuto(); });
    connect(updateClient, &Updater::updateAvailable, this, [this](const Updater::Release &r, bool isManual) {
        updateButton->setText("有新版 " + r.version);
        updateButton->show();
        if (isManual) {
            showUpdateSheet();
        }
    });
    connect(updateClient, &Updater::upToDate, this, [this] {
        updateButton->hide();
        showUpdateSheet();
        updateSheet->showUpToDate(updateClient->version());
        if (isEditing()) say("当前已是最新版 " + updateClient->version());
    });
    connect(updateClient, &Updater::checkFailed, this, [this](const QString &err) {
        showUpdateSheet();
        updateSheet->showError(err);
        if (isEditing()) say("检查更新失败：" + err, 8000);
    });
    connect(updateClient, &Updater::readyToInstall, this, &MainWindow::beginInstallUpdate);
    pages->setFocus();
}

/// 核心里的命令。名字取功能区里写的，快捷键取 keymap.json
void MainWindow::addCommands() {
    std::function<void(const QJsonValue &)> walk = [&](const QJsonValue &v) {
        for (const auto &c : v.toArray()) walk(c);
        const auto o = v.toObject();
        if (o.isEmpty()) return;
        const auto id = o["id"].toString();
        if (!id.isEmpty() && !actions.contains(id) && core->commandState(id.toUtf8())) {
            auto a = new QAction(o["title"].toString(), this);
            a->setCheckable(true);
            a->setData(id);
            if (!isBoardKey(id)) a->setShortcut(shortcut(id));
            connect(a, &QAction::triggered, this, [this, id] { run(id); });
            actions[id] = a;
            addAction(a);
        }
        for (auto part : {"groups", "items", "stack", "row", "menu"}) walk(o[part]);
    };
    const auto config = read("ribbon");
    walk(config["tabs"]);
    walk(config["drawMenu"]);
}

/// 看输出效果时也能用的：打印、查找这些不改内容的
static bool anytime(const QString &id) { return id.startsWith("show.") || id.startsWith("sheet.") || id == "file.print" || id.startsWith("play.") || id == "edit.find" || id == "edit.findNext" || id == "edit.findPrevious" || id == "search.organize"; }

int MainWindow::stateOf(const QString &id) const {
    const bool isOutput = pages && pages->isOutput;
    if (id.startsWith("edition.")) { const int s = core->commandState(id.toUtf8()); return isOutput ? s : s & ~EDU_ON; }
    if (commands["commands"].toObject().contains(id) && !core->commandState(id.toUtf8())) {
        const auto a = actions[id];
        return EDU_KNOWN | (a->isEnabled() ? EDU_ENABLED : 0) | (a->isChecked() ? EDU_ON : 0);
    }
    const int s = core->commandState(id.toUtf8());
    // 看输出效果时不能改内容，只能改显示什么
    return isOutput && !anytime(id) ? s & ~EDU_ENABLED : s;
}

void MainWindow::addTemplates(QMenu *menu) {
    for (const auto &tab : read("ribbon")["tabs"].toArray()) for (const auto &g : tab.toObject()["groups"].toArray()) {
        QMenu *group = nullptr;
        for (const auto &i : g.toObject()["items"].toArray()) for (const auto &v : i.toObject()["gallery"].toArray()) {
            const auto t = v.toObject();
            if (!t["text"].toString().startsWith('$')) continue;
            if (!group) group = menu->addMenu(g.toObject()["title"].toString());
            const auto id = "template." + t["title"].toString();
            auto a = group->addAction(t["title"].toString());
            a->setShortcut(shortcut(id));
            connect(a, &QAction::triggered, this, [this, id] { run(id); });
            actions[id] = a;
            templates[id] = t["text"].toString();
        }
        // 符号没有菜单，只有配了快捷键的才登记
        for (const auto &i : g.toObject()["items"].toArray()) for (const auto &v : i.toObject()["symbols"].toArray()) {
            const auto id = "symbol." + v.toString();
            const auto keys = shortcut(id);
            if (keys.isEmpty() || actions.contains(id)) continue;
            auto a = new QAction(v.toString(), this);
            a->setShortcut(keys);
            connect(a, &QAction::triggered, this, [this, id] { run(id); });
            addAction(a);
            actions[id] = a;
            templates[id] = "$\\" + v.toString() + " $";
        }
    }
}

void MainWindow::style() {
    setStyleSheet(Theme::sheet());
    const auto all = commands["commands"].toObject();
    for (auto it = all.begin(); it != all.end(); ++it) if (it->toObject().contains("icon")) actions[it.key()]->setIcon(Theme::icon(it->toObject()["icon"].toString()));
    for (auto b : rail->buttons()) b->setIcon(Theme::icon(all[b->objectName()].toObject()["icon"].toString()));
    fresh->setIcon(Theme::icon("plus"));
    find->setIcon(Theme::icon("search"));
    ribbon->repaintIcons();
    if (updateSheet) updateSheet->setStyleSheet(Theme::sheet());
    if (!core) return;
    right->repaint();
    sheet->repaint();
    ribbon->refresh(core);
    syncPanes();
}
void MainWindow::changeEvent(QEvent *event) {
    // 系统切换浅色、深色
    if (event->type() == QEvent::ThemeChange) style();
    if (event->type() == QEvent::WindowStateChange && lead) lead->setVisible(!isFullScreen());
    QMainWindow::changeEvent(event);
}

void MainWindow::sync() {
    if (!core) return;
    const auto s = core->state();
    const int page = pages->currentPage(), count = pages->isOutput ? core->outputPages() : s.pages;
    setWindowTitle(now().name + "[*]");
    setWindowModified(s.isModified);
    tabs->setTabText(index, tabs->fontMetrics().elidedText(now().name, Qt::ElideMiddle, 200) + (s.isModified ? " •" : ""));
    tabs->setTabToolTip(index, now().name);
    // 标签栏自己要的宽度里算了两个滚动按钮，只开一两份时加号会离得很远
    tabs->setMaximumWidth(tabs->sizeHint().width());
    zoom->setText(QString::number(qRound(pages->zoom() * 100)) + "%");
    { const QSignalBlocker still(slider); slider->setValue(qRound(std::log2(pages->zoom()) * 100)); }
    const auto status = QJsonDocument::fromJson(core->query("status")).object();
    place->setText(QString("第 %1 / %2 页　%3　│　%4　%5").arg(page + 1).arg(count).arg(status["paper"].toString(), pages->isOutput ? status["edition"].toString() + "输出效果" : status["kind"].toString(), status["place"].toString()));
    const auto noted = status["notes"].toArray().size();
    notes->setText(QString("有 %1 类内容要留意").arg(noted));
    notes->setVisible(noted > 0);
    hint->setText(QJsonDocument::fromJson(core->query("look"))["cell"].toString());
    mode->setText(pages->isDrawing() ? "画图" : s.isMath ? "数学" : "常规");
    mode->setStyleSheet("font-weight:600;color:" + Theme::color(pages->isDrawing() ? "accent" : s.isMath ? "mathAid" : "ink").name());
    actions["question.solve"]->setEnabled(!pages->isOutput && core->commandState("question.cancel") & EDU_ENABLED);
    actions["edit.undo"]->setEnabled(s.canUndo && !pages->isOutput);
    actions["edit.redo"]->setEnabled(s.canRedo && !pages->isOutput);
    for (auto id : {"edit.cut", "edit.copy", "edit.copyLatex"}) actions[id]->setEnabled(s.hasSelection);
    if (pages->isDrawing()) actions["edit.copyLatex"]->setEnabled(false);
    ribbon->refresh(core);
    across->refresh();
    down->refresh();
    list->mark(page);
    showing->setVisible(pages->isOutput);
    showingText->setText("正在看" + status["edition"].toString() + "的输出效果，这里不能改字");
    // 有话要说时先让它说完；开头的卡片在时不用再提示
    syncStart();
    syncMathGuide();
    const bool isQuiet = tip->text().isEmpty() && !pages->isOutput && start->isHidden() && actions["view.tips"]->isChecked();
    guide->setText(isQuiet ? Help::tip(QJsonDocument::fromJson(core->query("tip")).object()) : QString());
    if (!later.isActive()) later.start();
    if (s.isModified && Storage::isOn()) draft.start();
}
void MainWindow::syncStart() {
    const bool isWanted = core && index >= 0 && actions["view.start"]->isChecked() && !pages->isOutput && now().path.isEmpty() && !core->query("blank").isEmpty();
    if (isWanted) {
        // 放在第一行下面，让出正在打字的地方
        const auto paper = pages->pageRect(0);
        start->adjustSize();
        start->move(int(paper.center().x() - start->width() / 2.0), int(paper.top() + 130 * pages->zoom()));
    }
    start->setVisible(isWanted);
}
void MainWindow::syncMathGuide() {
    const bool isWanted = core && index >= 0 && actions["view.mathGuide"]->isChecked() && !pages->isOutput && !pages->isDrawing() && core->state().isMath;
    mathGuide->setVisible(isWanted && mathGuide->place(QRect(pages->viewport()->pos(), pages->viewport()->size()), pages->caretRect().toAlignedRect()));
}
void MainWindow::showKept() {
    auto isOn = [this](const char *id) { return actions[id]->isChecked(); };
    left->setVisible(isOn("view.leftPanel"));
    right->setVisible(isOn("view.rightPanel"));
    for (QWidget *w : std::initializer_list<QWidget *>{across, down, corner}) w->setVisible(isOn("view.ruler"));
    ribbon->setShown("home", isOn("view.home"));
    syncStart();
    syncMathGuide();
}
void MainWindow::keepSwitches() {
    if (!Storage::isOn()) return;
    QJsonObject out;
    for (const QJsonValue id : commands["kept"].toArray()) out[id.toString()] = actions[id.toString()]->isChecked();
    QDir().mkpath(Storage::path(""));
    QSaveFile f(Storage::path("界面.json"));
    if (!f.open(QFile::WriteOnly) || f.write(QJsonDocument(out).toJson()) < 0 || !f.commit()) say("界面开关没有存下来：" + f.errorString());
}
void MainWindow::syncPanes() {
    if (!core) return;
    list->refresh();
    if (outline->isVisible()) outline->show(QJsonDocument::fromJson(core->query("outline")).object());
    if (composer->isVisible()) composer->show(QJsonDocument::fromJson(core->query("paper")).object());
    right->refresh(core);
    corner->update();
}
void MainWindow::flush() { later.stop(); syncPanes(); }

void MainWindow::settle() {
    if (!core) return;
    sheet->refresh(core);
    search->refresh(core);
    if (const auto problem = Storage::write(*core); !problem.isEmpty()) say("没有存下来：" + problem);
    else if (const auto text = QString::fromUtf8(core->query("message")); !text.isEmpty()) say(text);
    sync();
}
void MainWindow::change(const QByteArray &name, const QString &value) {
    auto hides = [this] { return QJsonDocument::fromJson(core->query("look"))["hides"].toBool(); };
    const bool wasHiding = hides();
    pages->setQuietly(name, value);
    // 在“整卷”里隐藏了内容，马上切到输出效果看；都显示了就回到编辑
    if (hides() != wasHiding && (wasHiding ? pages->isOutput : name.startsWith("form.document."))) setOutput(!wasHiding);
    settle();
}
void MainWindow::say(const QString &text, int milliseconds) { tip->setText(text); tip->setToolTip(text); guide->clear(); quiet.start(milliseconds); }
QString MainWindow::why(const QString &id) const {
    const int s = stateOf(id);
    if (!(s & EDU_KNOWN) || s & EDU_ENABLED) return {};
    return pages->isOutput && !anytime(id) ? Help::outputWhy() : Help::why(id, pages->isDrawing());
}

void MainWindow::solve() {
    if (pages->isOutput) setOutput(false);
    if (!(core->commandState("question.cancel") & EDU_ENABLED)) return say("先把光标放在一道题里");
    auto settings = Ai::Settings::load(BankWindow::aiFile);
    if (!settings.isReady() && !solver->askHook) {
        if (askService) askService(); else AiSheet(this, BankWindow::aiFile).exec();
        settings = Ai::Settings::load(BankWindow::aiFile);
        if (!settings.isReady()) return say("要先填好 AI 服务的密钥，才能写解析");
    }
    QString why;
    if (!solver->start(now().core, settings, &why)) say(why, 8000);
}

// ---- 命令 ----

void MainWindow::zoomBy(int step) {
    static const double stops[] = {0.3, 0.5, 0.67, 0.75, 0.9, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4};
    const double now = pages->zoom();
    double next = now;
    if (step > 0) { for (double s : stops) if (s > now + 0.005) { next = s; break; } }
    else for (double s : stops) if (s < now - 0.005) next = s;
    pages->setZoom(next);
}

void MainWindow::setOutput(bool isOn) {
    actions["view.output"]->setChecked(isOn);
    pages->isOutput = now().isOutput = isOn;
    pages->refresh(false);
}

/// 去掉路径里的链接。文件已经挪走时，照还在的那一级上级算，不然 /var 和 /private/var 会当成两处
static QString settled(const QString &path) {
    const QFileInfo info(path);
    if (info.exists()) return info.canonicalFilePath();
    const auto above = info.absolutePath();
    return above == info.absoluteFilePath() ? above : QDir(settled(above)).filePath(info.fileName());
}
void MainWindow::follow(const QString &from, const QString &to) {
    for (int i = 0; i < all.size(); ++i) {
        auto &s = all[i];
        bool isMoved = false;
        for (auto place : {&s.path, &s.source}) {
            if (place->isEmpty()) continue;
            const auto now = settled(*place);
            if (now != from && !now.startsWith(from + "/")) continue;
            *place = to + now.mid(from.size());
            s.name = QFileInfo(*place).completeBaseName();
            s.kept = 0;
            isMoved = true;
        }
        if (isMoved) tabs->setTabText(i, tabs->fontMetrics().elidedText(s.name, Qt::ElideMiddle, 200) + (s.core->state().isModified ? " •" : ""));
    }
    settle();
}
BankWindow *MainWindow::bank() {
    if (!library) {
        library = new BankWindow({}, works);
        works->addWidget(library);
        connect(library, &BankWindow::documentReady, this, [this](std::shared_ptr<Core> made, const QString &name) { add({made, {}, name}); go("go.edit"); left->turn(2); flush(); });
        connect(library, &BankWindow::fileOpened, this, [this](const QString &file) { open(file); });
        connect(library, &BankWindow::lessonCreated, this, [this](const QString &file) { if (open(file)) run("file.lesson"); });
        connect(library, &BankWindow::fileMoved, this, &MainWindow::follow);
        connect(library, &BankWindow::documentAsked, this, [this] { go("go.edit"); });
        connect(library, &BankWindow::questionsWanted, this, [this](const Bank::Ids &ids) { insertQuestions(library->sheetOf(ids), int(ids.size())); });
        connect(library, &BankWindow::turned, this, [this](int page) {
            static const QHash<int, QString> names{{BankWindow::Browse, "bank.open"}, {BankWindow::Material, "bank.files"}, {BankWindow::Import, "bank.import"}, {BankWindow::Settings, "bank.settings"}};
            if (!isEditing()) for (auto b : rail->buttons()) if (b->objectName() == names[page]) b->setChecked(true);
        });
    }
    return library;
}
bool MainWindow::isEditing() const { return !works || works->currentIndex() == 0; }
int MainWindow::questionCount() const {
    int n = 0;
    for (const QJsonValue e : QJsonDocument::fromJson(core->query("paper"))["entries"].toArray()) n += e["category"].toInt() > 0;
    return n;
}
void MainWindow::go(const QString &id) {
    static const QHash<QString, BankWindow::Page> to{{"bank.open", BankWindow::Browse}, {"bank.files", BankWindow::Material}, {"bank.import", BankWindow::Import}, {"bank.settings", BankWindow::Settings}};
    const auto page = to.constFind(id);
    showWork(page == to.constEnd());
    if (page != to.constEnd()) { bank()->setDocument(now().name, questionCount()); bank()->turn(*page); }
    for (auto b : rail->buttons()) if (b->objectName() == id) b->setChecked(true);
}
/// 换到“编辑”或者题库。不在“编辑”时，改文档的命令都关掉，快捷键也就不会改到看不见的文档
void MainWindow::showWork(bool isDesk) {
    if (isDesk == isEditing()) { if (isDesk) pages->setFocus(); return; }
    if (!isDesk) bank();
    works->setCurrentIndex(isDesk ? 0 : 1);
    statusBar()->setVisible(isDesk);
    for (auto w : std::as_const(editing)) w->setVisible(isDesk);
    const auto kept = commands["anywhere"].toArray();
    for (auto it = actions.begin(); it != actions.end(); ++it) if (!kept.contains(it.key())) it.value()->setEnabled(isDesk);
    if (!isDesk) return works->currentWidget()->setFocus();
    pages->setFocus();
    settle();
    flush();
}
/// 题库里选中的题放进正在编辑的文档。看着输出效果时先回到编辑，不然放不进去
void MainWindow::insertQuestions(const QString &sheet, int count) {
    if (pages->isOutput) setOutput(false);
    const int before = questionCount();
    change("questions.insert", sheet);
    const int after = questionCount();
    library->setDocument(now().name, after);
    if (after == before) return library->say(pages->isDrawing() ? "文档里正在画图，先点一下正文再放" : "没有放进去", true);
    left->turn(2);
    library->say(QString("放进“%1”了，%2 道").arg(now().name).arg(count));
}
void MainWindow::trigger(const QString &id) { if (const auto a = actions.value(id)) a->trigger(); }

void MainWindow::run(const QString &id) {
    static const QHash<QString, int> panes{{"page.setup", SidePane::Document}, {"page.header", SidePane::Document}, {"page.number", SidePane::Document}, {"section.setup", SidePane::Document},
                                           {"para.dialog", SidePane::Paragraph}, {"question.dialog", SidePane::Paragraph}, {"style.template", SidePane::Template}};
    if (id == "file.new") { add({Core::blank(), {}, "未命名"}); showWork(true); rail->buttons().first()->setChecked(true); }
    else if (id == "file.open") { for (const auto &file : QFileDialog::getOpenFileNames(this, "打开", folder(), "支持的文件 (*.edudoc *.wsd *.tpl *.docx *.psq);;EduPaper 文档 (*.edudoc);;EE 文档 (*.wsd *.tpl);;Word 文档 (*.docx);;题目包 (*.psq);;所有文件 (*)")) open(file); }
    else if (id == "file.sample") {
        QString error;
        std::shared_ptr<Core> made = Core::paper(QJsonDocument(Samples::sheet()).toJson(), &error);
        if (!made) return say("示例卷没有打开：" + error);
        add({made, {}, "示例卷"});
        showWork(true);
        rail->buttons().first()->setChecked(true);
        if (left->isVisible()) { left->turn(2); flush(); }
    }
    else if (id.startsWith("guide.")) { Guides::show(this, commands["commands"][id]["page"].toString()); return; }
    else if (id == "file.close") { shut(index); return; }
    else if (id == "file.save") save(false);
    else if (id == "file.saveAs") save(true);
    else if (id == "file.pdf") change("export", "pdf");
    else if (id == "file.word") change("export", "docx");
    else if (id == "file.wsd") exportWsd();
    else if (id == "file.backups") QDesktopServices::openUrl(QUrl::fromLocalFile(Storage::path("原件备份")));
    else if (commands["rail"].toArray().contains(id)) return go(id == "bank.open" && !isEditing() && library->at() == BankWindow::Browse ? QString("go.edit") : id); // 已经在题库了，再按一次快捷键就回到文档
    else if (id == "question.solve") return solve();
    else if (id == "bank.collect") {
        const auto harvest = QJsonDocument::fromJson(core->query("questions")).object();
        if (harvest["questions"].toArray().isEmpty()) { go("go.edit"); return say("还没有标好的试题。先用“试题 › 批量识别”"); }
        go("bank.open");
        bank()->collect(harvest, QFileInfo(now().name).completeBaseName(), now().path.isEmpty() ? now().source : now().path);
        return;
    }
    else if (id == "app.search") return showFinder();
    else if (id == "app.checkUpdate") {
        showUpdateSheet();
        updateSheet->showChecking();
        updateClient->checkManual();
        return;
    }
    else if (id == "app.autoUpdate") {
        updateClient->setAutoCheck(actions[id]->isChecked());
        return;
    }
    else if (id == "view.zoomIn") zoomBy(1);
    else if (id == "view.zoomOut") zoomBy(-1);
    else if (id == "view.fitWidth") pages->fit(false);
    else if (id == "view.fitPage") pages->fit(true);
    else if (id == "view.previousPage") pages->showPage(pages->currentPage() - 1);
    else if (id == "view.nextPage") pages->showPage(pages->currentPage() + 1);
    else if (commands["kept"].toArray().contains(id)) { showKept(); keepSwitches(); pages->setFocus(); }
    else if (panes.contains(id)) {
        actions["view.rightPanel"]->setChecked(true);
        right->setVisible(true);
        right->turn(panes[id]);
    }
    else if (id == "view.aid" || id == "view.marks" || id == "view.guides") {
        pages->hints = (actions["view.aid"]->isChecked() ? EDU_AID : 0) | (actions["view.marks"]->isChecked() ? EDU_MARKS : 0) | (actions["view.guides"]->isChecked() ? EDU_GUIDES : 0);
        pages->refresh(false);
    }
    else if (id == "view.output") setOutput(actions[id]->isChecked());
    else if (id == "view.appearance") QGuiApplication::styleHints()->setColorScheme(Theme::isDark() ? Qt::ColorScheme::Light : Qt::ColorScheme::Dark);
    // 改了显示哪些内容，马上切到输出效果看；全部显示时回到编辑
    else if (id.startsWith("show.") && id != "show.hidden") {
        pages->runAnyway(id.toUtf8());
        setOutput(QJsonDocument::fromJson(core->query("look"))["hides"].toBool());
    }
    // 点一版就看它的输出效果，再点一次回到编辑
    else if (id.startsWith("edition.")) {
        const bool isShowing = stateOf(id) & EDU_ON;
        pages->runAnyway(id.toUtf8());
        setOutput(!isShowing);
    }
    else if (id == "insert.table") ribbon->askTable(true);
    else if (id == "insert.image") insertPictures(QFileDialog::getOpenFileNames(this, "插入图片", folder(), "图片和 GeoSketch 画板 (*.png *.jpg *.jpeg *.gif *.bmp *.emf *.wmf *.geosketch)"));
    else if (id == "insert.video" || id == "insert.audio") {
        const bool isVideo = id == "insert.video";
        const auto types = (isVideo ? MediaView::videoTypes() : MediaView::audioTypes()).join(" *.");
        insertMedia(QFileDialog::getOpenFileName(this, isVideo ? "插入视频" : "插入音频", folder(), (isVideo ? "视频 (*." : "音频 (*.") + types + ")"), isVideo);
    }
    else if (id == "play.start" || id == "play.current") { play(id == "play.start" ? 0 : pages->currentPage()); return; }
    else if (id == "insert.canvas") { pages->run(id.toUtf8()); ribbon->show("draw"); pages->setFocus(); }
    else if (id == "draw.geosketch") sendSketch();
    else if (id == "draw.saveSketch") {
        pages->run(id.toUtf8());
        const auto bytes = core->query("exported");
        const auto file = bytes.isEmpty() ? QString() : pickTarget("存成 GeoSketch 画板", folder() + "/" + now().name + "-图形.geosketch", "GeoSketch 画板 (*.geosketch)");
        if (!file.isEmpty() && put(this, file, bytes, "存不成画板。")) say("已存为 " + QFileInfo(file).fileName());
    }
    else if (id == "edit.copy" || id == "edit.cut") {
        if (!core->state().hasSelection) return;
        QApplication::clipboard()->setMimeData(copied());
        if (id == "edit.cut") pages->run("edit.cut");
    }
    else if (id == "edit.copyLatex") { if (core->state().hasSelection) QApplication::clipboard()->setText(QString::fromUtf8(core->query("copy.latex"))); }
    else if (id == "edit.paste") paste(QApplication::clipboard()->mimeData());
    else if (id == "edit.pasteOriginal") paste(QApplication::clipboard()->mimeData(), Original);
    else if (id == "edit.pasteMarked") { if (!pages->isOutput) pages->set("paste.marked", QApplication::clipboard()->text()); }
    else if (id == "edit.pasteText") paste(QApplication::clipboard()->mimeData(), TextOnly);
    else if (id == "search.close") { pages->runAnyway(id.toUtf8()); pages->setFocus(); }
    else if (id == "edit.find" || id == "edit.replace") { pages->runAnyway(id.toUtf8()); settle(); return search->begin(id == "edit.replace"); }
    else if (id == "edit.findNext" || id == "edit.findPrevious" || (id == "search.replaceOne" && !pages->isOutput)) {
        if (!pages->runAnyway(id.toUtf8())) QApplication::beep();
        pages->reveal(search->isVisible() ? search->size() : QSize());
    }
    else if (templates.contains(id)) pages->insertTemplate(templates[id]);
    // 窗口在看输出效果时也能开
    else if (anytime(id)) pages->runAnyway(id.toUtf8());
    else {
        // 按快捷键时按钮的提示看不到，在状态栏里说
        const auto reason = why(id);
        pages->run(id.toUtf8());
        if (!reason.isEmpty()) { settle(); return say(reason); }
    }
    settle();
}

// ---- 剪贴板和图片 ----

/// 本软件自己的格式，带着公式、表格、配图
static const char *const shapesType = "application/x-papersmith-shapes";


QMimeData *MainWindow::copied() const {
    // 画布里拷贝图形，GeoSketch 也能粘贴
    if (const auto shapes = core->query("copy.shapes"); !shapes.isEmpty()) {
        auto data = new QMimeData;
        data->setData(shapesType, shapes);
        if (const auto sketch = core->query("copy.sketch"); !sketch.isEmpty()) data->setData(Platform::sketchType, sketch);
        return data;
    }
    return Clipboard::copied(*core);
}
void MainWindow::paste(const QMimeData *data, Paste how) {
    if (!data || pages->isOutput) return;
    if (how != TextOnly && data->hasFormat(shapesType)) return pages->set("paste.shapes", QString::fromUtf8(data->data(shapesType)));
    if (how != TextOnly && data->hasFormat(Platform::sketchType)) return pages->set("insert.sketch", QString::fromUtf8(data->data(Platform::sketchType)));
    if (how != TextOnly && data->hasFormat(Clipboard::fragment)) return pages->set(how == Original ? "paste.original" : "paste.fragment", QString::fromUtf8(data->data(Clipboard::fragment)));
    if (how != TextOnly && Clipboard::pasteRich(*pages, *data, how == Original)) return;
    QStringList files;
    for (const auto &url : data->urls()) if (url.isLocalFile()) files << url.toLocalFile();
    if (how != TextOnly && !files.isEmpty()) return insertPictures(files);
    if (how != TextOnly && data->hasImage() && !data->hasText()) {
        const auto image = data->imageData().value<QImage>();
        QByteArray png;
        QBuffer buffer(&png);
        buffer.open(QBuffer::WriteOnly);
        image.save(&buffer, "PNG");
        insertPicture(png, image.dotsPerMeterX() * 0.0254);
        return;
    }
    if (data->hasText()) pages->set("paste.text", data->text());
}
bool MainWindow::insertPicture(const QByteArray &bytes, double dotsPerInch) {
    if (pages->isOutput) return false;
    pages->set("insert.picture", QString::number(dotsPerInch > 0 ? dotsPerInch : 96) + " " + QString::fromLatin1(bytes.toBase64()));
    return true;
}
void MainWindow::insertPictures(const QStringList &files) {
    for (const auto &file : files) {
        QFile f(file);
        if (!f.open(QFile::ReadOnly)) { say("读不出 " + QFileInfo(file).fileName()); continue; }
        const auto bytes = f.readAll();
        if (file.endsWith(".geosketch", Qt::CaseInsensitive)) { pages->set("insert.sketch", QString::fromUtf8(bytes)); continue; }
        // 图片里写了多大就按多大放，没写按 96
        insertPicture(bytes, QImage::fromData(bytes).dotsPerMeterX() * 0.0254);
    }
}

// ---- 播放 ----

bool MainWindow::insertMedia(const QString &file, bool isVideo) {
    if (file.isEmpty() || pages->isOutput) return false;
    QString error;
    const auto value = mediaValue(file, isVideo, &error);
    if (value.isEmpty()) { say(error); return false; }
    pages->set("insert.media", value);
    return true;
}

Player *MainWindow::play(int page) {
    if (player) return player;
    player = new Player(std::make_shared<DocumentSource>(now().core, folder()), page);
    player->setAttribute(Qt::WA_DeleteOnClose);
    player->makeMedia = mediaWidget;
    // 停在哪一页，回来就看哪一页
    connect(player, &Player::finished, this, [this](int page) { if (page >= 0) pages->showPage(page); activateWindow(); pages->setFocus(); });
    if (beginPlay) beginPlay(player); else player->begin(screen());
    return player;
}

// ---- GeoSketch ----

/// 在 GeoSketch 里打开选中的图形；在那边存盘，这里的图跟着变
void MainWindow::sendSketch() {
    if (!pages->run("draw.geosketch")) return;
    const auto group = QJsonDocument::fromJson(core->query("sent")).object();
    if (group.isEmpty()) return;
    const auto place = QDir::tempPath() + "/EduPaper-画板";
    const auto text = group["sketch"].toString();
    QString file;
    // GeoSketch 对已经开着的文件只切过去、不重读。内容没变才用原来的文件；这边改过的另写一份，免得那边拿旧的存回来
    sent.removeIf([&](const SentSketch &s) {
        if (s.core.lock() != now().core || s.group["figure"] != group["figure"] || s.group["group"] != group["group"]) return false;
        QFile old(s.file);
        if (s.group["sketch"].toString() == text && old.open(QFile::ReadOnly) && QString::fromUtf8(old.readAll()) == text) file = s.file;
        return true;
    });
    if (file.isEmpty()) {
        file = QString("%1/%2 %3.geosketch").arg(place, group["figure"].toString(), QUuid::createUuid().toString(QUuid::WithoutBraces).left(8));
        QFile out(file);
        const auto bytes = text.toUtf8();
        if (!QDir().mkpath(place) || !out.open(QFile::WriteOnly) || out.write(bytes) != bytes.size()) return say("写不了临时文件：" + out.errorString());
    }
    sent.append({now().core, file, group});
    watch.start();
    const bool isOpen = openSketch(file);
    // 画板先变成连着数据的一组时有话要说，留着那句
    if (const auto text = QString::fromUtf8(core->query("message")); isOpen) say(text.isEmpty() ? "已在 GeoSketch 里打开。改完存盘，这里的图会跟着变" : text);
    else say("没有找到 GeoSketch。装好并打开过一次以后再试，或用“存成 GeoSketch 画板”");
}
void MainWindow::readSketches() {
    /// 不用再看了的返回 true
    auto isDone = [this](SentSketch &s) {
        const auto owner = s.core.lock();
        if (!owner) return true;
        QFile f(s.file);
        if (!f.open(QFile::ReadOnly)) return false;
        const auto text = QString::fromUtf8(f.readAll());
        // 那边正写到一半的，下次再看
        if (text == s.group["sketch"].toString() || !QJsonDocument::fromJson(text.toUtf8()).isObject()) return false;
        s.group["sketch"] = text;
        const auto value = QString::fromUtf8(QJsonDocument(s.group).toJson(QJsonDocument::Compact));
        if (owner.get() != core) return !owner->set("draw.sketch", value);
        const bool isKept = pages->setQuietly("draw.sketch", value);
        settle();
        return !isKept;
    };
    for (int i = int(sent.size()) - 1; i >= 0; --i) if (isDone(sent[i])) sent.removeAt(i);
    if (sent.isEmpty()) watch.stop();
}

void MainWindow::showMenu(QPoint at) {
    auto menu = new QMenu(this);
    menu->setAttribute(Qt::WA_DeleteOnClose);
    const auto config = read("ribbon");
    auto fill = [&](const QJsonArray &items) {
        for (const QJsonValue i : items) {
            const auto id = i["id"].toString();
            if (id.isEmpty()) { menu->addSeparator(); continue; }
            const int s = stateOf(id);
            if (!(s & EDU_KNOWN)) continue;
            auto a = menu->addAction(i["title"].toString(), this, [this, id] { run(id); });
            a->setCheckable(s & EDU_ON);
            a->setChecked(s & EDU_ON);
            a->setEnabled(s & EDU_ENABLED);
            if (const auto known = actions.value(id)) a->setShortcut(known->shortcut());
        }
    };
    if (pages->isDrawing()) { fill(config["drawMenu"].toArray()); return menu->popup(at); }
    for (auto id : {"edit.cut", "edit.copy", "edit.paste"}) menu->addAction(actions[id]);
    menu->addSeparator();
    if (stateOf("table.delete") & EDU_ENABLED) fill(config["tableMenu"].toArray());
    fill(config["contextMenu"].toArray());
    menu->popup(at);
}

/// 菜单、功能区里有名字的命令都能搜到
void MainWindow::showFinder() {
    QVector<Finder::Entry> entries;
    QSet<QString> common;
    std::function<void(const QJsonValue &)> walk = [&](const QJsonValue &v) {
        for (const auto &c : v.toArray()) walk(c);
        const auto o = v.toObject();
        if (o.contains("id")) common << o["id"].toString();
        for (auto part : {"groups", "items", "stack", "menu"}) if (o.contains(part)) walk(o[part]);
    };
    walk(commands["home"]);
    for (auto it = actions.begin(); it != actions.end(); ++it) {
        if (!isEditing() && !it.value()->isEnabled()) continue;
        const auto reason = why(it.key());
        if (it.key() == "app.search" || !(templates.contains(it.key()) || stateOf(it.key()) & EDU_ENABLED || !reason.isEmpty())) continue;
        // 符号没有按钮，名字只写在 help.json
        const bool isSymbol = it.key().startsWith("symbol.");
        entries.append({it.key(), isSymbol ? Help::say(it.key()) : it.value()->text().remove("…"), it.value()->shortcut().toString(QKeySequence::NativeText), isSymbol ? QString() : Help::say(it.key()), Help::words(it.key()), reason, common.contains(it.key())});
    }
    std::sort(entries.begin(), entries.end(), [](const auto &a, const auto &b) { return a.title.localeAwareCompare(b.title) < 0; });
    finder->begin(entries);
}

/// 很快地连按两下 Control，中间没有按别的键
bool MainWindow::eventFilter(QObject *object, QEvent *event) {
#ifdef Q_OS_MACOS
    const int control = Qt::Key_Meta;
#else
    const int control = Qt::Key_Control;
#endif
    if (object->isWindowType() && (event->type() == QEvent::KeyPress || event->type() == QEvent::KeyRelease) && !static_cast<QKeyEvent *>(event)->isAutoRepeat()) {
        const bool isControl = static_cast<QKeyEvent *>(event)->key() == control;
        if (event->type() == QEvent::KeyPress) isControlAlone = isControl;
        else if (isControl && isControlAlone) {
            const auto time = QDateTime::currentMSecsSinceEpoch();
            const bool isDouble = time - lastControl < doubleControl;
            lastControl = isDouble ? 0 : time;
            if (isDouble && isEditing() && isActiveWindow() && !sheet->isVisible() && stateOf("style.manager") & EDU_ENABLED) run("style.manager");
        }
        if (!isControl) lastControl = 0;
    }
    return QMainWindow::eventFilter(object, event);
}

// ---- 几份文档 ----

void MainWindow::add(Session session) {
    if (session.id.isEmpty()) session.id = QUuid::createUuid().toString(QUuid::WithoutBraces);
    // 刚启动时那份没动过的空白文档，打开别的就不留了
    const bool replaces = all.size() == 1 && all[0].path.isEmpty() && all[0].source.isEmpty() && !all[0].core->state().isModified && !all[0].core->state().canUndo && (!session.path.isEmpty() || !session.source.isEmpty() || session.name != "未命名");
    if (index >= 0) now().scroll = {pages->horizontalScrollBar()->value(), pages->verticalScrollBar()->value()};
    const QSignalBlocker quiet(tabs);
    if (replaces) { pages->setCore(nullptr); list->setCore(nullptr); core = nullptr; index = -1; all[0] = std::move(session); }
    else { all.append(std::move(session)); tabs->addTab(all.last().name); }
    turnTo(int(all.size()) - 1);
}
void MainWindow::turnTo(int to) {
    if (index >= 0 && index != to && index < all.size()) now().scroll = {pages->horizontalScrollBar()->value(), pages->verticalScrollBar()->value()};
    index = to;
    core = now().core.get();
    exportNotices = {};
    if (exportNote) exportNote->hide();
    { const QSignalBlocker quiet(tabs); tabs->setCurrentIndex(to); }
    pages->isOutput = now().isOutput;
    actions["view.output"]->setChecked(now().isOutput);
    list->setCore(core);
    pages->setCore(core);
    pages->horizontalScrollBar()->setValue(now().scroll.x());
    pages->verticalScrollBar()->setValue(now().scroll.y());
    pages->setFocus();
    settle();
    flush();
}
bool MainWindow::shut(int i) {
    if (i < 0 || i >= all.size()) return true;
    if (all[i].core->state().isModified) {
        if (i != index) turnTo(i);
        const auto answer = QMessageBox::question(this, "要保存改动吗", "“" + all[i].name + "”有没保存的改动。", QMessageBox::Save | QMessageBox::Discard | QMessageBox::Cancel, QMessageBox::Save);
        if (answer == QMessageBox::Cancel || (answer == QMessageBox::Save && !save(false))) return false;
    }
    Storage::drop(all[i].id);
    // 只剩一份时换成空白的，窗口留着
    if (all.size() == 1) { run("file.new"); }
    const QSignalBlocker quiet(tabs);
    const int next = index > i ? index - 1 : std::min<int>(index, int(all.size()) - 2);
    pages->setCore(nullptr);
    list->setCore(nullptr);
    core = nullptr;
    index = -1;
    all.removeAt(i);
    tabs->removeTab(i);
    turnTo(next);
    return true;
}

QString MainWindow::folder() const {
    const auto file = now().path.isEmpty() ? now().source : now().path;
    return file.isEmpty() ? QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation) : QFileInfo(file).path();
}

bool MainWindow::open(const QString &file) {
    const QFileInfo info(file);
    if (info.suffix().compare("psq", Qt::CaseInsensitive) == 0) {
        go("bank.open");
        return bank()->openShare(file);
    }
    for (int i = 0; i < all.size(); ++i) if (const auto &old = all[i].path.isEmpty() ? all[i].source : all[i].path; !old.isEmpty() && QFileInfo(old) == info) { turnTo(i); go("go.edit"); return true; }
    QFile f(file);
    QString error = "读不出文件";
    std::unique_ptr<Core> fresh;
    QByteArray bytes;
    if (f.open(QFile::ReadOnly)) { bytes = f.readAll(); fresh = Core::open(bytes, &error); }
    if (!fresh) { QMessageBox::warning(this, "打不开这个文件", info.fileName() + "\n" + error); return false; }
    // Word 文件、模板不写回原处，第一次保存时另选位置
    const auto kind = info.suffix().toLower();
    Session s{std::move(fresh), kind == "wsd" || kind == "edudoc" ? file : "", info.completeBaseName(), file};
    s.written = bytes;
    add(std::move(s));
    go("go.edit");
    if (const auto n = QJsonDocument::fromJson(core->query("status"))["notes"].toArray().size()) say(QString("已打开，有 %1 类内容要留意，见左下角").arg(n));
    return true;
}

void MainWindow::recover() {
    int count = 0;
    for (const auto &d : Storage::drafts()) {
        QString error;
        auto fresh = Core::open(d.bytes, &error);
        // 读不出来的留在原处，不删
        if (!fresh) continue;
        fresh->command("file.recovered");
        Session s{std::move(fresh), d.origin, d.name, d.origin};
        s.id = d.id;
        add(std::move(s));
        // 没有原文件的，空白文档那一份还在，去掉
        if (!count++ && all.size() == 2 && all[0].path.isEmpty() && !all[0].core->state().isModified) shut(0);
    }
    if (count) say(QString("已恢复 %1 份没有保存的文档").arg(count));
}
/// 有改动的文档过一会儿自动备份一次；保存或关闭后删掉
void MainWindow::keepDrafts() {
    for (auto &s : all) {
        const auto state = s.core->state();
        if (!state.isModified) { if (s.kept) { Storage::drop(s.id); s.kept = 0; } continue; }
        if (s.kept == state.revision) continue;
        QString error;
        const auto bytes = s.core->save(EDU_NATIVE, &error);
        if (!bytes.isEmpty()) error = Storage::keep({s.id, s.path, s.name, bytes});
        if (error.isEmpty()) s.kept = state.revision; else say("自动备份失败：" + error);
    }
}

// ---- 文件 ----

bool MainWindow::save(bool asNew) {
    auto file = now().path;
    if (asNew || file.isEmpty()) {
        const auto name = now().name + (now().path.isEmpty() && !now().source.isEmpty() ? "（修改）" : "");
        file = pickTarget("保存", folder() + "/" + name + ".edudoc", "EduPaper 文档 (*.edudoc);;EE 文档 (*.wsd)");
        if (file.isEmpty()) return false;
        if (QFileInfo(file).suffix().isEmpty()) file += ".edudoc";
    }
    return write(file);
}
bool MainWindow::write(const QString &file) {
    const auto kind = QFileInfo(file).suffix().toLower();
    QString error;
    const auto bytes = core->save(kind == "wsd" ? EDU_WSD : EDU_NATIVE, &error);
    if (bytes.isEmpty()) {
        // 有的内容 .wsd 存不下，可以改存为自己的格式
        QMessageBox box(QMessageBox::Warning, "没有存成 .wsd", error + "\n\n可以改存为 .edudoc，全部内容都会保留。", QMessageBox::Cancel, this);
        const auto other = box.addButton("存为 .edudoc…", QMessageBox::AcceptRole);
        if (kind != "wsd") { QMessageBox::warning(this, "没有保存", error); return false; }
        box.exec();
        if (box.clickedButton() != other) return false;
        const auto next = pickTarget("保存", QFileInfo(file).path() + "/" + QFileInfo(file).completeBaseName() + ".edudoc", "EduPaper 文档 (*.edudoc)");
        return !next.isEmpty() && write(next);
    }
    // 盖掉的 .wsd 不是自己刚写的，先留一份。备份失败就不保存
    QFile old(file);
    bool isKept = false;
    if (kind == "wsd" && old.open(QFile::ReadOnly)) {
        const auto before = old.readAll();
        // Windows 上文件还开着就换不掉
        old.close();
        if (before != bytes && !(now().hasSaved && before == now().written)) {
            const auto folder = (Storage::isOn() ? Storage::path("") : QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) + "/") + "原件备份";
            const auto copy = folder + "/" + QFileInfo(file).completeBaseName() + QDateTime::currentDateTime().toString(" yyyy-MM-dd HH.mm.ss.zzz") + ".wsd";
            isKept = QDir().mkpath(folder) && QFile::copy(file, copy);
            if (!isKept) { QMessageBox::warning(this, "没有保存", "原来的内容没能备份，为了不丢东西，这次没有保存。"); return false; }
        }
    }
    QSaveFile out(file);
    if (!out.open(QFile::WriteOnly) || out.write(bytes) != bytes.size() || !out.commit()) { QMessageBox::warning(this, "没有保存", out.errorString()); return false; }
    auto &s = now();
    s.path = s.source = file;
    s.name = QFileInfo(file).completeBaseName();
    s.written = bytes;
    s.hasSaved = true;
    core->markSaved();
    Storage::drop(s.id);
    s.kept = 0;
    sync();
    say("已保存 " + QFileInfo(file).fileName() + (isKept ? "，原来的内容已备份，见“文件”菜单" : ""));
    return true;
}

static QString noticeSummary(const QJsonArray &notices) {
    if (notices.isEmpty()) return {};
    if (notices.size() == 1) return notices[0].toObject()["message"].toString();
    return QString("有 %1 项提醒").arg(notices.size());
}

void MainWindow::checkBeforeExport(const QString &action, std::function<void(const QJsonArray &)> proceed, std::function<void(bool)> cancel) {
    const auto allIssues = QJsonDocument::fromJson(core->query("exportCheck")).array();
    int severeCount = 0;
    QJsonArray notices;
    for (const QJsonValue v : allIssues) {
        if (v.toObject()["severity"].toString() == "severe") ++severeCount;
        else notices.append(v);
    }
    if (severeCount == 0) {
        proceed(notices);
        return;
    }
    if (checkDialog) checkDialog->close();
    if (sheet && sheet->isVisible()) sheet->hide();
    auto jump = [this, cancel](int paragraph) {
        if (cancel) cancel(true);
        change("outline.go", QString::number(paragraph));
        pages->reveal();
        pages->setFocus();
    };
    auto dlg = new ExportCheckDialog(
        this,
        action + "前检查",
        QString("发现 %1 项严重问题，继续%2可能会丢失内容").arg(severeCount).arg(action),
        allIssues,
        "照样" + action,
        jump,
        [proceed, notices] { proceed(notices); },
        [cancel] { if (cancel) cancel(false); }
    );
    checkDialog = dlg;
    dlg->open();
}

void MainWindow::showExportResult(const QString &doneText, const QJsonArray &notices) {
    if (notices.isEmpty()) {
        exportNotices = {};
        if (exportNote) exportNote->hide();
        say(doneText);
        return;
    }
    exportNotices = notices;
    tip->clear();
    quiet.stop();
    guide->clear();
    const auto text = doneText + "；" + noticeSummary(notices);
    exportNote->setText(text);
    exportNote->setToolTip("点开查看提醒列表");
    exportNote->show();
}

void MainWindow::showExportNotices() {
    if (exportNotices.isEmpty()) return;
    if (checkDialog) checkDialog->close();
    auto dlg = new ExportCheckDialog(
        this,
        "导出提醒",
        QString("共 %1 项提醒，点“定位”可跳到对应位置").arg(exportNotices.size()),
        exportNotices,
        {},
        [this](int paragraph) {
            change("outline.go", QString::number(paragraph));
            pages->reveal();
            pages->setFocus();
        },
        {},
        {}
    );
    checkDialog = dlg;
    dlg->open();
}

/// 写文件，出错时说明原因
static bool put(QWidget *owner, const QString &file, const QByteArray &bytes, const QString &problem) {
    QSaveFile out(file);
    const bool isDone = !bytes.isEmpty() && out.open(QFile::WriteOnly) && out.write(bytes) == bytes.size() && out.commit();
    if (!isDone) QMessageBox::warning(owner, "没有导出", bytes.isEmpty() ? problem : out.errorString());
    return isDone;
}
void MainWindow::exportAs(const QString &kind, const QString &suffix, std::function<void()> done) {
    checkBeforeExport("导出", [this, kind, suffix, done](const QJsonArray &notices) {
        const bool isPdf = kind == "pdf";
        const auto file = pickTarget(isPdf ? "导出 PDF" : "导出 Word", folder() + "/" + now().name + suffix + "." + kind, isPdf ? "PDF (*.pdf)" : "Word (*.docx)");
        if (!file.isEmpty()) {
            QString error = "生成文件时出错。";
            if (put(this, file, isPdf ? makePdf(*core, now().name) : core->save(EDU_WORD, &error), error)) {
                auto all = notices;
                if (!isPdf) for (const QJsonValue note : QJsonDocument::fromJson(core->query("wordNotes")).array()) all << QJsonObject{{"severity", "notice"}, {"message", note}, {"paragraph", -1}};
                showExportResult("已导出 " + QFileInfo(file).fileName(), all);
            }
        }
        if (done) done();
    }, [done](bool) { if (done) done(); });
}

/// 另写一份 .wsd 给 EE 用，正在编辑的还是原来那份文件
void MainWindow::exportWsd() {
    const auto file = pickTarget("导出 EE 文档", folder() + "/" + now().name + ".wsd", "EE 文档 (*.wsd)");
    if (file.isEmpty()) return;
    if (QFileInfo(file) == QFileInfo(now().path)) { write(file); return; }
    QString error = "生成文件时出错。";
    if (put(this, file, core->save(EDU_WSD, &error), error)) say("已导出 " + QFileInfo(file).fileName());
}

/// 命令写成“做什么:类型:名字”。做完把结果交回那一行
void MainWindow::ask(const QString &command) {
    const auto part = command.split(':');
    const auto what = part[0], kind = part.value(1), title = part.value(2);
    const auto reply = [&](const QString &value) { change(("form.sheet." + command).toUtf8(), value); };
    if (what == "command") { reply(""); return run(kind); }
    if (what == "export") { exportAs(kind, title, [this, command] { change(("form.sheet." + command).toUtf8(), ""); }); return; }
    if (what == "open") {
        QFile f(QFileDialog::getOpenFileName(this, "打开" + title, folder(), title + " (*." + kind + ")"));
        if (f.fileName().isEmpty()) return;
        return f.open(QFile::ReadOnly) ? reply(QString::fromLatin1(f.readAll().toBase64())) : say("读不出 " + QFileInfo(f).fileName());
    }
    if (what == "save") {
        const auto file = pickTarget("另存为", folder() + "/" + title + "." + kind, title + " (*." + kind + ")");
        if (file.isEmpty()) return;
        reply(QFileInfo(file).fileName());
        put(this, file, core->query("exported"), "这份内容存不成文件。");
        return;
    }
    if (what == "sheet.pdf") {
        const int pagesCount = sheet->pageCount();
        const auto size = sheet->pageSize();
        checkBeforeExport("导出", [this, pagesCount, size](const QJsonArray &notices) {
            const auto file = pickTarget("存为 PDF", folder() + "/" + now().name + "（拼版）.pdf", "PDF (*.pdf)");
            if (!file.isEmpty() && put(this, file, makePdf(*core, now().name, EDU_SHEET, pagesCount, size), "生成文件时出错。")) {
                showExportResult("已存为 " + QFileInfo(file).fileName(), notices);
            }
        }, [this](bool going) { if (going) run("sheet.close"); else sheet->refresh(core); });
        return;
    }
    if (what == "sheet.print") {
        const int pagesCount = sheet->pageCount();
        const auto size = sheet->pageSize();
        checkBeforeExport("打印", [this, pagesCount, size](const QJsonArray &notices) {
            QPrinter printer(QPrinter::HighResolution);
            printer.setDocName(now().name);
            printer.setPageSize(QPageSize(size, QPageSize::Point, {}, QPageSize::FuzzyMatch));
            QPrintDialog dialog(&printer, this);
            dialog.setMinMax(1, pagesCount);
            if (dialog.exec() == QDialog::Accepted) {
                if (print(*core, printer, EDU_SHEET, pagesCount, size)) showExportResult("已送到打印机", notices);
                else say("没有印出来");
            }
        }, [this](bool going) { if (going) run("sheet.close"); else sheet->refresh(core); });
    }
}

/// 看不见的栏目不刷新，所以窗口显示出来以后要再刷一次，不然打开文件启动时两边是空的
void MainWindow::showEvent(QShowEvent *event) {
    QMainWindow::showEvent(event);
    later.start(0);
}
void MainWindow::closeEvent(QCloseEvent *event) {
    keepDrafts();
    for (int i = int(all.size()) - 1; i >= 0; --i) if (all[i].core->state().isModified && !shut(i)) { pendingUpdate.clear(); updateClient->cancelAll(); return event->ignore(); }
    if (!pendingUpdate.isEmpty()) {
        const auto plan = pendingUpdate;
        pendingUpdate.clear();
        QString error;
        const bool ok = launchUpdate ? launchUpdate(plan, &error) : Updater::launchFinisher(plan, &error);
        if (!ok) {
            updateClient->cancelAll();
            say("启动新版失败：" + error, 10000);
            return event->ignore();
        }
    }
    event->accept();
}

UpdateSheet *MainWindow::updateWindow() const { return updateSheet; }

void MainWindow::startUpdateCheck() {
    if (!Storage::isOn()) return;
    if (const auto note = Updater::consumeFailureNote(); !note.isEmpty()) say("上次更新失败：" + note, 15000);
    Updater::cleanupStaging();
    QTimer::singleShot(2000, this, [] { Updater::cleanupStaging(); });
    updateTimer.start(updateClient->config().delaySeconds * 1000);
}

void MainWindow::showUpdateSheet() {
    if (!updateSheet) {
        updateSheet = new UpdateSheet(updateClient, this);
        updateSheet->setAttribute(Qt::WA_DeleteOnClose);
        connect(updateSheet, &UpdateSheet::skipped, this, [this](const QString &ver) {
            updateClient->skipVersion(ver);
            updateButton->hide();
        });
    }
    if (updateClient->hasAvailableRelease()) updateSheet->showRelease(updateClient->foundRelease());
    updateSheet->show();
    updateSheet->raise();
}

void MainWindow::beginInstallUpdate(const Updater::LaunchPlan &plan) {
    if (updateSheet) updateSheet->close();
    pendingUpdate = plan;
    close();
}
void MainWindow::dragEnterEvent(QDragEnterEvent *event) { if (event->mimeData()->hasUrls()) event->acceptProposedAction(); }
void MainWindow::dropEvent(QDropEvent *event) {
    static const QStringList pictures{"png", "jpg", "jpeg", "gif", "bmp", "emf", "wmf", "geosketch"};
    QStringList images;
    for (const auto &url : event->mimeData()->urls()) if (url.isLocalFile()) { const auto file = url.toLocalFile(); if (pictures.contains(QFileInfo(file).suffix().toLower())) images << file; else open(file); }
    insertPictures(images);
}
