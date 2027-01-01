#pragma once
#include "Files.h"
#include <QFileInfo>

namespace FileDisk {
struct Entry {
    QString path;
    QFileInfo info;
};
QString nfc(const QString &s);
QString leaf(const QString &path);
QString parentOf(const QString &path);
QString join(const QString &parent, const QString &name);
bool below(const QString &path, const QString &parent);
bool ignored(const QString &name);
bool linked(const QFileInfo &info);
QString nameError(const QString &name);
void checkLength(const QString &absolute);
QString relative(const QString &path);
QString resolve(const QString &root, const QString &path);
QString ensureRoot(const QString &root);
QFileInfoList children(const QString &dir);
QList<Entry> walk(const QString &root, bool bestEffort = false);
QString kind(const QString &path);
qint64 modified(const QFileInfo &info);
QByteArray digest(const QFileInfo &info, const std::function<bool()> &running = {});
bool nameLess(const QString &a, const QString &b);
}
