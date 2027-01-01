#include "AiSheet.h"
#include "Parts.h"
#include "Guides.h"
#include <QCheckBox>
#include <QComboBox>
#include <QDesktopServices>
#include <QFormLayout>
#include <QLineEdit>
#include <QSignalBlocker>
#include <QUrl>

namespace {
const Ai::Service &provider(const QString &id) {
    const auto &all = Ai::services();
    for (const auto &service : all) if (service.id == id) return service;
    return all.last();
}

}

AiSheet::AiSheet(QWidget *parent, const QString &file)
    : QDialog(parent), settings(Ai::Settings::load(file)), file(file) {
    setWindowTitle("AI 服务");
    setObjectName("sheet");
    setStyleSheet(Theme::sheet());
    setFixedWidth(420);
    auto all = Parts::column(this, 12, 8);
    form = new QFormLayout;
    form->setContentsMargins(0, 0, 0, 0);
    form->setSpacing(6);
    form->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);
    all->addLayout(form);

    service = new QComboBox;
    service->setObjectName("service");
    for (const auto &item : Ai::services()) service->addItem(item.name, item.id);
    form->addRow("服务商", service);

    model = new QComboBox;
    model->setObjectName("model");
    model->setEditable(true);
    model->setInsertPolicy(QComboBox::NoInsert);
    form->addRow("模型", model);

    address = new QLineEdit;
    address->setObjectName("address");
    address->setPlaceholderText("填服务的接口地址");
    form->addRow("地址", address);

    key = new QLineEdit;
    key->setObjectName("key");
    key->setEchoMode(QLineEdit::Password);
    key->setInputMethodHints(Qt::ImhSensitiveData | Qt::ImhNoPredictiveText);
    form->addRow("密钥", key);
    help = Parts::link("去哪儿拿密钥");
    auto links = Parts::row();
    auto steps = Parts::link("一步步怎么弄");
    links->addWidget(help);
    links->addWidget(steps);
    links->addStretch();
    form->addRow("", links);
    connect(steps, &QToolButton::clicked, this, [this] { Guides::show(this, "AI密钥"); });

    effort = new QComboBox;
    effort->setObjectName("effort");
    effort->addItem("快", "low");
    effort->addItem("细", "high");
    effort->addItem("最细", "max");
    form->addRow("识别仔细程度", effort);
    all->addWidget(Parts::label("一般用快就够，每道题都会核对两遍。写解析会自动再细一档", "caption"));

    solves = new QCheckBox("认完后自动写解析");
    solves->setObjectName("solves");
    solves->setChecked(settings.solves);
    redraws = new QCheckBox("认完后把配图重绘成能编辑的图形");
    redraws->setObjectName("redraws");
    redraws->setChecked(settings.redraws);
    all->addWidget(solves);
    all->addWidget(redraws);
    sorts = new QComboBox;
    sorts->setObjectName("sorts");
    sorts->addItem("不归", "");
    sorts->addItem("只归到已有的章节", "known");
    sorts->addItem("没有合适的就新建章节", "new");
    sorts->setCurrentIndex(qMax(0, sorts->findData(settings.sorts)));
    sorts->setToolTip("新建的章节照课本的名字起，题目入库时才真的建，跳过的题不会留下空章节");
    auto sortLine = Parts::row();
    sortLine->addWidget(Parts::label("认完后自动归知识点"));
    sortLine->addWidget(sorts, 1);
    all->addLayout(sortLine);
    all->addWidget(Parts::label("管以后放进来的卷子，每份卷子还能在“怎么认”里单独改。都要另外花钱，题目会发给 AI 服务，Word 也一样；AI 写的、归的，入库前要核对", "caption"));

    fromGeoSketch = Parts::button("用 GeoSketch 里填过的");
    all->addWidget(fromGeoSketch, 0, Qt::AlignLeft);
    if (file.isEmpty() && settings.key.isEmpty()) geoSketch = Ai::Settings::fromGeoSketch();

    auto tools = Parts::row();
    tester = Parts::button("试一下");
    message = Parts::label("", "caption");
    message->setObjectName("message");
    message->setTextFormat(Qt::PlainText);
    tools->addWidget(tester, 0, Qt::AlignTop);
    tools->addWidget(message, 1);
    all->addLayout(tools);

    auto bottom = Parts::row();
    auto cancel = Parts::button("取消");
    saver = Parts::button("保存", true);
    bottom->addStretch();
    bottom->addWidget(cancel);
    bottom->addWidget(saver);
    all->addLayout(bottom);

    connect(service, &QComboBox::currentIndexChanged, this, [this] {
        const auto id = service->currentData().toString();
        drafts.insert(editing.service, fields());
        showService(drafts.contains(id) ? drafts.value(id) : Ai::Settings::load(this->file, id));
    });
    connect(model, &QComboBox::currentTextChanged, this, &AiSheet::updateFields);
    connect(effort, &QComboBox::currentIndexChanged, this, &AiSheet::updateFields);
    connect(address, &QLineEdit::textChanged, this, &AiSheet::updateFields);
    connect(key, &QLineEdit::textChanged, this, &AiSheet::updateFields);
    connect(help, &QToolButton::clicked, this, [this] {
        const auto url = provider(editing.service).help;
        if (!url.isEmpty()) QDesktopServices::openUrl(QUrl(url));
    });
    connect(fromGeoSketch, &QToolButton::clicked, this, [this] { showService(geoSketch); });
    connect(tester, &QToolButton::clicked, this, &AiSheet::tryService);
    connect(cancel, &QToolButton::clicked, this, &QDialog::reject);
    connect(saver, &QToolButton::clicked, this, &AiSheet::save);
    connect(this, &QDialog::finished, this, [this] { request.reset(); });
    showService(settings);
}

Ai::Settings AiSheet::fields() const {
    auto out = editing;
    out.model = model->currentText().trimmed();
    if (model->currentIndex() >= 0 && model->currentText() == model->itemText(model->currentIndex()))
        out.model = model->currentData().toString();
    if (out.service == "custom") out.url = address->text().trimmed();
    out.effort = effort->currentData().toString();
    if (const auto entered = key->text().trimmed(); !entered.isEmpty()) out.key = entered;
    return out;
}

void AiSheet::showService(const Ai::Settings &value) {
    const QSignalBlocker a(service), b(model), c(effort), d(address), e(key);
    editing = value;
    const auto &item = provider(editing.service);
    editing.service = item.id;
    service->setCurrentIndex(service->findData(item.id));

    model->clear();
    for (const auto &m : item.models) {
        const auto name = m.name.isEmpty() ? m.id : m.name;
        model->addItem(m.seesPictures ? name : name + "（不能看图）", m.id);
    }
    const int found = model->findData(editing.model);
    if (found >= 0) model->setCurrentIndex(found);
    else {
        model->setCurrentIndex(-1);
        model->setEditText(editing.model);
    }
    model->lineEdit()->setPlaceholderText("填写能看图的模型名称");
    address->setText(item.id == "custom" ? editing.url : QString());
    form->setRowVisible(address, item.id == "custom");
    help->setVisible(!item.help.isEmpty());
    effort->setCurrentIndex(qMax(0, effort->findData(editing.effort)));

    key->clear();
    const auto tail = editing.tail();
    key->setPlaceholderText(editing.key.isEmpty() ? "填写服务密钥" : tail.isEmpty() ? "已填好" : "已填好，末四位 " + tail);
    updateFields();
}

void AiSheet::updateFields() {
    request.reset();
    const auto value = fields();
    const bool seesPictures = Ai::supportsImages(value);
    tester->setEnabled(seesPictures);
    saver->setEnabled(seesPictures);
    message->setText(seesPictures ? QString() : "这个模型不能看图，请换一个能看图的模型");
    fromGeoSketch->setVisible(!geoSketch.key.isEmpty() && value.key.isEmpty());
}

void AiSheet::tryService() {
    const auto value = fields();
    tester->setEnabled(false);
    message->setText("正在连接…");
    request = Ai::test(value, this, [this, key = value.key](const Ai::Answer &answer) {
        auto error = answer.error;
        if (!key.isEmpty()) error.replace(key, "***");
        message->setText(error.isEmpty() ? "连接成功" : error);
        tester->setEnabled(true);
    });
}

void AiSheet::save() {
    auto value = fields();
    value.solves = solves->isChecked();
    value.redraws = redraws->isChecked();
    value.sorts = sorts->currentData().toString();
    if (!value.save(file)) { message->setText("AI 服务设置存不下来"); return; }
    settings = value;
    const QSignalBlocker blocker(key);
    key->clear();
    accept();
}
