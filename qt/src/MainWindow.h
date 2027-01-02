#pragma once
#include "Core.h"
#include "Updater.h"
#include <QFileDialog>
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QLabel>
#include <QMainWindow>
#include <QPointer>
#include <QTimer>
#include <functional>
class BankWindow;
class PaperPane;
class QuestionSolver;
class QButtonGroup;
class QStackedWidget;
class Finder;
class StartPanel;
class MathGuide;
class OutlineList;
class PageList;
class PageView;
class QMimeData;
class QSlider;
class QTabBar;
class QToolButton;
class Ribbon;
class Ruler;
class SearchBar;
class SheetWindow;
class SidePane;
class TabKind;
class TabPane;
class UpdateSheet;

class Player;
class MainWindow : public QMainWindow {
    Q_OBJECT
public:
    /// 问存到哪里：标题、先给的位置、文件类型。测试时换掉，不开对话框
    /// 从某一页开始全屏播放。beginPlay 换掉全屏的那一步，检查时用
    Player *play(int page);
    std::function<void(Player *)> beginPlay;
    bool insertMedia(const QString &file, bool isVideo);
    std::function<QString(const QString &, const QString &, const QString &)> pickTarget = [this](const QString &title, const QString &path, const QString &filter) { return QFileDialog::getSaveFileName(this, title, path, filter); };
    MainWindow();
    ~MainWindow() override;
    /// 已经打开的只切过去
    bool open(const QString &path);
    /// 文件或整个文件夹在资料里改了名、挪了位置，打开着的以后还存回它自己
    void follow(const QString &from, const QString &to);
    /// 找回上次没保存的文档，程序启动时调一次
    void recover();
    PageView *view() const { return pages; }
    /// 按名字执行，菜单、按钮、快捷键都走这里
    void run(const QString &id);
    /// 和点按钮一样，带开关的会切换
    void trigger(const QString &id);
    Ribbon *tools() const { return ribbon; }
    SidePane *settings() const { return right; }
    SheetWindow *sheetWindow() const { return sheet; }
    QDialog *exportCheckWindow() const { return checkDialog; }
    QToolButton *exportNoticeButton() const { return exportNote; }
    Updater *updater() const { return updateClient; }
    QToolButton *updateNoticeButton() const { return updateButton; }
    UpdateSheet *updateWindow() const;
    /// 启动时清理上次更新残留、提示上次失败原因，并延迟在后台检查更新
    void startUpdateCheck();
    /// 启动新程序完成替换，测试时换掉
    std::function<bool(const Updater::LaunchPlan &, QString *)> launchUpdate;
    int documents() const { return int(all.size()); }
    /// 命令现在的样子，给功能区画按钮。位的含义见 EDU_KNOWN
    int stateOf(const QString &id) const;
    /// 命令现在为什么点不了，能点或说不清时为空
    QString why(const QString &id) const;
    /// 在状态栏说一句，过一会儿自己消失
    void say(const QString &text, int milliseconds = 5000);
    /// 剪贴板的内容由参数给，测试时不碰系统的剪贴板
    QMimeData *copied() const;
    /// 题库的几页，第一次用时才建
    BankWindow *bank();
    /// 正在“编辑”页，不是题库那几页
    bool isEditing() const;
    PaperPane *paper() const { return composer; }
    /// 让 AI 给光标所在的题（或选中的几道）写答案和解析。没填密钥时先打开设置
    void solve();
    QuestionSolver *solving() const { return solver; }
    /// 打开 AI 设置的窗口，测试时换掉
    std::function<void()> askService;
    enum Paste { Usual, Original, TextOnly };
    void paste(const QMimeData *data, Paste how = Usual);
    /// 带值的设置，名字见 edu.h 的 edu_set。面板、窗口、标尺改的都走这里
    void change(const QByteArray &name, const QString &value);
    /// 怎样打开交给 GeoSketch 的画板，测试时换掉
    std::function<bool(const QString &)> openSketch;
    /// 看交出去的画板有没有存过新的，每秒一次
    void readSketches();
    /// 把正在等的更新马上做完，截图和测试用
    void flush();
protected:
    void showEvent(QShowEvent *) override;
    void closeEvent(QCloseEvent *) override;
    void dragEnterEvent(QDragEnterEvent *) override;
    void dropEvent(QDropEvent *) override;
    void changeEvent(QEvent *) override;
    bool eventFilter(QObject *, QEvent *) override;
private:
    /// 一份打开的文档
    struct Session {
        std::shared_ptr<Core> core;
        /// 磁盘上的位置，没保存过、或不能写回原处时为空；source 是从哪个文件打开的
        QString path, name, source;
        /// 磁盘上现在的内容，打开或自己写的；hasSaved 表示是自己写的
        QByteArray written;
        bool hasSaved = false, isOutput = false;
        /// 自动备份的文件名；备份时排版的版本号，没变就不再写
        QString id;
        qint64 kept = 0;
        QPoint scroll;
    };
    void build();
    void addCommands();
    void addTemplates(QMenu *menu);
    void setOutput(bool isOn);
    /// 换到“编辑”，或者题库的哪一页
    void go(const QString &id);
    void showWork(bool isEditing);
    void insertQuestions(const QString &sheet, int count);
    int questionCount() const;
    void style();
    void add(Session session);
    void turnTo(int index);
    /// 关掉一份，有没保存的改动时先问；返回 false 表示用户取消
    bool shut(int index);
    void sync();
    /// 侧栏、导航这些慢一点的，等手停下来再更新
    void syncPanes();
    /// 核心做完一件事以后：要说的话、要写的文件、打开或关掉的窗口
    void settle();
    bool save(bool asNew);
    bool write(const QString &path);
    /// 导出前先在窗口里选版本，写完只提示一句，不自动打开
    void exportAs(const QString &kind, const QString &suffix, std::function<void()> done = {});
    /// 导出或打印前自动检查：有严重问题弹窗口确认，只有提醒则照常执行并在状态栏可点开查看
    void checkBeforeExport(const QString &action, std::function<void(const QJsonArray &)> proceed, std::function<void(bool)> cancel = {});
    void showExportResult(const QString &doneText, const QJsonArray &notices);
    void showExportNotices();
    void exportWsd();
    /// 窗口里要界面做的事
    void ask(const QString &command);
    void insertPictures(const QStringList &files);
    bool insertPicture(const QByteArray &bytes, double dotsPerInch);
    void showMenu(QPoint place);
    void sendSketch();
    void showFinder();
    void showUpdateSheet();
    void beginInstallUpdate(const Updater::LaunchPlan &plan);
    void zoomBy(int step);
    void keepDrafts();
    Session &now() { return all[index]; }
    const Session &now() const { return all[index]; }
    QString folder() const;

    QJsonObject commands;
    QHash<QString, QAction *> actions;
    /// 最左边一条，和它切换的两叠：编辑、题库
    QButtonGroup *rail = nullptr;
    QStackedWidget *works = nullptr;
    BankWindow *library = nullptr;
    PaperPane *composer = nullptr;
    QuestionSolver *solver = nullptr;
    /// 状态栏里“正在写第几题”，点一下停
    QToolButton *working = nullptr;
    /// 只在“编辑”页有用的按钮
    QList<QWidget *> editing;
    /// 公式模板的标记，按命令名找
    QHash<QString, QString> templates;
    QVector<Session> all;
    int index = -1;
    /// 当前文档的核心，和 now().core 是同一个
    Core *core = nullptr;
    QPointer<Player> player;
    PageView *pages = nullptr;
    PageList *list = nullptr;
    OutlineList *outline = nullptr;
    TabPane *left = nullptr;
    SidePane *right = nullptr;
    Ribbon *ribbon = nullptr;
    QTabBar *tabs = nullptr;
    QSlider *slider = nullptr;
    QToolButton *fresh = nullptr, *find = nullptr;
    QWidget *lead = nullptr;
    Ruler *across = nullptr, *down = nullptr;
    TabKind *corner = nullptr;
    SearchBar *search = nullptr;
    SheetWindow *sheet = nullptr;
    Finder *finder = nullptr;
    StartPanel *start = nullptr;
    MathGuide *mathGuide = nullptr;
    /// 看输出效果时，纸上面的一条：在看哪一版，怎么回去
    QWidget *showing = nullptr;
    QLabel *showingText = nullptr;
    /// 跟着光标变的一句话
    QLabel *guide = nullptr;
    /// 白纸时显示开头的几张卡片，有了内容就收起
    void syncStart();
    void syncMathGuide();
    /// 左右栏、标尺这些开关记到下次：show 照开关显示，keep 写进“界面.json”
    void showKept();
    void keepSwitches();
    QLabel *place, *hint, *mode, *tip;
    QToolButton *zoom, *notes, *exportNote = nullptr, *updateButton = nullptr;
    QPointer<QDialog> checkDialog;
    QPointer<UpdateSheet> updateSheet;
    Updater *updateClient = nullptr;
    Updater::LaunchPlan pendingUpdate;
    QJsonArray exportNotices;
    QTimer later, draft, quiet, watch, updateTimer;
    /// 交给 GeoSketch 的画板：哪份文档、图里的哪一组、上次见到的内容
    struct SentSketch { std::weak_ptr<Core> core; QString file; QJsonObject group; };
    QVector<SentSketch> sent;
    /// 双按 Control 打开样式管理器
    qint64 lastControl = 0, doubleControl = 400;
    bool isControlAlone = false;
};
