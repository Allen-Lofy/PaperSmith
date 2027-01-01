#include "BankSettings.h"
#include "Parts.h"
#include <QCheckBox>
#include <QComboBox>
#include <QDesktopServices>
#include <QDir>
#include <QDoubleSpinBox>
#include <QFile>
#include <QFileDialog>
#include <QGridLayout>
#include <QLineEdit>
#include <QUrl>

BankSettings::BankSettings(QWidget *parent) : QWidget(parent) {
    auto inner = new QWidget;
    auto wide = Parts::row(inner, 0);
    auto page = new QWidget;
    page->setMaximumWidth(820);
    body = Parts::column(page, 28, 8);
    wide->addStretch(1);
    wide->addWidget(page, 20);
    wide->addStretch(1);
    Parts::column(this)->addWidget(Parts::scroller(inner));
}
bool BankSettings::tried(const std::function<void()> &work) { try { work(); return true; } catch (const BankError &e) { emit failed(e.text); return false; } }
void BankSettings::head(const QString &text) { if (body->count()) body->addSpacing(18); auto l = Parts::label(text, "sheetTitle"); body->addWidget(l); }
void BankSettings::act(const QString &text, bool isMain, std::function<void()> work, const QString &note) {
    auto line = Parts::row(nullptr, 12);
    auto b = Parts::button(text, isMain);
    b->setFixedHeight(30);
    connect(b, &QToolButton::clicked, this, work);
    line->addWidget(b);
    line->addWidget(Parts::label(note, "caption"), 1);
    body->addLayout(line);
}

/// need 是没有题库时最上面那句话：为什么要先建一个
void BankSettings::show(Bank *b, const QString &folder, const QString &need) {
    bank = b;
    suggested = folder;
    Parts::empty(body);
    auto choose = [this](const QString &title) { return QFileDialog::getExistingDirectory(this, title, QFileInfo(suggested).path()); };
    auto open = [this, choose] {
        const auto f = choose("打开题库文件夹");
        if (f.isEmpty()) return;
        if (!Bank::version(f)) return void(emit failed("这个文件夹里没有题库"));
        emit folderChosen(f);
    };
    if (!bank) {
        head(need.isEmpty() ? "还没有题库" : need);
        body->addWidget(Parts::label("题库就是一个普通的文件夹，题目、配图、试卷都在里面。想换电脑或备份，把整个文件夹拷走就行。"));
        body->addSpacing(6);
        auto samples = new QCheckBox("放进 12 道示例题，先试试组卷");
        samples->setObjectName("samples");
        auto make = [this, samples](const QString &folder) { const bool isWanted = samples->isChecked(); emit folderChosen(folder); if (isWanted) emit samplesWanted(); };
        act("新建题库", true, [this, make] { make(suggested); }, "放在 " + QDir::toNativeSeparators(suggested));
        act("新建到别的地方…", false, [choose, make] { if (const auto f = choose("题库放在哪个文件夹里"); !f.isEmpty()) make(Bank::version(f) ? f : f + "/我的题库"); });
        body->addWidget(samples);
        act("打开已有的题库…", false, open);
        body->addStretch();
        return;
    }
    head("题库文件夹");
    body->addWidget(Parts::label(QDir::toNativeSeparators(bank->folder())));
    act("打开文件夹", false, [this] { QDesktopServices::openUrl(QUrl::fromLocalFile(bank->folder())); });
    act("换一个题库…", false, open);
    act("现在备份", false, [this] { tried([&] { const auto f = bank->backUp(); emit told(f.isEmpty() ? "今天已经备份过了" : "备份好了"); }); }, "每天第一次打开时自动备份一份，留最近 10 份。配图不会变，不用另外备份。");
    act("清理没用到的配图", false, [this] { tried([&] { emit told(QString("挪走了 %1 张，放在 assets/不用的 里").arg(bank->sweepPictures())); }); });

    if (bank->list().isEmpty()) act("放进 12 道示例题", false, [this] { emit samplesWanted(); }, "自编的高一数学题，带“示例”标签。不要了就点这个标签，全选删掉。");

    head("章节目录");
    body->addWidget(Parts::label("装上以后可以在左边的目录里改名、增删、拖动换次序。已经有的同名章节沿用，不会重复。", "caption"));
    for (const auto &name : QDir(":/bank/outlines").entryList()) {
        QFile f(":/bank/outlines/" + name);
        if (!f.open(QFile::ReadOnly)) continue;
        const auto outline = QJsonDocument::fromJson(f.readAll()).object();
        act("装上" + outline["title"].toString(), false, [this, outline] { if (tried([&] { bank->addOutline(outline); })) { emit told("章节装好了"); emit changed(); } });
    }
    act("从文件装…", false, [this] {
        QFile f(QFileDialog::getOpenFileName(this, "章节目录", {}, "目录文件 (*.json)"));
        if (f.fileName().isEmpty() || !f.open(QFile::ReadOnly)) return;
        const auto o = QJsonDocument::fromJson(f.readAll()).object();
        if (o["topics"].toArray().isEmpty()) return void(emit failed("这个文件里没有章节"));
        if (tried([&] { bank->addOutline(o); })) { emit told("章节装好了"); emit changed(); }
    });
    head("题型");
    types();
    body->addStretch();
}

/// 一行一种题型，改了马上存
void BankSettings::types() {
    body->addWidget(Parts::label("改过的内置题型可以恢复原样。满分写 0 表示组卷时再定。", "caption"));
    auto table = new QWidget;
    auto grid = new QGridLayout(table);
    grid->setContentsMargins(0, 4, 0, 4);
    grid->setHorizontalSpacing(8);
    grid->setVerticalSpacing(5);
    grid->setColumnStretch(0, 1);
    const QStringList heads{"名称", "满分", "部分给分", "选项几列", "答题留几行", ""};
    for (int i = 0; i < heads.size(); ++i) grid->addWidget(Parts::label(heads[i], "caption"), 0, i);
    int r = 0;
    for (const QJsonValue v : bank->types()) {
        const auto t = v.toObject();
        ++r;
        // 改哪一项就从现存的读一遍，再存那一项
        auto store = [this, id = t["id"].toString()](std::function<void(QJsonObject &)> change) {
            tried([&] { auto now = bank->type(id); change(now); bank->saveType(now); });
            emit changed();
            QMetaObject::invokeMethod(this, [this] { show(bank, suggested); }, Qt::QueuedConnection);
        };
        auto part = [store](const char *group, const char *key, const QJsonValue &value) { store([&](QJsonObject &o) { auto g = o[group].toObject(); g[key] = value; o[group] = g; }); };
        auto name = new QLineEdit(t["name"].toString());
        connect(name, &QLineEdit::editingFinished, this, [name, store, old = name->text()] { if (name->text() != old) store([&](QJsonObject &o) { o["name"] = name->text(); }); });
        grid->addWidget(name, r, 0);
        auto number = [&](int column, const char *group, const char *key, int most) {
            auto s = new QDoubleSpinBox;
            s->setDecimals(0);
            s->setRange(0, most);
            s->setValue(t[group].toObject()[key].toDouble());
            s->setKeyboardTracking(false);
            s->setFixedWidth(64);
            connect(s, &QDoubleSpinBox::valueChanged, this, [part, group, key](double n) { part(group, key, n); });
            grid->addWidget(s, r, column);
        };
        number(1, "scoring", "full", 200);
        const auto base = t["base"].toString();
        if (t["multiple"].toBool()) {
            auto c = new QComboBox;
            for (auto [text, key] : {std::pair{"全对才给", "none"}, {"按对的个数", "per_correct"}, {"漏选给固定分", "fixed"}}) c->addItem(text, key);
            c->setCurrentIndex(c->findData(t["scoring"].toObject()["partial"].toString()));
            connect(c, &QComboBox::activated, this, [part, c] { part("scoring", "partial", c->currentData().toString()); });
            grid->addWidget(c, r, 2);
        }
        if (QStringList{"choice", "cloze", "shared_choice"}.contains(base)) {
            auto c = new QComboBox;
            for (int n : {0, 1, 2, 4}) c->addItem(n ? QString::number(n) : "自动", n);
            c->setCurrentIndex(c->findData(t["layout"].toObject()["option_columns"].toInt()));
            connect(c, &QComboBox::activated, this, [part, c] { part("layout", "option_columns", c->currentData().toInt()); });
            grid->addWidget(c, r, 3);
        }
        if (QStringList{"solution", "essay", "fill"}.contains(base)) number(4, "layout", "answer_lines", 60);
        if (!t["builtin"].toBool() || t["modified"].toBool()) {
            auto b = Parts::link(t["builtin"].toBool() ? "恢复原样" : "删掉");
            connect(b, &QToolButton::clicked, this, [this, id = t["id"].toString()] { tried([&] { bank->removeType(id); }); emit changed(); QMetaObject::invokeMethod(this, [this] { show(bank, suggested); }, Qt::QueuedConnection); });
            grid->addWidget(b, r, 5);
        }
    }
    body->addWidget(table);
    auto line = Parts::row(nullptr, 8);
    auto name = new QLineEdit;
    name->setPlaceholderText("新题型的名称，如“双选题”");
    auto base = new QComboBox;
    for (const QJsonValue t : bank->types()) if (t["builtin"].toBool()) base->addItem("和“" + t["name"].toString() + "”一样", t["id"].toString());
    auto add = Parts::button("加题型");
    connect(add, &QToolButton::clicked, this, [this, name, base] {
        if (tried([&] { auto t = bank->type(base->currentData().toString()); t.remove("id"); t["name"] = name->text(); bank->saveType(t); })) { emit changed(); show(bank, suggested); }
    });
    line->addWidget(name, 1);
    line->addWidget(base);
    line->addWidget(add);
    body->addLayout(line);
}
