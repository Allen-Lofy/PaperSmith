#pragma once
#include "Bank.h"
#include "Core.h"
#include <QDialog>
class PageView;
class QComboBox;
class QHBoxLayout;
class QLabel;
class QLineEdit;
class QToolButton;
class QVBoxLayout;
class Ribbon;
class QMimeData;

/// 录入和改题的窗口。题目在编辑区里直接改，公式和正文用的是同一套输入
class QuestionSheet : public QDialog {
    Q_OBJECT
public:
    QMimeData *copied() const;
    void paste(const QMimeData *data);
    /// how：Usual 存回原题；Variant 存成新的一道，和原题互相找得到；Draft 是入库时校对，只改内容不存，改好的在 saved()
    enum How { Usual, Variant, Draft };
    QuestionSheet(Bank &bank, QJsonObject question, How how, QWidget *parent);
    ~QuestionSheet() override;
    /// 把原卷上这道题的图放在编辑区上面，对着改
    void setOriginal(const QImage &image);
    /// 存好以后的题
    const QJsonObject &saved() const { return done; }
    PageView *view() const { return page; }
    void add(const QString &what);
    void setType(const QString &id);
    bool save();
    QLabel *messageLabel() const { return message; }
protected:
    void reject() override;
private:
    void open();
    /// 把编辑区现在的内容收回到 question。读不懂时说明原因，返回 false
    bool collect();
    void restore(const QJsonObject &body);
    void showTools();
    bool tried(const std::function<void()> &work);

    Bank &bank;
    QJsonObject question, before, done, type;
    How how;
    std::unique_ptr<Core> core;
    PageView *page;
    Ribbon *ribbon;
    QHBoxLayout *tools;
    QComboBox *kinds;
    QLineEdit *grade, *year, *region, *exam, *number, *topic;
    QComboBox *level;
    QLabel *message, *notice;
    QToolButton *saver;
    QLabel *original;
    bool isChanged = false;
};
