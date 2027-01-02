#include "QuestionSheet.h"
#include "BankSide.h"
#include "Clipboard.h"
#include "PageView.h"
#include "Parts.h"
#include "Ribbon.h"
#include <QApplication>
#include <QBuffer>
#include <QClipboard>
#include <QComboBox>
#include <QCompleter>
#include <QFile>
#include <QFileDialog>
#include <QKeySequence>
#include <QLineEdit>
#include <QMimeData>
#include <QShortcut>

static QJsonObject config(const char *name) { QFile f(QString(":/config/%1.json").arg(name)); return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject(); }

QuestionSheet::QuestionSheet(Bank &b, QJsonObject q, How h, QWidget *parent) : QDialog(parent), bank(b), question(std::move(q)), how(h) {
    const bool isNew = !question["id"].toInteger();
    setWindowTitle(how == Draft ? "校对" : isNew ? "录入新题" : how == Variant ? "另存为变式" : "改题目");
    setObjectName("sheet");
    resize(1180, 800);
    auto all = Parts::column(this);
    auto head = Parts::panel("sheetHead");
    auto top = Parts::row(head, 10);
    top->setContentsMargins(16, 10, 16, 10);
    auto title = Parts::label(windowTitle(), "sheetTitle");
    title->setWordWrap(false);
    top->addWidget(title);
    notice = Parts::label("", "caption");
    top->addWidget(notice, 1);
    all->addWidget(head);

    ribbon = new Ribbon([this](const QString &id) { return core ? core->commandState(id.toUtf8()) : 0; }, [](const QString &) { return QString(); });
    connect(ribbon, &Ribbon::turned, this, [this] { ribbon->refresh(core.get()); });
    connect(ribbon, &Ribbon::triggered, this, [this](const QString &id) { page->run(id.toUtf8()); });
    connect(ribbon, &Ribbon::picked, this, [this](const QString &name, const QString &value) { page->set(name.toUtf8(), value); });
    connect(ribbon, &Ribbon::insertion, this, [this](const QString &markup) { page->insertTemplate(markup); });
    ribbon->show("formula");
    // 只要用得上的三页
    auto strip = Parts::panel("bar");
    auto names = Parts::row(strip, 2);
    names->setContentsMargins(12, 4, 12, 4);
    names->addWidget(Parts::segments({"公式", "符号", "文字"}, 0, [this](int i) { ribbon->show(QStringList{"formula", "symbol", "text"}[i]); }));
    names->addSpacing(14);
    tools = Parts::row(nullptr, 6);
    names->addLayout(tools);
    names->addStretch();
    all->addWidget(strip);
    all->addWidget(ribbon);

    auto middle = Parts::row(nullptr, 0);
    page = new PageView;
    auto work = Parts::column(nullptr);
    original = new QLabel;
    original->setAlignment(Qt::AlignCenter);
    original->setStyleSheet("background: white; padding: 6px;");
    original->hide();
    work->addWidget(original);
    work->addWidget(page, 1);
    middle->addLayout(work, 1);
    auto side = Parts::panel("bankSide");
    side->setFixedWidth(270);
    auto form = Parts::column(side, 16, 7);
    auto field = [&](const QString &name, auto *w) { form->addWidget(Parts::label(name, "caption")); form->addWidget(w); form->addSpacing(4); return w; };
    kinds = field("题型", new QComboBox);
    for (const QJsonValue t : bank.types()) kinds->addItem(t["name"].toString(), t["id"].toString());
    level = field("难度", new QComboBox);
    level->addItems({"没填", "很容易", "容易", "中等", "较难", "很难"});
    level->setCurrentIndex(question["difficulty"].toInt());
    topic = field("知识点（用分号隔开）", new QLineEdit);
    const auto paths = topicPaths(bank, question["subject"].toString());
    QStringList mine;
    for (const QJsonValue t : question["knowledge_points"].toArray()) {
        if (!t.isArray()) { mine << paths.value(t.toInteger()); continue; }
        QStringList path;
        for (const QJsonValue n : t.toArray()) path << n.toString();
        mine << path.join(" › ");
    }
    topic->setText(mine.join("；"));
    topic->setCursorPosition(0);
    topic->setPlaceholderText("打几个字就能找");
    auto known = paths.values();
    known.sort();
    // 一格里可以填几个：只补最后一段
    struct Last : QCompleter {
        using QCompleter::QCompleter;
        QStringList splitPath(const QString &path) const override { return {path.section("；", -1).trimmed()}; }
        QString pathFromIndex(const QModelIndex &i) const override { const auto e = qobject_cast<QLineEdit *>(widget()); auto before = e->text().section("；", 0, -2); return (before.isEmpty() ? "" : before + "；") + i.data().toString(); }
    };
    auto complete = new Last(known, topic);
    complete->setFilterMode(Qt::MatchContains);
    topic->setCompleter(complete);
    grade = field("年级（不填就跟着章节、试卷）", new QLineEdit(question["grade"].toString()));
    year = field("来源：年份", new QLineEdit(question["source_year"].isDouble() ? QString::number(question["source_year"].toInteger()) : QString()));
    region = field("地区", new QLineEdit(question["source_region"].toString()));
    exam = field("考试", new QLineEdit(question["source_exam"].toString()));
    number = field("第几题", new QLineEdit(question["source_number"].toString()));
    form->addStretch();
    middle->addWidget(side);
    all->addLayout(middle, 1);

    auto foot = Parts::panel("sheetFoot");
    auto bottom = Parts::row(foot, 8);
    bottom->setContentsMargins(16, 9, 16, 9);
    message = Parts::label("", "notice");
    bottom->addWidget(message, 1);
    auto cancel = Parts::button("取消");
    connect(cancel, &QToolButton::clicked, this, &QDialog::reject);
    bottom->addWidget(cancel);
    if (isNew && how != Draft) {
        auto more = Parts::button("存好，再录一道");
        connect(more, &QToolButton::clicked, this, [this] {
            if (!save()) return;
            // 题型、章节、来源留着，内容清空
            for (auto key : {"id", "uuid", "revision"}) question.remove(key);
            question["body"] = bodyFor(type);
            open();
        });
        bottom->addWidget(more);
    }
    saver = Parts::button(how == Draft ? "改好了" : how == Variant ? "存成变式" : isNew ? "存进题库" : "存好", true);
    connect(saver, &QToolButton::clicked, this, [this] { if (save()) accept(); });
    bottom->addWidget(saver);
    all->addWidget(foot);

    connect(kinds, &QComboBox::activated, this, [this] { setType(kinds->currentData().toString()); });
    // 键位和主窗口一样
    const auto keys = config("keymap");
    auto shortcut = [&](const QKeySequence &key, std::function<void()> work) { if (!key.isEmpty()) connect(new QShortcut(key, page, nullptr, nullptr, Qt::WidgetShortcut), &QShortcut::activated, this, work); };
    for (auto it = keys.begin(); it != keys.end(); ++it) if (it->isString() && !it.key().startsWith("file.") && !it.key().startsWith("view.") && !it.key().startsWith("edit.")) shortcut(QKeySequence(it->toString().replace("cmd", "Ctrl").replace("opt", "Alt")), [this, id = it.key()] { if (core->commandState(id.toUtf8())) page->run(id.toUtf8()); });
    shortcut(QKeySequence::Undo, [this] { page->run("edit.undo"); });
    shortcut(QKeySequence::Redo, [this] { page->run("edit.redo"); });
    shortcut(QKeySequence::SelectAll, [this] { page->run("edit.selectAll"); });
    shortcut(QKeySequence::Paste, [this] { paste(QApplication::clipboard()->mimeData()); });
    for (bool cuts : {false, true}) shortcut(cuts ? QKeySequence::Cut : QKeySequence::Copy, [this, cuts] {
        if (!core->state().hasSelection) return;
        QApplication::clipboard()->setMimeData(copied());
        if (cuts) page->run("edit.cut");
    });
    shortcut(QKeySequence::Save, [this] { if (save()) accept(); });
    connect(page, &PageView::changed, this, [this] { ribbon->refresh(core.get()); if (core->state().isModified) isChanged = true; });

    if (question["type_id"].toString().isEmpty()) question["type_id"] = "single_choice";
    type = bank.type(question["type_id"].toString());
    kinds->setCurrentIndex(kinds->findData(question["type_id"].toString()));
    if (!question["body"].isObject()) question["body"] = bodyFor(type);
    if (how == Variant) notice->setText("原题不变，存成新的一道。两道互相找得到。");
    else if (!isNew) if (const auto used = bank.papersWith(question["id"].toInteger()); !used.isEmpty()) notice->setText(used.size() == 1 ? "这道题在“" + used[0].toObject()["title"].toString() + "”里，改了那份卷也跟着变。" : QString("这道题在 %1 份卷里，改了都会跟着变。只想改一份，用“另存为变式”。").arg(used.size()));
    open();
}
void QuestionSheet::setOriginal(const QImage &image) {
    if (image.isNull()) return;
    // 太高的缩一缩，给编辑区留地方
    const double scale = devicePixelRatioF(), zoom = std::min({1.0, 860 * scale / image.width(), 260 * scale / image.height()});
    auto shown = QPixmap::fromImage(image.scaled(image.size() * zoom, Qt::IgnoreAspectRatio, Qt::SmoothTransformation));
    shown.setDevicePixelRatio(scale);
    original->setPixmap(shown);
    original->show();
}
QuestionSheet::~QuestionSheet() { page->setCore(nullptr); }

bool QuestionSheet::tried(const std::function<void()> &work) {
    try { work(); message->clear(); return true; } catch (const BankError &e) { message->setText(e.text); return false; }
}
void QuestionSheet::open() {
    QString error;
    auto next = Core::paper(Parts::text(bank.sheet(question, {{"width", 180}, {"isEditing", true}, {"number", 0}})), &error);
    if (!next) { message->setText(error); return; }
    // 换好了再放掉旧的，编辑区还在用它
    const auto old = std::exchange(core, std::move(next));
    page->setCore(core.get());
    before = QJsonDocument::fromJson(core->query("question")).object();
    page->fit(false);
    showTools();
    ribbon->refresh(core.get());
    page->setFocus();
}
void QuestionSheet::showTools() {
    Parts::empty(tools);
    const auto base = type["base"].toString();
    QList<std::pair<QString, QString>> list;
    if (base == "choice" || base == "shared_choice") list << std::pair{"加一个选项", "option"};
    if (base == "choice") list << std::pair{"加一个命题", "statement"};
    if (base == "solution") list << std::pair{"加一问", "part"} << std::pair{"加一个可选条件", "condition"};
    if (base == "group") list << std::pair{"加选择小题", "child.choice"} << std::pair{"加填空小题", "child.fill"} << std::pair{"加解答小题", "child.solution"};
    if (QStringList{"fill", "cloze", "shared_choice", "group"}.contains(base)) list << std::pair{"插入一个空", "blank"};
    list << std::pair{"配图…", "picture"} << std::pair{"简要过程", "brief"};
    for (const auto &[text, what] : list) {
        auto b = Parts::button(text);
        connect(b, &QToolButton::clicked, this, [this, w = what] { add(w); });
        tools->addWidget(b);
    }
}

bool QuestionSheet::collect() {
    return tried([&] {
        const auto after = QJsonDocument::fromJson(core->query("question")).object();
        question["body"] = bank.edited(type, question["body"].toObject(), before, after);
    });
}
void QuestionSheet::restore(const QJsonObject &body) { question["body"] = body; isChanged = true; open(); }
void QuestionSheet::setType(const QString &id) {
    if (!collect()) { kinds->setCurrentIndex(kinds->findData(question["type_id"].toString())); return; }
    type = bank.type(id);
    question["type_id"] = id;
    restore(bodyFor(type, question["body"].toObject()));
    kinds->setCurrentIndex(kinds->findData(id));
}
void QuestionSheet::add(const QString &what) {
    if (what == "blank") return page->insertTemplate("\\blank{6}");
    if (what == "picture") {
        for (const auto &file : QFileDialog::getOpenFileNames(this, "配图", {}, "图片 (*.png *.jpg *.jpeg *.gif *.webp *.svg)")) {
            QFile f(file);
            if (!f.open(QFile::ReadOnly) || !collect()) continue;
            tried([&] {
                const auto picture = bank.addPicture(f.readAll());
                auto body = question["body"].toObject();
                auto figures = body.value("figures").toArray();
                figures << QJsonObject{{"asset", picture["key"]}};
                body["figures"] = figures;
                // 位置和大小存的时候按题目补，这里先给个合适的，马上看得见
                restore(body);
            });
        }
        return;
    }
    if (!collect()) return;
    auto body = question["body"].toObject();
    auto append = [&](const char *key, const QJsonValue &v) { auto a = body.value(key).toArray(); a << v; body[key] = a; };
    if (what == "option") { const auto n = body["options"].toArray().size(); append("options", QJsonObject{{"label", optionLabels(type["label_style"].toString(), type["custom_labels"].toString(), int(n) + 1).last()}, {"text", ""}}); }
    if (what == "statement") append("statements", "");
    if (what == "part") append("parts", QJsonObject{{"stem", ""}, {"answer", ""}, {"solution", ""}});
    if (what == "condition") append("conditions", "");
    if (what == "brief" && body["brief"].toString().isEmpty()) body["brief"] = "　";
    if (what.startsWith("child.")) {
        const auto base = what.mid(6);
        for (const QJsonValue t : bank.types()) if (t["base"] == base) { auto child = bodyFor(t.toObject()); append("children", child); break; }
    }
    restore(body);
}
QMimeData *QuestionSheet::copied() const { return Clipboard::copied(*core); }
void QuestionSheet::paste(const QMimeData *data) {
    if (!data || page->isOutput) return;
    if (data->hasFormat(Clipboard::fragment)) page->set("paste.fragment", QString::fromUtf8(data->data(Clipboard::fragment)));
    else if (Clipboard::pasteRich(*page, *data)) return;
    else if (data->hasImage()) {
        QByteArray png;
        QBuffer out(&png);
        out.open(QBuffer::WriteOnly);
        qvariant_cast<QImage>(data->imageData()).save(&out, "PNG");
        page->set("insert.picture", "150 " + QString::fromLatin1(png.toBase64()));
    } else if (data->hasText()) page->set("paste.text", data->text());
}

bool QuestionSheet::save() {
    if (!collect()) return false;
    return tried([&] {
        const auto diff = level->currentIndex();
        question["difficulty"] = diff ? QJsonValue(diff) : QJsonValue();
        question["grade"] = grade->text();
        question["source_year"] = year->text().toInt() ? QJsonValue(year->text().toInt()) : QJsonValue();
        question["source_region"] = region->text();
        question["source_exam"] = exam->text();
        question["source_number"] = number->text();
        const auto subject = question["subject"].toString();
        QJsonArray topics;
        for (const auto &path : topic->text().split("；", Qt::SkipEmptyParts)) if (!path.trimmed().isEmpty()) {
            QStringList names;
            for (const auto &n : path.split("›", Qt::SkipEmptyParts)) names << n.trimmed();
            topics << bank.topicAt(subject, names);
        }
        question["knowledge_points"] = topics;
        if (question["body"].toObject()["stem"].toString().trimmed().isEmpty()) fail("题干还空着");
        done = how == Draft ? question : how == Variant ? bank.saveVariant(question["id"].toInteger(), question) : bank.save(question);
        isChanged = false;
    });
}
void QuestionSheet::reject() {
    // 有改动时按第二次才真的关，不另外弹窗
    if ((isChanged || core->state().isModified) && message->text() != "改动还没存。再按一次“取消”就不要了") { message->setText("改动还没存。再按一次“取消”就不要了"); return; }
    QDialog::reject();
}
