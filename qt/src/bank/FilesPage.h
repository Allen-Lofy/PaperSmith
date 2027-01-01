#pragma once
#include "Files.h"
#include <QCache>
#include <QDialog>
#include <QListView>
#include <QTimer>
#include <QTreeWidget>
#include <QWidget>
class QComboBox;
class QLabel;
class QLineEdit;
class QProgressBar;
class QToolButton;
class QVBoxLayout;

/// 资料页左边的树：按文件夹，或者按章节。文件可以拖到上面，访达、资源管理器里的也行
class FileTree : public QTreeWidget {
    Q_OBJECT
public:
    enum Mode { ByFolder, ByTopic };
    enum { Place = Qt::UserRole + 10 };
    explicit FileTree(QWidget *parent = nullptr);
    void show(const Files &files, const Bank &bank, Mode mode, const QString &subject);
    Mode mode() const { return now; }
    /// folder、topic、unclassified
    QString kind() const;
    QString path() const { return currentItem() ? currentItem()->data(0, Place).toString() : QString(); }
    qint64 topic() const;
    QJsonObject filter() const;
    QString title() const { return currentItem() ? currentItem()->text(0) : QString(); }
    bool go(const QString &kind, const QString &path, qint64 topic = 0);
    void rename() { if (currentItem()) editItem(currentItem()); }
signals:
    void picked();
    void renamed(const QString &path, const QString &name);
    void filesDropped(const Files::Ids &files, const QString &kind, const QString &path, qint64 topic);
    void folderDropped(const QString &path, const QString &into);
    void outsideDropped(const QStringList &sources, const QString &into);
    void menuAsked(QTreeWidgetItem *item, QPoint place);
protected:
    void dragEnterEvent(QDragEnterEvent *) override;
    void dragMoveEvent(QDragMoveEvent *) override;
    void dropEvent(QDropEvent *) override;
    void drawBranches(QPainter *, const QRect &, const QModelIndex &) const override;
private:
    QTreeWidgetItem *add(QTreeWidgetItem *parent, const QString &kind, const QString &path, qint64 topic, const QString &title, int count);
    Mode now = ByFolder;
    bool isFilling = false;
};

/// 加文件：先量有多少、哪些已经有了，选好放到哪里再复制。原来的不动
class AddFilesSheet : public QDialog {
    Q_OBJECT
public:
    AddFilesSheet(Files &files, const QStringList &sources, const QString &into, QWidget *parent);
    bool copy();
    const QJsonObject &result() const { return done; }
    QString folder() const { return into; }
protected:
    void reject() override;
private:
    void measure();
    void fill();
    Files &files;
    QStringList sources;
    QString into;
    QJsonObject done;
    QTreeWidget *places;
    QLabel *amount, *note;
    QProgressBar *bar;
    QToolButton *start;
    bool isCopying = false, isStopped = false;
};

/// 资料页：题库里的“资料/”文件夹
class FilesPage : public QWidget {
    Q_OBJECT
public:
    explicit FilesPage(QWidget *parent = nullptr);
    ~FilesPage() override;
    /// bank 为空时放下手里的题库
    void setBank(Bank *bank, const QString &subject);
    /// 翻到这一页时和磁盘对一遍
    void enter();
    /// 和磁盘对一遍再刷新。wantsNews 时把外面改了什么说出来
    void sync(bool wantsNews = true);
    void refresh();
    Files *data() const { return files.get(); }
    FileTree *directory() const { return tree; }
    QJsonArray shown() const;
    Files::Ids selection() const;
    void select(const Files::Ids &ids);
    bool go(qint64 file);
    void search(const QString &text);
    void add(const QStringList &sources, const QString &into);
    /// 按钮和右键菜单上的动作：open、outside、reveal、collect、rename、trash、questions
    void act(const QString &what);
    void newLesson();
    /// 在后台一份份取文字；测试里可以一次做完
    bool readNext();
    std::function<void(QDialog &)> sheetHook;
signals:
    void said(const QString &text, bool isProblem);
    void lessonCreated(const QString &path);
    void openAsked(const QString &file);
    void collectAsked(qint64 file, const QString &path);
    /// 识别 PDF、图片里的题
    void readAsked(qint64 id);
    void questionsAsked(const Bank::Ids &questions);
    /// 打开着的文档要跟着换位置
    void moved(const QString &from, const QString &to);
protected:
    void dragEnterEvent(QDragEnterEvent *) override;
    void dropEvent(QDropEvent *) override;
private:
    bool tried(const std::function<void()> &work);
    void list_();
    void side();
    void preview(const QJsonObject &file);
    void banner();
    void folderMenu(QTreeWidgetItem *item, QPoint at);
    void fileMenu(QPoint at);
    void newFolder(const QString &parent);
    void rename(const QString &path, const QString &name, bool isFolder, qint64 id = 0);
    Bank *bank = nullptr;
    QString subject;
    std::unique_ptr<Files> files;
    std::unique_ptr<FileWatch> watch;
    QJsonArray unsure;
    FileTree *tree;
    QListView *view;
    class FileModel *model;
    QLineEdit *find;
    QComboBox *order;
    QLabel *heading, *count, *picture = nullptr;
    QWidget *doubt;
    QVBoxLayout *body, *doubtLine;
    QToolButton *lesson;
    QCache<QString, QImage> seen{60};
    QTimer later, reading, looking, again;
    qint64 wanted = 0, readingFile = 0;
    bool isSyncing = false;
};
