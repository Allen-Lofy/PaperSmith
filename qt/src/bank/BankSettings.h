#pragma once
#include "Bank.h"
#include <QWidget>
class QVBoxLayout;

/// 设置页：题库放在哪、备份、章节目录、题型。还没有题库时是开头的引导
class BankSettings : public QWidget {
    Q_OBJECT
public:
    explicit BankSettings(QWidget *parent = nullptr);
    /// bank 为空时显示引导，suggested 是建议的新文件夹
    void show(Bank *bank, const QString &suggested, const QString &need = {});
signals:
    /// 打开或新建
    void folderChosen(const QString &folder);
    /// 把示例题放进现在的题库
    void samplesWanted();
    void failed(const QString &text);
    void told(const QString &text);
    void changed();
private:
    void types();
    bool tried(const std::function<void()> &work);
    void act(const QString &text, bool isMain, std::function<void()> work, const QString &note = {});
    void head(const QString &text);
    QVBoxLayout *body;
    Bank *bank = nullptr;
    QString suggested;
};
