#include "BankWindow.h"
#include "Guides.h"
#include "BankSettings.h"
#include "BankSide.h"
#include "BankTree.h"
#include "CollectSheet.h"
#include "FilesPage.h"
#include "Parts.h"
#include "QuestionList.h"
#include "QuestionSheet.h"
#include "ReadingPage.h"
#include "Storage.h"
#include <QApplication>
#include <QComboBox>
#include <QClipboard>
#include <QMimeData>
#include <QDir>
#include <QFile>
#include <QFileDialog>
#include <QJsonDocument>
#include <QLineEdit>
#include <QMenu>
#include <QRegularExpression>
#include <QSaveFile>
#include <QShortcut>
#include <QStackedWidget>
#include <QStandardPaths>

/// 上次用的题库、学科。检查工具和测试不设 Storage，就不读也不写
static QJsonObject remembered() { QFile f(Storage::path("bank.json")); return Storage::isOn() && f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject(); }

BankWindow::BankWindow(const QString &folder, QWidget *parent) : QWidget(parent) {
    setWindowTitle("题库");
    resize(1440, 900);
    build();
    style();
    later.setSingleShot(true);
    later.setInterval(180);
    connect(&later, &QTimer::timeout, this, &BankWindow::list_);
    quiet.setSingleShot(true);
    connect(&quiet, &QTimer::timeout, this, [this] { status->clear(); });
    const auto last = remembered();
    const auto from = folder.isEmpty() ? last["folder"].toString() : folder;
    if (from.isEmpty() || (folder.isEmpty() && !Bank::version(from)) || !openBank(from)) turn(Browse);
}
// 识别的队列还用着题库，先放掉它
BankWindow::~BankWindow() { intake->setBank(nullptr, {}); }
QString BankWindow::message() const { return status->text(); }

/// 新题库放哪儿。同名的文件夹已经有了就往后编号，不占用别人的
QString BankWindow::suggested() const {
    const auto base = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation) + "/PaperSmith/我的题库";
    auto name = base;
    for (int n = 2; Storage::isOn() && QDir(name).exists(); ++n) name = base + QString(" %1").arg(n);
    return name;
}

void BankWindow::build() {
    setObjectName("bankWindow");
    setAcceptDrops(true);
    setAttribute(Qt::WA_StyledBackground);
    auto down = Parts::column(this);
    top = Parts::panel("bankBar");
    auto bar = Parts::row(top, 10);
    bar->setContentsMargins(12, 5, 12, 5);
    subjects = new QComboBox;
    subjects->setMinimumWidth(90);
    connect(subjects, &QComboBox::activated, this, [this] { sharedIds.clear(); subject = subjects->currentText(); remember(); refresh(); });
    bar->addWidget(Parts::label("学科", "caption"));
    bar->addWidget(subjects);
    bar->addStretch();
    find = new QLineEdit;
    find->setObjectName("bankFind");
    find->setPlaceholderText("搜题目里的字和公式，如“单调 区间”");
    find->setClearButtonEnabled(true);
    find->setFixedWidth(330);
    connect(find, &QLineEdit::textChanged, this, [this] { later.start(); });
    bar->addWidget(find);
    auto importPackage = Parts::button("导入题目包…");
    importPackage->setToolTip("把同事发来的 .psq 文件收进题库，也可以把文件拖到这里");
    connect(importPackage, &QToolButton::clicked, this, [this] { openShare({}); });
    bar->addWidget(importPackage);
    down->addWidget(top);

    pages = new QStackedWidget;
    auto browse = new QWidget;
    auto line = Parts::row(browse, 0);
    auto left = Parts::panel("bankLeft");
    left->setFixedWidth(248);
    auto leftColumn = Parts::column(left);
    leftColumn->setContentsMargins(0, 0, 1, 0); // 右边的线
    switcher = new QWidget;
    Parts::column(switcher, 10);
    leftColumn->addWidget(switcher);
    tree = new BankTree;
    leftColumn->addWidget(tree, 1);
    auto leftFoot = Parts::row(nullptr, 4);
    leftFoot->setContentsMargins(10, 4, 10, 8);
    auto addHere = Parts::link("＋ 加章节");
    connect(addHere, &QToolButton::clicked, this, [this] {
        if (!bank) return;
        tried([&] {
            // 加在选中的那一章下面，名字先占着，马上可以改
            const auto parent = tree->kind() == "topic" ? tree->id() : 0;
            QString name = "新的章节";
            for (int k = 2;; ++k) { try { const auto id = bank->addTopic(subject, parent, name); refresh(); tree->go("topic", id); tree->rename(tree->currentItem()); return; } catch (const BankError &) { if (k > 50) throw; name = QString("新的章节 %1").arg(k); } }
        });
    });
    leftFoot->addWidget(addHere);
    leftFoot->addStretch();
    leftColumn->addLayout(leftFoot);
    line->addWidget(left);
    auto show = [this, addHere](int i) { addHere->setVisible(!i); if (bank) { tried([&] { tree->show(*bank, BankTree::Mode(i), subject); }); list_(); } };
    switcher->layout()->addWidget(Parts::segments({"按知识点", "按试卷"}, 0, show));

    auto middle = new QWidget;
    auto center = Parts::column(middle);
    auto tools = Parts::panel("bankBar");
    auto toolLine = Parts::row(tools, 8);
    toolLine->setContentsMargins(12, 5, 12, 5);
    heading = Parts::label("", "sheetTitle");
    heading->setWordWrap(false);
    count = Parts::label("", "caption");
    count->setWordWrap(false);
    toolLine->addWidget(heading);
    toolLine->addWidget(count);
    leaveShared = Parts::link("返回题库");
    leaveShared->hide();
    connect(leaveShared, &QToolButton::clicked, this, [this] { sharedIds.clear(); list_(); });
    toolLine->addWidget(leaveShared);
    toolLine->addStretch();
    kind = new QComboBox;
    level = new QComboBox;
    level->addItems({"难度", "很容易", "容易", "中等", "较难", "很难"});
    since = new QComboBox;
    since->setToolTip("按入库时间找");
    // 值是往前几天，今天是 0
    for (auto [text, days] : {std::pair{"入库时间", -1}, {"今天入库", 0}, {"最近 7 天", 6}, {"最近 30 天", 29}, {"最近一年", 364}}) since->addItem(text, days);
    order = new QComboBox;
    for (auto [text, key] : {std::pair{"最近改的在前", "updated"}, {"最近入库的在前", "created"}, {"从易到难", "difficulty"}}) order->addItem(text, key);
    for (auto c : {kind, level, since, order}) { toolLine->addWidget(c); connect(c, &QComboBox::activated, this, &BankWindow::list_); }
    answers = Parts::button("看答案");
    answers->setCheckable(true);
    connect(answers, &QToolButton::toggled, this, [this] { list->reload(); });
    toolLine->addWidget(answers);
    auto fresh = Parts::button("录入新题", true);
    connect(fresh, &QToolButton::clicked, this, &BankWindow::newQuestion);
    toolLine->addWidget(fresh);
    center->addWidget(tools);
    list = new QuestionList;
    center->addWidget(list, 1);
    line->addWidget(middle, 1);
    inspector = new BankSide;
    line->addWidget(inspector);
    pages->addWidget(browse);
    shelf = new FilesPage;
    connect(shelf, &FilesPage::said, this, &BankWindow::say);
    connect(shelf, &FilesPage::openAsked, this, &BankWindow::fileOpened);
    connect(shelf, &FilesPage::lessonCreated, this, &BankWindow::lessonCreated);
    connect(shelf, &FilesPage::moved, this, &BankWindow::fileMoved);
    connect(shelf, &FilesPage::collectAsked, this, [this](qint64, const QString &place) { collectFile(place); });
    connect(shelf, &FilesPage::questionsAsked, this, [this](const Bank::Ids &ids) { turn(Browse); find->clear(); tag.clear(); tree->go("all"); list_(); list->select(ids); });
    connect(shelf, &FilesPage::readAsked, this, [this](qint64 id) { turn(Import); intake->begin(id); });
    pages->addWidget(shelf);
    intake = new ReadingPage;
    connect(intake, &ReadingPage::said, this, &BankWindow::say);
    pages->addWidget(intake);
    settings = new BankSettings;
    pages->addWidget(settings);
    down->addWidget(pages, 1);

    auto foot = Parts::panel("bankFoot");
    auto bottom = Parts::row(foot, 10);
    bottom->setContentsMargins(12, 4, 12, 4);
    working = Parts::label("");
    working->setWordWrap(false);
    working->setTextFormat(Qt::PlainText);
    bottom->addWidget(working);
    bottom->addStretch();
    status = Parts::label("", "tip");
    status->setWordWrap(false);
    status->setTextFormat(Qt::PlainText);
    bottom->addWidget(status);
    put = Parts::button("放进文档", true);
    put->setToolTip("放在文档里光标所在那道题后面，题号接着排（" + QKeySequence("Ctrl+Return").toString(QKeySequence::NativeText) + "）");
    connect(put, &QToolButton::clicked, this, [this] { act("add"); });
    bottom->addWidget(put);
    back = Parts::button("回到文档");
    connect(back, &QToolButton::clicked, this, &BankWindow::documentAsked);
    bottom->addWidget(back);
    down->addWidget(foot);

    list->draw = [this](qint64 id, int number, QSizeF *size) {
        const auto q = bank->question(id);
        const auto key = QString("%1.%2.%3.%4").arg(id).arg(q["revision"].toInteger()).arg(number).arg(answers->isChecked());
        if (auto known = drawn[key]) { *size = known->size; return known->drawing; }
        QJsonObject how{{"number", number}, {"width", 180}};
        if (answers->isChecked()) how["answers"] = QJsonObject{{"place", "each"}};
        const auto out = Core::question(Parts::text(bank->sheet(q, how)), size);
        drawn.insert(key, new Shown{out, *size});
        return out;
    };
    // 一种看法里带着另一种看法的去处
    list->chips = [this](qint64 id) {
        QVector<QuestionList::Chip> out;
        const auto q = bank->question(id);
        const auto papers = bank->papersWith(id);
        if (tree->kind() != "paper") {
            for (const QJsonValue p : papers) if (out.size() < 4) out << QuestionList::Chip{p["title"].toString() + QString("　第 %1 题").arg(p["number"].toInt()), "paper", p["id"].toInteger(), {}};
            if (out.isEmpty()) {
                QStringList from;
                if (!q["source_year"].isNull()) from << QString::number(q["source_year"].toInteger());
                for (auto k : {"source_region", "source_exam"}) if (!q[k].toString().isEmpty()) from << q[k].toString();
                if (!q["source_number"].toString().isEmpty()) from << "第 " + q["source_number"].toString() + " 题";
                if (!from.isEmpty()) out << QuestionList::Chip{from.join(" "), "", 0, {}};
            }
        } else {
            const auto paths = topicPaths(*bank, {});
            for (const QJsonValue t : q["knowledge_points"].toArray()) out << QuestionList::Chip{paths.value(t.toInteger()).section(" › ", -1), "topic", t.toInteger(), {}};
            if (out.isEmpty()) out << QuestionList::Chip{"待归类", "", 0, QColor("#A85B00")};
        }
        out << QuestionList::Chip{Parts::day(q["created_at"].toString()) + "入库", "", 0, {}};
        return out;
    };
    connect(list, &QuestionList::selected, this, &BankWindow::side);
    connect(list, &QuestionList::opened, this, [this](qint64 id) { edit(id); });
    connect(list, &QuestionList::putAsked, this, [this] { if (tree->kind() != "deleted") act("add"); });
    connect(list, &QuestionList::deleteAsked, this, [this] { act(tree->kind() == "deleted" ? "purge" : tree->kind() == "paper" ? "take.here" : "remove"); });
    auto go = [this](const QString &to, qint64 id) {
        const auto on = list->selection();
        if (to == "file") { turn(Material); shelf->go(id); return; }
        if (to.startsWith("tag:")) { tag = to.mid(4); find->clear(); tree->go("all"); list_(); return; }
        if (to == "question") { tree->go("all"); find->clear(); list_(); list->select({id}); return; }
        // 换到另一种看法，还停在同一道题上
        const auto mode = to == "paper" ? BankTree::ByPaper : BankTree::ByTopic;
        if (tree->mode() != mode) { const auto buttons = switcher->findChildren<QToolButton *>(); buttons[mode]->click(); }
        find->clear();
        tree->go(to, id);
        list_();
        list->select(on);
    };
    connect(list, &QuestionList::chipClicked, this, go);
    const auto copy = [this](bool answers) {
        if (!bank || tree->kind() == "deleted") return;
        tried([&] { if (auto data = list->copied(*bank, answers)) QApplication::clipboard()->setMimeData(data); });
    };
    connect(list, &QuestionList::copyAsked, this, [copy] { copy(false); });
    connect(list, &QuestionList::menuAsked, this, [this, copy](QPoint at) {
        auto m = new QMenu(this);
        m->setAttribute(Qt::WA_DeleteOnClose);
        const bool isOne = list->selection().size() == 1, isGone = tree->kind() == "deleted";
        auto add = [&](const QString &text, const char *what) { return m->addAction(text, this, [this, w = QString(what)] { act(w); }); };
        if (isGone) { add("放回题库", "restore"); add("彻底删掉", "purge"); } else {
            if (isOne) { add("改题目…", "edit"); add("另存为变式…", "variant"); m->addSeparator(); }
            m->addAction("复制", this, [copy] { copy(false); });
            m->addAction("连答案解析一起复制", this, [copy] { copy(true); });
            add("放进正在编辑的文档", "add"); add("组成一份新卷", "make");
            add("存成题目包…", "share")->setToolTip("把选中的题存成一个文件发给同事");
            m->setToolTipsVisible(true);
            if (tree->kind() == "paper") add("从这份卷里拿掉", "take.here");
            m->addSeparator();
            add("放进回收站", "remove");
        }
        m->popup(at);
    });
    connect(tree, &BankTree::picked, this, [this] { sharedIds.clear(); tag.clear(); list_(); });
    connect(tree, &BankTree::renamed, this, [this](const QString &what, qint64 id, const QString &name) {
        tried([&] { if (what == "topic") bank->renameTopic(id, name); else { auto p = bank->paper(id); p["title"] = name; bank->savePaper(p); } });
        QMetaObject::invokeMethod(this, &BankWindow::refresh, Qt::QueuedConnection);
    });
    connect(tree, &BankTree::topicMoved, this, [this](qint64 id, qint64 parent, int index) { tried([&] { bank->moveTopic(id, parent, index); }); refresh(); });
    connect(tree, &BankTree::questionsDropped, this, [this](const Bank::Ids &ids, const QString &what, qint64 id) {
        if (tried([&] { if (what == "topic") bank->setTopic(ids, id, true); else if (what == "paper") bank->addToPaper(id, ids); else bank->remove(ids); })) say(what == "topic" ? QString("%1 道题归好了").arg(ids.size()) : what == "paper" ? "加进去了" : "放进回收站了");
        refresh();
    });
    connect(tree, &BankTree::menuAsked, this, &BankWindow::treeMenu);

    connect(inspector, &BankSide::went, this, go);
    connect(inspector, &BankSide::asked, this, &BankWindow::act);
    auto changing = [this](const std::function<void(const Bank::Ids &)> &work) { const auto ids = list->selection(); tried([&] { work(ids); }); refresh(); };
    connect(inspector, &BankSide::topicChanged, this, [this, changing](qint64 t, bool on) { changing([&](const Bank::Ids &ids) { bank->setTopic(ids, t, on); }); });
    connect(inspector, &BankSide::topicWanted, this, [this, changing](const QString &path) {
        // 没有这个章节：整条路径都对不上时才新建，免得打错字多出一章
        QStringList names;
        for (const auto &n : path.split("›", Qt::SkipEmptyParts)) names << n.trimmed();
        if (names.size() < 2) return say("没有叫“" + path + "”的章节。先在左边加上，或者写成“上一级 › 这一级”", true);
        changing([&](const Bank::Ids &ids) { bank->setTopic(ids, bank->topicAt(subject, names), true); });
    });
    connect(inspector, &BankSide::tagChanged, this, [this, changing](const QString &t, bool on) { changing([&](const Bank::Ids &ids) { bank->setTag(ids, t, on); }); });
    connect(inspector, &BankSide::fieldsChanged, this, [this, changing](const QJsonObject &f) {
        changing([&](const Bank::Ids &ids) {
            if (f.contains("type_id")) for (auto id : ids) {
                auto q = bank->question(id);
                const auto type = bank->type(f["type_id"].toString());
                if (type["base"] != bank->type(q["type_id"].toString())["base"]) fail("这两种题型的结构不一样，请在“改题目”里换，内容才对得上");
            }
            bank->change(ids, f);
        });
    });
    connect(inspector, &BankSide::detailsChanged, this, [this, changing](const QJsonObject &f) { changing([&](const Bank::Ids &ids) { auto q = bank->question(ids[0]); for (auto it = f.begin(); it != f.end(); ++it) q[it.key()] = it.value(); bank->save(q); }); });

    connect(settings, &BankSettings::samplesWanted, this, [this] {
        // 先有题的题库不掺进去
        if (!bank || !bank->list().isEmpty()) return;
        if (tried([&] { bank->saveAll(Samples::questions(subject)); })) { say("放进了示例题。全选，再点“组成一份新卷”试试"); turn(at() == Import || at() == Material ? at() : Browse); }
        // 设置页上的按钮用不着了。这时可能正点着它，等一下再重排
        QMetaObject::invokeMethod(this, [this] { if (bank) settings->show(bank.get(), suggested()); }, Qt::QueuedConnection);
    });
    connect(settings, &BankSettings::folderChosen, this, [this](const QString &f) { const auto to = bank ? Browse : wanted; if (openBank(f)) turn(to); });
    connect(settings, &BankSettings::failed, this, [this](const QString &t) { say(t, true); });
    connect(settings, &BankSettings::told, this, [this](const QString &t) { say(t); });
    connect(settings, &BankSettings::changed, this, [this] { drawn.clear(); refresh(); });
    connect(new QShortcut(QKeySequence::Find, this), &QShortcut::activated, this, [this] { turn(Browse); find->setFocus(); find->selectAll(); });
}
void BankWindow::style() {
    // 在主窗口里时用主窗口的样式
    if (!parentWidget()) setStyleSheet(Theme::sheet());
}
void BankWindow::changeEvent(QEvent *e) { if (e->type() == QEvent::ThemeChange) { style(); if (bank) refresh(); } QWidget::changeEvent(e); }
bool BankWindow::tried(const std::function<void()> &work) { try { work(); return true; } catch (const BankError &e) { say(e.text, true); return false; } }
void BankWindow::say(const QString &text, bool isProblem) {
    status->setStyleSheet(isProblem ? "color:" + Theme::color("redPen").name() : QString());
    status->setText(status->fontMetrics().elidedText(text, Qt::ElideRight, 620));
    status->setToolTip(text);
    quiet.start(isProblem ? 12000 : 5000);
}

// ---- 打开、刷新 ----

bool BankWindow::openBank(const QString &folder) {
    std::unique_ptr<Bank> next;
    if (!tried([&] { next = std::make_unique<Bank>(folder); })) return false;
    const auto last = remembered();
    shelf->setBank(nullptr, {});
    intake->setBank(nullptr, {});
    bank = std::move(next);
    sharedIds.clear();
    drawn.clear();
    tried([&] { bank->backUp(); });
    const auto known = bank->subjects();
    subjects->clear();
    subjects->addItems(known);
    if (known.contains(last["subject"].toString())) subject = last["subject"].toString();
    subjects->setCurrentText(subject);
    loadKinds();
    shelf->setBank(bank.get(), subject);
    intake->setBank(bank.get(), subject, aiFile);
    settings->show(bank.get(), suggested());
    remember();
    turn(Browse);
    if (!pendingShare.isEmpty()) {
        const auto path = std::exchange(pendingShare, {});
        QTimer::singleShot(0, this, [this, path] { openShare(path); });
    }
    return true;
}
void BankWindow::remember() {
    if (!Storage::isOn() || !bank) return;
    QSaveFile f(Storage::path("bank.json"));
    if (f.open(QFile::WriteOnly)) { f.write(QJsonDocument(QJsonObject{{"folder", bank->folder()}, {"subject", subject}}).toJson()); f.commit(); }
}
void BankWindow::turn(Page to) {
    wanted = to;
    emit turned(to);
    if (!bank) {
        // 停在想去的那一页，直接说缺什么、怎么办，建好就接着去
        static const QHash<int, QString> needs{{Browse, "还没有题库"}, {Material, "有了题库才能放资料"}, {Import, "有了题库才能把卷子认进来"}, {Settings, "还没有题库"}};
        settings->show(nullptr, suggested(), needs.value(to, "还没有题库"));
        pages->setCurrentIndex(Settings);
        top->hide();
        return sync();
    }
    pages->setCurrentIndex(to);
    top->setVisible(to == Browse);
    if (to == Browse) refresh();
    if (to == Import) intake->setBank(bank.get(), subject, aiFile);
    if (to == Material) { shelf->setBank(bank.get(), subject); shelf->enter(); }
    sync();
}
void BankWindow::refresh() {
    if (!bank) return;
    tried([&] { tree->show(*bank, tree->mode(), subject); });
    list_();
}
void BankWindow::search(const QString &text) { find->setText(text); later.stop(); list_(); }
void BankWindow::list_() {
    if (!bank) return;
    later.stop();
    tried([&] {
        auto f = sharedIds.isEmpty() ? tree->filter() : QJsonObject();
        const bool isPaper = f.contains("paper");
        if (!isPaper) {
            if (sharedIds.isEmpty()) f["subject"] = subject;
            f["sort"] = order->currentData().toString();
        }
        if (const auto t = find->text().trimmed(); !t.isEmpty()) f["query"] = t;
        if (!tag.isEmpty()) f["tag"] = tag;
        if (!kind->currentData().toString().isEmpty()) f["type_id"] = kind->currentData().toString();
        if (level->currentIndex() > 0) f["difficulty"] = level->currentIndex();
        if (const int days = since->currentData().toInt(); days >= 0) f["since"] = QDate::currentDate().addDays(-days).startOfDay().toUTC().toString("yyyy-MM-dd'T'HH:mm:ss'Z'");
        auto ids = bank->list(f);
        if (!sharedIds.isEmpty()) {
            const QSet<qint64> keep(sharedIds.begin(), sharedIds.end());
            ids.removeIf([&](qint64 id) { return !keep.contains(id); });
        }
        leaveShared->setVisible(!sharedIds.isEmpty());
        order->setEnabled(!isPaper);
        heading->setText(!sharedIds.isEmpty() ? "刚导入的题" : tag.isEmpty() ? tree->title() : "标签：" + tag);
        const bool isNarrowed = f.contains("query") || f.contains("type_id") || f.contains("difficulty") || f.contains("tag") || f.contains("since");
        count->setText(QString("%1 题").arg(ids.size()) + (isNarrowed ? "，按条件筛过" : ""));
        list->setNote(bank->list().isEmpty() ? "题库还是空的。\n\n点左边的“入库”把卷子认进来，或者点右上角“录入新题”。" : isNarrowed ? "没有符合条件的题。换个词，或者把上面的题型、难度、入库时间放开。" : "这里还没有题。\n\n把题目从别处拖到左边的这一项上就行。");
        if (ids == list->questions()) { list->reload(); side(); } else list->setQuestions(ids);
        side();
    });
    sync();
}
void BankWindow::side() { sync(); tried([&] { inspector->show(bank.get(), bank ? list->selection() : Bank::Ids(), subject, bank && shelf->data() && list->selection().size() == 1 ? shelf->data()->sourcesOf(list->selection()[0]) : QJsonArray()); }); }
void BankWindow::sync() {
    const bool isBrowsing = bank && pages->currentIndex() == Browse;
    put->setVisible(isBrowsing);
    put->setEnabled(isBrowsing && !list->selection().isEmpty() && tree->kind() != "deleted");
    back->setVisible(isBrowsing && !document.isEmpty());
    if (bank && pages->currentIndex() == Material) return working->setText("文件都在“" + QDir::toNativeSeparators(shelf->data() ? shelf->data()->root() : bank->folder()) + "”里，在外面改也会跟着变");
    if (bank && pages->currentIndex() == Import) return working->setText("↑↓ 换题　回车 入库　空格 改　删除键 跳过　　认过的都存着，随时可以关掉接着来");
    working->setText(isBrowsing && !document.isEmpty() ? QString("正在编辑：%1　%2 题").arg(document).arg(inside) : QString());
}

// ---- 动作 ----

void BankWindow::act(const QString &what) {
    const auto ids = list->selection();
    if (!bank || ids.isEmpty()) return;
    if (what == "share") return exportShare(ids);
    if (what == "edit" || what == "variant") return edit(ids[0], what == "variant");
    tried([&] {
        if (what == "remove") { bank->remove(ids); say(QString("%1 道题放进回收站了，可以放回来").arg(ids.size())); }
        if (what == "restore") { bank->restore(ids); say("放回来了"); }
        if (what == "purge") { const auto kept = bank->purge(ids); say(kept.isEmpty() ? "删掉了" : QString("%1 道还在试卷里，没有删").arg(kept.size()), !kept.isEmpty()); }
        if (what == "add") {
            emit questionsWanted(ids);
            return;
        }
        if (what == "make") {
            // 照列表里的次序归到各个大题，分值用题型里设的；卷还没存进题库，改好了再收
            const QString title = "新的试卷";
            QString error;
            std::shared_ptr<Core> core = Core::paper(Parts::text(bank->sheet(bank->grouped({{"title", title}}, ids), {{"place", "each"}}, false)), &error);
            if (!core) fail(error);
            emit documentReady(core, title);
            return;
        }
        if (what == "take.here") {
            auto p = bank->paper(tree->id());
            QJsonArray sections;
            for (const QJsonValue s : p["sections"].toArray()) { auto o = s.toObject(); QJsonArray items; for (const QJsonValue i : o["items"].toArray()) if (!ids.contains(i["question_id"].toInteger())) items << i; o["items"] = items; if (!items.isEmpty()) sections << o; }
            p["sections"] = sections;
            bank->savePaper(p);
            say("从卷里拿掉了，题还在题库里");
        }
    });
    refresh();
}
void BankWindow::edit(qint64 id, bool isVariant) {
    tried([&] {
        const auto q = bank->question(id);
        QuestionSheet sheet(*bank, q, isVariant ? QuestionSheet::Variant : QuestionSheet::Usual, this);
        if (sheetHook) sheetHook(sheet); else sheet.exec();
        if (sheet.saved().isEmpty()) return;
        say(isVariant ? "变式存好了" : "存好了");
        refresh();
        list->select({sheet.saved()["id"].toInteger()});
    });
    sync();
}
void BankWindow::newQuestion() {
    if (!bank) return;
    tried([&] {
        QJsonObject q{{"subject", subject}};
        // 正看着哪一章，新题就先归到哪一章
        if (tree->kind() == "topic") q["knowledge_points"] = QJsonArray{tree->id()};
        QuestionSheet sheet(*bank, q, QuestionSheet::Usual, this);
        if (sheetHook) sheetHook(sheet); else sheet.exec();
        if (sheet.saved().isEmpty()) return;
        refresh();
        list->select({sheet.saved()["id"].toInteger()});
        int n = 0;
        for (const QJsonValue s : bank->similar(sheet.saved())) n += s["level"] != "maybe";
        say(n ? "存进题库了。题库里还有很像的题，右边能看到" : "存进题库了", n);
    });
}
void BankWindow::collectFile(const QString &place) {
    QFile f(place);
    QString error = "读不出文件";
    std::unique_ptr<Core> core;
    if (f.open(QFile::ReadOnly)) core = Core::open(f.readAll(), &error);
    if (!core) return say("打不开“" + QFileInfo(place).fileName() + "”：" + error, true);
    const auto harvest = QJsonDocument::fromJson(core->query("questions")).object();
    if (harvest["questions"].toArray().isEmpty()) return say("里面还没有标好的试题。先点“编辑”，用“试题 › 批量识别”标好，再收进来", true);
    collect(harvest, QFileInfo(place).completeBaseName(), place);
}
void BankWindow::collect(const QJsonObject &harvest, const QString &name, const QString &place) {
    if (!bank) return say("先准备一个题库，再从编辑器里收题", true);
    tried([&] {
        CollectSheet sheet(*bank, harvest, name, subject, this);
        if (sheetHook) sheetHook(sheet); else sheet.exec();
        if (sheet.questions().isEmpty()) return;
        // 资料里的文件，记下题从哪里来，以后能从题找回原文件
        if (auto files = shelf->data(); files && !place.isEmpty()) {
            const auto at = QDir(files->root()).relativeFilePath(QFileInfo(place).canonicalFilePath());
            if (!at.startsWith("..")) { shelf->sync(false); for (const QJsonValue v : files->list()) if (v["path"] == at) files->link(v["id"].toInteger(), sheet.questions()); }
        }
        turn(Browse);
        find->clear();
        if (sheet.paper()) { switcher->findChildren<QToolButton *>()[1]->click(); tree->go("paper", sheet.paper()); }
        list_();
        list->select(sheet.questions());
        say(QString("收进来 %1 道").arg(sheet.added()) + (sheet.questions().size() > sheet.added() ? QString("，另有 %1 道用的是题库里原有的").arg(sheet.questions().size() - sheet.added()) : ""));
    });
}
void BankWindow::treeMenu(QTreeWidgetItem *item, QPoint at) {
    if (!bank || !item) return;
    const auto what = item->data(0, BankTree::Kind).toString();
    const auto id = item->data(0, BankTree::Id).toLongLong();
    if (what != "topic" && what != "paper") return;
    auto m = new QMenu(this);
    m->setAttribute(Qt::WA_DeleteOnClose);
    auto share = m->addAction(what == "topic" ? "把这一章存成题目包…" : "把这份卷的题存成题目包…", this, [this, what, id] {
        tried([&] { exportShare(bank->list({{what == "topic" ? "knowledge_point" : "paper", id}})); });
    });
    share->setToolTip(what == "topic" ? "把这一章和下级章节的题存成一个文件" : "把卷里的题存成一个文件发给同事");
    m->setToolTipsVisible(true);
    m->addAction("改名", this, [this, item] { tree->rename(item); });
    auto grades = m->addMenu("年级");
    QStringList known{"高一上", "高一下", "高二上", "高二下", "高三", "初一", "初二", "初三"};
    for (const QJsonValue g : bank->grades()) if (const auto n = g["grade"].toString(); !n.isEmpty() && !known.contains(n)) known << n;
    known << "不填";
    for (const auto &g : known) grades->addAction(g, this, [this, what, id, g] {
        const auto value = g == "不填" ? QString() : g;
        tried([&] { if (what == "topic") bank->setTopicGrade(id, value); else { auto p = bank->paper(id); p["grade"] = value; bank->savePaper(p); } });
        refresh();
    });
    if (what == "topic") {
        const auto use = bank->topicUsage(id);
        m->addSeparator();
        // 会影响多少先写在菜单上，不再弹窗问
        m->addAction(QString("删掉这一章（%1题目不删）").arg(use["topics"].toInt() ? QString("连同 %1 个下级，").arg(use["topics"].toInt()) : QString()), this, [this, id] { tried([&] { bank->removeTopic(id); }); refresh(); });
    } else {
        m->addAction("在编辑器里打开", this, [this, id] { openPaper(id); });
        m->addSeparator();
        m->addAction("删掉这份卷（题目不删）", this, [this, id] { tried([&] { bank->removePaper(id); }); refresh(); });
    }
    m->popup(at);
}

// ---- 出卷 ----

QString BankWindow::sheetOf(const Bank::Ids &ids) const {
    QJsonArray items;
    for (auto id : ids) items << QJsonObject{{"question_id", id}};
    return QString::fromUtf8(Parts::text(bank->sheet({{"title", ""}, {"sections", QJsonArray{QJsonObject{{"title", ""}, {"items", items}}}}}, {{"place", "each"}, {"subtitle", ""}, {"scores", false}}, false)));
}
void BankWindow::setDocument(const QString &name, int questions) { document = name; inside = questions; sync(); }
/// 一份卷排成普通文档，在编辑器里接着改。答案跟在每题后面
void BankWindow::openPaper(qint64 id) {
    tried([&] {
        const auto p = bank->paper(id);
        QString error;
        std::shared_ptr<Core> core = Core::paper(Parts::text(bank->sheet(p, {{"place", "each"}}, false)), &error);
        if (!core) fail(error);
        emit documentReady(core, p["title"].toString());
    });
}
