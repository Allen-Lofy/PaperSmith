#include "FileDisk.h"
#include <QDir>
#include <QFileSystemWatcher>
#include <QHash>
#include <QSet>
#include <QTimer>
#include <memory>
#ifdef Q_OS_WIN
#include <QWinEventNotifier>
#include <qt_windows.h>
#endif

using namespace FileDisk;

#ifdef Q_OS_WIN
namespace {
/// Qt 给每个文件夹各开一个句柄，里面的开着，外面的就不能改名。这里整个资料文件夹只开一个，连里面的一起管
class Whole : public QObject {
public:
    Whole(QTimer *quiet, QObject *parent) : QObject(parent), quiet(quiet) {}
    ~Whole() override { close(); }
    void open(const QString &root) {
        close();
        handle = FindFirstChangeNotificationW(reinterpret_cast<const wchar_t *>(QDir::toNativeSeparators(root).utf16()), TRUE,
                                              FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME | FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE);
        if (handle == INVALID_HANDLE_VALUE) return;
        notifier = new QWinEventNotifier(handle, this);
        connect(notifier, &QWinEventNotifier::activated, this, [this] { quiet->start(); FindNextChangeNotification(handle); });
    }
    void close() {
        delete notifier;
        notifier = nullptr;
        if (handle != INVALID_HANDLE_VALUE) FindCloseChangeNotification(handle);
        handle = INVALID_HANDLE_VALUE;
    }
private:
    QTimer *quiet;
    QWinEventNotifier *notifier = nullptr;
    HANDLE handle = INVALID_HANDLE_VALUE;
};
}
#endif

FileWatch::FileWatch(const QString &root, QObject *parent) : QObject(parent) {
    const auto base = QDir(root).absolutePath();
    const auto above = QFileInfo(base).absolutePath();
    auto watcher = new QFileSystemWatcher(this);
    auto quiet = new QTimer(this);
    quiet->setSingleShot(true);
    quiet->setInterval(300);
    auto fallback = new QTimer(this);
    fallback->setInterval(5000);
    auto stamps = std::make_shared<QHash<QString, qint64>>();
    auto hasRoot = [base] { const QFileInfo info(base); return info.isDir() && !linked(info); };
#ifdef Q_OS_WIN
    auto whole = new Whole(quiet, this);
#endif
    auto refresh = [=] {
#ifdef Q_OS_WIN
        // 资料文件夹可能换过一个同名的，每次重新开
        if (hasRoot()) whole->open(base); else whole->close();
#endif
        QStringList dirs{above}, files;
        if (hasRoot()) {
            dirs << base;
            try {
                for (const auto &entry : walk(base, true)) {
                    if (entry.info.isDir()) dirs << entry.info.filePath();
                    else files << entry.info.filePath();
                }
            } catch (const BankError &) { /* 无法读取的目录由定时核对重试。 */ }
        }
        stamps->clear();
        for (const auto &dir : dirs) (*stamps)[dir] = modified(QFileInfo(dir));
#ifdef Q_OS_WIN
        dirs = {above};
        files.clear();
#endif
        const auto oldDirs = watcher->directories(), oldFiles = watcher->files();
        const QSet<QString> wantedDirs(dirs.begin(), dirs.end()), wantedFiles(files.begin(), files.end());
        QStringList drop;
        for (const auto &path : oldDirs) if (!wantedDirs.contains(path)) drop << path;
        for (const auto &path : oldFiles) if (!wantedFiles.contains(path)) drop << path;
        if (!drop.isEmpty()) watcher->removePaths(drop);
        const QSet<QString> haveDirs(oldDirs.begin(), oldDirs.end()), haveFiles(oldFiles.begin(), oldFiles.end());
        dirs.removeIf([&](const auto &dir) { return haveDirs.contains(dir); });
        files.removeIf([&](const auto &file) { return haveFiles.contains(file); });
        if (!dirs.isEmpty()) watcher->addPaths(dirs);
        if (!files.isEmpty()) watcher->addPaths(files);
    };
    connect(watcher, &QFileSystemWatcher::directoryChanged, this, [=](const QString &dir) {
        if (dir != above || hasRoot() != stamps->contains(base)) quiet->start();
    });
    connect(watcher, &QFileSystemWatcher::fileChanged, quiet, qOverload<>(&QTimer::start));
    connect(quiet, &QTimer::timeout, this, [this, refresh] { refresh(); emit changed(); });
    connect(fallback, &QTimer::timeout, this, [=] {
        if (hasRoot() != stamps->contains(base)) { quiet->start(); return; }
        for (auto at = stamps->cbegin(); at != stamps->cend(); ++at) {
            // 有的网络盘允许注册监听，却不发送改动通知。
            if (at.key() != above && modified(QFileInfo(at.key())) != at.value()) {
                quiet->start();
                return;
            }
        }
    });
    refresh();
    fallback->start();
}
