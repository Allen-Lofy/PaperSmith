#include "BankWindow.h"
#include "BankTree.h"
#include "Parts.h"
#include "QuestionList.h"
#include "Share.h"
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QDragEnterEvent>
#include <QFileDialog>
#include <QFileInfo>
#include <QLineEdit>
#include <QLocale>
#include <QMimeData>
#include <QProgressBar>
#include <QStackedWidget>

namespace {
const QString packageFilter = "题目包 (*.psq)";

QString droppedPackage(const QMimeData *mime) {
    const auto urls = mime->urls();
    if (urls.size() != 1 || !urls.first().isLocalFile()) return {};
    const auto path = urls.first().toLocalFile();
    return QFileInfo(path).suffix().compare("psq", Qt::CaseInsensitive) == 0 ? path : QString();
}

QLabel *words(const QString &text, const char *style = "label") {
    auto l = Parts::label(text, style);
    l->setTextFormat(Qt::PlainText);
    return l;
}

QToolButton *buttons(QDialog &dialog, QVBoxLayout *layout, const QString &title, QToolButton *&main) {
    auto row = Parts::row();
    row->addStretch();
    auto cancel = Parts::button("取消");
    QObject::connect(cancel, &QToolButton::clicked, &dialog, &QDialog::reject);
    row->addWidget(cancel);
    main = Parts::button(title, true);
    row->addWidget(main);
    layout->addLayout(row);
    return cancel;
}
}

void BankWindow::dragEnterEvent(QDragEnterEvent *e) {
    if (wanted == Browse && !droppedPackage(e->mimeData()).isEmpty()) e->acceptProposedAction();
}
void BankWindow::dropEvent(QDropEvent *e) {
    const auto path = droppedPackage(e->mimeData());
    if (wanted != Browse || path.isEmpty()) return;
    e->acceptProposedAction();
    QTimer::singleShot(0, this, [this, path] { openShare(path); });
}

void BankWindow::loadKinds() {
    const auto selected = kind->currentData();
    kind->clear();
    kind->addItem("题型", "");
    for (const QJsonValue t : bank->types()) kind->addItem(t["name"].toString(), t["id"].toString());
    kind->setCurrentIndex(qMax(0, kind->findData(selected)));
}

void BankWindow::exportShare(const Bank::Ids &given) {
    Bank::Ids ids;
    QSet<qint64> seen;
    for (const auto id : given) if (!seen.contains(id)) { seen << id; ids << id; }
    if (ids.isEmpty()) return say("这里没有题目可以存成题目包", true);
    QDialog dialog(this);
    dialog.setObjectName("exportQuestionPackage");
    dialog.setWindowTitle("存成题目包");
    auto layout = Parts::column(&dialog, 14, 8);
    auto size = words({}, "sheetTitle");
    layout->addWidget(size);
    auto omitAnswers = new QCheckBox("不带答案和解析"), omitSources = new QCheckBox("不带来源");
    omitAnswers->setToolTip("同事仍能看到题目和选项，小问的答案也会去掉");
    omitSources->setToolTip("去掉年份、地区、考试名称和原题号");
    layout->addWidget(omitAnswers);
    layout->addWidget(omitSources);
    QToolButton *save;
    buttons(dialog, layout, "存到…", save);
    save->setToolTip("选个位置，把这些题存成一个 .psq 文件");
    auto options = [&] { return Share::ExportOptions{!omitAnswers->isChecked(), !omitSources->isChecked()}; };
    auto estimate = [&] {
        const bool ok = tried([&] {
            const auto bytes = Share::estimate(*bank, ids, options());
            size->setText(QString("%1 道题 · 约 %2").arg(ids.size()).arg(QLocale::c().formattedDataSize(bytes, 1, QLocale::DataSizeTraditionalFormat)));
        });
        if (!ok) size->setText(message());
        save->setEnabled(ok);
    };
    connect(omitAnswers, &QCheckBox::toggled, &dialog, estimate);
    connect(omitSources, &QCheckBox::toggled, &dialog, estimate);
    connect(save, &QToolButton::clicked, &dialog, [&] {
        auto path = packageFileHook ? packageFileHook(true)
            : QFileDialog::getSaveFileName(&dialog, "存成题目包", "分享的题目.psq", packageFilter);
        if (path.isEmpty()) return;
        if (QFileInfo(path).suffix().compare("psq", Qt::CaseInsensitive)) path += ".psq";
        if (tried([&] { Share::write(*bank, ids, path, options()); })) {
            say("题目包存好了，可以发给同事");
            dialog.accept();
        } else size->setText(message());
    });
    estimate();
    if (sheetHook) sheetHook(dialog); else dialog.exec();
}

bool BankWindow::openShare(const QString &path) {
    if (wanted != Browse || pages->currentIndex() != Browse) turn(Browse);
    if (!bank) {
        pendingShare = path;
        say("先新建或打开题库，再导入题目包", true);
        return false;
    }
    const auto file = !path.isEmpty() ? path : packageFileHook ? packageFileHook(false)
        : QFileDialog::getOpenFileName(this, "导入题目包", {}, packageFilter);
    if (file.isEmpty()) return false;
    Share::Preview preview;
    if (!tried([&] { preview = Share::look(file, bank.get()); })) return false;
    QDialog dialog(this);
    dialog.setObjectName("importQuestionPackage");
    dialog.setWindowTitle("导入题目包");
    dialog.setMinimumWidth(370);
    auto layout = Parts::column(&dialog, 14, 8);
    layout->addWidget(words(QString("%1 道题 · 题库里已有 %2 道").arg(preview.count).arg(preview.same), "sheetTitle"));
    QStringList types;
    for (auto it = preview.types.begin(); it != preview.types.end(); ++it) types << QString("%1 %2 道").arg(it.key()).arg(it.value());
    auto details = new QWidget;
    auto detailsLayout = Parts::column(details, 6, 6);
    detailsLayout->addWidget(words(types.join("　")));
    if (!preview.newChapters.isEmpty()) {
        detailsLayout->addWidget(words(QString("包里有 %1 个新章节%2").arg(preview.newChapters.size())
            .arg(preview.newChapters.size() > 20 ? "（下方只列前 20 个）" : ""), "sheetTitle"));
        detailsLayout->addWidget(words(preview.newChapters.mid(0, 20).join('\n')));
    }
    auto scroll = Parts::scroller(details);
    scroll->setFixedHeight(preview.newChapters.isEmpty() && types.size() < 6 ? 65 : 155);
    layout->addWidget(scroll);
    auto chapters = new QCheckBox("沿用包里的章节，缺少的就新建");
    chapters->setChecked(true);
    chapters->setToolTip("去掉这个勾，新收的题就都放进“待归类”");
    layout->addWidget(chapters);
    auto duplicates = new QComboBox;
    duplicates->addItems({"同一道题：跳过", "同一道题：也存一份"});
    duplicates->setToolTip("题库里已经有同一道题时，可以跳过，也可以再存一份");
    layout->addWidget(duplicates);
    auto tag = new QLineEdit;
    tag->setPlaceholderText("给这批题加一个标签（可不填）");
    tag->setToolTip("新收的题都会加上这个标签，以后可以按标签找");
    layout->addWidget(tag);
    auto progress = new QProgressBar;
    progress->setRange(0, int(preview.count));
    progress->setFormat("已处理 %v / %m 道");
    progress->hide();
    layout->addWidget(progress);
    auto note = words({}, "tip");
    note->hide();
    layout->addWidget(note);
    QToolButton *start;
    auto close = buttons(dialog, layout, "导入", start);
    start->setToolTip("按上面的选项把题目收进当前题库");
    bool imported = false;
    connect(start, &QToolButton::clicked, &dialog, [&] {
        Share::Result result;
        progress->show();
        const bool ok = tried([&] {
            result = Share::read(*bank, file, {chapters->isChecked(), duplicates->currentIndex() == 0, tag->text()},
                [&](qsizetype done, qsizetype total) {
                    if (!done) progress->setMaximum(int(total));
                    progress->setValue(int(done));
                });
        });
        progress->hide();
        note->show();
        if (!ok) return note->setText(message());
        imported = true;
        close->setText("关闭");
        loadKinds();
        const auto current = subjects->currentText();
        subjects->clear();
        subjects->addItems(bank->subjects());
        subjects->setCurrentText(current);
        refresh();
        const auto summary = QString("新增 %1 道，跳过 %2 道已经有的").arg(result.added.size()).arg(result.skipped);
        say(summary);
        note->setText(summary);
        for (auto widget : QList<QWidget *>{chapters, duplicates, tag}) widget->setEnabled(false);
        if (result.added.isEmpty()) start->setEnabled(false);
        else {
            disconnect(start, nullptr, &dialog, nullptr);
            start->setText("查看刚导入的题");
            start->setToolTip("只看这次新收到的题，最近入库的在前");
            connect(start, &QToolButton::clicked, &dialog, [this, &dialog, ids = result.added] {
                showShared(ids);
                dialog.accept();
            });
        }
    });
    if (sheetHook) sheetHook(dialog); else dialog.exec();
    return imported;
}

void BankWindow::showShared(const Bank::Ids &ids) {
    const auto buttons = switcher->findChildren<QToolButton *>();
    if (tree->mode() != BankTree::ByTopic) buttons[BankTree::ByTopic]->click();
    tree->go("all");
    sharedIds = ids;
    tag.clear();
    find->clear();
    kind->setCurrentIndex(0);
    level->setCurrentIndex(0);
    since->setCurrentIndex(0);
    order->setCurrentIndex(order->findData("created"));
    list_();
}
