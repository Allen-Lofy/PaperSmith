#pragma once
#include "Files.h"
#include "Imports.h"
#include "Reading.h"
#include <QPointer>
#include <QTimer>
#include <QWidget>
class PageCells;
class QCheckBox;
class QDialog;
class QLabel;
class QListView;
class QComboBox;
class QThread;
class ReadingJobs;
class QLineEdit;
class QMenu;
class QMimeData;
class QScrollArea;
class QToolButton;
class QVBoxLayout;
class DraftHelper;
class TopicSorter;
class ReadingQueue;
class ScanView;

/// 入库页：左边是识别着的几份卷子和每一页的进度，中间是原卷，右边是这一页认出来的题，对着原卷校对后存进题库
class ReadingPage : public QWidget {
    Q_OBJECT
public:
    explicit ReadingPage(QWidget *parent = nullptr);
    ~ReadingPage() override;
    /// 换题库，空的是关掉。settings 是 AI 服务的设置存在哪儿，空的是默认位置，检查工具和测试另给
    void setBank(Bank *bank, const QString &subject, const QString &settings = {});
    /// 放进来几份卷子开始识别。几张图片合成一份；已经在资料里的不再复制
    void add(const QStringList &paths);
    /// 从剪贴板数据粘贴文件、题目或截图入库
    void paste(const QMimeData *data);
    /// 识别资料里的一份
    void begin(qint64 file);
    void showJob(qint64 job);
    void showPage(int page);
    void select(qint64 draft);
    /// 对选中的题做一件事：accept skip reopen edit join reuse，solve、redraw 让 AI 写解析、重绘配图，undo.solve、undo.redraw 撤掉；
    /// page.accept 是这一页没有疑问的都入库，page.solve、page.redraw 是这一页没校对的都做
    void act(const QString &what);
    Imports *data() const { return imports.get(); }
    ReadingQueue *reading() const { return queue.get(); }
    DraftHelper *helping() const { return helper.get(); }
    TopicSorter *sortingTopics() const { return sorter.get(); }
    ScanView *original() const { return view; }
    qint64 job() const { return current; }
    int page() const { return at; }
    qint64 selected() const { return on; }
    /// 改题窗口、设置窗口打开前交出来，截图和测试用
    std::function<void(QDialog &)> sheetHook;
signals:
    void said(const QString &text, bool isProblem);
    /// 题库里多了题
    void bankChanged();
protected:
    void dragEnterEvent(QDragEnterEvent *) override;
    void dropEvent(QDropEvent *) override;
private:
    void refresh();
    void jobs(QJsonArray rows);
    void refreshSoon();
    void state();
    void cards();
    void boxes();
    void picture();
    void next();
    void edit();
    void service();
    void choose();
    void chooseFolder();
    void copyPending();
    void finishCopying();
    void report(qint64 batch = 0);
    void retryJob(qint64 job);
    static bool isReady(const QJsonObject &draft);
    void acceptBatch();
    void acceptNext();
    QJsonObject intakeDefaults() const;
    void setReading(const QString &key, const QJsonValue &value, bool again);
    void again(bool whole);
    void recrop(qint64 draft, int figure, const QRectF &rect);
    void more(qint64 draft, QPoint place);
    void collected(const Bank::Ids &drafts);
    bool tried(const std::function<void()> &work);
    void open(QDialog &sheet);
    QWidget *card(const QJsonObject &draft);
    /// 卡片上写 AI 写解析、重绘的进度
    void helpLines(QVBoxLayout *into, const QJsonObject &draft);
    QJsonObject draft(qint64 id) const;
    QString place() const;

    Bank *bank = nullptr;
    QString subject, file;
    std::unique_ptr<Files> files;
    std::unique_ptr<Imports> imports;
    std::unique_ptr<ReadingQueue> queue;
    std::unique_ptr<DraftHelper> helper;
    std::unique_ptr<TopicSorter> sorter;
    qint64 current = 0, on = 0;
    int at = 1;
    /// 这一页的草稿
    QList<QJsonObject> drafts;
    QHash<qint64, QPointer<QWidget>> shown;
    /// 屏幕上的原卷，来回翻页不用重画
    QString pictured;
    std::shared_ptr<bool> alive = std::make_shared<bool>(true);
    QTimer later;

    struct Copier;
    std::shared_ptr<Copier> copier;
    QThread *copyThread = nullptr;
    QTimer saving;
    Bank::Ids toSave;
    QHash<qint64, Bank::Ids> readyToSave;
    qsizetype savingAt = 0, savedPapers = 0, savedQuestions = 0, readyQuestions = 0, remainingQuestions = 0;
    bool checking = false;
    QStringList saveErrors;
    QSet<qint64> announced;
    void stopCopying();
    void saveFinished(bool stopped);
    void updateCopyProgress();
    QTimer copyUpdates;
    qsizetype lastCopied = 0;
    QSet<QString> plannedQuestions;
    qint64 asked = 0;

    QVBoxLayout *body;
    QListView *list;
    ReadingJobs *jobModel;
    QComboBox *filter;
    QLabel *totalProgress, *copyProgress, *readingNow, *selectedStatus;
    QToolButton *stopCopy, *batchReport, *saveAll, *stopSave;
    QWidget *selectedTools;
    PageCells *cells;
    ScanView *view;
    QScrollArea *scroll;
    QLabel *heading, *problem, *aiText;
    QToolButton *pause, *masker, *cropper, *acceptAll, *options;
    QLineEdit *grade, *year, *region;
    QCheckBox *asPaper;
    QWidget *notice, *work, *empty;
};
