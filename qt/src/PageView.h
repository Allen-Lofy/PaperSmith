#pragma once
#include "Core.h"
#include <QAbstractScrollArea>
#include <QElapsedTimer>
#include <QHash>
#include <QJsonObject>
#include <QPixmap>
#include <QTimer>
class QLineEdit;
class WordList;

/// 编辑区：显示各页，处理键盘、输入法和鼠标
class PageView : public QAbstractScrollArea {
    Q_OBJECT
public:
    explicit PageView(QWidget *parent = nullptr);
    void setCore(Core *core);
    Core *core() const { return doc; }

    double zoom() const { return scale; }
    /// 以窗口里的 anchor 为中心缩放
    void setZoom(double zoom, QPointF anchor);
    void setZoom(double zoom) { setZoom(zoom, viewport()->rect().center()); }
    void fit(bool wholePage);

    int currentPage() const;
    /// 第几页画在哪里，窗口坐标
    QRectF pageRect(int page) const;
    /// 光标在哪里，按看到的那一块算
    QRectF caretRect() const;
    void showPage(int page);
    /// 执行核心里的命令，然后刷新
    bool run(const QByteArray &command, bool extend = false);
    /// 只改显示内容、不碰文字的命令，看输出效果时也能用
    bool runAnyway(const QByteArray &command);
    void set(const QByteArray &name, const QString &value);
    /// 面板、窗口、标尺改的，画面不跟着光标跑
    bool setQuietly(const QByteArray &name, const QString &value);
    void insert(const QString &text);
    /// 光标滚到看得见的地方。keeping 是右上角被挡住的大小
    void reveal(QSize keeping = {});
    void insertTemplate(const QString &markup);
    /// 画布的状态，见 edu_query 的 drawing
    const QJsonObject &board() const { return canvas; }
    bool isDrawing() const { return canvas["isOpen"].toBool(); }
    /// 图里正在改的字
    QLineEdit *fieldEditor() const { return field; }
    /// 助记符的候选
    WordList *wordList() const { return words; }

    /// 屏幕上的提示：公式底色、编辑标记、试题范围
    int hints = EDU_AID | EDU_MARKS | EDU_GUIDES;
    /// 看输出效果：不带提示，隐藏答案等，这时不能编辑
    bool isOutput = false;
    void refresh(bool follow);
    QVariant inputMethodQuery(Qt::InputMethodQuery) const override;
signals:
    /// 内容、光标或显示方式变了
    void changed();
    void pageShown(int page);
    void refused(const QString &reason);
    /// 右击以后要菜单；按着空格又按了别的键；按了 Esc
    void menuAsked(QPoint place);
    void spaceKey(QChar key);
    /// 画布打开时单按的键，如 f、shift+g
    void boardKey(const QString &key);
    /// 在画布上做完一件事，可能要开窗口、有话要说
    void acted();
    void escaped();
    /// 滚动、缩放以后，标尺要跟着动
    void moved();
protected:
    void paintEvent(QPaintEvent *) override;
    void resizeEvent(QResizeEvent *) override;
    void scrollContentsBy(int dx, int dy) override;
    void keyPressEvent(QKeyEvent *) override;
    void keyReleaseEvent(QKeyEvent *) override;
    void inputMethodEvent(QInputMethodEvent *) override;
    bool event(QEvent *) override;
    /// Tab 是编辑用的（跳到下一处），不拿来换焦点
    bool focusNextPrevChild(bool) override { return false; }
    bool eventFilter(QObject *, QEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseDoubleClickEvent(QMouseEvent *) override;
    void mouseReleaseEvent(QMouseEvent *) override;
    void contextMenuEvent(QContextMenuEvent *) override;
    void wheelEvent(QWheelEvent *) override;
    bool viewportEvent(QEvent *) override;
    void focusInEvent(QFocusEvent *) override;
    void focusOutEvent(QFocusEvent *) override;
private:
    /// 一页画好的样子。指令没变就不重画
    struct Cached { PageDrawing drawing; qint64 revision = -1; QPixmap image; double scale = 0; };

    int pageCount() const { return isOutput ? doc->outputPages() : state.pages; }
    std::pair<int, QPointF> locate(QPointF point) const;
    const QPixmap &pageImage(int page);
    void updateRange();
    void restartBlink();
    void finishSpace();
    bool isBlocked();
    /// 鼠标下面有什么，见 edu_query 的 spot
    QJsonObject spot(QPointF at) const;
    bool isPainting() const;
    /// 交给画布的一次鼠标动作
    QString touch(QPointF at, Qt::KeyboardModifiers keys, int clicks = 1) const;
    bool pressBoard(QPointF at, Qt::KeyboardModifiers keys, int clicks);
    bool pressBoardKey(QKeyEvent *event);
    void findWords();
    void placeWords();
    bool pressWords(QKeyEvent *event);
    void showField();
    void closeField(bool keeps);
    void showAnswers(QPointF at, const QJsonArray &answers);
    int options() const;

    Core *doc = nullptr;
    EduState state{};
    double scale = 1.25;
    QHash<int, Cached> pages;
    int lastPage = -1;
    QTimer blink;
    bool isCaretOn = true;
    /// 按下空格以后等它放开，才知道是短按还是长按
    /// 按着空格、按着左 Alt（Mac 上是 Option）有多久了
    QElapsedTimer space, alt;
    /// 空格还按着，但已经用掉了，不再重复。isLetterCombo：是配着字母用掉的，接着按字母仍算组合键
    bool isCombo = false, isLetterCombo = false;
    WordList *words;
    QTimer wordDelay;
    double holdSeconds = 0.8, comboSeconds = 0.25, tapSeconds = 0.5;
    QElapsedTimer sinceDouble;
    QPointF doublePoint;
    /// 正在拖的表格竖线：按下的地方，现在的横坐标
    QPointF columnStart;
    double columnX = -1;
    QJsonObject canvas;
    QLineEdit *field = nullptr;
    /// 画布上按着鼠标；⌘⇧ 拖出来的新画布
    bool isOnBoard = false, isFraming = false;
    QPointF frameStart, frameEnd;
    /// 从左侧空白处按下的，接着拖按行选
    bool isPickingLines = false, isDragging = false;
};
