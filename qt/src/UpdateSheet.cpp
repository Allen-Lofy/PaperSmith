#include "UpdateSheet.h"
#include "Parts.h"
#include "Theme.h"
#include <QCloseEvent>
#include <QDesktopServices>
#include <QPlainTextEdit>
#include <QProgressBar>
#include <QStyle>
#include <QUrl>

namespace {
QString formatSize(qint64 bytes) {
    if (bytes >= 1024 * 1024) return QString::number(bytes / (1024.0 * 1024.0), 'f', 1) + " MB";
    if (bytes >= 1024) return QString::number(bytes / 1024.0, 'f', 0) + " KB";
    return QString::number(bytes) + " B";
}

void repolish(QWidget *w) {
    w->style()->unpolish(w);
    w->style()->polish(w);
}

void setMessageLook(QLabel *label, const char *name, const QString &text) {
    label->setObjectName(name);
    repolish(label);
    label->setText(text);
    label->show();
}
}

UpdateSheet::UpdateSheet(Updater *updater, QWidget *parent)
    : QDialog(parent), updater(updater) {
    setWindowTitle("软件更新");
    setObjectName("sheet");
    setStyleSheet(Theme::sheet());
    setFixedWidth(460);

    auto all = Parts::column(this, 14, 10);

    title = Parts::label("", "sheetTitle");
    title->setObjectName("sheetTitle");
    subtitle = Parts::label("", "caption");
    subtitle->setObjectName("updateSubtitle");
    all->addWidget(title);
    all->addWidget(subtitle);

    notes = new QPlainTextEdit;
    notes->setObjectName("updateNotes");
    notes->setReadOnly(true);
    notes->setFixedHeight(200);
    notes->hide();
    all->addWidget(notes);

    progress = new QProgressBar;
    progress->setObjectName("updateProgress");
    progress->setTextVisible(false);
    progress->setFixedHeight(6);
    progress->hide();
    all->addWidget(progress);

    message = Parts::label("", "caption");
    message->setObjectName("updateMessage");
    message->setTextFormat(Qt::PlainText);
    message->hide();
    all->addWidget(message);

    auto bottom = Parts::row(nullptr, 6);
    skipBtn = Parts::button("跳过这个版本");
    skipBtn->setObjectName("skipUpdate");
    pageBtn = Parts::button("打开下载页");
    pageBtn->setObjectName("openDownloadPage");
    retryBtn = Parts::button("重试");
    retryBtn->setObjectName("retryUpdate");
    laterBtn = Parts::button("以后再说");
    laterBtn->setObjectName("laterUpdate");
    cancelBtn = Parts::button("取消");
    cancelBtn->setObjectName("cancelUpdate");
    closeBtn = Parts::button("关闭", true);
    closeBtn->setObjectName("closeUpdate");
    installBtn = Parts::button("更新并重新打开", true);
    installBtn->setObjectName("installUpdate");

    bottom->addWidget(skipBtn);
    bottom->addStretch();
    bottom->addWidget(pageBtn);
    bottom->addWidget(retryBtn);
    bottom->addWidget(laterBtn);
    bottom->addWidget(cancelBtn);
    bottom->addWidget(closeBtn);
    bottom->addWidget(installBtn);
    all->addLayout(bottom);

    connect(skipBtn, &QToolButton::clicked, this, [this] {
        if (!release.version.isEmpty()) emit skipped(release.version);
        close();
    });
    connect(laterBtn, &QToolButton::clicked, this, &QDialog::close);
    connect(closeBtn, &QToolButton::clicked, this, &QDialog::close);
    connect(pageBtn, &QToolButton::clicked, this, &UpdateSheet::openDownloadPage);
    connect(retryBtn, &QToolButton::clicked, this, [this] {
        showChecking();
        this->updater->checkManual();
    });
    connect(installBtn, &QToolButton::clicked, this, [this] {
        showProgressUi(true);
        this->updater->startDownload(release);
    });
    connect(cancelBtn, &QToolButton::clicked, this, [this] {
        if (this->updater->isDownloading()) {
            this->updater->cancelDownload();
        } else {
            close();
        }
    });

    connect(updater, &Updater::downloadProgress, this, [this](qint64 received, qint64 total) {
        if (total > 0) {
            progress->setRange(0, 100);
            const int pct = qBound(0, int((received * 100) / total), 100);
            progress->setValue(pct);
            message->setText(QString("正在下载… %1%（%2 / %3）").arg(pct).arg(formatSize(received), formatSize(total)));
        } else {
            progress->setRange(0, 0);
            message->setText(QString("正在下载… %1").arg(formatSize(received)));
        }
        message->show();
    });
    connect(updater, &Updater::downloadStage, this, [this](const QString &text) {
        if (!text.startsWith("正在下载")) progress->setRange(0, 0);
        setMessageLook(message, "caption", text);
    });
    connect(updater, &Updater::downloadFailed, this, [this](const QString &err) {
        showProgressUi(false);
        setMessageLook(message, "notice", err);
        pageBtn->show();
    });
    connect(updater, &Updater::downloadCancelled, this, [this] {
        showProgressUi(false);
        setMessageLook(message, "caption", "已取消下载");
    });
}

void UpdateSheet::showChecking() {
    release = {};
    title->setText("检查更新");
    subtitle->setText("当前版本 " + updater->version());
    notes->hide();
    progress->setRange(0, 0);
    progress->show();
    setMessageLook(message, "caption", "正在检查新版本…");
    skipBtn->hide();
    pageBtn->hide();
    retryBtn->hide();
    laterBtn->hide();
    installBtn->hide();
    closeBtn->hide();
    cancelBtn->show();
    adjustSize();
}

void UpdateSheet::showUpToDate(const QString &currentVer) {
    release = {};
    title->setText("当前已是最新版");
    subtitle->setText("当前版本 " + currentVer);
    notes->hide();
    progress->hide();
    message->hide();
    skipBtn->hide();
    pageBtn->hide();
    retryBtn->hide();
    laterBtn->hide();
    installBtn->hide();
    cancelBtn->hide();
    closeBtn->show();
    adjustSize();
}

void UpdateSheet::showError(const QString &error) {
    release = {};
    title->setText("检查更新失败");
    subtitle->setText("当前版本 " + updater->version());
    notes->hide();
    progress->hide();
    setMessageLook(message, "notice", error);
    skipBtn->hide();
    laterBtn->hide();
    installBtn->hide();
    cancelBtn->hide();
    pageBtn->setProperty("main", false);
    repolish(pageBtn);
    pageBtn->show();
    retryBtn->show();
    closeBtn->show();
    adjustSize();
}

void UpdateSheet::showRelease(const Updater::Release &r) {
    release = r;
    title->setText("发现新版本 " + r.version);
    subtitle->setText(QString("当前版本 %1　·　安装包 %2").arg(updater->version(), formatSize(r.size)));
    // 纯文本显示，绝不加载网络图片或执行任何内容
    notes->setPlainText(r.notes.trimmed().isEmpty() ? "暂无更新说明" : r.notes);
    notes->show();
    progress->hide();

    QString cantReason;
    replaceable = Updater::canReplaceInPlace(updater->installTarget(), updater->platformIsMac(), &cantReason);
    if (replaceable) {
        message->hide();
        pageBtn->setProperty("main", false);
        repolish(pageBtn);
        pageBtn->hide();
        installBtn->show();
    } else {
        setMessageLook(message, "notice", cantReason);
        installBtn->hide();
        pageBtn->setProperty("main", true);
        repolish(pageBtn);
        pageBtn->show();
    }
    skipBtn->show();
    laterBtn->show();
    retryBtn->hide();
    cancelBtn->hide();
    closeBtn->hide();
    adjustSize();
}

void UpdateSheet::showProgressUi(bool on) {
    progress->setVisible(on);
    if (on) {
        progress->setRange(0, 100);
        progress->setValue(0);
    }
    skipBtn->setVisible(!on && !release.version.isEmpty());
    laterBtn->setVisible(!on && !release.version.isEmpty());
    installBtn->setVisible(!on && replaceable && !release.version.isEmpty());
    pageBtn->setVisible(!on && !replaceable && !release.version.isEmpty());
    retryBtn->hide();
    closeBtn->hide();
    cancelBtn->setVisible(on);
    adjustSize();
}

void UpdateSheet::openDownloadPage() {
    const QUrl url(updater->config().page);
    if (!url.isValid() || url.scheme().toLower() != "https") return;
    if (openUrl) openUrl(url);
    else QDesktopServices::openUrl(url);
}

void UpdateSheet::done(int result) {
    if (updater->isBusy()) updater->cancelAll();
    QDialog::done(result);
}
