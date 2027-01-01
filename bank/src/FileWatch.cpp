#include "FileDisk.h"
#include <QDir>
#include <QFileSystemWatcher>
#include <QHash>
#include <QSet>
#include <QTimer>
#include <memory>

using namespace FileDisk;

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
    auto refresh = [=] {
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
