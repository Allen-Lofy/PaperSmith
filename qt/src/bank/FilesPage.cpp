#include "FilesPage.h"
#include "BankSide.h"
#include "BankTree.h"
#include "Core.h"
#include "Drawing.h"
#include "Parts.h"
#include "SystemFile.h"
#include <QApplication>
#include <QComboBox>
#include <QCompleter>
#include <QDateTime>
#include <QDropEvent>
#include <QElapsedTimer>
#include <QFileDialog>
#include <QFileInfo>
#include <QHeaderView>
#include <QLineEdit>
#include <QLocale>
#include <QMenu>
#include <QMimeData>
#include <QPainter>
#include <QPointer>
#include <QProgressBar>
#include <QSaveFile>
#include <QShortcut>
#include <QStyledItemDelegate>
#include <QThreadPool>
#include <QUrl>

static const char *fileMime = "application/x-papersmith-files";

/// 各种文件叫什么、标签用什么颜色
static std::pair<QString, QColor> badge(const QString &kind, const QString &name) {
    static const QHash<QString, std::pair<QString, QColor>> known{
        {"lesson", {"学案", QColor("#1E3F7A")}}, {"word", {"Word", QColor("#2F6BC0")}}, {"pdf", {"PDF", QColor("#C0392B")}}, {"slides", {"课件", QColor("#B8621B")}},
        {"sheet", {"表格", QColor("#4A7A3A")}}, {"picture", {"图片", QColor("#7A4FB5")}}, {"sketch", {"画板", QColor("#2C7F95")}}, {"media", {"音视频", QColor("#8A5A44")}}, {"text", {"文字", QColor("#6B7280")}}};
    if (const auto it = known.find(kind); it != known.end()) return *it;
    const auto suffix = QFileInfo(name).suffix().toUpper();
    return {suffix.isEmpty() || suffix.size() > 5 ? "文件" : suffix, QColor("#6B7280")};
}
static QString day(qint64 ms) {
    const auto d = QDateTime::fromMSecsSinceEpoch(ms).date(), now = QDate::currentDate();
    return d == now ? "今天" : d == now.addDays(-1) ? "昨天" : d.year() == now.year() ? QString("%1 月 %2 日").arg(d.month()).arg(d.day()) : d.toString("yyyy-MM-dd");
}
static QString amountOf(qint64 bytes) { return QLocale(QLocale::Chinese).formattedDataSize(bytes, bytes < 1024 * 1024 ? 0 : 1, QLocale::DataSizeTraditionalFormat); }
static QString folderName(const QString &path) { return path.isEmpty() ? QString("资料") : QString(path).replace("/", " / "); }
/// 能在编辑器里打开的
static bool isOurs(const QJsonObject &f) { const auto s = QFileInfo(f["name"].toString()).suffix().toLower(); return s == "edudoc" || s == "wsd" || s == "docx"; }
static QStringList localFiles(const QMimeData *mime) { QStringList out; for (const auto &u : mime->urls()) if (u.isLocalFile()) out << u.toLocalFile(); return out; }

// ---- 树 ----

FileTree::FileTree(QWidget *parent) : QTreeWidget(parent) {
    setObjectName("bankTree");
    setItemDelegate(treeRows(this));
    setHeaderHidden(true);
    setIndentation(16);
    setFrameShape(NoFrame);
    setEditTriggers(EditKeyPressed);
    setDragDropMode(DragDrop);
    setDropIndicatorShown(false);
    setAutoExpandDelay(600);
    setContextMenuPolicy(Qt::CustomContextMenu);
    setVerticalScrollMode(ScrollPerPixel);
    setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    header()->setStretchLastSection(true);
    connect(this, &QTreeWidget::currentItemChanged, this, [this] { if (!isFilling) emit picked(); });
    connect(this, &QTreeWidget::itemChanged, this, [this](QTreeWidgetItem *i) { if (!isFilling) emit renamed(i->data(0, Place).toString(), i->text(0)); });
    connect(this, &QWidget::customContextMenuRequested, this, [this](QPoint at) { emit menuAsked(itemAt(at), viewport()->mapToGlobal(at)); });
}
QTreeWidgetItem *FileTree::add(QTreeWidgetItem *parent, const QString &kind, const QString &path, qint64 topic, const QString &title, int count) {
    auto i = parent ? new QTreeWidgetItem(parent) : new QTreeWidgetItem(this);
    i->setText(0, title);
    i->setToolTip(0, title);
    i->setData(0, BankTree::Kind, kind);
    i->setData(0, BankTree::Id, topic);
    i->setData(0, BankTree::Count, count);
    i->setData(0, Place, path);
    Qt::ItemFlags flags = Qt::ItemIsEnabled;
    if (kind != "head") flags |= Qt::ItemIsSelectable | Qt::ItemIsDropEnabled;
    if (kind == "folder" && !path.isEmpty()) flags |= Qt::ItemIsEditable | Qt::ItemIsDragEnabled;
    i->setFlags(flags);
    return i;
}
void FileTree::show(const Files &files, const Bank &bank, Mode mode, const QString &subject) {
    const auto keptKind = kind(), kept = path();
    const auto keptTopic = topic();
    const bool isSame = mode == now && topLevelItemCount() > 0;
    QSet<QString> closed;
    auto key = [](QTreeWidgetItem *i) { return i->data(0, Place).toString() + "|" + i->data(0, BankTree::Id).toString(); };
    for (QTreeWidgetItemIterator it(this); *it; ++it) if ((*it)->childCount() && !(*it)->isExpanded()) closed << key(*it);
    now = mode;
    isFilling = true;
    clear();
    if (mode == ByFolder) {
        QHash<QString, QTreeWidgetItem *> at;
        for (const QJsonValue v : files.folders()) {
            const auto path = v["path"].toString();
            // “资料”这一层放在最上面，下面的从它旁边开始缩进
            const auto above = path.contains('/') ? at.value(path.left(path.lastIndexOf('/'))) : nullptr;
            at[path] = add(above, "folder", path, 0, path.isEmpty() ? QString("全部资料") : v["name"].toString(), v["total"].toInt());
        }
    } else {
        add(nullptr, "unclassified", {}, 0, "没标章节", int(files.list({{"unclassified", true}}).size()));
        add(nullptr, "head", {}, 0, "教材章节", -1);
        const auto counts = files.topicCounts();
        QHash<qint64, QList<QJsonObject>> below;
        for (const QJsonValue t : bank.topics(subject)) below[t["parent_id"].toInteger()] << t.toObject();
        std::function<void(QTreeWidgetItem *, qint64)> fill = [&](QTreeWidgetItem *parent, qint64 of) {
            for (const auto &t : below.value(of)) { const auto id = t["id"].toInteger(); fill(add(parent, "topic", {}, id, t["name"].toString(), counts[QString::number(id)].toInt(-1) > 0 ? counts[QString::number(id)].toInt() : -1), id); }
        };
        fill(nullptr, 0);
    }
    for (QTreeWidgetItemIterator it(this); *it; ++it) {
        int level = 0;
        for (auto p = (*it)->parent(); p; p = p->parent()) ++level;
        (*it)->setExpanded(isSame ? !closed.contains(key(*it)) : level < 1);
    }
    // 选着的文件夹没了，就停在还在的上一级
    bool isFound = go(keptKind, kept, keptTopic);
    for (auto p = kept; !isFound && mode == ByFolder && p.contains('/');) { p = p.left(p.lastIndexOf('/')); isFound = go("folder", p); }
    if (!isFound) setCurrentItem(topLevelItem(0));
    isFilling = false;
}
QString FileTree::kind() const { return currentItem() ? currentItem()->data(0, BankTree::Kind).toString() : QString(); }
qint64 FileTree::topic() const { return currentItem() ? currentItem()->data(0, BankTree::Id).toLongLong() : 0; }
QJsonObject FileTree::filter() const {
    if (kind() == "topic") return {{"topic", topic()}};
    if (kind() == "unclassified") return {{"unclassified", true}};
    return {{"folder", path()}};
}
bool FileTree::go(const QString &kind, const QString &path, qint64 topic) {
    for (QTreeWidgetItemIterator it(this); *it; ++it) if ((*it)->data(0, BankTree::Kind) == kind && (*it)->data(0, Place) == path && (*it)->data(0, BankTree::Id).toLongLong() == topic) {
        for (auto p = (*it)->parent(); p; p = p->parent()) p->setExpanded(true);
        setCurrentItem(*it);
        scrollToItem(*it);
        return true;
    }
    return false;
}
void FileTree::dragEnterEvent(QDragEnterEvent *e) { if (e->mimeData()->hasUrls() || e->mimeData()->hasFormat(fileMime) || e->source() == this) e->acceptProposedAction(); }
void FileTree::dragMoveEvent(QDragMoveEvent *e) {
    QTreeWidget::dragMoveEvent(e);
    const auto i = itemAt(e->position().toPoint());
    const auto k = i ? i->data(0, BankTree::Kind).toString() : QString();
    const bool isInside = e->mimeData()->hasFormat(fileMime);
    // 资料里的文件能放到文件夹和章节上，外面来的和整个文件夹只能放到文件夹上
    e->setAccepted(k == "folder" || (isInside && k == "topic"));
    if (e->isAccepted()) e->setDropAction(isInside || e->source() == this ? Qt::MoveAction : Qt::CopyAction);
}
void FileTree::dropEvent(QDropEvent *e) {
    const auto i = itemAt(e->position().toPoint());
    if (!i) return;
    const auto kind = i->data(0, BankTree::Kind).toString(), to = i->data(0, Place).toString(), from = path();
    const auto topic = i->data(0, BankTree::Id).toLongLong();
    const bool isFolder = e->source() == this;
    const auto ids = Parts::unpacked(e->mimeData()->data(fileMime));
    const auto outside = localFiles(e->mimeData());
    // 改完会重新列一遍，等这次拖放收尾再做；动作写成复制，免得 Qt 自己去删原来那一行
    e->setDropAction(Qt::CopyAction);
    e->accept();
    QMetaObject::invokeMethod(this, [=, this] {
        if (isFolder) { if (kind == "folder" && from != to) emit folderDropped(from, to); }
        else if (!ids.isEmpty()) emit filesDropped(ids, kind, to, topic);
        else if (!outside.isEmpty() && kind == "folder") emit outsideDropped(outside, to);
    }, Qt::QueuedConnection);
}
void FileTree::drawBranches(QPainter *p, const QRect &rect, const QModelIndex &index) const { if (model()->hasChildren(index)) drawFold(p, rect, isExpanded(index)); }

// ---- 列表 ----

class FileModel : public QAbstractListModel {
public:
    QList<QJsonObject> rows;
    QHash<qint64, QString> topics;
    /// 正看着哪个文件夹，放在下级里的写出在哪
    QString folder;
    QString root;
    std::function<void(qint64, const QString &)> renamed;
    using QAbstractListModel::QAbstractListModel;
    void set(QList<QJsonObject> next) { beginResetModel(); rows = std::move(next); endResetModel(); }
    int rowCount(const QModelIndex &i) const override { return i.isValid() ? 0 : int(rows.size()); }
    QVariant data(const QModelIndex &i, int role) const override {
        if (!i.isValid()) return {};
        const auto &f = rows[i.row()];
        if (role == Qt::DisplayRole || role == Qt::ToolTipRole) return f["name"].toString();
        // 改名时不碰后缀
        if (role == Qt::EditRole) return QFileInfo(f["name"].toString()).completeBaseName();
        return {};
    }
    bool setData(const QModelIndex &i, const QVariant &v, int) override {
        const auto &f = rows[i.row()];
        const auto suffix = QFileInfo(f["name"].toString()).suffix(), name = v.toString().trimmed() + (suffix.isEmpty() ? "" : "." + suffix);
        if (v.toString().trimmed().isEmpty() || name == f["name"].toString()) return false;
        renamed(f["id"].toInteger(), name);
        return true;
    }
    Qt::ItemFlags flags(const QModelIndex &i) const override { return i.isValid() ? Qt::ItemIsEnabled | Qt::ItemIsSelectable | Qt::ItemIsEditable | Qt::ItemIsDragEnabled : Qt::NoItemFlags; }
    QStringList mimeTypes() const override { return {fileMime, "text/uri-list"}; }
    Qt::DropActions supportedDragActions() const override { return Qt::CopyAction | Qt::MoveAction; }
    /// 拖到访达、邮件里是复制一份出去
    QMimeData *mimeData(const QModelIndexList &list) const override {
        auto m = new QMimeData;
        Files::Ids ids;
        QList<QUrl> urls;
        for (const auto &i : list) { ids << rows[i.row()]["id"].toInteger(); urls << QUrl::fromLocalFile(root + "/" + rows[i.row()]["path"].toString()); }
        m->setData(fileMime, Parts::packed(ids));
        m->setUrls(urls);
        return m;
    }
};

namespace {
class FileDelegate : public QStyledItemDelegate {
public:
    using QStyledItemDelegate::QStyledItemDelegate;
    QSize sizeHint(const QStyleOptionViewItem &, const QModelIndex &) const override { return {10, 38}; }
    static QRect nameBox(QRect r) { return {r.x() + 74, r.y(), std::max(60, r.width() - 74 - side(r.width()) - 8), r.height()}; }
    static int side(int width) { return std::min(350, width / 2); }
    void paint(QPainter *p, const QStyleOptionViewItem &option, const QModelIndex &i) const override {
        const auto m = static_cast<const FileModel *>(i.model());
        const auto &f = m->rows[i.row()];
        const auto r = option.rect;
        const bool isOn = option.state & QStyle::State_Selected;
        p->save();
        p->setRenderHint(QPainter::Antialiasing);
        p->fillRect(r, Theme::color(isOn ? "accentSoft" : option.state & QStyle::State_MouseOver ? "hover" : "surface"));
        p->fillRect(QRect(r.x(), r.bottom(), r.width(), 1), Theme::color("line"));
        const auto [word, color] = badge(f["kind"].toString(), f["name"].toString());
        auto font = option.font;
        font.setPixelSize(11);
        p->setFont(font);
        const QRectF tag(r.x() + 12, r.center().y() - 9, 50, 19);
        const bool isOurs = f["kind"] == "lesson";
        auto soft = color;
        soft.setAlphaF(Theme::isDark() ? 0.35 : 0.13);
        p->setPen(Qt::NoPen);
        p->setBrush(isOurs ? color : soft);
        p->drawRoundedRect(tag, 4, 4);
        p->setPen(isOurs || Theme::isDark() ? QColor(Qt::white) : color);
        p->drawText(tag, Qt::AlignCenter, word);
        font.setPixelSize(13);
        p->setFont(font);
        const auto box = nameBox(r);
        p->setPen(Theme::color("ink"));
        const auto name = QFileInfo(f["name"].toString()).completeBaseName(), shown = p->fontMetrics().elidedText(name, Qt::ElideMiddle, box.width());
        p->drawText(box, Qt::AlignVCenter | Qt::AlignLeft, shown);
        const int used = p->fontMetrics().horizontalAdvance(shown) + 10;
        font.setPixelSize(12);
        p->setFont(font);
        p->setPen(Theme::color("inkSoft"));
        if (const auto at = f["folder"].toString(); at != m->folder && box.width() - used > 50) {
            const auto rest = m->folder.isEmpty() || !at.startsWith(m->folder + "/") ? at : at.mid(m->folder.size() + 1);
            p->drawText(box.adjusted(used, 0, 0, 0), Qt::AlignVCenter | Qt::AlignLeft, p->fontMetrics().elidedText(folderName(rest), Qt::ElideLeft, box.width() - used));
        }
        const int width = side(r.width()), x = r.right() - width;
        QStringList topics;
        for (const QJsonValue t : f["topics"].toArray()) topics << m->topics.value(t.toInteger()).section(" › ", -1);
        const QRect topic(x, r.y(), width - 170, r.height()), number(r.right() - 160, r.y(), 60, r.height()), date(r.right() - 96, r.y(), 84, r.height());
        if (topics.isEmpty()) p->setPen(QColor(Theme::isDark() ? "#E0A458" : "#A85B00"));
        if (topic.width() > 30) p->drawText(topic, Qt::AlignVCenter | Qt::AlignLeft, p->fontMetrics().elidedText(topics.isEmpty() ? "没标章节" : topics.join("、"), Qt::ElideRight, topic.width()));
        p->setPen(Theme::color("inkSoft"));
        if (const int n = f["questions"].toInt()) p->drawText(number, Qt::AlignVCenter | Qt::AlignLeft, QString("收过 %1 题").arg(n));
        p->drawText(date, Qt::AlignVCenter | Qt::AlignRight, day(f["modified"].toInteger()));
        p->restore();
    }
    void updateEditorGeometry(QWidget *e, const QStyleOptionViewItem &option, const QModelIndex &) const override { e->setGeometry(nameBox(option.rect).adjusted(-4, 6, 0, -6)); }
};
/// 列表是空的时候写一句话
class FileView : public QListView {
public:
    QString note;
protected:
    void paintEvent(QPaintEvent *e) override {
        QListView::paintEvent(e);
        if (model()->rowCount()) return;
        QPainter p(viewport());
        p.setPen(Theme::color("inkSoft"));
        p.drawText(viewport()->rect().adjusted(40, 0, -40, 0), Qt::AlignCenter | Qt::TextWordWrap, note);
    }
};
}

// ---- 页面 ----

FilesPage::FilesPage(QWidget *parent) : QWidget(parent) {
    setAcceptDrops(true);
    auto line = Parts::row(this, 0);
    auto left = Parts::panel("bankLeft");
    left->setFixedWidth(248);
    auto leftColumn = Parts::column(left);
    leftColumn->setContentsMargins(0, 0, 1, 0);
    auto switcher = new QWidget;
    Parts::column(switcher, 10);
    leftColumn->addWidget(switcher);
    tree = new FileTree;
    leftColumn->addWidget(tree, 1);
    auto foot = Parts::row(nullptr, 4);
    foot->setContentsMargins(10, 4, 10, 8);
    auto fresh = Parts::link("＋ 新建文件夹");
    connect(fresh, &QToolButton::clicked, this, [this] { newFolder(tree->kind() == "folder" ? tree->path() : QString()); });
    foot->addWidget(fresh);
    foot->addStretch();
    leftColumn->addLayout(foot);
    switcher->layout()->addWidget(Parts::segments({"按文件夹", "按章节"}, 0, [this, fresh](int i) { fresh->setVisible(!i); if (files) { tried([&] { tree->show(*files, *bank, FileTree::Mode(i), subject); }); list_(); } }));
    line->addWidget(left);

    auto middle = new QWidget;
    auto center = Parts::column(middle);
    auto tools = Parts::panel("bankBar");
    auto bar = Parts::row(tools, 8);
    bar->setContentsMargins(12, 5, 12, 5);
    heading = Parts::label("", "sheetTitle");
    count = Parts::label("", "caption");
    for (auto l : {heading, count}) { l->setWordWrap(false); l->setTextFormat(Qt::PlainText); bar->addWidget(l); }
    bar->addStretch();
    find = new QLineEdit;
    find->setObjectName("bankFind");
    find->setPlaceholderText("搜文件名和里面的字");
    find->setClearButtonEnabled(true);
    find->setFixedWidth(210);
    later.setSingleShot(true);
    later.setInterval(180);
    connect(find, &QLineEdit::textChanged, this, [this] { later.start(); });
    connect(&later, &QTimer::timeout, this, &FilesPage::list_);
    bar->addWidget(find);
    order = new QComboBox;
    for (auto [text, key] : {std::pair{"按名字", "name"}, {"最近改的在前", "modified"}, {"大的在前", "size"}, {"按种类", "kind"}}) order->addItem(text, key);
    connect(order, &QComboBox::activated, this, &FilesPage::list_);
    bar->addWidget(order);
    auto more = Parts::button("加文件");
    connect(more, &QToolButton::clicked, this, [this, more] {
        auto m = new QMenu(this);
        m->setAttribute(Qt::WA_DeleteOnClose);
        const auto into = tree->kind() == "folder" ? tree->path() : QString();
        m->addAction("选文件…", this, [this, into] { if (const auto f = QFileDialog::getOpenFileNames(this, "加到资料里"); !f.isEmpty()) add(f, into); });
        m->addAction("选文件夹…", this, [this, into] { if (const auto f = QFileDialog::getExistingDirectory(this, "加到资料里"); !f.isEmpty()) add({f}, into); });
        m->popup(more->mapToGlobal(QPoint(0, more->height() + 2)));
    });
    bar->addWidget(more);
    lesson = Parts::button("新建学案", true);
    connect(lesson, &QToolButton::clicked, this, &FilesPage::newLesson);
    bar->addWidget(lesson);
    center->addWidget(tools);
    doubt = Parts::panel("fileDoubt");
    doubtLine = Parts::column(doubt, 10, 6);
    doubt->hide();
    center->addWidget(doubt);
    auto list = new FileView;
    view = list;
    view->setObjectName("fileList");
    view->setFrameShape(QFrame::NoFrame);
    model = new FileModel(view);
    model->renamed = [this](qint64 id, const QString &name) { QMetaObject::invokeMethod(this, [=, this] { rename({}, name, false, id); }, Qt::QueuedConnection); };
    view->setModel(model);
    view->setItemDelegate(new FileDelegate(view));
    view->setUniformItemSizes(true);
    view->setSelectionMode(QAbstractItemView::ExtendedSelection);
    view->setEditTriggers(QAbstractItemView::EditKeyPressed);
    view->setDragEnabled(true);
    view->setDragDropMode(QAbstractItemView::DragOnly);
    view->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    view->setContextMenuPolicy(Qt::CustomContextMenu);
    view->setMouseTracking(true);
    connect(view->selectionModel(), &QItemSelectionModel::selectionChanged, this, [this] { looking.start(); });
    connect(view, &QAbstractItemView::doubleClicked, this, [this] { act("open"); });
    connect(view, &QWidget::customContextMenuRequested, this, [this](QPoint at) { fileMenu(view->viewport()->mapToGlobal(at)); });
    for (auto key : {Qt::Key_Delete, Qt::Key_Backspace}) { auto s = new QShortcut(key, view); s->setContext(Qt::WidgetShortcut); connect(s, &QShortcut::activated, this, [this] { act("trash"); }); }
    center->addWidget(view, 1);
    line->addWidget(middle, 1);

    auto right = Parts::panel("bankSide");
    right->setFixedWidth(290);
    auto inner = new QWidget;
    body = Parts::column(inner, 16, 7);
    Parts::column(right)->addWidget(Parts::scroller(inner));
    line->addWidget(right);

    looking.setSingleShot(true);
    looking.setInterval(60);
    connect(&looking, &QTimer::timeout, this, &FilesPage::side);
    reading.setInterval(120);
    connect(&reading, &QTimer::timeout, this, [this] { if (!readNext()) reading.stop(); });
    again.setSingleShot(true);
    again.setInterval(3000);
    connect(&again, &QTimer::timeout, this, [this] { sync(); });

    connect(tree, &FileTree::picked, this, &FilesPage::list_);
    connect(tree, &FileTree::renamed, this, [this](const QString &path, const QString &name) { QMetaObject::invokeMethod(this, [=, this] { rename(path, name, true); }, Qt::QueuedConnection); });
    connect(tree, &FileTree::filesDropped, this, [this](const Files::Ids &ids, const QString &kind, const QString &path, qint64 topic) {
        tried([&] {
            if (kind == "topic") { files->setTopic(ids, topic, true); emit said(QString("%1 个文件归好了").arg(ids.size()), false); return; }
            // 一个个挪，中间有一个重名挪不动时，前面挪好的也要通知到
            for (auto id : ids) { const auto from = files->file(id)["path"].toString(); files->move({id}, path); emit moved(files->place(from), files->place(files->file(id)["path"].toString())); }
            emit said(QString("%1 个文件挪到“%2”了").arg(ids.size()).arg(folderName(path)), false);
        });
        refresh();
    });
    connect(tree, &FileTree::folderDropped, this, [this](const QString &from, const QString &into) {
        tried([&] { const auto to = files->moveFolder(from, into); emit moved(files->place(from), files->place(to)); refresh(); tree->go("folder", to); });
        refresh();
    });
    connect(tree, &FileTree::outsideDropped, this, &FilesPage::add);
    connect(tree, &FileTree::menuAsked, this, &FilesPage::folderMenu);
}
FilesPage::~FilesPage() = default;

bool FilesPage::tried(const std::function<void()> &work) { try { work(); return true; } catch (const BankError &e) { emit said(e.text, true); return false; } }

void FilesPage::setBank(Bank *next, const QString &of) {
    subject = of;
    if (next == bank) return;
    reading.stop();
    again.stop();
    watch.reset();
    files.reset();
    seen.clear();
    unsure = {};
    bank = next;
    if (bank) tried([&] { files = std::make_unique<Files>(*bank); });
}
void FilesPage::enter() {
    if (!files) return;
    if (!watch) {
        watch = std::make_unique<FileWatch>(files->root());
        connect(watch.get(), &FileWatch::changed, this, [this] { sync(); });
        refresh();
    }
    sync(false);
}
void FilesPage::sync(bool wantsNews) {
    // 对的时候界面还要能画，可能又来一次通知，留到后面
    if (!files || isSyncing) { if (files) again.start(); return; }
    isSyncing = true;
    QElapsedTimer clock;
    clock.start();
    qint64 last = 400;
    tried([&] {
        const auto now = files->scan([&](qint64 done, qint64 all) {
            if (clock.elapsed() > last) { last = clock.elapsed() + 100; emit said(QString("正在核对资料，%1 / %2").arg(done).arg(all), false); QApplication::processEvents(QEventLoop::ExcludeUserInputEvents); }
            return true;
        });
        unsure = now["unsure"].toArray();
        if (!now["busy"].toArray().isEmpty()) again.start();
        if (last > 400 && now["isSame"].toBool()) emit said("资料核对好了", false);
        if (now["isSame"].toBool()) return banner();
        for (const QJsonValue m : now["moved"].toArray()) emit moved(files->place(m["from"].toString()), files->place(m["to"].toString()));
        if (wantsNews) {
            QStringList news;
            for (auto [key, text] : {std::pair{"added", "多了 %1 个"}, {"removed", "少了 %1 个"}, {"moved", "挪了 %1 个"}}) if (const auto n = now[key].toArray().size()) news << QString(text).arg(n);
            if (!news.isEmpty()) emit said("资料文件夹里" + news.join("，"), false);
        }
        refresh();
    });
    isSyncing = false;
    reading.start();
}
void FilesPage::refresh() {
    if (!files) return;
    tried([&] { tree->show(*files, *bank, tree->mode(), subject); });
    list_();
    banner();
}
void FilesPage::search(const QString &text) { find->setText(text); later.stop(); list_(); }
QJsonArray FilesPage::shown() const { QJsonArray out; for (const auto &r : model->rows) out << r; return out; }
void FilesPage::list_() {
    if (!files) return;
    later.stop();
    const auto kept = selection();
    tried([&] {
        auto f = tree->filter();
        f["sort"] = order->currentData().toString();
        const auto words = find->text().trimmed();
        if (!words.isEmpty()) f["query"] = words;
        QList<QJsonObject> rows;
        for (const QJsonValue v : files->list(f)) rows << v.toObject();
        model->topics = topicPaths(*bank, {});
        model->folder = tree->path();
        model->root = files->root();
        model->set(std::move(rows));
        heading->setText(tree->title());
        count->setText(QString("%1 个文件").arg(model->rows.size()) + (words.isEmpty() ? "" : "，按字搜过"));
        static_cast<FileView *>(view)->note = !words.isEmpty() ? "没有搜到。刚加进来的文件，里面的字过一会儿才能搜到。" : tree->kind() == "folder" ? "这个文件夹是空的。\n\n把文件从访达、资源管理器拖进来，或者点上面的“加文件”。" : "这里还没有文件。\n\n在“按文件夹”里选中文件，右边可以标章节。";
    });
    select(kept);
    side();
}
Files::Ids FilesPage::selection() const {
    Files::Ids out;
    auto rows = view->selectionModel()->selectedRows();
    std::sort(rows.begin(), rows.end());
    for (const auto &i : rows) out << model->rows[i.row()]["id"].toInteger();
    return out;
}
void FilesPage::select(const Files::Ids &ids) {
    QItemSelection on;
    QModelIndex first;
    const QSet<qint64> want(ids.begin(), ids.end());
    for (int i = 0; i < model->rows.size(); ++i) if (want.contains(model->rows[i]["id"].toInteger())) { const auto at = model->index(i); on.select(at, at); if (!first.isValid()) first = at; }
    view->selectionModel()->select(on, QItemSelectionModel::ClearAndSelect);
    if (first.isValid()) { view->selectionModel()->setCurrentIndex(first, QItemSelectionModel::NoUpdate); view->scrollTo(first); }
}
bool FilesPage::go(qint64 file) {
    if (!files) return false;
    return tried([&] {
        const auto f = files->file(file);
        if (f["isMissing"].toBool()) fail("原文件“" + f["name"].toString() + "”已经不在了，题还在");
        find->clear();
        if (tree->mode() == FileTree::ByTopic) for (auto b : findChildren<QToolButton *>()) if (b->text() == "按文件夹") b->click();
        tree->go("folder", f["folder"].toString());
        list_();
        select({file});
        side();
    });
}

// ---- 右边 ----

void FilesPage::side() {
    looking.stop();
    Parts::empty(body);
    picture = nullptr;
    wanted = 0;
    const auto ids = selection();
    if (!files || ids.isEmpty()) {
        body->addWidget(Parts::label(files ? "这些文件都在题库文件夹的“资料”里，在访达、资源管理器里新建、改名、删除也算数，这里会跟着变。" : "", "tip"));
        auto where = Parts::button("打开“资料”文件夹", false, true);
        connect(where, &QToolButton::clicked, this, [this] { if (files) SystemFile::open(files->place(tree->path())); });
        where->setVisible(files != nullptr);
        body->addWidget(where);
        body->addStretch();
        return;
    }
    tried([&] {
        QList<QJsonObject> chosen;
        for (auto id : ids) chosen << files->file(id);
        const auto &f = chosen[0];
        const bool isOne = ids.size() == 1;
        if (isOne) {
            picture = new QLabel;
            picture->setObjectName("filePicture");
            picture->setFixedWidth(258);
            picture->setMinimumHeight(90);
            picture->setAlignment(Qt::AlignCenter);
            body->addWidget(picture);
            preview(f);
        }
        auto name = Parts::label(isOne ? f["name"].toString() : QString("选了 %1 个文件").arg(ids.size()), "sheetTitle");
        name->setTextFormat(Qt::PlainText);
        body->addWidget(name);
        qint64 bytes = 0;
        for (const auto &c : chosen) bytes += c["size"].toInteger();
        for (const auto &line : isOne ? QStringList{folderName(f["folder"].toString()), amountOf(bytes) + "　" + day(f["modified"].toInteger()) + "改过"} : QStringList{"一共 " + amountOf(bytes)}) {
            auto l = Parts::label(line, "caption");
            l->setTextFormat(Qt::PlainText);
            body->addWidget(l);
        }

        auto act = [&](const QString &text, const char *what, bool isMain = false) {
            auto b = Parts::button(text, isMain, true);
            connect(b, &QToolButton::clicked, this, [this, w = QString(what)] { this->act(w); });
            body->addWidget(b);
        };
        auto head = [&](const QString &text) { body->addSpacing(10); body->addWidget(Parts::label(text, "formTitle")); };
        if (isOne) {
            act(isOurs(f) ? "编辑" : "打开", "open", true);
            if (isOurs(f)) {
                act("把里面的题收进题库", "collect");
                if (f["kind"] == "word") body->addWidget(Parts::label("编辑后另存成学案，原来的 Word 不动。", "tip"));
            }
            if (f["kind"] == "pdf" || f["kind"] == "picture" || isOurs(f)) act("识别里面的题", "read");
        }

        // 都挂着的章节才列出来，成批时加一个是全加上
        auto common = [&](const char *key) { QHash<QString, int> n; for (const auto &c : chosen) for (const QJsonValue v : c[key].toArray()) ++n[v.toVariant().toString()]; QStringList out; for (auto it = n.begin(); it != n.end(); ++it) if (it.value() == chosen.size()) out << it.key(); out.sort(); return out; };
        auto changing = [this, ids](const std::function<void()> &work) { QMetaObject::invokeMethod(this, [=, this] { tried(work); refresh(); }, Qt::QueuedConnection); };
        const auto paths = topicPaths(*bank, subject);
        head("章节");
        QSet<qint64> has;
        for (const auto &t : common("topics")) {
            const auto id = t.toLongLong();
            has << id;
            auto r = new Parts::LinkRow(model->topics.value(id).section(" › ", -1), "", false);
            r->setToolTip(model->topics.value(id));
            r->canCut([=, this] { changing([=, this] { files->setTopic(ids, id, false); }); });
            body->addWidget(r);
        }
        if (isOne && has.isEmpty()) for (auto id : files->guess(ids[0])) {
            auto b = Parts::link("是“" + model->topics.value(id).section(" › ", -1) + "”吗？点一下标上");
            b->setToolTip(model->topics.value(id));
            connect(b, &QToolButton::clicked, this, [=, this] { changing([=, this] { files->setTopic(ids, id, true); }); });
            body->addWidget(b);
        }
        auto field = [&](const QString &hint, const QStringList &known, std::function<void(const QString &)> done) {
            auto e = new QLineEdit;
            e->setPlaceholderText(hint);
            auto c = new QCompleter(known, e);
            c->setFilterMode(Qt::MatchContains);
            e->setCompleter(c);
            connect(e, &QLineEdit::returnPressed, this, [e, done] { if (const auto t = e->text().trimmed(); !t.isEmpty()) done(t); }, Qt::QueuedConnection);
            body->addWidget(e);
        };
        auto names = paths.values();
        names.sort();
        field(has.isEmpty() ? "标上章节" : "再标一个", names, [=, this](const QString &t) {
            const auto id = paths.key(t);
            if (!id) return emit said("没有叫“" + t + "”的章节，从提示里选一个", true);
            changing([=, this] { files->setTopic(ids, id, true); });
        });
        head("标签");
        for (const auto &t : common("tags")) { auto r = new Parts::LinkRow(t, "", false); r->canCut([=, this] { changing([=, this] { files->setTag(ids, t, false); }); }); body->addWidget(r); }
        field("加标签，如 公开课", {}, [=, this](const QString &t) { changing([=, this] { files->setTag(ids, t, true); }); });
        if (isOne) if (const auto from = files->questionsFrom(ids[0]); !from.isEmpty()) {
            head("收进题库的题");
            auto r = new Parts::LinkRow(QString("%1 道题是从这里来的").arg(from.size()), "去看看", false);
            r->go = [this, from] { emit questionsAsked(from); };
            body->addWidget(r);
        }
        body->addSpacing(12);
        if (isOne && isOurs(f)) act("用别的软件打开", "outside");
#ifdef Q_OS_MACOS
        if (isOne) act("在访达里显示", "reveal");
#else
        if (isOne) act("在资源管理器里显示", "reveal");
#endif
        act("移到废纸篓", "trash");
        body->addStretch();
    });
}
void FilesPage::preview(const QJsonObject &f) {
    const auto id = wanted = f["id"].toInteger();
    const auto key = QString("%1.%2").arg(id).arg(f["modified"].toInteger());
    const auto file = files->place(f["path"].toString());
    auto place = [this, id](const QImage &image) {
        if (wanted != id || !picture) return;
        if (image.isNull()) { picture->setText("这种文件看不到样子"); return; }
        auto shown = image.scaled(QSize(256, 340) * picture->devicePixelRatioF(), Qt::KeepAspectRatio, Qt::SmoothTransformation);
        shown.setDevicePixelRatio(picture->devicePixelRatioF());
        picture->setPixmap(QPixmap::fromImage(shown));
        picture->setFixedHeight(int(shown.height() / shown.devicePixelRatio()) + 2);
    };
    if (auto known = seen[key]) return place(*known);
    picture->setText("…");
    if (!isOurs(f)) return SystemFile::thumbnail(file, 680, this, [this, key, place](const QImage &image) { seen.insert(key, new QImage(image)); place(image); });
    // 自己认识的直接排第一页，先让名字和按钮出来
    QTimer::singleShot(0, this, [=, this] {
        if (wanted != id) return;
        QFile in(file);
        QString error;
        QImage image;
        if (in.open(QFile::ReadOnly)) if (const auto core = Core::open(in.readAll(), &error)) {
            const auto s = core->state();
            const double k = 600 / s.pageWidth;
            image = QImage(600, std::max(1, int(s.pageHeight * k)), QImage::Format_RGB32);
            image.fill(Qt::white);
            QPainter p(&image);
            p.setRenderHint(QPainter::Antialiasing);
            p.scale(k, k);
            play(core->page(0, EDU_OUTPUT), p);
        }
        seen.insert(key, new QImage(image));
        place(image);
    });
}
/// 又改名又改内容，认不准的，问一句
void FilesPage::banner() {
    Parts::empty(doubtLine);
    // 已经不在候选里的不再问
    QJsonArray left;
    for (const QJsonValue v : unsure) if (!v["maybe"].toArray().isEmpty()) left << v;
    unsure = left;
    doubt->setVisible(!unsure.isEmpty());
    if (unsure.isEmpty()) return;
    const auto first = unsure[0].toObject();
    const auto id = first["id"].toInteger();
    const auto old = first["path"].toString();
    auto text = Parts::label(QString("“%1”找不到了。是不是改成了下面的哪一个？认出来以后，标好的章节和收过的题会跟过去。").arg(old.section('/', -1)) + (unsure.size() > 1 ? QString("（还有 %1 个要认）").arg(unsure.size() - 1) : ""));
    text->setTextFormat(Qt::PlainText);
    doubtLine->addWidget(text);
    auto line = Parts::row(nullptr, 8);
    auto answer = [this, id](const QString &path) {
        QMetaObject::invokeMethod(this, [=, this] {
            tried([&] { files->settle(id, path); });
            for (qsizetype i = unsure.size(); i-- > 0;) if (unsure.at(i)["id"].toInteger() == id) unsure.removeAt(i);
            // 认走的那个不再当别人的候选
            for (qsizetype i = 0; i < unsure.size(); ++i) { auto o = unsure[i].toObject(); QJsonArray maybe; for (const QJsonValue m : o["maybe"].toArray()) if (m != path) maybe << m; o["maybe"] = maybe; unsure[i] = o; }
            refresh();
        }, Qt::QueuedConnection);
    };
    int n = 0;
    for (const QJsonValue m : first["maybe"].toArray()) {
        if (n++ == 3) break;
        auto b = Parts::button(m.toString().section('/', -1));
        b->setToolTip(folderName(m.toString()));
        connect(b, &QToolButton::clicked, this, [=] { answer(m.toString()); });
        line->addWidget(b);
    }
    auto none = Parts::link("都不是，确实删了");
    connect(none, &QToolButton::clicked, this, [=] { answer({}); });
    line->addWidget(none);
    line->addStretch();
    doubtLine->addLayout(line);
}

// ---- 动作 ----

void FilesPage::act(const QString &what) {
    const auto ids = selection();
    if (!files || ids.isEmpty()) return;
    tried([&] {
        const auto f = files->file(ids[0]);
        const auto place = files->place(f["path"].toString());
        if (what == "open" && isOurs(f)) return emit openAsked(place);
        if (what == "open" || what == "outside") { if (!SystemFile::open(place)) fail("没有能打开它的软件"); }
        if (what == "reveal" && !SystemFile::reveal(place)) fail("显示不了：" + f["path"].toString());
        if (what == "read") emit readAsked(ids[0]);
        if (what == "collect") emit collectAsked(ids[0], place);
        if (what == "questions") emit questionsAsked(files->questionsFrom(ids[0]));
        if (what == "rename") view->edit(view->currentIndex());
        if (what == "trash") { files->trash(ids); emit said(ids.size() == 1 ? "“" + f["name"].toString() + "”移到废纸篓了，收进题库的题还在" : QString("%1 个文件移到废纸篓了，收进题库的题还在").arg(ids.size()), false); }
    });
    if (what == "trash") refresh();
}
void FilesPage::rename(const QString &path, const QString &name, bool isFolder, qint64 id) {
    tried([&] {
        const auto from = isFolder ? path : files->file(id)["path"].toString();
        const auto to = isFolder ? files->renameFolder(from, name.trimmed()) : files->rename(id, name);
        emit moved(files->place(from), files->place(to));
        if (isFolder) { refresh(); tree->go("folder", to); }
    });
    refresh();
}
void FilesPage::newFolder(const QString &parent) {
    if (!files) return;
    tried([&] {
        // 名字先占着，马上可以改
        for (int k = 1;; ++k) {
            const auto name = k == 1 ? QString("新的文件夹") : QString("新的文件夹 %1").arg(k);
            if (QFileInfo::exists(files->place(parent.isEmpty() ? name : parent + "/" + name))) continue;
            const auto made = files->makeFolder(parent, name);
            refresh();
            tree->go("folder", made);
            tree->rename();
            return;
        }
    });
}
void FilesPage::newLesson() {
    if (!files) return;
    tried([&] {
        const auto folder = tree->kind() == "folder" ? tree->path() : QString();
        QString path;
        for (int k = 1;; ++k) { path = files->place((folder.isEmpty() ? "" : folder + "/") + (k == 1 ? QString("新的学案.edudoc") : QString("新的学案 (%1).edudoc").arg(k))); if (!QFileInfo::exists(path)) break; }
        QString error = "新建不了学案";
        const auto bytes = Core::blank()->save(EDU_NATIVE, &error);
        QSaveFile out(path);
        if (bytes.isEmpty() || !out.open(QFile::WriteOnly) || out.write(bytes) != bytes.size() || !out.commit()) fail(bytes.isEmpty() ? error : out.errorString());
        const auto now = files->scan();
        refresh();
        for (const QJsonValue id : now["added"].toArray()) if (files->place(files->file(id.toInteger())["path"].toString()) == path) {
            // 正看着哪一章，就先标到哪一章
            if (tree->kind() == "topic") files->setTopic({id.toInteger()}, tree->topic(), true);
            select({id.toInteger()});
        }
        emit lessonCreated(path);
    });
    refresh();
}
void FilesPage::add(const QStringList &sources, const QString &into) {
    if (!files || sources.isEmpty() || isSyncing) return;
    // 复制的工夫里不核对磁盘，复制完再对
    isSyncing = true;
    tried([&] {
        AddFilesSheet sheet(*files, sources, into, this);
        if (sheetHook) sheetHook(sheet); else sheet.exec();
        const auto done = sheet.result();
        if (done.isEmpty()) return;
        Files::Ids ids;
        for (const QJsonValue v : done["added"].toArray()) ids << v.toInteger();
        refresh();
        if (tree->mode() == FileTree::ByFolder) tree->go("folder", sheet.folder());
        list_();
        select(ids);
        side();
        const auto skipped = done["skipped"].toArray().size();
        emit said(QString("加进来 %1 个文件").arg(ids.size()) + (skipped ? QString("，跳过 %1 个").arg(skipped) : "") + (done["isStopped"].toBool() ? "，后面的没有复制" : ""), false);
        reading.start();
    });
    isSyncing = false;
    again.start();
}
void FilesPage::folderMenu(QTreeWidgetItem *item, QPoint at) {
    if (!files || !item || item->data(0, BankTree::Kind) != "folder") return;
    const auto path = item->data(0, FileTree::Place).toString();
    auto m = new QMenu(this);
    m->setAttribute(Qt::WA_DeleteOnClose);
    m->addAction("新建下级文件夹", this, [this, path] { newFolder(path); });
    m->addAction("打开这个文件夹", this, [this, path] { SystemFile::open(files->place(path)); });
    if (!path.isEmpty()) {
        m->addAction("改名", this, [this, path] { if (tree->go("folder", path)) tree->rename(); });
        m->addSeparator();
        // 里面有多少先写在菜单上，不再弹窗问；从废纸篓能放回来
        const int n = item->data(0, BankTree::Count).toInt();
        m->addAction("移到废纸篓" + (n ? QString("（连同里面 %1 个文件）").arg(n) : QString()), this, [this, path] { if (tried([&] { files->trashFolder(path); })) emit said("移到废纸篓了", false); refresh(); });
    }
    m->popup(at);
}
void FilesPage::fileMenu(QPoint at) {
    const auto ids = selection();
    if (ids.isEmpty()) return;
    auto m = new QMenu(this);
    m->setAttribute(Qt::WA_DeleteOnClose);
    auto add = [&](const QString &text, const char *what) { m->addAction(text, this, [this, w = QString(what)] { act(w); }); };
    tried([&] {
        const auto f = files->file(ids[0]);
        if (ids.size() == 1) {
            add(isOurs(f) ? "编辑" : "打开", "open");
            if (isOurs(f)) { add("用别的软件打开", "outside"); add("把里面的题收进题库", "collect"); }
            if (f["kind"] == "pdf" || f["kind"] == "picture" || isOurs(f)) add("识别里面的题", "read");
            m->addSeparator();
            add("改名", "rename");
            add("显示在文件夹里", "reveal");
        }
        add("移到废纸篓", "trash");
    });
    m->popup(at);
}
void FilesPage::dragEnterEvent(QDragEnterEvent *e) { if (files && e->mimeData()->hasUrls() && !e->mimeData()->hasFormat(fileMime)) e->acceptProposedAction(); }
void FilesPage::dropEvent(QDropEvent *e) {
    const auto from = localFiles(e->mimeData());
    const auto into = tree->kind() == "folder" ? tree->path() : QString();
    e->setDropAction(Qt::CopyAction);
    e->accept();
    QMetaObject::invokeMethod(this, [=, this] { add(from, into); }, Qt::QueuedConnection);
}

// ---- 取里面的字，给搜索用 ----

bool FilesPage::readNext() {
    if (!files || readingFile) return files != nullptr;
    const auto ids = files->needText(1);
    if (ids.isEmpty()) return false;
    const auto id = ids[0];
    tried([&] {
        const auto f = files->file(id);
        const auto path = files->place(f["path"].toString());
        // 读的工夫里文件又变了就算了，下次对磁盘后重来
        auto keep = [this, id](const QString &text) { try { if (files) files->setText(id, text); } catch (const BankError &) { reading.stop(); again.start(); } };
        if (isOurs(f)) {
            QFile in(path);
            QString error;
            QString text;
            if (in.open(QFile::ReadOnly)) if (const auto core = Core::open(in.readAll(), &error)) text = QString::fromUtf8(core->query("plain"));
            return keep(text);
        }
        const auto kind = f["kind"].toString();
        if (kind == "picture" || kind == "media" || kind == "sketch") return keep({});
        readingFile = id;
        const auto from = files.get();
        QThreadPool::globalInstance()->start([this, path, keep, from, me = QPointer<FilesPage>(this)] {
            const auto text = SystemFile::text(path);
            // 窗口可能已经关了，回到主线程再看
            QMetaObject::invokeMethod(qApp, [this, me, keep, text, from] { if (!me) return; readingFile = 0; if (files.get() == from) keep(text); }, Qt::QueuedConnection);
        });
    });
    return true;
}

// ---- 加文件 ----

AddFilesSheet::AddFilesSheet(Files &f, const QStringList &from, const QString &to, QWidget *parent) : QDialog(parent), files(f), sources(from), into(to) {
    setWindowTitle("加文件到资料");
    setObjectName("sheet");
    resize(520, 560);
    auto all = Parts::column(this);
    auto head = Parts::panel("sheetHead");
    auto top = Parts::column(head, 16, 4);
    auto title = Parts::label(sources.size() == 1 ? QFileInfo(sources[0]).fileName() : QString("选了 %1 项").arg(sources.size()), "sheetTitle");
    title->setTextFormat(Qt::PlainText);
    top->addWidget(title);
    amount = Parts::label("", "caption");
    top->addWidget(amount);
    all->addWidget(head);
    auto inner = new QWidget;
    auto column = Parts::column(inner, 16, 8);
    column->addWidget(Parts::label("复制到", "formTitle"));
    places = new QTreeWidget;
    places->setObjectName("bankTree");
    places->setItemDelegate(treeRows(places));
    places->setHeaderHidden(true);
    places->setIndentation(16);
    column->addWidget(places, 1);
    auto fresh = Parts::link("＋ 在这里新建文件夹");
    column->addWidget(fresh);
    note = Parts::label("", "tip");
    column->addWidget(note);
    bar = new QProgressBar;
    bar->setTextVisible(false);
    bar->setFixedHeight(6);
    bar->hide();
    column->addWidget(bar);
    all->addWidget(inner, 1);
    auto foot = Parts::panel("bankFoot");
    auto line = Parts::row(foot, 8);
    line->setContentsMargins(16, 8, 16, 8);
    line->addStretch();
    auto cancel = Parts::button("取消");
    connect(cancel, &QToolButton::clicked, this, &AddFilesSheet::reject);
    line->addWidget(cancel);
    start = Parts::button("复制", true);
    connect(start, &QToolButton::clicked, this, &AddFilesSheet::copy);
    line->addWidget(start);
    all->addWidget(foot);
    fill();
    connect(places, &QTreeWidget::currentItemChanged, this, [this](QTreeWidgetItem *i) { if (i) { into = i->data(0, FileTree::Place).toString(); measure(); } });
    connect(fresh, &QToolButton::clicked, this, [this] {
        try {
            for (int k = 1;; ++k) { const auto name = k == 1 ? QString("新的文件夹") : QString("新的文件夹 %1").arg(k), path = into.isEmpty() ? name : into + "/" + name; if (QFileInfo::exists(files.place(path))) continue; into = files.makeFolder(into, name); break; }
            fill();
            measure();
            places->editItem(places->currentItem());
        } catch (const BankError &e) { note->setText(e.text); }
    });
    connect(places, &QTreeWidget::itemChanged, this, [this](QTreeWidgetItem *i) {
        const auto path = i->data(0, FileTree::Place).toString(), name = i->text(0).trimmed();
        QMetaObject::invokeMethod(this, [=, this] { QString why; try { into = files.renameFolder(path, name); } catch (const BankError &e) { why = e.text; } fill(); measure(); if (!why.isEmpty()) note->setText(why); }, Qt::QueuedConnection);
    });
    measure();
}
void AddFilesSheet::fill() {
    const QSignalBlocker quiet(places);
    places->clear();
    QHash<QString, QTreeWidgetItem *> at;
    for (const QJsonValue v : files.folders()) {
        const auto path = v["path"].toString();
        const auto above = path.contains('/') ? at.value(path.left(path.lastIndexOf('/'))) : nullptr;
        auto i = at[path] = above ? new QTreeWidgetItem(above) : new QTreeWidgetItem(places);
        i->setText(0, path.isEmpty() ? QString("资料（最外面一层）") : v["name"].toString());
        i->setData(0, BankTree::Kind, "folder");
        i->setData(0, BankTree::Count, -1);
        i->setData(0, FileTree::Place, path);
        if (!path.isEmpty()) i->setFlags(i->flags() | Qt::ItemIsEditable);
    }
    places->setEditTriggers(QAbstractItemView::EditKeyPressed);
    places->expandAll();
    if (!at.contains(into)) into.clear();
    places->setCurrentItem(at.value(into));
    places->scrollToItem(at.value(into));
}
void AddFilesSheet::measure() {
    try {
        const auto m = files.measure(sources, into);
        const auto n = m["files"].toInt(), same = m["same"].toInt(), renamed = m["renamed"].toInt();
        const auto other = m["skipped"].toArray().size() - same;
        amount->setText(QString("%1 个文件，%2").arg(n + same).arg(amountOf(m["bytes"].toInteger())));
        QStringList text;
        if (same) text << QString("有 %1 个这里已经有了，会跳过。").arg(same);
        if (renamed) text << QString("有 %1 个和这里的重名但内容不同，名字后面会加“(2)”。").arg(renamed);
        if (other) { text << QString("有 %1 个带不进来：").arg(other); int k = 0; for (const QJsonValue s : m["skipped"].toArray()) if (!s["why"].toString().contains("内容相同") && k++ < 3) text << "　" + QFileInfo(s["path"].toString()).fileName() + "，" + s["why"].toString(); }
        const bool isFull = m["bytes"].toInteger() > m["free"].toInteger();
        text << (isFull ? QString("磁盘只剩 %1，放不下。").arg(amountOf(m["free"].toInteger())) : QString("是复制一份，原来的文件不动，以后改原来那份，这里的不会跟着变。"));
        note->setText(text.join("\n"));
        start->setText(n ? QString("复制 %1 个文件").arg(n) : QString("没有要复制的"));
        start->setEnabled(n && !isFull);
    } catch (const BankError &e) { amount->clear(); note->setText(e.text); start->setText("复制"); start->setEnabled(false); }
}
bool AddFilesSheet::copy() {
    if (isCopying) return false;
    isCopying = true;
    start->setEnabled(false);
    places->setEnabled(false);
    bar->show();
    QElapsedTimer clock;
    clock.start();
    qint64 last = 0;
    bool isFine = true;
    try {
        done = files.copyIn(sources, into, [&](qint64 now, qint64 all) {
            if (clock.elapsed() > last) { last = clock.elapsed() + 60; bar->setRange(0, 1000); bar->setValue(all ? int(now * 1000 / all) : 0); QApplication::processEvents(); }
            return !isStopped;
        });
    } catch (const BankError &e) { note->setText(e.text); isFine = false; }
    isCopying = false;
    places->setEnabled(true);
    bar->hide();
    if (isFine) accept(); else { const auto why = note->text(); measure(); note->setText(why); }
    return isFine;
}
/// 正在复制时先停下来，已经放好的留着
void AddFilesSheet::reject() { if (isCopying) isStopped = true; else QDialog::reject(); }
