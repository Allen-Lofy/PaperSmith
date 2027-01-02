#pragma once
#include "Updater.h"
#include <QDialog>
#include <functional>
class QLabel;
class QPlainTextEdit;
class QProgressBar;
class QToolButton;

/// 更新详情与下载进度窗口，外观与 AiSheet 一致
class UpdateSheet : public QDialog {
    Q_OBJECT
public:
    explicit UpdateSheet(Updater *updater, QWidget *parent = nullptr);

    void showChecking();
    void showUpToDate(const QString &currentVer);
    void showError(const QString &error);
    void showRelease(const Updater::Release &release);

    /// 测试时替换打开网页动作
    std::function<void(const QUrl &)> openUrl;

signals:
    void skipped(const QString &version);

public:
    /// 点叉、按 Esc、点按钮都走这里，没下完的就停下
    void done(int result) override;

private:
    void showProgressUi(bool on);
    void openDownloadPage();

    Updater *updater = nullptr;
    Updater::Release release;
    bool replaceable = true;

    QLabel *title = nullptr;
    QLabel *subtitle = nullptr;
    QPlainTextEdit *notes = nullptr;
    QLabel *message = nullptr;
    QProgressBar *progress = nullptr;
    QToolButton *skipBtn = nullptr;
    QToolButton *laterBtn = nullptr;
    QToolButton *installBtn = nullptr;
    QToolButton *pageBtn = nullptr;
    QToolButton *retryBtn = nullptr;
    QToolButton *cancelBtn = nullptr;
    QToolButton *closeBtn = nullptr;
};
