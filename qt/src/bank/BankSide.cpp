#include "BankSide.h"
#include "Parts.h"
#include <QComboBox>
#include <QCompleter>
#include <QFormLayout>
#include <QLineEdit>

QHash<qint64, QString> topicPaths(const Bank &bank, const QString &subject) {
    QHash<qint64, std::pair<qint64, QString>> all;
    for (const QJsonValue t : bank.topics(subject)) all[t["id"].toInteger()] = {t["parent_id"].toInteger(), t["name"].toString()};
    QHash<qint64, QString> out;
    for (auto it = all.begin(); it != all.end(); ++it) { QStringList path; for (auto id = it.key(); id && all.contains(id); id = all[id].first) path.prepend(all[id].second); out[it.key()] = path.join(" › "); }
    return out;
}

BankSide::BankSide(QWidget *parent) : QWidget(parent) {
    setObjectName("bankSide");
    setAttribute(Qt::WA_StyledBackground);
    setFixedWidth(290);
    auto inner = new QWidget;
    body = Parts::column(inner, 16, 7);
    Parts::column(this)->addWidget(Parts::scroller(inner));
}
void BankSide::head(const QString &text) { if (body->count()) body->addSpacing(12); body->addWidget(Parts::label(text, "formTitle")); }
void BankSide::row(const QString &text, const QString &note, const QString &kind, qint64 id) {
    auto r = new Parts::LinkRow(text, note, false);
    r->go = [this, kind, id] { emit went(kind, id); };
    body->addWidget(r);
}
QWidget *BankSide::field(const QString &name, QWidget *value) {
    auto w = new QWidget;
    auto r = Parts::row(w, 6);
    auto l = Parts::label(name, "caption");
    l->setFixedWidth(52);
    r->addWidget(l);
    r->addWidget(value, 1);
    body->addWidget(w);
    return value;
}
QWidget *BankSide::stars(int level) {
    auto w = new QWidget;
    auto r = Parts::row(w, 0);
    static const QStringList names{"很容易", "容易", "中等", "较难", "很难"};
    for (int i = 1; i <= 5; ++i) {
        auto b = Parts::link(i <= level ? "●" : "○");
        b->setToolTip(names[i - 1]);
        // 再点一下现在的难度就是不填
        connect(b, &QToolButton::clicked, this, [this, i, level] { emit fieldsChanged({{"difficulty", i == level ? QJsonValue() : QJsonValue(i)}}); });
        r->addWidget(b);
    }
    r->addWidget(Parts::label(level ? names[level - 1] : "没填", "caption"), 1);
    return w;
}

void BankSide::show(const Bank *b, const Bank::Ids &ids, const QString &subject, const QJsonArray &sources) {
    bank = b;
    Parts::empty(body);
    if (!bank || ids.isEmpty()) {
        auto l = Parts::label("点一道题，这里显示它的知识点、出现在哪些卷、难度和来源。\n\n按住 Command（Windows 是 Ctrl）或 Shift 可以选好几道，一起归类、改难度、放进文档。\n\n双击题目可以改。题目也可以直接拖到左边的章节或试卷上。", "caption");
        body->addWidget(l);
        body->addStretch();
        return;
    }
    const bool isOne = ids.size() == 1;
    const auto q = bank->question(ids[0]);
    const auto paths = topicPaths(*bank, subject);
    // 好几道题时只列每道都有的
    QHash<qint64, int> topics;
    QHash<QString, int> tags;
    bool isDeleted = false;
    QJsonObject common;
    for (auto id : ids) {
        const auto x = bank->question(id);
        for (const QJsonValue t : x["knowledge_points"].toArray()) ++topics[t.toInteger()];
        for (const QJsonValue t : x["tags"].toArray()) ++tags[t.toString()];
        isDeleted = isDeleted || !x["deleted_at"].isNull();
        for (auto key : {"type_id", "difficulty", "grade"}) if (id == ids[0]) common[key] = x[key]; else if (common[key] != x[key]) common[key] = QJsonValue();
    }
    if (isDeleted) {
        body->addWidget(Parts::label(isOne ? "这道题在回收站里" : QString("回收站里的 %1 道题").arg(ids.size()), "formTitle"));
        for (auto [text, what] : {std::pair{"放回题库", "restore"}, {"彻底删掉", "purge"}}) { auto x = Parts::button(text, false, true); connect(x, &QToolButton::clicked, this, [this, w = QString(what)] { emit asked(w); }); body->addWidget(x); }
        body->addWidget(Parts::label("还在试卷里的题不会真的删掉。", "caption"));
        body->addStretch();
        return;
    }
    if (!isOne) { body->addWidget(Parts::label(QString("选中 %1 道题").arg(ids.size()), "formTitle")); body->addWidget(Parts::label("下面改的，每一道都跟着改。", "caption")); }

    head(isOne ? "知识点" : "共同的知识点");
    for (auto it = topics.begin(); it != topics.end(); ++it) {
        if (it.value() != ids.size()) continue;
        const auto path = paths.value(it.key());
        auto r = new Parts::LinkRow(path.section(" › ", -1), "", true);
        r->setToolTip(path);
        r->go = [this, id = it.key()] { emit went("topic", id); };
        r->canCut([this, id = it.key()] { emit topicChanged(id, false); });
        body->addWidget(r);
    }
    auto find = new QLineEdit;
    find->setPlaceholderText("加一个知识点，打几个字就能找");
    auto names = paths.values();
    names.sort();
    auto complete = new QCompleter(names, find);
    complete->setFilterMode(Qt::MatchContains);
    complete->setCaseSensitivity(Qt::CaseInsensitive);
    find->setCompleter(complete);
    // 选中的写法是整条路径，照它反查编号
    auto take = [this, paths](const QString &path) { for (auto it = paths.begin(); it != paths.end(); ++it) if (it.value() == path) { emit topicChanged(it.key(), true); return true; } return false; };
    connect(complete, qOverload<const QString &>(&QCompleter::activated), this, [take](const QString &p) { take(p); }, Qt::QueuedConnection);
    connect(find, &QLineEdit::returnPressed, this, [this, find, take] { const auto t = find->text().trimmed(); if (!t.isEmpty() && !take(t)) emit topicWanted(t); }, Qt::QueuedConnection);
    body->addWidget(find);

    if (isOne) {
        const auto papers = bank->papersWith(ids[0]);
        head("出现在这些试卷");
        for (const QJsonValue p : papers) row(p["title"].toString(), QString("第 %1 题").arg(p["number"].toInt()), "paper", p["id"].toInteger());
        body->addWidget(Parts::label(papers.isEmpty() ? "还没用过。" : papers.size() == 1 ? "题目只存一份，在这里改，卷里也跟着变。" : QString("题目只存一份，改错字时 %1 份卷都跟着变。只想改其中一份，用“另存为变式”。").arg(papers.size()), "caption"));
        if (!sources.isEmpty()) head("从这里收来的");
        for (const QJsonValue s : sources) {
            const auto name = s["path"].toString().section('/', -1);
            if (!s["isMissing"].toBool()) { row(name, "去看看", "file", s["id"].toInteger()); continue; }
            auto gone = Parts::label(name + "（原文件已删，题还在）", "caption");
            gone->setTextFormat(Qt::PlainText);
            body->addWidget(gone);
        }
        if (const auto family = bank->variants(ids[0]); !family.isEmpty()) { head("变式"); for (auto id : family) { const auto v = bank->question(id); row(v["variant_of"].isNull() ? "原题" : "变式", Parts::date(v["created_at"].toString()), "question", id); } }
        int n = 0;
        for (const QJsonValue s : bank->similar(q, 6)) {
            if (s["level"] == "maybe" || bank->variants(ids[0]).contains(s["id"].toInteger())) continue;
            if (!n++) head("题库里很像的");
            row(Parts::levelName(s["level"].toString()), "去看看", "question", s["id"].toInteger());
        }
    }

    head("题目");
    auto type = new QComboBox;
    for (const QJsonValue t : bank->types()) type->addItem(t["name"].toString(), t["id"].toString());
    type->setCurrentIndex(type->findData(common["type_id"].toString()));
    // 换题型要改内容的结构，成批时只能在同一种结构里换
    connect(type, &QComboBox::activated, this, [this, type] { emit fieldsChanged({{"type_id", type->currentData().toString()}}); });
    field("题型", type);
    field("难度", stars(common["difficulty"].toInt()));
    auto line = [&](const QString &name, const QString &text, const QString &hint, std::function<void(const QString &)> done) {
        auto e = new QLineEdit(text);
        e->setPlaceholderText(hint);
        connect(e, &QLineEdit::editingFinished, this, [e, text, done] { if (e->text() != text) done(e->text()); });
        field(name, e);
    };
    const auto effective = q["effective_grade"].toString();
    line("年级", common["grade"].toString(), isOne && q["grade"].isNull() && !effective.isEmpty() ? effective + "（跟着章节或试卷）" : "没填", [this](const QString &t) { emit fieldsChanged({{"grade", t}}); });
    if (isOne) {
        line("年份", q["source_year"].isNull() ? QString() : QString::number(q["source_year"].toInteger()), "", [this](const QString &t) { emit detailsChanged({{"source_year", t.toInt() ? QJsonValue(t.toInt()) : QJsonValue()}}); });
        for (auto [name, key] : {std::pair{"地区", "source_region"}, {"考试", "source_exam"}, {"题号", "source_number"}}) line(name, q[key].toString(), "", [this, k = QString(key)](const QString &t) { emit detailsChanged({{k, t}}); });
    }
    if (isOne) field("入库时间", Parts::label(Parts::day(q["created_at"].toString(), true)));
    QStringList shared;
    for (auto it = tags.begin(); it != tags.end(); ++it) if (it.value() == ids.size()) shared << it.key();
    shared.sort();
    auto tag = new QLineEdit;
    tag->setPlaceholderText(shared.isEmpty() ? "加标签" : "再加一个");
    auto known = new QCompleter(bank->tags(), tag);
    tag->setCompleter(known);
    connect(tag, &QLineEdit::returnPressed, this, [this, tag] { if (const auto t = tag->text().trimmed(); !t.isEmpty()) emit tagChanged(t, true); }, Qt::QueuedConnection);
    field("标签", tag);
    for (const auto &t : shared) { auto r = new Parts::LinkRow(t, "", false); r->go = [this, t] { emit went("tag:" + t, 0); }; r->canCut([this, t] { emit tagChanged(t, false); }); body->addWidget(r); }

    body->addSpacing(12);
    auto act = [&](const QString &text, const char *what, bool isMain = false, bool isOff = false) {
        auto x = Parts::button(text, isMain, true);
        x->setEnabled(!isOff);
        if (QLatin1StringView(what) == "share") x->setToolTip("把选中的题存成一个文件发给同事");
        connect(x, &QToolButton::clicked, this, [this, w = QString(what)] { emit asked(w); });
        body->addWidget(x);
    };
    act("放进正在编辑的文档", "add", true);
    act("组成一份新卷", "make");
    act("存成题目包…", "share");
    if (isOne) { act("改题目", "edit"); act("另存为变式", "variant"); }
    act("放进回收站", "remove");
    body->addStretch();
}
