#include "ExportCheckDialog.h"
#include "Parts.h"
#include <QJsonObject>
#include <QScreen>
#include <algorithm>

ExportCheckDialog::ExportCheckDialog(QWidget *parent, const QString &titleText, const QString &noteText, const QJsonArray &issues,
                  const QString &proceedText, std::function<void(int)> go, std::function<void()> proceed, std::function<void()> dismiss)
    : QDialog(parent), onDismiss(std::move(dismiss)) {
    setObjectName("sheet");
    setWindowTitle(titleText);
    setModal(true);
    setFixedWidth(440);
    auto col = Parts::column(this);

    auto head = new QWidget;
    head->setObjectName("sheetHead");
    head->setAttribute(Qt::WA_StyledBackground);
    auto headCol = Parts::column(head, 0, 2);
    headCol->setContentsMargins(16, 11, 16, 11);
    headCol->addWidget(Parts::label(titleText, "sheetTitle"));
    if (!noteText.isEmpty()) headCol->addWidget(Parts::label(noteText, "caption"));
    col->addWidget(head);

    auto body = new QWidget;
    auto list = Parts::column(body, 12, 6);
    int firstTarget = -1;
    for (const QJsonValue v : issues) {
        const auto o = v.toObject();
        const bool isSevere = o["severity"].toString() == "severe";
        const int para = o["paragraph"].toInt(0);
        if (firstTarget < 0) firstTarget = para;
        auto card = new QWidget;
        card->setObjectName("linkRow");
        card->setAttribute(Qt::WA_StyledBackground);
        auto cardCol = Parts::column(card, 0, 3);
        cardCol->setContentsMargins(10, 8, 10, 8);

        auto top = Parts::row(nullptr, 6);
        auto tag = Parts::label(isSevere ? "严重" : "提醒", isSevere ? "notice" : "caption");
        tag->setWordWrap(false);
        top->addWidget(tag);
        const auto q = o["question"].toString();
        // 整份文档的事没有位置可去
        auto where = Parts::label(para < 0 ? QString("Word 里") : q.isEmpty() ? QString("第 %1 段").arg(para + 1) : QString("第 %1 题").arg(q), "caption");
        where->setWordWrap(false);
        top->addWidget(where);
        top->addStretch();
        if (para >= 0) {
            auto jump = Parts::link("定位");
            connect(jump, &QToolButton::clicked, this, [this, go, para] { settled = true; accept(); go(para); });
            top->addWidget(jump);
        }
        cardCol->addLayout(top);
        cardCol->addWidget(Parts::label(o["message"].toString(), "label"));
        list->addWidget(card);
    }
    list->addStretch();
    auto scroll = Parts::scroller(body);
    col->addWidget(scroll, 1);

    auto footBar = new QWidget;
    footBar->setObjectName("sheetFoot");
    footBar->setAttribute(Qt::WA_StyledBackground);
    auto foot = Parts::row(footBar, 8);
    foot->setContentsMargins(16, 10, 16, 10);
    foot->addStretch();
    if (!proceedText.isEmpty() && proceed) {
        auto anyway = Parts::button(proceedText, false);
        connect(anyway, &QToolButton::clicked, this, [this, proceed] { settled = true; accept(); proceed(); });
        foot->addWidget(anyway);
        auto look = Parts::button("去看看", true);
        connect(look, &QToolButton::clicked, this, [this, go, firstTarget] { settled = true; accept(); go(std::max(firstTarget, 0)); });
        foot->addWidget(look);
    } else {
        auto closeBtn = Parts::button("关闭", true);
        connect(closeBtn, &QToolButton::clicked, this, &QDialog::accept);
        foot->addWidget(closeBtn);
    }
    col->addWidget(footBar);

    for (auto w : findChildren<QWidget *>()) w->ensurePolished();
    list->activate();
    const int contentH = list->totalHeightForWidth(416) > 0 ? list->totalHeightForWidth(416) : list->sizeHint().height();
    const int wanted = head->sizeHint().height() + footBar->sizeHint().height() + contentH + 16;
    const auto scr = parent && parent->screen() ? parent->screen()->availableSize().height() - 100 : 520;
    setFixedHeight(std::clamp(wanted, 180, std::min(480, scr)));
    setAttribute(Qt::WA_DeleteOnClose);
    if (parent) setAttribute(Qt::WA_DontShowOnScreen, parent->testAttribute(Qt::WA_DontShowOnScreen));
}
void ExportCheckDialog::reject() {
    const auto cb = onDismiss;
    const bool was = settled;
    settled = true;
    QDialog::reject();
    if (!was && cb) cb();
}
