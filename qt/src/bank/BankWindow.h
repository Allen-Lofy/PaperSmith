#pragma once
#include "Bank.h"
#include "Core.h"
#include <QCache>
#include <QTimer>
#include <QWidget>
class BankSettings;
class BankSide;
class BankTree;
class FilesPage;
class QComboBox;
class QLabel;
class QLineEdit;
class QStackedWidget;
class QToolButton;
class QuestionList;
class ReadingPage;

/// 主界面里题库的几页：题库、资料、入库、设置。切换的功能栏在主窗口
class BankWindow : public QWidget {
    Q_OBJECT
public:
    enum Page { Browse, Material, Import, Settings };
    /// folder 为空时用上次的；没有就显示引导，不自己建
    explicit BankWindow(const QString &folder = {}, QWidget *parent = nullptr);
    ~BankWindow() override;
    void turn(Page page);
    /// 正停在哪一页；没有题库时是想去的那一页
    Page at() const { return wanted; }
    /// 正在编辑的文档叫什么、有几道题，写在下面一条上
    void setDocument(const QString &name, int questions);
    /// 这几道题排成能放进文档的样子
    QString sheetOf(const Bank::Ids &ids) const;
    /// 下面一条右边说一句话
    void say(const QString &text, bool isProblem = false);
    void openPaper(qint64 id);
    bool openBank(const QString &folder);
    bool openShare(const QString &path);
    std::function<QString(bool saving)> packageFileHook;
    Bank *data() const { return bank.get(); }
    BankTree *directory() const { return tree; }
    QuestionList *questions() const { return list; }
    FilesPage *materials() const { return shelf; }
    ReadingPage *reading() const { return intake; }
    /// AI 服务的设置存在哪儿，空的是默认位置。检查工具和测试在打开题库前换掉
    static inline QString aiFile;
    void search(const QString &text);
    /// 属性栏、右键菜单上的动作，见 BankSide::asked
    void act(const QString &what);
    void edit(qint64 question, bool isVariant = false);
    /// 把编辑器里标好的试题收进来，见 CollectSheet。place 是这份文档在磁盘上的位置，在资料里的会记下题从哪里来
    void collect(const QJsonObject &harvest, const QString &name, const QString &place = {});
    /// 直接收资料里的一份
    void collectFile(const QString &place);
    /// 重新读目录和题目
    void refresh();
    QString message() const;
    /// 改题窗口打开前交出来，截图和测试用；为空时照常显示
    std::function<void(QDialog &)> sheetHook;
signals:
    /// 换到了哪一页
    void turned(int page);
    /// 把选中的题放进正在编辑的文档
    void questionsWanted(const Bank::Ids &ids);
    void documentAsked();
    /// 在编辑器里打开一份卷
    void documentReady(std::shared_ptr<Core> core, const QString &name);
    /// 在编辑器里打开资料里的一份；资料里的文件换了位置，打开着的要跟着换
    void fileOpened(const QString &file);
    void lessonCreated(const QString &file);
    void fileMoved(const QString &from, const QString &to);
protected:
    void changeEvent(QEvent *) override;
    void dragEnterEvent(QDragEnterEvent *) override;
    void dropEvent(QDropEvent *) override;
private:
    void build();
    void exportShare(const Bank::Ids &ids);
    void showShared(const Bank::Ids &ids);
    void loadKinds();
    void style();
    void list_();
    void sync();
    void side();
    bool tried(const std::function<void()> &work);
    void remember();
    void newQuestion();
    void treeMenu(class QTreeWidgetItem *item, QPoint at);
    QString suggested() const;

    std::unique_ptr<Bank> bank;
    QString subject = "数学", tag;
    struct Shown { PageDrawing drawing; QSizeF size; };
    /// 画过的题，按编号、版本、题号记着，来回翻不用重排
    QCache<QString, Shown> drawn{600};
    BankTree *tree;
    QuestionList *list;
    BankSide *inspector;
    FilesPage *shelf;
    ReadingPage *intake;
    BankSettings *settings;
    QStackedWidget *pages;
    QLineEdit *find;
    QComboBox *subjects, *kind, *level, *since, *order;
    QLabel *heading, *count, *status, *working;
    QToolButton *answers, *put, *back, *leaveShared;
    Bank::Ids sharedIds;
    QString pendingShare;
    Page wanted = Browse;
    QString document;
    int inside = 0;
    QWidget *switcher, *top;
    QTimer later, quiet;
};
