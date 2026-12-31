#include "MainWindow.h"
#include "PageList.h"
#include "PageView.h"
#include "Pdf.h"
#include "Theme.h"
#include <QActionGroup>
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
#include <QStandardPaths>
#include <QStatusBar>
#include <QToolButton>

MainWindow::MainWindow() {
    QFile f(":/commands.json");
    if (f.open(QFile::ReadOnly)) commands = QJsonDocument::fromJson(f.readAll()).object();
    setAcceptDrops(true);
    resize(1180, 820);
    build();
    style();
    load(Core::blank(), {}, "未命名");
}

// ---- 搭界面 ----

void MainWindow::build() {
    const auto all = commands["commands"].toObject();
    for (auto it = all.begin(); it != all.end(); ++it) {
        const auto o = it->toObject();
        auto a = new QAction(o["title"].toString(), this);
        if (o.contains("key")) a->setShortcut(QKeySequence(o["key"].toString()));
        if (o.contains("isOn")) { a->setCheckable(true); a->setChecked(o["isOn"].toBool()); }
        a->setToolTip(a->text().remove("…") + (a->shortcut().isEmpty() ? "" : "　" + a->shortcut().toString(QKeySequence::NativeText)));
        connect(a, &QAction::triggered, this, [this, id = it.key()] { run(id); });
        actions[it.key()] = a;
        addAction(a);
    }
    for (const auto &v : commands["menus"].toArray()) {
        const auto m = v.toObject();
        auto menu = menuBar()->addMenu(m["title"].toString());
        if (m["templates"].toBool()) addTemplates(menu);
        for (const auto &id : m["items"].toArray()) id == "-" ? menu->addSeparator() : (menu->addAction(actions[id.toString()]), nullptr);
    }

    auto body = new QWidget;
    auto column = new QVBoxLayout(body);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(0);
    auto bar = new QWidget;
    bar->setObjectName("bar");
    bar->setAttribute(Qt::WA_StyledBackground);
    bar->setFixedHeight(48);
    auto row = new QHBoxLayout(bar);
    row->setContentsMargins(12, 0, 12, 0);
    row->setSpacing(4);
    auto button = [&](const QString &id) {
        auto b = new QToolButton;
        b->setDefaultAction(actions[id]);
        b->setFocusPolicy(Qt::TabFocus);
        b->setProperty("main", all[id]["isMain"].toBool());
        b->setToolButtonStyle(all[id]["icon"].isUndefined() ? Qt::ToolButtonTextOnly : Qt::ToolButtonIconOnly);
        b->setIconSize({20, 20});
        return b;
    };
    title = new QLabel;
    title->setObjectName("name");
    for (const auto &v : commands["toolbar"].toArray()) {
        const auto id = v.toString();
        if (id == "|") {
            auto line = new QWidget;
            line->setObjectName("line");
            line->setAttribute(Qt::WA_StyledBackground);
            line->setFixedSize(1, 20);
            row->addSpacing(6); row->addWidget(line); row->addSpacing(6);
        } else if (id == "<>") { row->addStretch(); row->addWidget(title); row->addStretch(); }
        else if (id == "mode") {
            auto group = new QWidget;
            group->setObjectName("group");
            group->setAttribute(Qt::WA_StyledBackground);
            auto inner = new QHBoxLayout(group);
            inner->setContentsMargins(1, 1, 1, 1);
            inner->setSpacing(0);
            for (auto [slot, which] : {std::pair{&normal, "mode.normal"}, {&math, "mode.math"}}) { *slot = button(which); (*slot)->defaultAction()->setCheckable(true); inner->addWidget(*slot); }
            row->addWidget(group, 0, Qt::AlignVCenter);
        } else if (id == "zoom") {
            row->addWidget(button("view.zoomOut"));
            zoom = new QToolButton;
            zoom->setMinimumWidth(54);
            zoom->setToolTip("适合宽度");
            connect(zoom, &QToolButton::clicked, this, [this] { run("view.fitWidth"); });
            row->addWidget(zoom);
            row->addWidget(button("view.zoomIn"));
        } else row->addWidget(button(id));
    }
    column->addWidget(bar);
    auto middle = new QHBoxLayout;
    middle->setSpacing(0);
    list = new PageList;
    pages = new PageView;
    middle->addWidget(list);
    middle->addWidget(pages, 1);
    column->addLayout(middle, 1);
    setCentralWidget(body);

    place = new QLabel;
    hint = new QLabel;
    statusBar()->setSizeGripEnabled(false);
    statusBar()->addWidget(place);
    statusBar()->addPermanentWidget(hint);
    connect(pages, &PageView::changed, this, &MainWindow::sync);
    connect(pages, &PageView::pageShown, this, &MainWindow::sync);
    connect(pages, &PageView::refused, this, &MainWindow::say);
    connect(list, &PageList::currentRowChanged, pages, [this](int row) { if (row >= 0) pages->showPage(row); });
    pages->setFocus();
}

void MainWindow::addTemplates(QMenu *menu) {
    auto read = [](const char *name) { QFile f(QString(":/config/%1.json").arg(name)); return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject(); };
    const auto keys = read("keymap");
    // 旧版的键位写成 cmd+opt+x
    auto key = [&](const QString &id) { return QKeySequence(keys[id].toString().replace("cmd", "Ctrl").replace("opt", "Alt")); };
    for (const auto &tab : read("ribbon")["tabs"].toArray()) for (const auto &g : tab.toObject()["groups"].toArray()) {
        QMenu *group = nullptr;
        for (const auto &i : g.toObject()["items"].toArray()) for (const auto &v : i.toObject()["gallery"].toArray()) {
            const auto t = v.toObject();
            if (!t["text"].toString().startsWith('$')) continue;
            if (!group) group = menu->addMenu(g.toObject()["title"].toString());
            const auto id = "template." + t["title"].toString();
            auto a = group->addAction(t["title"].toString());
            a->setShortcut(key(id));
            connect(a, &QAction::triggered, this, [this, id] { run(id); });
            actions[id] = a;
            templates[id] = t["text"].toString();
        }
    }
}

void MainWindow::style() {
    setStyleSheet(Theme::sheet());
    const auto all = commands["commands"].toObject();
    for (auto it = all.begin(); it != all.end(); ++it) if (it->toObject().contains("icon")) actions[it.key()]->setIcon(Theme::icon(it->toObject()["icon"].toString()));
}
void MainWindow::changeEvent(QEvent *event) {
    // 系统切换浅色、深色
    if (event->type() == QEvent::ThemeChange) style();
    QMainWindow::changeEvent(event);
}

void MainWindow::sync() {
    if (!core) return;
    const auto s = core->state();
    const int page = pages->currentPage(), count = pages->isOutput ? core->outputPages() : s.pages;
    title->setText(name + (s.isModified ? "　未保存" : ""));
    setWindowTitle(name + "[*]");
    setWindowModified(s.isModified);
    zoom->setText(QString::number(qRound(pages->zoom() * 100)) + "%");
    place->setText(QString("第 %1 页，共 %2 页").arg(page + 1).arg(count));
    actions["mode.normal"]->setChecked(!s.isMath);
    actions["mode.math"]->setChecked(s.isMath);
    actions["edit.undo"]->setEnabled(s.canUndo && !pages->isOutput);
    actions["edit.redo"]->setEnabled(s.canRedo && !pages->isOutput);
    for (auto id : {"edit.cut", "edit.copy"}) actions[id]->setEnabled(s.hasSelection);
    list->refresh();
    list->mark(page);
}
void MainWindow::say(const QString &text) { statusBar()->showMessage("　" + text, 4000); }

// ---- 命令 ----

void MainWindow::zoomBy(int step) {
    static const double stops[] = {0.3, 0.5, 0.67, 0.75, 0.9, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4};
    const double now = pages->zoom();
    double next = now;
    if (step > 0) { for (double s : stops) if (s > now + 0.005) { next = s; break; } }
    else for (double s : stops) if (s < now - 0.005) next = s;
    pages->setZoom(next);
}

void MainWindow::trigger(const QString &id) { if (const auto a = actions.value(id)) a->trigger(); }

void MainWindow::run(const QString &id) {
    if (id == "file.new") { if (settle()) load(Core::blank(), {}, "未命名"); }
    else if (id == "file.open") {
        const auto file = QFileDialog::getOpenFileName(this, "打开", {}, "文档 (*.wsd *.tpl *.docx *.edudoc);;所有文件 (*)");
        if (!file.isEmpty() && settle()) open(file);
    }
    else if (id == "file.save") save(false);
    else if (id == "file.saveAs") save(true);
    else if (id == "file.exportPdf") exportPdf();
    else if (id == "view.zoomIn") zoomBy(1);
    else if (id == "view.zoomOut") zoomBy(-1);
    else if (id == "view.fitWidth") pages->fit(false);
    else if (id == "view.fitPage") pages->fit(true);
    else if (id == "view.previousPage") pages->showPage(pages->currentPage() - 1);
    else if (id == "view.nextPage") pages->showPage(pages->currentPage() + 1);
    else if (id == "view.pages") { list->setVisible(actions[id]->isChecked()); pages->setFocus(); }
    else if (id == "view.marks") { pages->showsHints = actions[id]->isChecked(); pages->refresh(false); }
    else if (id == "view.output") { pages->isOutput = actions[id]->isChecked(); pages->refresh(false); }
    else if (id == "edit.copy" || id == "edit.cut") {
        const auto text = core->selectedText();
        if (text.isEmpty()) return;
        QApplication::clipboard()->setText(text);
        if (id == "edit.cut") pages->run("delete.backward");
    }
    else if (id == "edit.paste") pages->insert(QApplication::clipboard()->text().replace("\r\n", "\n"));
    else if (templates.contains(id)) pages->insertTemplate(templates[id]);
    else { pages->run(id.toUtf8()); sync(); }
}

// ---- 文件 ----

void MainWindow::load(std::unique_ptr<Core> fresh, const QString &file, const QString &title) {
    pages->setCore(nullptr);
    list->setCore(nullptr);
    core = std::move(fresh);
    path = file;
    name = title;
    list->setCore(core.get());
    pages->setCore(core.get());
    pages->setFocus();
    sync();
}
bool MainWindow::open(const QString &file) {
    QFile f(file);
    QString error = "读不出文件";
    std::unique_ptr<Core> fresh;
    if (f.open(QFile::ReadOnly)) { written = f.readAll(); fresh = Core::open(written, &error); }
    if (!fresh) { QMessageBox::warning(this, "打不开这个文件", QFileInfo(file).fileName() + "\n" + error); return false; }
    // Word 文件、模板不写回原处，第一次保存时另选位置
    const auto kind = QFileInfo(file).suffix().toLower();
    load(std::move(fresh), kind == "wsd" || kind == "edudoc" ? file : "", QFileInfo(file).completeBaseName());
    return true;
}

bool MainWindow::settle() {
    if (!core->state().isModified) return true;
    const auto answer = QMessageBox::question(this, "要保存改动吗", "“" + name + "”有没保存的改动。", QMessageBox::Save | QMessageBox::Discard | QMessageBox::Cancel, QMessageBox::Save);
    return answer == QMessageBox::Save ? save(false) : answer == QMessageBox::Discard;
}
bool MainWindow::save(bool asNew) {
    auto file = path;
    if (asNew || file.isEmpty()) {
        file = QFileDialog::getSaveFileName(this, "保存", (path.isEmpty() ? QDir::homePath() : QFileInfo(path).path()) + "/" + name + ".wsd", "EE 文档 (*.wsd);;Word (*.docx);;EduEditor Mac 文档 (*.edudoc)");
        if (file.isEmpty()) return false;
    }
    return write(file);
}
bool MainWindow::write(const QString &file) {
    const auto kind = QFileInfo(file).suffix().toLower();
    QString error;
    const auto bytes = core->save(kind == "docx" ? EDU_WORD : kind == "wsd" ? EDU_WSD : EDU_NATIVE, &error);
    if (bytes.isEmpty()) { QMessageBox::warning(this, "没有保存", error); return false; }
    // 盖掉的 .wsd 不是自己刚写的，先留一份。备份失败就不保存
    QFile old(file);
    if (kind == "wsd" && old.open(QFile::ReadOnly)) {
        const auto before = old.readAll();
        const bool isMine = !path.isEmpty() && before == written && property("hasSaved").toBool();
        if (before != bytes && !isMine) {
            const auto folder = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation) + "/原件备份";
            const auto copy = folder + "/" + QFileInfo(file).completeBaseName() + QDateTime::currentDateTime().toString(" yyyy-MM-dd HH.mm.ss.zzz") + ".wsd";
            if (!QDir().mkpath(folder) || !QFile::copy(file, copy)) { QMessageBox::warning(this, "没有保存", "原来的内容没能备份，为了不丢东西，这次没有保存。"); return false; }
        }
    }
    QSaveFile out(file);
    if (!out.open(QFile::WriteOnly) || out.write(bytes) != bytes.size() || !out.commit()) { QMessageBox::warning(this, "没有保存", out.errorString()); return false; }
    if (kind == "docx") { say("已导出 " + QFileInfo(file).fileName()); return true; }
    path = file;
    name = QFileInfo(file).completeBaseName();
    written = bytes;
    setProperty("hasSaved", true);
    core->markSaved();
    sync();
    say("已保存 " + QFileInfo(file).fileName());
    return true;
}
void MainWindow::exportPdf() {
    const auto file = QFileDialog::getSaveFileName(this, "导出 PDF", (path.isEmpty() ? QDir::homePath() : QFileInfo(path).path()) + "/" + name + ".pdf", "PDF (*.pdf)");
    if (file.isEmpty()) return;
    const auto bytes = makePdf(*core, name);
    if (bytes.isEmpty()) return void(QMessageBox::warning(this, "没有导出", "生成 PDF 时出错。"));
    // 导出以后只提示一句，不自动打开
    QSaveFile out(file);
    if (!out.open(QFile::WriteOnly) || out.write(bytes) != bytes.size() || !out.commit()) return void(QMessageBox::warning(this, "没有导出", out.errorString()));
    say("已导出 " + QFileInfo(file).fileName());
}

void MainWindow::closeEvent(QCloseEvent *event) { settle() ? event->accept() : event->ignore(); }
void MainWindow::dragEnterEvent(QDragEnterEvent *event) { if (event->mimeData()->hasUrls()) event->acceptProposedAction(); }
void MainWindow::dropEvent(QDropEvent *event) {
    const auto urls = event->mimeData()->urls();
    if (!urls.isEmpty() && urls[0].isLocalFile() && settle()) open(urls[0].toLocalFile());
}
