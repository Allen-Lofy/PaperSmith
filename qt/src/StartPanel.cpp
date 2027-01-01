#include "StartPanel.h"
#include "Help.h"
#include <QHBoxLayout>
#include <QJsonArray>
#include <QLabel>
#include <QToolButton>
#include <QVBoxLayout>

StartPanel::StartPanel(const QJsonObject &config, QWidget *parent) : QWidget(parent) {
    setObjectName("start");
    setFixedWidth(430);
    auto label = [](const QString &text, const char *name) { auto l = new QLabel(text); l->setObjectName(name); return l; };
    auto button = [this](const QString &text, const char *name) {
        auto b = new QToolButton;
        b->setText(text);
        b->setObjectName(name);
        // 焦点留在纸上，随时可以打字
        b->setFocusPolicy(Qt::NoFocus);
        b->setCursor(Qt::PointingHandCursor);
        return b;
    };
    auto column = new QVBoxLayout(this);
    column->setContentsMargins(0, 0, 0, 0);
    column->setSpacing(8);
    column->addWidget(label(config["title"].toString(), "startTitle"));
    for (const QJsonValue card : config["cards"].toArray()) {
        auto box = new QWidget;
        box->setObjectName("startCard");
        box->setAttribute(Qt::WA_StyledBackground);
        auto row = new QHBoxLayout(box);
        row->setContentsMargins(14, 9, 10, 9);
        row->setSpacing(6);
        auto words = new QVBoxLayout;
        words->setSpacing(2);
        words->addWidget(label(card["title"].toString(), "startName"));
        auto note = label(card["note"].toString(), "startNote");
        note->setWordWrap(true);
        words->addWidget(note);
        row->addLayout(words, 1);
        for (const QJsonValue item : card["items"].toArray()) {
            auto b = button(item["title"].toString(), "startButton");
            const auto id = item["id"].toString();
            b->setToolTip(Help::say(id));
            connect(b, &QToolButton::clicked, this, [this, id] { emit triggered(id); });
            row->addWidget(b);
        }
        column->addWidget(box);
    }
    auto foot = new QHBoxLayout;
    foot->addWidget(label(config["foot"].toString(), "startNote"));
    foot->addStretch();
    auto never = button("不再显示", "startLink");
    connect(never, &QToolButton::clicked, this, &StartPanel::declined);
    foot->addWidget(never);
    column->addLayout(foot);
}
