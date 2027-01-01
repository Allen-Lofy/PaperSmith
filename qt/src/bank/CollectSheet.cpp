#include "CollectSheet.h"
#include "BankSide.h"
#include "Parts.h"
#include <QCheckBox>
#include <QComboBox>
#include <QCompleter>
#include <QLineEdit>
#include <QRegularExpression>

/// 大题标题里自己打的序号和“（每题 5 分）”去掉，出卷时会重新编、重新算
static QString plain(QString title) {
    static const QRegularExpression lead("^\\s*([一二三四五六七八九十]+|\\d+)\\s*[、．.]\\s*"), tail("\\s*[（(：:][^（(：:]*(分|题)[^（(：:]*[)）]?.*$");
    title.remove(lead);
    title.remove(tail);
    return title.trimmed();
}

CollectSheet::CollectSheet(Bank &b, const QJsonObject &harvest, const QString &name, const QString &of, QWidget *parent) : QDialog(parent), bank(b), subject(of) {
    setWindowTitle("收进题库");
    setObjectName("sheet");
    resize(980, 780);
    auto all = Parts::column(this);
    auto head = Parts::panel("sheetHead");
    auto top = Parts::column(head, 16, 8);
    auto line = Parts::row(nullptr, 10);
    auto heading = Parts::label("收进题库", "sheetTitle");
    heading->setWordWrap(false);
    line->addWidget(heading);
    line->addWidget(Parts::label("核对一下题型，不要的去掉勾。原文档不会改。", "caption"), 1);
    top->addLayout(line);
    auto fields = Parts::row(nullptr, 8);
    asPaper = new QCheckBox("连同试卷一起记下来");
    asPaper->setChecked(true);
    title = new QLineEdit(harvest["title"].toString().isEmpty() ? name : harvest["title"].toString());
    grade = new QLineEdit;
    grade->setPlaceholderText("年级，如 高一上");
    grade->setFixedWidth(130);
    held = new QLineEdit;
    held->setPlaceholderText("考试时间，如 2025-11");
    held->setFixedWidth(160);
    fields->addWidget(asPaper);
    fields->addWidget(title, 1);
    fields->addWidget(grade);
    fields->addWidget(held);
    top->addLayout(fields);
    auto place = Parts::row(nullptr, 8);
    topic = new QLineEdit;
    topic->setPlaceholderText("都归到哪一章（可以先不填，之后在“待归类”里拖）");
    auto known = topicPaths(bank, subject).values();
    known.sort();
    auto complete = new QCompleter(known, topic);
    complete->setFilterMode(Qt::MatchContains);
    topic->setCompleter(complete);
    place->addWidget(topic, 1);
    top->addLayout(place);
    connect(asPaper, &QCheckBox::toggled, this, [this](bool on) { for (auto e : {title, grade, held}) e->setEnabled(on); });
    all->addWidget(head);

    auto body = new QWidget;
    auto column = Parts::column(body, 16, 8);
    const auto types = bank.types();
    for (const QJsonValue v : bank.collected(harvest)) {
        Row r{v.toObject(), new QCheckBox, new QComboBox, nullptr};
        auto card = Parts::panel("card");
        auto in = Parts::row(card, 10);
        in->setContentsMargins(10, 8, 10, 8);
        r.use->setChecked(true);
        connect(r.use, &QCheckBox::toggled, this, &CollectSheet::count);
        in->addWidget(r.use, 0, Qt::AlignTop);
        in->addWidget(Parts::sample(bank, {{"body", r.question["body"]}, {"type_id", r.question["type_id"]}}, 620, r.question["number"].toInt()));
        in->addStretch();
        auto side = Parts::column(nullptr, 0, 5);
        for (const QJsonValue t : types) r.kind->addItem(t["name"].toString(), t["id"].toString());
        r.kind->setCurrentIndex(r.kind->findData(r.question["type_id"].toString()));
        r.kind->setFixedWidth(210);
        side->addWidget(r.kind);
        // 题库里已经有的不再存第二份
        if (r.question["level"] == "same") {
            r.reuse = new QCheckBox("题库里已经有，用那一道");
            r.reuse->setChecked(true);
            side->addWidget(r.reuse);
            connect(r.reuse, &QCheckBox::toggled, this, &CollectSheet::count);
        } else if (r.question["level"] == "numbers") side->addWidget(Parts::label("题库里有一道很像的", "caption"));
        if (const auto concern = r.question["concern"].toString(); !concern.isEmpty()) side->addWidget(Parts::label(concern, "notice"));
        side->addStretch();
        in->addLayout(side);
        column->addWidget(card);
        rows << r;
    }
    column->addStretch();
    all->addWidget(Parts::scroller(body), 1);

    auto foot = Parts::panel("sheetFoot");
    auto bottom = Parts::row(foot, 8);
    bottom->setContentsMargins(16, 9, 16, 9);
    message = Parts::label("", "caption");
    bottom->addWidget(message, 1);
    auto cancel = Parts::button("取消");
    connect(cancel, &QToolButton::clicked, this, &QDialog::reject);
    bottom->addWidget(cancel);
    saver = Parts::button("收进题库", true);
    connect(saver, &QToolButton::clicked, this, [this] { if (save()) accept(); });
    bottom->addWidget(saver);
    all->addWidget(foot);
    count();
}
void CollectSheet::count() {
    int used = 0, old = 0;
    for (const auto &r : std::as_const(rows)) { used += r.use->isChecked(); old += r.use->isChecked() && r.reuse && r.reuse->isChecked(); }
    message->setText(rows.isEmpty() ? "这份文档里还没有标好的试题。先用“试题 › 批量识别”。" : QString("收 %1 道").arg(used) + (old ? QString("，其中 %1 道题库里已经有").arg(old) : ""));
    saver->setEnabled(used);
}
bool CollectSheet::save() {
    try {
        QJsonArray topics;
        if (!topic->text().trimmed().isEmpty()) {
            QStringList names;
            for (const auto &n : topic->text().split("›", Qt::SkipEmptyParts)) names << n.trimmed();
            topics << bank.topicAt(subject, names);
        }
        QList<QJsonObject> list;
        for (const auto &r : std::as_const(rows)) {
            if (!r.use->isChecked() || (r.reuse && r.reuse->isChecked())) continue;
            const auto type = r.kind->currentData().toString();
            auto body = r.question["body"].toObject();
            if (type != r.question["type_id"].toString()) body = bodyFor(bank.type(type), body);
            list << QJsonObject{{"subject", subject}, {"type_id", type}, {"body", body}, {"knowledge_points", topics}, {"grade", asPaper->isChecked() ? QString() : grade->text()}};
        }
        const auto saved = bank.saveAll(list);
        fresh = int(saved.size());
        ids.clear();
        QJsonArray sections;
        QString last;
        int n = 0;
        for (const auto &r : std::as_const(rows)) {
            if (!r.use->isChecked()) continue;
            const auto id = r.reuse && r.reuse->isChecked() ? r.question["like"].toInteger() : saved[n++];
            // 同一份卷里同一道题只记一次
            if (ids.contains(id)) continue;
            ids << id;
            auto section = plain(r.question["section"].toString());
            if (section.isEmpty()) section = bank.type(r.kind->currentData().toString())["name"].toString();
            if (sections.isEmpty() || section != last) sections << QJsonObject{{"title", last = section}, {"items", QJsonArray()}};
            auto s = sections.last().toObject();
            auto items = s["items"].toArray();
            items << QJsonObject{{"question_id", id}, {"score", r.question.contains("score") ? QJsonObject{{"total", r.question["score"]}} : QJsonObject()}};
            s["items"] = items;
            sections[sections.size() - 1] = s;
        }
        if (asPaper->isChecked()) made = bank.savePaper({{"title", title->text()}, {"kind", "collected"}, {"grade", grade->text()}, {"held_on", held->text().trimmed().isEmpty() ? QJsonValue() : QJsonValue(held->text().trimmed())}, {"sections", sections}})["id"].toInteger();
        return true;
    } catch (const BankError &e) { message->setText(e.text); return false; }
}
