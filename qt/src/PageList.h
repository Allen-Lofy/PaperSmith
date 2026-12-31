#pragma once
#include <QListWidget>
#include <QTimer>
class Core;

/// 左边的页面缩略图，点一下跳过去
class PageList : public QListWidget {
    Q_OBJECT
public:
    explicit PageList(QWidget *parent = nullptr);
    void setCore(Core *core);
    /// 内容变了，歇一会儿再重画看得见的几张
    void refresh();
    void mark(int page);
protected:
    void scrollContentsBy(int dx, int dy) override;
    void resizeEvent(QResizeEvent *) override;
private:
    void drawSeen();
    Core *doc = nullptr;
    qint64 revision = -1;
    QTimer later;
};
