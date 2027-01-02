#include "ReadingPage.h"
#include "AiSheet.h"
#include "DocIntake.h"
#include "DraftHelper.h"
#include "Parts.h"
#include "QuestionSheet.h"
#include "Reader.h"
#include "ReadingQueue.h"
#include "ScanView.h"
#include "BankSide.h"
#include "TopicSorter.h"
#include <QApplication>
#include <QBuffer>
#include <QCheckBox>
#include <QClipboard>
#include <QComboBox>
#include <QItemSelectionModel>
#include <QListView>
#include <QStyledItemDelegate>
#include <QSignalBlocker>
#include <QDateTime>
#include <QDragEnterEvent>
#include <QFileDialog>
#include <QFileInfo>
#include <QLineEdit>
#include <QMenu>
#include <QMimeData>
#include <QMouseEvent>
#include <QPainter>
#include <QScrollBar>
#include <QShortcut>
#include <QStyle>
#include <QThreadPool>

static QRectF rectOf(const QJsonValue &v) { const auto a = v.toArray(); return QRectF(QPointF(a[0].toDouble(), a[1].toDouble()), QPointF(a[2].toDouble(), a[3].toDouble())); }
static QJsonArray arrayOf(const QRectF &r) { auto f = [](double v) { return std::round(v * 10000) / 10000; }; return {f(r.left()), f(r.top()), f(r.right()), f(r.bottom())}; }

/// 每一页一小格，颜色是进度，点了看那一页
class PageCells : public QWidget {
public:
    std::function<void(int)> go;
    PageCells() { setMouseTracking(true); setSizePolicy(QSizePolicy::Preferred, QSizePolicy::Fixed); }
    void show(const QJsonArray &p, int page) { pages = p; on = page; setFixedHeight(height()); update(); }
    int columns() const { return std::max(1, (width() + 3) / 29); }
    int height() const { return pages.isEmpty() ? 0 : int((pages.size() + columns() - 1) / columns()) * 23; }
protected:
    void resizeEvent(QResizeEvent *) override { setFixedHeight(height()); }
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        auto f = font();
        f.setPixelSize(11);
        p.setFont(f);
        for (int i = 0; i < pages.size(); ++i) {
            const auto page = pages.at(i);
            const auto s = page["status"].toString();
            const QRectF r(i % columns() * 29 + 0.5, i / columns() * 23 + 0.5, 25, 19);
            const bool isDone = s == "done", hasWork = page["drafts"].toInt() > 0;
            const QColor fill = s == "failed" ? Theme::color("redPen") : s == "reading" ? Theme::color("accentSoft") : isDone && hasWork ? Theme::color("accentFill") : Theme::color("hover");
            p.setPen(Qt::NoPen);
            p.setBrush(fill);
            p.drawRoundedRect(r, 4, 4);
            if (i + 1 == on) { p.setPen(QPen(QColor("#E07A14"), 2)); p.setBrush(Qt::NoBrush); p.drawRoundedRect(r.adjusted(0.5, 0.5, -0.5, -0.5), 4, 4); }
            p.setPen(s == "failed" || isDone && hasWork ? Qt::white : s == "reading" ? Theme::color("accent") : Theme::color("inkSoft"));
            p.drawText(r, Qt::AlignCenter, s == "empty" ? "–" : isDone && !hasWork ? "✓" : QString::number(i + 1));
        }
    }
    void mousePressEvent(QMouseEvent *e) override { if (const int i = hit(e->pos()); i >= 0 && go) go(i + 1); }
    void mouseMoveEvent(QMouseEvent *e) override {
        const int i = hit(e->pos());
        if (i < 0) return setToolTip({});
        const auto p = pages.at(i);
        const auto s = p["status"].toString();
        setToolTip(QString("第 %1 页：").arg(i + 1) + (s == "waiting" ? "还没认" : s == "reading" ? "正在认" : s == "empty" ? "没有题（答题纸、封面）" : s == "failed" ? p["error"].toString() : p["drafts"].toInt() ? QString("还有 %1 道没校对").arg(p["drafts"].toInt()) : "都处理完了"));
    }
private:
    int hit(QPoint at) const { const int i = at.y() / 23 * columns() + at.x() / 29; return at.x() / 29 < columns() && i < pages.size() ? i : -1; }
    QJsonArray pages;
    int on = 0;
};

/// 一道题的卡片，点哪儿都是选中
class DraftCard : public QFrame {
public:
    std::function<void()> pick, open;
    std::function<void(QPoint)> menu;
    DraftCard() { setObjectName("draftCard"); }
    void setOn(bool isOn) { setProperty("on", isOn); style()->unpolish(this); style()->polish(this); }
protected:
    void mousePressEvent(QMouseEvent *) override { pick(); }
    void mouseDoubleClickEvent(QMouseEvent *) override { open(); }
    void contextMenuEvent(QContextMenuEvent *e) override { pick(); menu(e->globalPos()); }
};

class ReadingJobs : public QAbstractListModel {
public:
    explicit ReadingJobs(QObject *parent) : QAbstractListModel(parent) {}
    int rowCount(const QModelIndex &parent = {}) const override { return parent.isValid() ? 0 : int(rows.size()); }
    QVariant data(const QModelIndex &index, int role) const override {
        if (!index.isValid()) return {};
        const auto row = rows.at(index.row());
        if (role == Qt::DisplayRole) return row["title"].toString();
        if (role == Qt::UserRole) return row["note"].toString();
        if (role == Qt::ToolTipRole) return row["title"].toString() + "\n" + row["note"].toString();
        return {};
    }
    qint64 job(int row) const { return rows.at(row)["id"].toInteger(); }
    qint64 batch(int row) const { return rows.at(row)["batch"].toInteger(); }
    void show(QList<QJsonObject> next) {
        if (rows == next) return;
        if (rows.size() == next.size() && std::equal(rows.cbegin(), rows.cend(), next.cbegin(),
            [](const auto &a, const auto &b) { return a["id"] == b["id"]; })) {
            rows = std::move(next);
            if (!rows.isEmpty()) emit dataChanged(index(0), index(rowCount() - 1));
        } else {
            beginResetModel();
            rows = std::move(next);
            endResetModel();
        }
    }
private:
    QList<QJsonObject> rows;
};

class ReadingJobRow : public QStyledItemDelegate {
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &) const override { return {180, 42}; }
    void paint(QPainter *p, const QStyleOptionViewItem &o, const QModelIndex &index) const override {
        const bool on = o.state & QStyle::State_Selected;
        if (on || o.state & QStyle::State_MouseOver)
            p->fillRect(o.rect, Theme::color(on ? "accentSoft" : "hover"));
        const auto title = o.rect.adjusted(9, 3, -6, -20), note = o.rect.adjusted(9, 21, -6, -3);
        p->save();
        p->setFont(o.font);
        p->setPen(Theme::color(on ? "accent" : "ink"));
        p->drawText(title, Qt::AlignVCenter, p->fontMetrics().elidedText(index.data().toString(), Qt::ElideRight, title.width()));
        auto small = o.font;
        small.setPixelSize(11);
        p->setFont(small);
        p->setPen(Theme::color("inkSoft"));
        p->drawText(note, Qt::AlignVCenter, p->fontMetrics().elidedText(index.data(Qt::UserRole).toString(), Qt::ElideRight, note.width()));
        p->restore();
    }
};

ReadingPage::ReadingPage(QWidget *parent) : QWidget(parent) {
    setAcceptDrops(true);
    auto across = Parts::row(this, 0);

    // 左边：卷子和进度
    auto left = Parts::panel("bankLeft");
    left->setFixedWidth(232);
    auto side = Parts::column(left);
    side->setContentsMargins(0, 0, 1, 0);
    auto head = Parts::column(nullptr, 10, 6);
    auto pick = Parts::button("选卷子…", true, true);
    pick->setToolTip("PDF、Word、照片、截图都行；几张照片会合成一份。也可以直接拖进来，或者粘贴题目、截图");
    connect(pick, &QToolButton::clicked, this, &ReadingPage::choose);
    auto pickFolder = Parts::button("选文件夹…", false, true);
    connect(pickFolder, &QToolButton::clicked, this, &ReadingPage::chooseFolder);
    auto choices = Parts::row();
    choices->addWidget(pick);
    choices->addWidget(pickFolder);
    head->addLayout(choices);
    totalProgress = Parts::label("", "caption");
    head->addWidget(totalProgress);
    readingNow = Parts::label("", "caption");
    readingNow->setTextFormat(Qt::PlainText);
    readingNow->hide();
    head->addWidget(readingNow);
    copyProgress = Parts::label("", "caption");
    copyProgress->hide();
    head->addWidget(copyProgress);
    auto actions = Parts::row();
    batchReport = Parts::link("导入汇总…");
    connect(batchReport, &QToolButton::clicked, this, [this] { report(); });
    actions->addWidget(batchReport);
    stopCopy = Parts::link("停止复制");
    connect(stopCopy, &QToolButton::clicked, this, &ReadingPage::stopCopying);
    stopCopy->hide();
    actions->addWidget(stopCopy);
    actions->addStretch();
    head->addLayout(actions);
    saveAll = Parts::button("把没有疑问的全部入库", false, true);
    connect(saveAll, &QToolButton::clicked, this, &ReadingPage::acceptBatch);
    head->addWidget(saveAll);
    stopSave = Parts::link("停止入库");
    connect(stopSave, &QToolButton::clicked, this, [this] { saveFinished(true); });
    stopSave->hide();
    head->addWidget(stopSave);
    filter = new QComboBox;
    filter->addItems({"全部卷子", "只看有疑问的", "只看没成的"});
    connect(filter, &QComboBox::currentIndexChanged, this, [this] { refresh(); });
    head->addWidget(filter);
    side->addLayout(head);
    list = new QListView;
    list->setObjectName("readingJobs");
    list->setFrameShape(QFrame::NoFrame);
    list->setStyleSheet("QListView { background: transparent; }");
    list->setUniformItemSizes(true);
    list->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    list->setMouseTracking(true);
    jobModel = new ReadingJobs(list);
    list->setModel(jobModel);
    list->setItemDelegate(new ReadingJobRow(list));
    connect(list, &QListView::clicked, this, [this](const QModelIndex &i) {
        if (const auto id = jobModel->job(i.row()); id > 0) showJob(id);
        else report(jobModel->batch(i.row()));
    });
    connect(list->selectionModel(), &QItemSelectionModel::currentChanged, this, [this](const QModelIndex &i) {
        if (i.isValid() && jobModel->job(i.row()) > 0) showJob(jobModel->job(i.row()));
    });
    list->setContextMenuPolicy(Qt::CustomContextMenu);
    connect(list, &QListView::customContextMenuRequested, this, [this](QPoint where) {
        const auto i = list->indexAt(where);
        if (!i.isValid()) return;
        const auto id = jobModel->job(i.row());
        auto m = new QMenu(list);
        m->setAttribute(Qt::WA_DeleteOnClose);
        if (id < 0) m->addAction("查看原因或再试一次", this, [this, batch = jobModel->batch(i.row())] { report(batch); });
        else {
            m->addAction("再试一次", this, [this, id] { retryJob(id); });
            m->addAction("从列表拿掉", this, [this, id] {
                tried([&] {
                    const auto j = imports->job(id);
                    const auto todo = j["drafts"].toInt();
                    if (todo && asked != id) {
                        asked = id;
                        emit said(QString("“%1”还有 %2 道没校对。再点一次“从列表拿掉”确认").arg(j["title"].toString()).arg(todo), true);
                        return;
                    }
                    queue->stop(id);
                    helper->stop(id);
                    sorter->stop(id);
                    imports->remove(id);
                    queue->wake();
                    refresh();
                });
            });
        }
        m->popup(list->viewport()->mapToGlobal(where));
    });
    side->addWidget(list, 1);
    selectedTools = new QWidget;
    auto details = Parts::column(selectedTools, 8, 3);
    cells = new PageCells;
    cells->go = [this](int p) { showPage(p); };
    details->addWidget(cells);
    auto pageLine = Parts::row(nullptr, 4);
    selectedStatus = Parts::label("", "caption");
    pageLine->addWidget(selectedStatus, 1);
    pause = Parts::link("暂停");
    pageLine->addWidget(pause);
    details->addLayout(pageLine);
    side->addWidget(selectedTools);
    auto foot = Parts::panel("paneFoot");
    auto footLine = Parts::row(foot, 4);
    footLine->setContentsMargins(10, 5, 8, 5);
    aiText = Parts::label("", "caption");
    footLine->addWidget(aiText, 1);
    auto set = Parts::link("设置");
    connect(set, &QToolButton::clicked, this, &ReadingPage::service);
    footLine->addWidget(set);
    side->addWidget(foot);
    across->addWidget(left);

    // 没有卷子时的说明
    empty = new QWidget;
    auto center = Parts::column(empty, 40, 10);
    center->addStretch();
    auto big = Parts::label("把卷子拖到这里，或直接粘贴题目、截图", "sheetTitle");
    big->setAlignment(Qt::AlignCenter);
    center->addWidget(big);
    auto words = Parts::label("扫描件、照片、Word、粘贴的题目都行，自动分出每一道题，公式、选项、配图都认好；学生写过的也行，手写的不会进来。\n答题纸自动跳过，班级姓名那一栏在本机先盖住，不发出去。\n\n扫描件和照片要发给你自己选的 AI 服务识别；Word、.wsd、.edudoc 和粘贴的题目在本机认，不联网。认出来的题对着原卷校对后才存进题库。", "caption");
    words->setAlignment(Qt::AlignCenter);
    center->addWidget(words);
    center->addStretch();
    across->addWidget(empty, 1);

    work = new QWidget;
    auto down = Parts::column(work);
    auto tools = Parts::panel("bankBar");
    auto line = Parts::row(tools, 8);
    line->setContentsMargins(12, 5, 12, 5);
    heading = Parts::label("", "sheetTitle");
    heading->setWordWrap(false);
    line->addWidget(heading);
    line->addStretch();
    for (auto [e, text, w, key] : {std::tuple{&grade, "年级", 74, "grade"}, {&year, "年份", 52, "source_year"}, {&region, "地区", 74, "source_region"}}) {
        *e = new QLineEdit;
        (*e)->setPlaceholderText(text);
        (*e)->setFixedWidth(w);
        (*e)->setToolTip("存进题库时每道题都写上");
        connect(*e, &QLineEdit::editingFinished, this, [this, e = *e, k = QString(key)] { tried([&] { const auto t = e->text().trimmed(); imports->setDefaults(current, {{k, t.isEmpty() ? QJsonValue() : k == "source_year" ? QJsonValue(t.toInt()) : QJsonValue(t)}}); }); });
        line->addWidget(*e);
    }
    asPaper = new QCheckBox("同时收成卷");
    asPaper->setToolTip("入库的题按卷头上的名字收成一份份卷，在“题库 › 按试卷”里看");
    asPaper->setChecked(true);
    line->addWidget(asPaper);
    acceptAll = Parts::button("这一页都入库", true);
    acceptAll->setToolTip("标黄的有疑问的题不算，要一道一道看");
    connect(acceptAll, &QToolButton::clicked, this, [this] { act("page.accept"); });
    line->addWidget(acceptAll);
    down->addWidget(tools);

    notice = Parts::panel("warning");
    auto warn = Parts::row(notice, 8);
    warn->setContentsMargins(12, 5, 12, 5);
    problem = Parts::label("", "notice");
    warn->addWidget(problem, 1);
    auto fix = Parts::button("AI 服务…");
    connect(fix, &QToolButton::clicked, this, &ReadingPage::service);
    warn->addWidget(fix);
    auto retry = Parts::button("接着认");
    connect(retry, &QToolButton::clicked, this, [this] { queue->wake(); state(); });
    warn->addWidget(retry);
    down->addWidget(notice);

    auto middle = Parts::row(nullptr, 0);
    auto scan = new QWidget;
    auto scanColumn = Parts::column(scan);
    auto scanBar = Parts::panel("bankBar");
    auto scanLine = Parts::row(scanBar, 6);
    scanLine->setContentsMargins(10, 4, 10, 4);
    auto small = [&](const QString &text, const QString &tip, std::function<void()> f) { auto b = Parts::button(text); b->setToolTip(tip); connect(b, &QToolButton::clicked, this, f); scanLine->addWidget(b); return b; };
    small("‹", "上一页", [this] { showPage(at - 1); });
    small("›", "下一页", [this] { showPage(at + 1); });
    scanLine->addSpacing(6);
    small("－", "缩小（也可以按住 ⌘/Ctrl 滚动）", [this] { view->setZoom(view->zoom() / 1.25); });
    small("＋", "放大", [this] { view->setZoom(view->zoom() * 1.25); });
    scanLine->addSpacing(6);
    masker = small("遮住一块", "在原卷上拖一块，这里不识别，也不发出去", [this] { view->setMode(view->mode() == ScanView::Mask ? ScanView::Look : ScanView::Mask); });
    cropper = small("框一张图", "给选中的题加一张配图：在原卷上拖一块。已经有的橙色框可以直接拖动、拉大拉小", [this] { if (!on) { emit said("先选一道题", true); cropper->setChecked(false); return; } view->setMode(view->mode() == ScanView::Crop ? ScanView::Look : ScanView::Crop); });
    for (auto b : {masker, cropper}) b->setCheckable(true);
    scanLine->addStretch();
    options = small("怎么认", "", [this] {
        auto m = new QMenu(this);
        m->setAttribute(Qt::WA_DeleteOnClose);
        const auto how = imports->defaults(current).value("reading").toObject();
        // 文档在本机认，下面几项是给扫描件的
        const bool isDoc = DocIntake::handles(place());
        if (!isDoc) for (auto [key, text] : {std::pair{"isMarked", "卷子上有学生写的字、老师的批改"}, {"hidesName", "自动盖住班级姓名那一栏"}, {"isCareful", "每道题认两遍，互相核对"}}) {
            auto a = m->addAction(text);
            a->setCheckable(true);
            a->setChecked(how[key].toBool(true));
            connect(a, &QAction::triggered, this, [this, k = QString(key)](bool isOn) { setReading(k, isOn, false); });
        }
        if (!isDoc) m->addSeparator();
        for (auto [key, text] : {std::pair{"solves", "认完后自动写解析"}, {"redraws", "认完后把配图重绘成能编辑的图形"}}) {
            auto a = m->addAction(text);
            a->setCheckable(true);
            a->setChecked(how[key].toBool());
            connect(a, &QAction::triggered, this, [this, k = QString(key)](bool isOn) { tried([&] { imports->setDefaults(current, {{"reading", QJsonObject{{k, isOn}}}}); helper->wake(); }); refresh(); });
        }
        auto sorts = m->addMenu("认完后归知识点");
        for (auto [key, text] : {std::pair{"", "不归"}, {"known", "只归到已有的章节"}, {"new", "没有合适的就新建章节"}}) {
            auto a = sorts->addAction(text);
            a->setCheckable(true);
            a->setChecked(how["sorts"].toString() == key);
            connect(a, &QAction::triggered, this, [this, k = QString(key)] { tried([&] { imports->setDefaults(current, {{"reading", QJsonObject{{"sorts", k}}}}); sorter->stop(current); sorter->wake(); }); refresh(); });
        }
        m->addSeparator();
        m->addAction("给这一页的题归知识点", this, [this] { act("page.sort"); });
        m->addAction("给这一页的题写解析", this, [this] { act("page.solve"); });
        m->addAction("重绘这一页的配图", this, [this] { act("page.redraw"); });
        m->addSeparator();
        m->addAction("这一页重认", this, [this] { again(false); });
        m->addAction("整份重认", this, [this] { again(true); });
        m->addAction("这一页没有题，不认", this, [this] { tried([&] { queue->stop(current); imports->skipPage({current, at}); queue->wake(); }); refresh(); });
        m->popup(options->mapToGlobal(QPoint(0, options->height())));
    });
    scanColumn->addWidget(scanBar);
    view = new ScanView;
    scanColumn->addWidget(view, 1);
    middle->addWidget(scan, 11);
    auto right = Parts::panel("bankSide");
    auto rightColumn = Parts::column(right);
    rightColumn->setContentsMargins(1, 0, 0, 0);
    auto cardsIn = new QWidget;
    body = Parts::column(cardsIn, 10, 8);
    scroll = Parts::scroller(cardsIn);
    rightColumn->addWidget(scroll);
    middle->addWidget(right, 9);
    down->addLayout(middle, 1);
    across->addWidget(work, 1);

    connect(pause, &QToolButton::clicked, this, [this] {
        tried([&] { const bool isOn = !imports->job(current)["isPaused"].toBool(); imports->setPaused(current, isOn); if (isOn) { queue->stop(current); helper->stop(current); sorter->stop(current); } queue->wake(); helper->wake(); sorter->wake(); });
        refresh();
    });

    connect(view, &ScanView::picked, this, &ReadingPage::select);
    connect(view, &ScanView::opened, this, [this] { edit(); });
    connect(view, &ScanView::figureMoved, this, &ReadingPage::recrop);
    connect(view, &ScanView::modeChanged, this, [this] { masker->setChecked(view->mode() == ScanView::Mask); cropper->setChecked(view->mode() == ScanView::Crop); });
    connect(view, &ScanView::drawn, this, [this](QRectF r) {
        const auto mode = view->mode();
        view->setMode(ScanView::Look);
        if (mode == ScanView::Crop) return recrop(on, -1, r);
        auto masks = imports->defaults(current).value("reading")["masks"].toObject();
        auto mine = masks[QString::number(at)].toArray();
        mine << arrayOf(r);
        masks[QString::number(at)] = mine;
        setReading("masks", masks, true);
    });
    connect(view, &ScanView::maskCut, this, [this](int i) {
        auto masks = imports->defaults(current).value("reading")["masks"].toObject();
        auto mine = masks[QString::number(at)].toArray();
        mine.removeAt(i);
        masks[QString::number(at)] = mine;
        setReading("masks", masks, true);
    });
    auto key = [this](QKeySequence k, std::function<void()> f) { connect(new QShortcut(k, this, nullptr, nullptr, Qt::WidgetWithChildrenShortcut), &QShortcut::activated, this, f); };
    auto step = [this](int by) { for (int i = 0; i < drafts.size(); ++i) if (drafts[i]["id"].toInteger() == on) { if (const int n = i + by; n >= 0 && n < drafts.size()) select(drafts[n]["id"].toInteger()); return; } if (!drafts.isEmpty()) select(drafts[0]["id"].toInteger()); };
    key(Qt::Key_Down, [step] { step(1); });
    key(Qt::Key_Up, [step] { step(-1); });
    key(Qt::Key_Return, [this] { act("accept"); });
    key(Qt::Key_Space, [this] { act("edit"); });
    key(Qt::Key_Delete, [this] { act("skip"); });
    key(Qt::Key_Backspace, [this] { act("skip"); });
    key(Qt::Key_PageDown, [this] { showPage(at + 1); });
    key(Qt::Key_PageUp, [this] { showPage(at - 1); });
    key(QKeySequence::Paste, [this] { paste(QApplication::clipboard()->mimeData()); });
    later.setSingleShot(true);
    later.setInterval(60);
    connect(&later, &QTimer::timeout, this, &ReadingPage::refresh);
    copyUpdates.setInterval(75);
    connect(&copyUpdates, &QTimer::timeout, this, &ReadingPage::updateCopyProgress);
    saving.setSingleShot(true);
    saving.setInterval(1);
    connect(&saving, &QTimer::timeout, this, &ReadingPage::acceptNext);
    work->hide();
    notice->hide();
    selectedTools->hide();
    batchReport->setEnabled(false);
    saveAll->setEnabled(false);
}
ReadingPage::~ReadingPage() { finishCopying(); sorter.reset(); helper.reset(); queue.reset(); }

bool ReadingPage::tried(const std::function<void()> &f) { try { f(); return true; } catch (const BankError &e) { emit said(e.text, true); return false; } }

/// 整页入库时能一起存的：识别和 AI 写的解析都没有疑问，题库里也没有同一道
bool ReadingPage::isReady(const QJsonObject &d) {
    const auto solved = d["help"]["solve"];
    return d["status"] == "waiting" && d["layout"]["unsure"].toString().isEmpty() && d["level"] != "same" && !(solved["status"] == "done" && (solved["differs"].toBool() || !solved["note"].toString().isEmpty()));
}
void ReadingPage::setBank(Bank *b, const QString &s, const QString &settings) {
    subject = s;
    if (b == bank) { if (sorter) sorter->wake(); return refresh(); }
    finishCopying();
    saving.stop();
    toSave.clear();
    readyToSave.clear();
    stopSave->hide();
    readingNow->hide();
    announced.clear();
    sorter.reset();
    helper.reset();
    queue.reset();
    imports.reset();
    files.reset();
    bank = b;
    file = settings;
    current = on = 0;
    at = 1;
    pictured.clear();
    drafts.clear();
    if (bank) tried([&] {
        files = std::make_unique<Files>(*bank);
        imports = std::make_unique<Imports>(*bank, *files);
        queue = std::make_unique<ReadingQueue>(*bank, *files, *imports);
        helper = std::make_unique<DraftHelper>(*bank, *files, *imports);
        sorter = std::make_unique<TopicSorter>(*bank, *imports);
        // 一份认完了接着归章节、写解析、重绘配图
        connect(queue.get(), &ReadingQueue::changed, this, [this](qint64, int) { helper->wake(); sorter->wake(); refreshSoon(); });
        connect(sorter.get(), &TopicSorter::changed, this, [this](qint64, bool savedToo) { refreshSoon(); if (savedToo) emit bankChanged(); });
        connect(helper.get(), &DraftHelper::changed, this, [this](qint64, qint64) { refreshSoon(); });
        connect(helper.get(), &DraftHelper::stateChanged, this, [this] { refreshSoon(); });
        connect(queue.get(), &ReadingQueue::stateChanged, this, [this] { refreshSoon(); });
        connect(queue.get(), &ReadingQueue::documentStarted, this, [this](const QString &name) {
            if (!name.isEmpty()) readingNow->setText("正在读《" + name + "》");
            readingNow->setVisible(!name.isEmpty());
        });
        queue->setSettings(Ai::Settings::load(file));
        helper->setSettings(Ai::Settings::load(file));
        sorter->setSettings(Ai::Settings::load(file));
        if (const auto all = imports->list(); !all.isEmpty()) current = all[0]["id"].toInteger();
        queue->wake();
        copyPending();
    });
    refresh();
}

QString ReadingPage::place() const { return files->place(imports->job(current)["path"].toString()); }

// ---- 显示 ----

void ReadingPage::refreshSoon() { if (!later.isActive()) later.start(); }

void ReadingPage::refresh() {
    later.stop();
    if (!bank || !imports) {
        jobModel->show({});
        work->hide();
        empty->show();
        selectedTools->hide();
        totalProgress->clear();
        saveAll->setEnabled(false);
        batchReport->setEnabled(false);
        return;
    }
    tried([&] {
        const auto all = imports->list();
        if (std::none_of(all.begin(), all.end(), [&](const QJsonValue &j) { return j["id"].toInteger() == current; })) {
            current = on = 0;
            at = 1;
            // 先停在有题可校对的一份；都读过了还没有，才停在没认成的
            const bool opening = std::any_of(all.begin(), all.end(), [](const QJsonValue &j) { return j["needsOpen"].toBool() && j["waiting"].toInt() && !j["isMissing"].toBool(); });
            for (const QJsonValue j : all) if (j["drafts"].toInt()) { current = j["id"].toInteger(); break; }
            if (!current && !copier && !opening && !all.isEmpty()) current = all[0]["id"].toInteger();
        }
        work->setVisible(current);
        empty->setVisible(!current);
        jobs(all);
        state();
        if (!current) return;
        const auto how = imports->defaults(current);
        for (auto [e, k] : {std::pair{grade, "grade"}, {year, "source_year"}, {region, "source_region"}}) if (!e->hasFocus()) e->setText(how[k].isDouble() ? QString::number(how[k].toInt()) : how[k].toString());
        QList<QJsonObject> now;
        for (const QJsonValue d : imports->drafts(current)) if (d["page"].toInt() == at) now << d.toObject();
        const bool isSame = now == drafts && !shown.isEmpty();
        drafts = now;
        if (std::none_of(drafts.begin(), drafts.end(), [&](auto &d) { return d["id"].toInteger() == on; })) { on = 0; for (const auto &d : std::as_const(drafts)) if (d["status"] == "waiting") { on = d["id"].toInteger(); break; } }
        if (!isSame) cards();
        boxes();
        picture();
        QString title;
        for (const auto &d : std::as_const(drafts)) if (title.isEmpty()) title = d["question"]["source_exam"].toString();
        heading->setText((title.isEmpty() ? imports->job(current)["title"].toString() : title) + QString("　第 %1 页").arg(at));
        int ready = 0;
        for (const auto &d : std::as_const(drafts)) ready += isReady(d);
        acceptAll->setText(ready ? QString("这一页 %1 道都入库").arg(ready) : "这一页都入库");
        acceptAll->setEnabled(ready);
    });
}
void ReadingPage::jobs(QJsonArray all) {
    QList<QJsonObject> rows;
    int done = 0, todo = 0, count = int(all.size());
    selectedTools->setVisible(current);
    for (const QJsonValue value : all) {
        auto j = value.toObject();
        const auto id = j["id"].toInteger();
        const int left = j["waiting"].toInt(), pages = j["pages"].toInt(), drafts = j["drafts"].toInt();
        const bool failed = j["isMissing"].toBool() || j["failed"].toInt() || (!left && pages && !j["done"].toInt());
        const bool isPaused = j["isPaused"].toBool();
        done += !left || j["isMissing"].toBool();
        todo += drafts;
        const auto text = j["isMissing"].toBool() ? QString("原文件找不到了") :
            left ? (j["needsOpen"].toBool() ? QString("等着读") : QString("%1/%2 页").arg(pages - left).arg(pages)) + (isPaused ? "，停着" : "") :
            failed ? (drafts ? QString("%1 道待校对，部分没认成").arg(drafts) : "没认成，右键可重试") :
            drafts ? QString("%1 道待校对").arg(drafts) : QString("校对完了");
        if (id == current) {
            cells->show(imports->pages(id), at);
            selectedStatus->setText(text);
            pause->setText(isPaused ? "接着认" : "暂停");
            pause->setVisible(left != 0);
        }
        if ((filter->currentIndex() == 1 && !j["concerns"].toInt()) || (filter->currentIndex() == 2 && !failed)) continue;
        j["note"] = text;
        rows << j;
    }
    const auto batches = imports->batches();
    QHash<qint64, QJsonObject> byId;
    for (const QJsonValue j : all) byId.insert(j["id"].toInteger(), j.toObject());
    for (const QJsonValue batch : batches) {
        const auto batchId = batch["id"].toInteger();
        bool pending = false, failed = false, waitingForService = false;
        int good = 0, questions = 0, errors = 0;
        QSet<qint64> accounted;
        for (const QJsonValue item : imports->batchItems(batchId)) {
            const auto id = item["job"].toInteger();
            if (id) {
                if (accounted.contains(id)) continue;
                accounted.insert(id);
                const auto j = byId.value(id);
                if (j["waiting"].toInt() && !j["isMissing"].toBool()) {
                    const auto path = j["path"].toString();
                    if (queue->problem().isEmpty() || DocIntake::handles(path)) pending = true;
                    else waitingForService = true;
                }
                if (j["done"].toInt()) {
                    good += !j["waiting"].toInt() && !j["failed"].toInt() && !j["isMissing"].toBool();
                    questions += j["drafts"].toInt() + j["saved"].toInt() + j["skipped"].toInt();
                }
                if (j["failed"].toInt() || j["isMissing"].toBool() || (!j["done"].toInt() && !j["waiting"].toInt())) ++errors;
                continue;
            }
            if (!item["pending"].toBool() && item["error"].toString().isEmpty()) continue;
            ++count;
            if (item["pending"].toBool()) { pending = true; continue; }
            ++done;
            ++errors;
            failed = true;
            if (filter->currentIndex() != 1)
                rows << QJsonObject{{"id", -item["id"].toInteger()}, {"batch", batchId}, {"title", item["name"]},
                                    {"note", item["error"].toString("已从入库列表拿掉")}, {"drafts", 0}};
        }
        if (!pending && !announced.contains(batchId) && batchId == batches[0]["id"].toInteger()) {
            announced.insert(batchId);
            emit said(QString("导入汇总：认成 %1 份，已认出 %2 道，%3 份有失败%4").arg(good).arg(questions).arg(errors)
                .arg(waitingForService ? "，还有卷子等 AI 服务" : ""), failed || errors);
        }
    }
    std::stable_sort(rows.begin(), rows.end(), [](const auto &a, const auto &b) { return (a["drafts"].toInt() > 0) > (b["drafts"].toInt() > 0); });
    totalProgress->setText(QString("认完 %1/%2 份，%3 道待校对").arg(done).arg(count).arg(todo));
    batchReport->setEnabled(!batches.isEmpty());
    if (toSave.isEmpty()) saveAll->setEnabled(todo != 0);
    const QSignalBlocker blocked(list->selectionModel());
    jobModel->show(rows);
    for (int i = 0; i < rows.size(); ++i) if (rows[i]["id"].toInteger() == current) {
        list->selectionModel()->setCurrentIndex(jobModel->index(i), QItemSelectionModel::ClearAndSelect);
        return;
    }
    list->selectionModel()->clear();
}
void ReadingPage::state() {
    const auto &s = queue->current();
    QString name = "还没选";
    for (const auto &x : Ai::services()) if (x.id == s.service) name = x.name;
    aiText->setText(s.isReady() ? name + " · " + s.model : "还没填 AI 服务");
    QString text = queue->problem();
    if (text.isEmpty()) text = helper->problem();
    if (text.isEmpty()) text = sorter->problem();
    if (text.isEmpty() && current && imports->wantsTopics(current)) text = "题库里还没有章节，知识点归不了。在“设置”里装上章节目录，或者在“怎么认”里改成没有就新建";
    if (text.isEmpty() && current && !s.isReady() && !DocIntake::handles(place()) && imports->job(current)["waiting"].toInt()) text = "识别要用 AI 服务，先填一下密钥";
    problem->setText(text);
    notice->setVisible(!text.isEmpty());
}
void ReadingPage::boxes() {
    QVector<ScanView::Box> out;
    QVector<ScanView::Figure> figures;
    for (const auto &d : std::as_const(drafts)) {
        const auto id = d["id"].toInteger();
        const auto layout = d["layout"].toObject();
        const auto status = d["status"].toString(), number = d["question"]["source_number"].toString();
        const auto state = status == "saved" ? ScanView::Saved : status == "skipped" ? ScanView::Skipped : layout["unsure"].toString().isEmpty() ? ScanView::Waiting : ScanView::Doubtful;
        for (const QJsonValue r : layout["regions"].toArray()) if (r["page"].toInt(at) == at) out << ScanView::Box{id, rectOf(r["rect"]), state, number.isEmpty() ? "?" : number};
        const auto list = layout["figures"].toArray();
        for (int i = 0; i < list.size(); ++i) if (list[i]["page"].toInt(at) == at) if (list[i]["rect"].isArray()) figures << ScanView::Figure{id, i, rectOf(list[i]["rect"])};
    }
    view->setBoxes(out, figures);
    QList<QRectF> masks;
    for (const QJsonValue m : imports->defaults(current).value("reading")["masks"][QString::number(at)].toArray()) masks << rectOf(m);
    view->setMasks(masks);
    view->select(on, false);
}
void ReadingPage::picture() {
    const auto how = imports->defaults(current).value("reading").toObject();
    Reader::Options options;
    options.isMarked = how["isMarked"].toBool(true);
    options.hidesName = how["hidesName"].toBool(true);
    const auto path = place(), key = path + QString("|%1|%2%3").arg(at).arg(options.isMarked).arg(options.hidesName);
    if (pictured == key) return;
    if (imports->job(current)["needsOpen"].toBool()) {
        pictured.clear();
        view->setPicture({});
        view->setNameBar({});
        view->setNote(imports->job(current)["waiting"].toInt() ? "等读完卷子就能看原卷" : "这份卷子打不开");
        return;
    }
    pictured = key;
    view->setPicture({});
    view->setNameBar({});
    view->setNote(QFileInfo::exists(path) ? "正在打开…" : "原文件找不到了。认出来的题还在，可以照常校对");
    std::weak_ptr<bool> still = alive;
    if (DocIntake::handles(path)) { if (const auto image = ReadingQueue::picture(path, at, 3000); !image.isNull()) { view->setPicture(image); view->select(on); } else view->setNote("这一页打不开"); return; }
    // 大图打开要零点几秒，放在后台
    QThreadPool::globalInstance()->start([this, still, path, key, options, page = at] {
        // 和识别时用同样大的图，盖的地方才一样
        auto image = ReadingQueue::picture(path, page, 4300);
        const auto bar = image.isNull() ? QRectF() : Reader::nameBar(image, options);
        if (std::max(image.width(), image.height()) > 3000) image = image.scaled(3000, 3000, Qt::KeepAspectRatio, Qt::SmoothTransformation);
        QMetaObject::invokeMethod(qApp, [this, still, key, image, bar] { if (still.expired() || pictured != key) return; if (image.isNull()) view->setNote("这一页打不开"); else { view->setPicture(image); view->setNameBar(bar); view->select(on); } });
    });
}

QJsonObject ReadingPage::draft(qint64 id) const { for (const auto &d : drafts) if (d["id"].toInteger() == id) return d; return {}; }
void ReadingPage::cards() {
    const int was = scroll->verticalScrollBar()->value();
    Parts::empty(body);
    shown.clear();
    if (drafts.isEmpty()) {
        QString text = "这一页没有题。";
        for (const QJsonValue p : imports->pages(current)) if (p["page"].toInt() == at) {
            const auto s = p["status"].toString();
            if (s == "waiting") text = "还没认到这一页。";
            if (s == "reading") text = "正在认这一页，一般要一分钟左右。\n可以先看别的页，不用等。";
            if (s == "failed") text = "这一页没认成：" + p["error"].toString() + "\n\n在“怎么认”里可以让它重认。";
            if (s == "empty") text = "这一页没有题（答题纸、封面），没有识别。\n\n认错了的话，在“怎么认”里选“这一页重认”。";
        }
        auto note = Parts::label(text, "caption");
        note->setAlignment(Qt::AlignCenter);
        body->addSpacing(60);
        body->addWidget(note);
    }
    QString section;
    for (const auto &d : std::as_const(drafts)) {
        if (const auto s = d["layout"]["section"].toString(); !s.isEmpty() && s != section) body->addWidget(Parts::label(section = s, "formTitle"));
        auto c = card(d);
        shown[d["id"].toInteger()] = c;
        body->addWidget(c);
    }
    body->addStretch();
    QTimer::singleShot(0, scroll, [this, was] { scroll->verticalScrollBar()->setValue(was); });
}
QWidget *ReadingPage::card(const QJsonObject &d) {
    const auto id = d["id"].toInteger();
    const auto q = d["question"].toObject();
    const auto status = d["status"].toString(), level = d["level"].toString(), unsure = d["layout"]["unsure"].toString();
    const bool isWaiting = status == "waiting";
    auto c = new DraftCard;
    c->pick = [this, id] { select(id); };
    c->open = [this] { edit(); };
    c->menu = [this, id](QPoint p) { more(id, p); };
    c->setProperty("doubt", isWaiting && !unsure.isEmpty());
    c->setProperty("done", !isWaiting);
    c->setProperty("on", id == on);
    auto in = Parts::column(c, 0, 4);
    in->setContentsMargins(10, 6, 8, 7);
    auto top = Parts::row(nullptr, 8);
    const auto number = q["source_number"].toString();
    auto name = Parts::label(number.isEmpty() ? "接着上一页的题" : "第 " + number + " 题", "formTitle");
    name->setWordWrap(false);
    top->addWidget(name);
    auto kind = Parts::label(bank->type(q["type_id"].toString())["name"].toString(), "caption");
    kind->setWordWrap(false);
    top->addWidget(kind);
    top->addStretch();
    auto link = [&](const QString &text, const QString &tip, const char *what) { auto b = Parts::link(text); b->setToolTip(tip); connect(b, &QToolButton::clicked, this, [this, id, w = QString(what)] { select(id); act(w); }); top->addWidget(b); };
    if (isWaiting) {
        link("入库", "回车", "accept");
        link("改", "空格，或者双击", "edit");
        link("跳过", "删除键", "skip");
    } else {
        auto state = Parts::label(status == "saved" ? "已入库" : "跳过了", "caption");
        state->setWordWrap(false);
        top->addWidget(state);
        link("放回来", "重新校对", "reopen");
    }
    auto dots = Parts::link("⋯");
    connect(dots, &QToolButton::clicked, this, [this, id, dots] { select(id); more(id, dots->mapToGlobal(QPoint(0, dots->height()))); });
    top->addWidget(dots);
    in->addLayout(top);
    if (isWaiting && !unsure.isEmpty()) { auto l = Parts::label(unsure, "notice"); l->setTextFormat(Qt::PlainText); in->addWidget(l); }
    if (isWaiting && level == "same") {
        auto line = Parts::row(nullptr, 6);
        line->addWidget(Parts::label("题库里已经有这一道", "notice"));
        auto use = Parts::link("用那一道，不再存");
        connect(use, &QToolButton::clicked, this, [this, id] { select(id); act("reuse"); });
        line->addWidget(use);
        line->addStretch();
        in->addLayout(line);
    } else if (isWaiting && !level.isEmpty()) in->addWidget(Parts::label(level == "twin" ? "和这份卷里的另一道很像" : "题库里有一道：" + Parts::levelName(level), "caption"));
    tried([&] {
        // 卡片有多宽，题就排多宽
        const int width = std::clamp(scroll->viewport()->width() - 44, 300, 620);
        auto s = Parts::sample(*bank, q, width, number.toInt(), true);
        in->addWidget(s);
    });
    if (isWaiting) helpLines(in, d);
    return c;
}
void ReadingPage::helpLines(QVBoxLayout *into, const QJsonObject &d) {
    const auto id = d["id"].toInteger();
    const auto help = d["help"].toObject();
    auto line = [&](const QString &text, bool isNotice, const QString &link, const QString &what) {
        auto row = Parts::row(nullptr, 6);
        auto l = Parts::label(text, isNotice ? "notice" : "caption");
        l->setTextFormat(Qt::PlainText);
        row->addWidget(l, 1);
        if (!link.isEmpty()) { auto b = Parts::link(link); connect(b, &QToolButton::clicked, this, [this, id, what] { select(id); act(what); }); row->addWidget(b, 0, Qt::AlignTop); }
        into->addLayout(row);
    };
    const auto sort = help["sort"].toObject();
    const auto sorting = sort["status"].toString();
    if (const auto topics = d["question"]["knowledge_points"].toArray(); !topics.isEmpty()) {
        const auto paths = topicPaths(*bank, {});
        QStringList names;
        for (const QJsonValue t : topics) {
            if (!t.isArray()) { if (const auto path = paths.value(t.toInteger()); !path.isEmpty()) names << path; continue; }
            QStringList path;
            for (const QJsonValue n : t.toArray()) path << n.toString();
            names << path.join(" › ") + "（新建）";
        }
        const bool isAi = topics == sort["topics"].toArray();
        if (!names.isEmpty()) line((isAi ? "AI 归的知识点：" : "知识点：") + names.join("；"), false, isAi ? "去掉" : "", "undo.sort");
    } else if (sorting == "done") line("没有合适的章节", false, "再归一次", "sort");
    if (sorting == "waiting") line("等着归知识点", false, {}, {});
    if (sorting == "working") line("正在归知识点…", false, {}, {});
    if (sorting == "failed") line("知识点没归成：" + sort["error"].toString(), true, "再归一次", "sort");
    if (const auto s = help["solve"].toObject(); !s.isEmpty()) {
        const auto status = s["status"].toString();
        if (status == "waiting") line("等着写解析", false, {}, {});
        if (status == "working") line("正在写解析…", false, {}, {});
        if (status == "failed") line("解析没写成：" + s["error"].toString(), true, "再写一次", "solve");
        const auto note = s["note"].toString();
        const bool isDoubtful = s["differs"].toBool() || !note.isEmpty();
        if (status == "done") line(QString(s["differs"].toBool() ? "AI 写的解析。几次算出来的答案不一样，请自己算一下" : isDoubtful ? "AI 写的解析，它有疑问" : "AI 写的解析，入库前看一眼") + (note.isEmpty() ? "" : "：" + note), isDoubtful, "去掉", "undo.solve");
    }
    if (const auto r = help["redraw"].toObject(); !r.isEmpty()) {
        const auto status = r["status"].toString();
        if (status == "waiting") line("等着重绘配图", false, {}, {});
        if (status == "working") line("正在重绘配图…", false, {}, {});
        if (status == "failed") line("配图没重绘成：" + r["error"].toString(), true, "再画一次", "redraw");
        int drawn = 0;
        QStringList notes;
        for (const QJsonValue f : r["figures"].toArray()) { if (!f["asset"].toString().isEmpty()) ++drawn; else if (const auto n = f["note"].toString(); !n.isEmpty()) notes << n; }
        if (status == "done" && drawn) line("配图重绘成能编辑的图形了，对一下原卷", false, "换回原图", "undo.redraw");
        if (status == "done" && !notes.isEmpty()) {
            line(notes[0].left(40) + (notes[0].size() > 40 ? "…" : ""), false, "再画一次", "redraw");
            into->itemAt(into->count() - 1)->layout()->itemAt(0)->widget()->setToolTip("<p>" + notes.join("；").toHtmlEscaped() + "</p>");
        }
    }
}
void ReadingPage::showJob(qint64 id) { if (id == current) return; current = id; at = 1; on = 0; for (const QJsonValue p : imports->pages(id)) if (p["drafts"].toInt()) { at = p["page"].toInt(); break; } shown.clear(); refresh(); }
void ReadingPage::showPage(int page) {
    if (!current || page < 1 || page > imports->job(current)["pages"].toInt()) return;
    at = page;
    on = 0;
    shown.clear();
    refresh();
    scroll->verticalScrollBar()->setValue(0);
}
void ReadingPage::select(qint64 id) {
    on = id;
    for (auto it = shown.begin(); it != shown.end(); ++it) if (*it) static_cast<DraftCard *>(it->data())->setOn(it.key() == id);
    view->select(id);
    if (auto c = shown.value(id)) scroll->ensureWidgetVisible(c, 0, 30);
}

// ---- 校对 ----

void ReadingPage::next() {
    // 下一道没校对的；这一页完了翻到下一页还有题的
    int from = 0;
    for (int i = 0; i < drafts.size(); ++i) if (drafts[i]["id"].toInteger() == on) from = i;
    for (int k = 1; k <= drafts.size(); ++k) { const auto &d = drafts[(from + k) % drafts.size()]; if (d["status"] == "waiting" && d["id"].toInteger() != on) return select(d["id"].toInteger()); }
    for (const QJsonValue p : imports->pages(current)) if (p["page"].toInt() > at && p["drafts"].toInt()) return showPage(p["page"].toInt());
}
void ReadingPage::collected(const Bank::Ids &ids) { if (asPaper->isChecked()) imports->gather(ids); emit bankChanged(); }
void ReadingPage::act(const QString &what) {
    if (!imports) return;
    if (what == "service") return service();
    if (what == "batch.accept") return acceptBatch();
    if (what == "batch.report") return report();
    if (what == "page.accept") {
        Bank::Ids ids;
        int left = 0;
        for (const auto &d : std::as_const(drafts)) if (d["status"] == "waiting") { if (isReady(d)) ids << d["id"].toInteger(); else ++left; }
        if (ids.isEmpty() || !tried([&] { imports->accept(ids); collected(ids); })) return;
        emit said(QString("%1 道入库了").arg(ids.size()) + (left ? QString("，还有 %1 道有疑问，要看一眼").arg(left) : ""), false);
        refresh();
        if (!left) next();
        return;
    }
    if (what == "page.sort") {
        Bank::Ids ids;
        for (const auto &d : std::as_const(drafts)) if (d["status"] == "waiting") ids << d["id"].toInteger();
        if (ids.isEmpty()) return emit said("这一页没有要归知识点的题", false);
        tried([&] { imports->wantTopics(ids); sorter->wake(); });
        return refresh();
    }
    if (what == "page.solve" || what == "page.redraw") {
        Bank::Ids ids;
        for (const auto &d : std::as_const(drafts)) if (d["status"] == "waiting" && (what == "page.solve" || !d["layout"]["figures"].toArray().isEmpty())) ids << d["id"].toInteger();
        if (ids.isEmpty()) return emit said(what == "page.solve" ? "这一页没有要写解析的题" : "这一页没有裁下来的配图", false);
        tried([&] { imports->want(ids, what.mid(5)); helper->wake(); });
        return refresh();
    }
    const auto d = draft(on);
    if (d.isEmpty()) return;
    const bool isWaiting = d["status"] == "waiting";
    if (what == "edit") return edit();
    if (what == "reopen") { tried([&] { imports->reopen({on}); }); return refresh(); }
    if (!isWaiting) return next();
    if (!tried([&] {
        if (what == "accept") { imports->accept({on}); collected({on}); }
        if (what == "reuse") { imports->reuse(on, d["like"].toInteger()); collected({on}); }
        if (what == "skip") imports->skip({on});
        if (what == "join") imports->joinPrevious(on);
        if (what == "solve" || what == "redraw") { imports->want({on}, what); helper->wake(); }
        if (what == "sort") { imports->wantTopics({on}); sorter->wake(); }
        if (what == "undo.sort") imports->dropTopics(on);
        else if (what.startsWith("undo.")) imports->undoHelp(on, what.mid(5));
    })) return;
    if (what == "sort" || what == "solve" || what == "redraw" || what.startsWith("undo.")) return refresh();
    if (what != "join") next(); else on = 0;
    refresh();
}
void ReadingPage::open(QDialog &sheet) { if (sheetHook) sheetHook(sheet); else sheet.exec(); }
void ReadingPage::edit() {
    const auto d = draft(on);
    if (d.isEmpty() || d["status"] != "waiting") return;
    auto q = d["question"].toObject();
    if (q["subject"].toString().isEmpty()) q["subject"] = subject;
    QuestionSheet sheet(*bank, q, QuestionSheet::Draft, this);
    // 原卷上这道题占的那几块，上下接起来
    const auto page = ReadingQueue::picture(place(), at, 3000);
    QList<QImage> parts;
    int w = 0, h = 0;
    for (const QJsonValue r : d["layout"]["regions"].toArray()) {
        if (r["page"].toInt(at) != at || page.isNull()) continue;
        const auto a = rectOf(r["rect"]);
        const auto part = page.copy(QRectF(a.x() * page.width(), a.y() * page.height(), a.width() * page.width(), a.height() * page.height()).toAlignedRect().adjusted(-12, -10, 12, 10));
        parts << part;
        w = std::max(w, part.width());
        h += part.height();
    }
    if (h) {
        QImage whole(w, h, QImage::Format_RGB32);
        whole.fill(Qt::white);
        QPainter p(&whole);
        int y = 0;
        for (const auto &part : parts) { p.drawImage(0, y, part); y += part.height(); }
        p.end();
        sheet.setOriginal(whole);
    }
    open(sheet);
    if (sheet.result() != QDialog::Accepted) return;
    auto layout = d["layout"].toObject();
    layout.remove("unsure"); // 看过、改过了
    tried([&] { imports->change(on, sheet.saved(), layout); });
    refresh();
}
void ReadingPage::more(qint64 id, QPoint where) {
    const auto d = draft(id);
    const bool isWaiting = d["status"] == "waiting";
    auto m = new QMenu(this);
    m->setAttribute(Qt::WA_DeleteOnClose);
    if (isWaiting) {
        m->addAction("和前一道合成一道", this, [this] { act("join"); });
        auto cut = m->addMenu("从这里拆成两道");
        const auto stem = d["question"]["body"]["stem"].toString();
        const auto parts = d["question"]["body"]["parts"].toArray();
        auto split = [this, id](int part, int place) { tried([&] { on = imports->split(id, part, place); }); refresh(); };
        for (int i = 1; i < parts.size(); ++i) cut->addAction(QString("第 (%1) 问起").arg(i + 1), this, [split, i] { split(i, 0); });
        for (qsizetype n = stem.indexOf("\n\n"); n > 0; n = stem.indexOf("\n\n", n + 2)) cut->addAction("“" + stem.mid(n + 2, 14).simplified() + "…”起", this, [split, n] { split(-1, int(n) + 2); });
        cut->setEnabled(!cut->isEmpty());
        const auto figures = d["layout"]["figures"].toArray();
        m->addSeparator();
        m->addAction(d["help"]["solve"]["status"] == "done" ? "重新写解析" : "写解析", this, [this] { act("solve"); });
        m->addAction(d["help"]["sort"]["status"] == "done" ? "重新归知识点" : "归知识点", this, [this] { act("sort"); });
        if (!figures.isEmpty()) m->addAction("把配图重绘成能编辑的", this, [this] { act("redraw"); });
        m->addSeparator();
        for (int i = 0; i < figures.size(); ++i) m->addAction(figures.size() == 1 ? "去掉配图" : QString("去掉第 %1 张图").arg(i + 1), this, [this, id, i] { recrop(id, i, {}); });
        if (!d["layout"]["unsure"].toString().isEmpty()) m->addAction("看过了，没问题", this, [this, id, d] { auto l = d["layout"].toObject(); l.remove("unsure"); tried([&] { imports->change(id, d["question"].toObject(), l); }); refresh(); });
    }
    if (d["status"] == "saved" || d["status"] == "skipped") m->addAction("放回来重新校对", this, [this] { act("reopen"); });
    m->popup(where);
}

/// figure 是第几张，-1 是新加一张；rect 空的是去掉
void ReadingPage::recrop(qint64 id, int figure, const QRectF &rect) {
    const auto d = draft(id);
    if (d.isEmpty() || d["status"] != "waiting") { emit said("这道题已经处理过了，先放回来再改", true); return refresh(); }
    tried([&] {
        auto q = d["question"].toObject();
        auto layout = d["layout"].toObject();
        auto body = q["body"].toObject();
        auto list = layout["figures"].toArray();
        QString key;
        if (!rect.isEmpty()) {
            const auto png = Reader::crop(ReadingQueue::picture(place(), at, 4300), rect);
            if (png.isEmpty()) fail("原卷打不开，裁不了图");
            key = bank->addPicture(png)["key"].toString();
        }
        auto mine = body.value("figures").toArray();
        if (figure < 0) {
            list << QJsonObject{{"path", QJsonArray{"figures", mine.size()}}, {"page", at}, {"rect", arrayOf(rect)}};
            mine << QJsonObject{{"asset", key}};
            body["figures"] = mine;
        } else {
            auto f = list[figure].toObject();
            const auto path = f["path"].toArray();
            // 顺着 path 走到那一处换掉；去掉时后面几张的次序跟着往前
            std::function<QJsonValue(QJsonValue, int)> walk = [&](QJsonValue v, int depth) -> QJsonValue {
                const bool isLast = depth == path.size() - 1;
                if (path[depth].isString()) {
                    auto o = v.toObject();
                    const auto k = path[depth].toString();
                    if (isLast) { if (key.isEmpty()) o.remove(k); else o[k] = key; } else o[k] = walk(o[k], depth + 1);
                    return o;
                }
                auto a = v.toArray();
                const int i = path[depth].toInt();
                if (i >= a.size()) return a;
                if (!isLast) a[i] = walk(a[i], depth + 1);
                else if (key.isEmpty()) a.removeAt(i);
                else { auto o = a[i].toObject(); o["asset"] = key; o.remove("aspect"); a[i] = o; }
                return a;
            };
            body = walk(body, 0).toObject();
            if (key.isEmpty()) {
                list.removeAt(figure);
                if (path.last().isDouble()) for (int i = 0; i < list.size(); ++i) {
                    auto x = list[i].toObject();
                    auto p = x["path"].toArray();
                    if (p.size() != path.size()) continue;
                    bool isSibling = true;
                    for (int k = 0; k + 1 < p.size(); ++k) isSibling &= p[k] == path[k];
                    if (isSibling && p.last().toInt() > path.last().toInt()) { p[p.size() - 1] = p.last().toInt() - 1; x["path"] = p; list[i] = x; }
                }
            } else { f["rect"] = arrayOf(rect); list[figure] = f; }
        }
        q["body"] = body;
        layout["figures"] = list;
        imports->change(id, q, layout);
    });
    refresh();
}

// ---- 怎么认 ----

void ReadingPage::setReading(const QString &key, const QJsonValue &value, bool isAgain) {
    tried([&] { auto how = imports->defaults(current).value("reading").toObject(); how[key] = value; imports->setDefaults(current, {{"reading", how}}); });
    if (isAgain) again(false); else { emit said("记下了。已经认过的页要重认才变", false); refresh(); }
}
void ReadingPage::again(bool isWhole) {
    tried([&] {
        queue->stop(current);
        for (const QJsonValue p : imports->pages(current)) if (isWhole || p["page"].toInt() == at) imports->retry({current, p["page"].toInt()});
        queue->wake();
    });
    refresh();
}
void ReadingPage::service() {
    AiSheet sheet(this, file);
    open(sheet);
    if (sheet.result() != QDialog::Accepted) return;
    if (queue) { queue->setSettings(Ai::Settings::load(file)); helper->setSettings(Ai::Settings::load(file)); sorter->setSettings(Ai::Settings::load(file)); }
    refresh();
}
