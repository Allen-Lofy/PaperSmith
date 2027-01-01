#pragma once
#include "Core.h"
#include <QDialog>
#include <QJsonObject>
class FormView;
class QHBoxLayout;
class QLabel;
class QScrollArea;
class SheetPages;

/// 核心里打开着的窗口。内容全部来自 edu_query 的 form.sheet，这里只管摆放
class SheetWindow : public QDialog {
    Q_OBJECT
public:
    explicit SheetWindow(QWidget *parent);
    /// 按核心里的内容更新，没有窗口时关掉
    void refresh(Core *core);
    void repaint();
    /// 要打印、预览的几面
    int pageCount() const;
    QSizeF pageSize() const;
signals:
    void changed(const QString &id, const QString &value);
    /// 要界面做的事，如选文件、打印
    void asked(const QString &command);
    void closed();
protected:
    void reject() override { emit closed(); }
private:
    /// 没写高度的窗口按内容多少来
    void fit();
    QJsonObject shown;
    QLabel *title, *note;
    FormView *side, *main;
    QScrollArea *sideArea, *mainArea, *pageArea;
    SheetPages *pages;
    QHBoxLayout *foot;
    QString footShape, name;
};
