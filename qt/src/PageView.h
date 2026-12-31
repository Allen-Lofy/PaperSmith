#pragma once
#include "Core.h"
#include <QAbstractScrollArea>
#include <QElapsedTimer>
#include <QHash>
#include <QPixmap>
#include <QTimer>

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
    void showPage(int page);
    /// 执行核心里的命令，然后刷新
    bool run(const QByteArray &command, bool extend = false);
    void insert(const QString &text);
    void insertTemplate(const QString &markup);

    bool showsHints = true;
    /// 看输出效果：不带提示，隐藏答案等，这时不能编辑
    bool isOutput = false;
    void refresh(bool follow);
    QVariant inputMethodQuery(Qt::InputMethodQuery) const override;
signals:
    /// 内容、光标或显示方式变了
    void changed();
    void pageShown(int page);
    void refused(const QString &reason);
protected:
    void paintEvent(QPaintEvent *) override;
    void resizeEvent(QResizeEvent *) override;
    void scrollContentsBy(int dx, int dy) override;
    void keyPressEvent(QKeyEvent *) override;
    void keyReleaseEvent(QKeyEvent *) override;
    void inputMethodEvent(QInputMethodEvent *) override;
    void mousePressEvent(QMouseEvent *) override;
    void mouseMoveEvent(QMouseEvent *) override;
    void mouseDoubleClickEvent(QMouseEvent *) override;
    void wheelEvent(QWheelEvent *) override;
    bool viewportEvent(QEvent *) override;
    void focusInEvent(QFocusEvent *) override;
    void focusOutEvent(QFocusEvent *) override;
private:
    /// 一页画好的样子。指令没变就不重画
    struct Cached { PageDrawing drawing; qint64 revision = -1; QPixmap image; double scale = 0; };

    int pageCount() const { return isOutput ? doc->outputPages() : state.pages; }
    QRectF pageRect(int page) const;
    std::pair<int, QPointF> locate(QPointF point) const;
    const QPixmap &pageImage(int page);
    void updateRange();
    void reveal();
    void restartBlink();
    void finishSpace();
    bool isBlocked();
    int options() const;
    QRectF caretRect() const;

    Core *doc = nullptr;
    EduState state{};
    double scale = 1.25;
    QHash<int, Cached> pages;
    int lastPage = -1;
    QTimer blink;
    bool isCaretOn = true;
    /// 按下空格以后等它放开，才知道是短按还是长按
    QElapsedTimer space;
    double holdSeconds = 0.8;
    QElapsedTimer sinceDouble;
    QPointF doublePoint;
};
