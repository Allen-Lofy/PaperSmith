#pragma once
#include "Core.h"
#include <QHash>
#include <QJsonObject>
#include <QLabel>
#include <QMainWindow>
class PageList;
class PageView;
class QToolButton;

class MainWindow : public QMainWindow {
    Q_OBJECT
public:
    MainWindow();
    bool open(const QString &path);
    PageView *view() const { return pages; }
    /// 按名字执行，菜单、按钮、快捷键都走这里
    void run(const QString &id);
    /// 和点按钮一样，带开关的会切换
    void trigger(const QString &id);
protected:
    void closeEvent(QCloseEvent *) override;
    void dragEnterEvent(QDragEnterEvent *) override;
    void dropEvent(QDropEvent *) override;
    void changeEvent(QEvent *) override;
private:
    void build();
    void addTemplates(QMenu *menu);
    void style();
    void load(std::unique_ptr<Core> core, const QString &path, const QString &name);
    void sync();
    /// 有没保存的改动时先问，返回 false 表示用户取消
    bool settle();
    bool save(bool asNew);
    bool write(const QString &path);
    void exportPdf();
    void zoomBy(int step);
    void say(const QString &text);

    QJsonObject commands;
    QHash<QString, QAction *> actions;
    /// 公式模板的标记，按命令名找
    QHash<QString, QString> templates;
    std::unique_ptr<Core> core;
    /// 磁盘上的位置，没保存过、或不能写回原处时为空
    QString path, name;
    QByteArray written;
    PageView *pages;
    PageList *list;
    QLabel *title, *place, *hint;
    QToolButton *zoom, *normal, *math;
};
