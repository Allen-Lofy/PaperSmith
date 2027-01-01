#include "Finder.h"
#include "Theme.h"
#include <QEvent>
#include <QKeyEvent>
#include <QLineEdit>
#include <QListWidget>
#include <QRegularExpression>
#include <QVBoxLayout>

Finder::Finder(QWidget *parent) : QWidget(parent) {
    setObjectName("finder");
    setAttribute(Qt::WA_StyledBackground);
    setFixedWidth(520);
    auto column = new QVBoxLayout(this);
    column->setContentsMargins(10, 10, 10, 10);
    field = new QLineEdit;
    field->setPlaceholderText("想做什么，例如“去掉答案”“打分数”");
    field->installEventFilter(this);
    list = new QListWidget;
    list->setFocusPolicy(Qt::NoFocus);
    list->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    column->addWidget(field);
    column->addWidget(list);
    connect(field, &QLineEdit::textEdited, this, &Finder::filter);
    connect(list, &QListWidget::itemClicked, this, &Finder::finish);
    hide();
}
void Finder::begin(const QVector<Entry> &entries) {
    all = entries;
    field->clear();
    filter({});
    move((parentWidget()->width() - width()) / 2, 90);
    show();
    raise();
    field->setFocus();
}
/// 有多对得上，越小越靠前，对不上为 -1
static int rank(const Finder::Entry &e, const QString &text) {
    if (text.isEmpty()) return e.isCommon && e.why.isEmpty() ? 0 : -1;
    if (e.title.contains(text, Qt::CaseInsensitive)) return 0;
    // 别的说法：打一半算，说得更长也算，如“怎么去掉答案”
    for (const auto &w : e.words.split(' ', Qt::SkipEmptyParts)) if (w.contains(text, Qt::CaseInsensitive) || (w.size() > 1 && text.contains(w, Qt::CaseInsensitive))) return 1;
    // 每个字按次序出现就算，打“页脚”能找到“页眉页脚”
    qsizetype at = 0;
    for (const auto c : text) { at = e.title.indexOf(c, at, Qt::CaseInsensitive) + 1; if (!at) break; }
    return at ? 2 : text.size() > 1 && e.say.contains(text, Qt::CaseInsensitive) ? 3 : -1;
}
void Finder::filter(const QString &typed) {
    auto text = typed;
    text.remove(QRegularExpression("[\\s　]"));
    list->clear();
    // 对得越上越靠前；一样时现在点不了的排在后面，写明原因
    for (int n = 0; n < 8; ++n) for (const auto &e : all) {
        if (rank(e, text) != n / 2 || e.why.isEmpty() != (n % 2 == 0)) continue;
        QStringList parts{e.title};
        for (const auto &part : {e.detail, e.why.isEmpty() ? e.say : "现在点不了：" + e.why}) if (!part.isEmpty()) parts << part;
        auto item = new QListWidgetItem(parts.join("　"));
        item->setData(Qt::UserRole, e.id);
        item->setSizeHint({0, 24});
        if (!e.why.isEmpty()) item->setForeground(Theme::color("inkSoft"));
        list->addItem(item);
    }
    list->setCurrentRow(0);
    list->setFixedHeight(std::clamp<int>(list->count(), 1, 10) * std::max(list->sizeHintForRow(0), 20) + 6);
    adjustSize();
}
void Finder::finish() {
    const auto item = list->currentItem();
    hide();
    parentWidget()->setFocus();
    emit chosen(item ? item->data(Qt::UserRole).toString() : QString());
}
bool Finder::eventFilter(QObject *o, QEvent *e) {
    if (e->type() == QEvent::FocusOut && isVisible()) hide();
    if (e->type() == QEvent::KeyPress) switch (static_cast<QKeyEvent *>(e)->key()) {
        case Qt::Key_Escape: hide(); emit chosen({}); return true;
        case Qt::Key_Return: case Qt::Key_Enter: finish(); return true;
        case Qt::Key_Down: list->setCurrentRow(std::min(list->currentRow() + 1, list->count() - 1)); return true;
        case Qt::Key_Up: list->setCurrentRow(std::max(list->currentRow() - 1, 0)); return true;
        default: break;
    }
    return QWidget::eventFilter(o, e);
}
