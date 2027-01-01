#include "FileDisk.h"
#include <QCollator>
#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QLocale>
#include <QRegularExpression>
#include <QStorageInfo>
#include <QTemporaryFile>
#include <QTimeZone>
#include <climits>
#include <limits>
#include <utility>

namespace FileDisk {
QString nfc(const QString &s) { return s.normalized(QString::NormalizationForm_C); }
QString leaf(const QString &path) { return path.mid(path.lastIndexOf('/') + 1); }
QString parentOf(const QString &path) { return path.left(qMax<qsizetype>(0, path.lastIndexOf('/'))); }
QString join(const QString &parent, const QString &name) { return parent.isEmpty() ? name : parent + '/' + name; }
bool below(const QString &path, const QString &parent) { return parent.isEmpty() ? !path.isEmpty() : path.startsWith(parent + '/'); }

bool ignored(const QString &name) {
    const auto lower = name.toCaseFolded();
    return lower.startsWith('.') || lower.startsWith("~$") || lower == "thumbs.db" || lower == "desktop.ini"
        || lower.endsWith(".part") || lower.endsWith(".crdownload") || lower.endsWith(".tmp")
        || lower.endsWith(".lnk") || lower.endsWith(".url") || lower.endsWith(".webloc") || lower.endsWith(".alias");
}
bool linked(const QFileInfo &info) {
    return info.isSymbolicLink() || info.isJunction() || info.isShortcut() || info.isAlias();
}
QString nameError(const QString &name) {
    if (name.trimmed().isEmpty()) return "名称不能为空";
    static const QRegularExpression bad(R"([/\\:*?"<>|\x00-\x1f])");
    if (name.contains(bad)) return "名称含有不能使用的字符";
    if (name.endsWith('.') || name.endsWith(' ')) return "名称结尾不能是点或空格";
    static const QRegularExpression reserved(R"(^(CON|PRN|AUX|NUL|CLOCK\$|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³])$)", QRegularExpression::CaseInsensitiveOption);
    if (reserved.match(name.section('.', 0, 0).trimmed()).hasMatch()) return "这是 Windows 保留名称";
    if (name.size() > 255 || name.toUtf8().size() > 255) return "名称太长了（最多 255 字节）";
    if (ignored(name)) return "这个名称留给隐藏文件、快捷方式或临时文件";
    return {};
}
void checkLength(const QString &absolute) {
#ifdef Q_OS_WIN
    if (absolute.size() > 32760) fail("资料路径太长了：" + absolute);
#else
    if (QFile::encodeName(absolute).size() >= PATH_MAX) fail("资料路径太长了：" + absolute);
#endif
}
QString relative(const QString &path) {
    if (QDir::isAbsolutePath(path)) fail("资料路径必须相对于“资料”文件夹");
    if (path.isEmpty()) return {};
    for (const auto &part : path.split('/')) {
        if (part == "." || part == "..") fail("资料路径不能含有 . 或 ..");
        if (const auto why = nameError(nfc(part)); !why.isEmpty()) fail("资料路径不合用：" + why);
    }
    return nfc(path);
}
QFileInfoList children(const QString &dir) {
    const QFileInfo info(dir);
    if (linked(info) || !info.isDir() || !info.isReadable()) fail("打不开文件夹：" + dir);
    return QDir(dir).entryInfoList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden | QDir::System, QDir::Unsorted);
}
QString resolve(const QString &root, const QString &path) {
    const auto rel = relative(path);
    checkLength(join(root, rel));
    if (linked(QFileInfo(root))) fail("“资料”文件夹不能是链接：" + root);
    auto at = root;
    if (rel.isEmpty()) return at;
    for (const auto &part : rel.split('/')) {
        auto next = join(at, part);
        QFileInfo info(next);
        if (!info.exists() && !linked(info) && QFileInfo(at).isDir()) {
            for (const auto &entry : children(at)) {
                if (nfc(entry.fileName()) != part) continue;
                if (next != join(at, part)) fail("同一位置有两个等价的名称：" + next);
                next = entry.filePath();
                info = entry;
            }
        }
        if (linked(info)) fail("资料路径不能经过链接：" + next);
        at = next;
    }
    checkLength(at);
    return at;
}
QString ensureRoot(const QString &root) {
    resolve(root, {});
    if (!QFileInfo(root).isDir() && !QDir().mkdir(root)) fail("建不了“资料”文件夹：" + root);
    return root;
}
QList<Entry> walk(const QString &root, bool bestEffort) {
    QList<Entry> entries;
    if (!QFileInfo(resolve(root, {})).exists()) return entries;
    QList<Entry> pending{{{}, QFileInfo(root)}};
    while (!pending.isEmpty()) {
        const auto dir = pending.takeLast();
        QFileInfoList entriesHere;
        try { entriesHere = children(dir.info.filePath()); }
        catch (const BankError &) { if (bestEffort) continue; throw; }
        QSet<QString> names;
        for (const auto &info : std::as_const(entriesHere)) {
            const auto name = nfc(info.fileName());
            if (!nameError(name).isEmpty() || linked(info) || (!info.isFile() && !info.isDir())) continue;
            if (names.contains(name)) {
                if (bestEffort) continue;
                fail("同一文件夹有两个等价的名称：" + info.filePath());
            }
            names.insert(name);
            checkLength(info.filePath());
            Entry entry{join(dir.path, name), info};
            entries << entry;
            if (info.isDir()) pending << entry;
        }
    }
    return entries;
}
QString kind(const QString &path) {
    static const QList<std::pair<QString, QStringList>> kinds{
        {"lesson", {"edudoc", "wsd"}}, {"word", {"docx", "doc"}}, {"pdf", {"pdf"}},
        {"slides", {"pptx", "ppt", "odp"}}, {"sheet", {"xlsx", "xls", "ods", "csv"}},
        {"picture", {"png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "svg", "heic", "avif"}},
        {"sketch", {"geosketch"}}, {"media", {"mp3", "wav", "m4a", "flac", "ogg", "aac", "mp4", "mov", "avi", "mkv", "webm"}},
        {"text", {"txt", "md", "rtf", "json", "xml", "html", "htm", "tex"}}
    };
    const auto suffix = QFileInfo(path).suffix().toLower();
    for (const auto &[name, suffixes] : kinds) if (suffixes.contains(suffix)) return name;
    return "other";
}
qint64 modified(const QFileInfo &info) { return info.lastModified(QTimeZone::UTC).toMSecsSinceEpoch(); }
QByteArray digest(const QFileInfo &info, const std::function<bool()> &running) {
    const auto path = info.filePath();
    const QFileInfo before(path);
    if (linked(before) || !before.isFile() || before.size() != info.size() || modified(before) != modified(info))
        fail("资料在读取前发生变化，请重新扫描：" + path);
    QFile in(path);
    if (!in.open(QFile::ReadOnly)) fail("读不了文件：" + path);
    QCryptographicHash hash(QCryptographicHash::Sha256);
    if (running) {
        QByteArray buffer(256 * 1024, Qt::Uninitialized);
        while (!in.atEnd()) {
            if (!running()) return {};
            const auto n = in.read(buffer.data(), buffer.size());
            if (n <= 0) fail("读不了文件：" + path);
            hash.addData(QByteArrayView(buffer.constData(), n));
        }
    } else if (!hash.addData(&in)) fail("读不了文件：" + path);
    const QFileInfo after(path);
    if (in.pos() != info.size() || !after.isFile() || linked(after) || after.size() != info.size() || modified(after) != modified(info))
        fail("资料在读取时发生变化，请重新扫描：" + path);
    return hash.result();
}
bool nameLess(const QString &a, const QString &b) {
    static thread_local const auto collator = [] {
        QCollator c(QLocale(QLocale::Chinese, QLocale::China));
        c.setNumericMode(true);
        c.setCaseSensitivity(Qt::CaseInsensitive);
        return c;
    }();
    const auto order = collator.compare(a, b);
    return order == 0 ? a < b : order < 0;
}
}

using namespace FileDisk;

namespace {
QString checkedName(const QString &name) {
    const auto clean = nfc(name);
    if (const auto why = nameError(clean); !why.isEmpty()) fail(why + "：" + name);
    return clean;
}
QString existingFolder(const Files &files, const QString &folder) {
    const QFileInfo info(files.place(folder));
    if (!info.isDir()) fail("找不到资料文件夹：" + info.filePath());
    return info.filePath();
}
QString fromDisk(const QString &root, const QString &path) { return nfc(QDir(root).relativeFilePath(path)); }
QString otherName(const QString &name, qint64 number, bool isDir) {
    const auto dot = isDir ? -1 : name.lastIndexOf('.');
    auto stem = dot < 0 ? name : name.left(dot);
    const auto suffix = dot < 0 ? QString() : name.mid(dot);
    const auto counter = QString(" (%1)").arg(number);
    while (!stem.isEmpty() && (stem + counter + suffix).toUtf8().size() > 255) {
        stem.chop(stem.back().isLowSurrogate() ? 2 : 1);
    }
    if (stem.isEmpty()) fail("重名后无法加上编号：" + name);
    return stem + counter + suffix;
}
struct CopyItem { QFileInfo source; QString path; bool isDir; };
struct CopyPlan {
    QList<CopyItem> items;
    QJsonArray skipped;
    qint64 files = 0, bytes = 0, free = 0, same = 0, renamed = 0;
};
struct Target {
    QString path;
    QFileInfo contents;
    bool isDir = false;
};
CopyPlan planCopy(const Files &files, const QStringList &sources, const QString &folder) {
    CopyPlan plan;
    const auto dest = existingFolder(files, folder);
    const auto actualDest = QFileInfo(dest).canonicalFilePath();
    const auto root = QFileInfo(files.root()).canonicalFilePath();
    const QStorageInfo disk(dest);
    if (!disk.isReady() || disk.bytesAvailable() < 0) fail("查不到目标磁盘的剩余空间");
    plan.free = disk.bytesAvailable();
    QHash<QString, QHash<QString, Target>> planned;
    auto skipped = [&](const QString &source, const QString &why) { plan.skipped << QJsonObject{{"path", source}, {"why", why}}; };
    QList<std::pair<QFileInfo, QString>> pending;
    for (auto it = sources.crbegin(); it != sources.crend(); ++it) {
        if (it->trimmed().isEmpty()) fail("来源路径不能为空");
        const QFileInfo source(*it);
        const auto actual = source.canonicalFilePath();
        const auto sourceParent = QFileInfo(source.absolutePath()).canonicalFilePath();
        const auto apparent = join(sourceParent, source.fileName());
        if (actual == root || below(actual, root) || apparent == root || below(apparent, root))
            fail("来源已经在“资料”里，请用移动整理：" + source.absoluteFilePath());
        if (source.isDir() && !actual.isEmpty() && (actual == actualDest || below(actualDest, actual)))
            fail("不能复制到来源文件夹里面：" + source.absoluteFilePath());
        pending << std::pair{QFileInfo(linked(source) || actual.isEmpty() ? source.absoluteFilePath() : actual), actualDest};
    }
    while (!pending.isEmpty()) {
        const auto [source, parent] = pending.takeLast();
        const auto name = nfc(source.fileName());
        const auto path = source.absoluteFilePath();
        if (linked(source)) { skipped(path, "不复制链接或快捷方式"); continue; }
        if (const auto why = nameError(name); !why.isEmpty()) { skipped(path, why); continue; }
        if ((!source.isFile() && !source.isDir()) || !source.isReadable()) { skipped(path, "读不了来源"); continue; }
        auto at = planned.find(parent);
        if (at == planned.end()) {
            QHash<QString, Target> entries;
            if (QFileInfo(parent).isDir()) {
                for (const auto &entry : children(parent)) {
                    const auto key = nfc(entry.fileName()).toCaseFolded();
                    const auto prior = entries.find(key);
                    if (prior != entries.end()) {
                        prior->contents = {};
                        prior->isDir = false;
                    } else {
                        const bool usable = !linked(entry) && !ignored(entry.fileName());
                        entries.insert(key, {entry.filePath(), usable ? entry : QFileInfo(), usable && entry.isDir()});
                    }
                }
            }
            at = planned.insert(parent, std::move(entries));
        }
        auto &entries = at.value();
        const auto existing = entries.constFind(name.toCaseFolded());
        if (source.isDir() && existing != entries.cend() && existing->isDir) {
            const auto into = existing->path;
            const auto childrenHere = children(path);
            for (auto it = childrenHere.crbegin(); it != childrenHere.crend(); ++it) pending << std::pair{*it, into};
            continue;
        }
        if (source.isFile() && existing != entries.cend() && existing->contents.isFile() && existing->contents.size() == source.size()) {
            try {
                if (digest(source) == digest(existing->contents)) {
                    ++plan.same;
                    skipped(path, "目标已有同名且内容相同的文件");
                    continue;
                }
            } catch (const BankError &e) { skipped(path, e.text); continue; }
        }
        auto chosen = name;
        for (qint64 n = 2; entries.contains(chosen.toCaseFolded()); ++n) chosen = otherName(name, n, source.isDir());
        const auto target = join(parent, chosen);
        checkLength(target);
        entries.insert(chosen.toCaseFolded(), {target, source, source.isDir()});
        plan.items << CopyItem{source, fromDisk(root, target), source.isDir()};
        if (source.isDir()) {
            const auto childrenHere = children(path);
            for (auto it = childrenHere.crbegin(); it != childrenHere.crend(); ++it) pending << std::pair{*it, target};
        } else {
            if (chosen != name) ++plan.renamed;
            ++plan.files;
            if (source.size() > std::numeric_limits<qint64>::max() - plan.bytes) fail("要复制的资料太大了");
            plan.bytes += source.size();
        }
    }
    return plan;
}

QByteArray copyBytes(const QFileInfo &source, QFileDevice &out, qint64 &done, qint64 total, const Files::Progress &progress) {
    const QFileInfo before(source.filePath());
    QFile in(before.filePath());
    if (linked(before) || !before.isFile() || before.size() != source.size() || modified(before) != modified(source) || !in.open(QFile::ReadOnly))
        fail("读不了来源文件，或文件已经变动：" + source.filePath());
    QCryptographicHash hash(QCryptographicHash::Sha256);
    QByteArray buffer(256 * 1024, Qt::Uninitialized);
    while (!in.atEnd()) {
        const auto n = in.read(buffer.data(), buffer.size());
        if (n <= 0) fail("读取来源文件失败：" + source.filePath());
        if (out.write(buffer.constData(), n) != n) fail("写入资料失败，请检查磁盘空间：" + source.fileName());
        hash.addData(QByteArrayView(buffer.constData(), n));
        done += n;
        if (progress && !progress(done, total)) return {};
    }
    if (source.size() == 0 && progress && !progress(done, total)) return {};
    const QFileInfo after(source.filePath());
    if (!after.isFile() || linked(after) || modified(after) != modified(source) || after.size() != source.size() ||
        !out.flush() || out.size() != source.size())
        fail("复制后的大小不对，或来源文件已变动：" + source.filePath());
    if (!out.setFileTime(source.lastModified(), QFileDevice::FileModificationTime))
        fail("保留不了资料的修改时间：" + source.fileName());
    return hash.result();
}

void exactChild(const QString &dir, const QString &name, const QString &except = {}) {
    for (const auto &info : children(dir)) {
        if (nfc(info.fileName()).toCaseFolded() != nfc(name).toCaseFolded()) continue;
        if (info.filePath() != except) fail("已经有同名文件或文件夹：“" + name + "”");
    }
}
QString renameDisk(const Files &files, const QString &from, const QString &folder, const QString &name, bool tree) {
    if (from.isEmpty()) fail("不能移动或改名整个“资料”文件夹");
    const QFileInfo source(files.place(from));
    if (tree ? !source.isDir() : !source.isFile()) fail("找不到要整理的资料：" + from);
    const auto base = existingFolder(files, folder);
    const auto old = source.canonicalFilePath(), dest = QFileInfo(base).canonicalFilePath();
    if (tree && (dest == old || below(dest, old))) fail("不能移到自己或下级文件夹里面");
    const auto target = join(dest, name);
    checkLength(target);
    const auto rel = fromDisk(files.root(), target);
    if (from == rel) return from;
    exactChild(dest, name, old);
    if (tree) for (const auto &entry : walk(old)) checkLength(join(target, entry.path));
    if (QFileInfo::exists(target)) {
        const auto temp = join(dest, ".改名-" + newUuid());
        checkLength(temp);
        if (!QDir().rename(old, temp)) fail("改不了名字：" + from);
        if (!QDir().rename(temp, target)) {
            if (!QDir().rename(temp, old)) fail("改名没有完成，原资料还在：" + temp);
            fail("改不了名字：" + from);
        }
    } else if (!QDir().rename(old, target)) fail("移动或改名失败：" + from);
    return rel;
}
}

QJsonObject Files::measure(const QStringList &sources, const QString &folder) const {
    const auto plan = planCopy(*this, sources, folder);
    return {{"files", plan.files}, {"bytes", plan.bytes}, {"free", plan.free}, {"same", plan.same}, {"renamed", plan.renamed}, {"skipped", plan.skipped}};
}
QJsonObject Files::copyIn(const QStringList &sources, const QString &folder, const Progress &progress) {
    const auto plan = planCopy(*this, sources, folder);
    if (plan.bytes > plan.free) fail("磁盘剩余空间不够，放不下这些资料");
    QJsonArray added;
    qint64 done = 0;
    bool stopped = progress && !progress(done, plan.bytes);
    for (const auto &item : plan.items) {
        if (stopped) break;
        const auto &source = item.source;
        const auto parent = existingFolder(*this, parentOf(item.path)), name = leaf(item.path);
        const auto where = join(parent, name);
        const QFileInfo target(where);
        if (target.exists() || linked(target)) fail("目标已经有同名资料：" + item.path);
        if (item.isDir) {
            if (!QDir().mkdir(where)) fail("建不了资料文件夹：" + item.path);
            bank.touch();
            Query(bank.db, "INSERT OR IGNORE INTO material_folders VALUES (?)").bind(item.path).run();
            continue;
        }
        QTemporaryFile out(join(parent, ".导入-XXXXXX.tmp"));
        if (!out.open()) fail("写不了资料文件夹：" + parent);
        const auto hash = copyBytes(source, out, done, plan.bytes, progress);
        if (hash.isEmpty()) { stopped = true; break; }
        out.close();
        if (existingFolder(*this, parentOf(item.path)) != parent) fail("目标文件夹在复制时发生变化");
        const QFileInfo finalTarget(where);
        if (finalTarget.exists() || linked(finalTarget)) fail("目标已经有同名资料：" + item.path);
        if (!out.rename(where)) fail("存不了复制好的资料：" + item.path);
        out.setAutoRemove(false);
        const QFileInfo copied(where);
        if (copied.size() != source.size()) fail("复制后的资料大小不对：" + item.path);
        added << record(item.path, copied.size(), modified(copied), hash);
    }
    return {{"added", added}, {"skipped", plan.skipped}, {"isStopped", stopped}};
}

qint64 Files::copyForReading(const QString &source, const QString &target, qint64 item, QString prepared,
                             QByteArray hash, const std::function<void(const QString &, const QByteArray &)> &remember,
                             const Progress &progress) {
    const auto rel = relative(target);
    const auto folder = parentOf(rel), parent = place(folder);
    const auto stage = join(parent, QString(".导入-%1.tmp").arg(item));
    const QFileInfo staging(stage);
    if (linked(staging)) fail("临时资料的位置被链接占用：" + stage);
    auto publish = [&](const QString &path) {
        const auto where = join(parent, leaf(path));
        checkLength(where);
        if (place(folder) != parent) fail("目标文件夹在复制时发生变化");
        if (!QFile::rename(stage, where)) {
            QFile::remove(stage);
            if (remember) remember({}, {});
            fail("存不了复制好的资料：" + path);
        }
        const QFileInfo copied(where);
        return record(path, copied.size(), modified(copied), hash);
    };
    if (!prepared.isEmpty()) {
        if (parentOf(prepared) != folder || hash.isEmpty()) fail("复制记录的位置不对");
        const QFileInfo final(place(prepared));
        if (final.isFile() && digest(final) == hash) {
            if (staging.exists()) QFile::remove(stage);
            return record(prepared, final.size(), modified(final), hash);
        }
        if (!final.exists() && staging.isFile() && digest(staging) == hash) return publish(prepared);
        if (remember) remember({}, {});
    }
    if (staging.exists() && !QFile::remove(stage)) fail("清理不了上次复制的临时文件：" + stage);
    if (progress && !progress(0, 0)) return 0;
    const QFileInfo info(source);
    const auto actual = info.canonicalFilePath();
    if (actual.isEmpty() || linked(info) || !info.isFile()) fail("读不了来源文件：" + source);
    const auto signature = digest(info, [&] { return !progress || progress(0, info.size()); });
    if (signature.isEmpty()) return 0;
    if (below(actual, directory)) {
        const auto inside = fromDisk(directory, actual);
        if (QFileInfo(place(inside)).canonicalFilePath() != actual) fail("原卷路径已经变动");
        return record(inside, info.size(), modified(info), signature);
    }
    {
        Query same(bank.db, "SELECT id, path, size, modified FROM material_files WHERE missing = 0 AND hash = ? ORDER BY id");
        same.bind(signature);
        while (same.next()) {
            try {
                const QFileInfo existing(place(same.text(1)));
                if (existing.isFile() && existing.size() == same.number(2) && modified(existing) == same.number(3))
                    return same.number(0);
            } catch (const BankError &) {}
        }
    }
    if (!QDir().mkpath(parent)) fail("建不了资料文件夹：" + folder);
    QFile out(stage);
    if (!out.open(QFile::WriteOnly | QFile::NewOnly)) fail("写不了资料文件夹：" + folder);
    bool recoverable = false;
    try {
        qint64 done = 0;
        hash = copyBytes(info, out, done, info.size(), progress);
        out.close();
        if (hash.isEmpty()) { QFile::remove(stage); return 0; }
        if (hash != signature) fail("复制时来源文件的内容变了：" + source);
        QString name = leaf(rel);
        if (!readingNames.contains(parent)) {
            auto &names = readingNames[parent];
            for (const auto &entry : children(parent)) names.insert(nfc(entry.fileName()).toCaseFolded());
        }
        auto &occupied = readingNames[parent];
        for (qint64 n = 2; occupied.contains(name.toCaseFolded()) || QFileInfo::exists(join(parent, name)); ++n)
            name = otherName(leaf(rel), n, false);
        occupied.insert(name.toCaseFolded());
        prepared = join(folder, name);
        if (item) {
            if (!remember) fail("缺少复制进度的记录");
            remember(prepared, hash);
            recoverable = true;
        }
        return publish(prepared);
    } catch (...) {
        out.close();
        if (!recoverable) QFile::remove(stage);
        throw;
    }
}

QString Files::makeFolder(const QString &parent, const QString &name) {
    const auto base = existingFolder(*this, parent), clean = checkedName(name);
    exactChild(base, clean);
    const auto target = join(base, clean);
    checkLength(target);
    if (!QDir().mkdir(target)) fail("建不了资料文件夹：" + clean);
    bank.touch();
    const auto path = fromDisk(directory, target);
    Query(bank.db, "INSERT OR IGNORE INTO material_folders VALUES (?)").bind(path).run();
    return path;
}
QString Files::renameFolder(const QString &path, const QString &name) {
    const auto from = relative(path);
    const auto to = renameDisk(*this, from, parentOf(from), checkedName(name), true);
    if (from != to) relocate(from, to, true);
    return to;
}
QString Files::rename(qint64 id, const QString &name) {
    const auto info = file(id);
    if (info["isMissing"].toBool()) fail("这份资料不在磁盘上");
    const auto from = info["path"].toString();
    const auto to = renameDisk(*this, from, parentOf(from), checkedName(name), false);
    if (from != to) relocate(from, to, false);
    return to;
}
void Files::move(const Ids &ids, const QString &folder) {
    existingFolder(*this, folder);
    QSet<qint64> done;
    for (auto id : ids) {
        if (done.contains(id)) continue;
        done.insert(id);
        const auto info = file(id);
        if (info["isMissing"].toBool()) fail("这份资料不在磁盘上");
        const auto from = info["path"].toString();
        const auto to = renameDisk(*this, from, folder, leaf(from), false);
        if (from != to) relocate(from, to, false);
    }
}
QString Files::moveFolder(const QString &path, const QString &folder) {
    const auto from = relative(path);
    const auto to = renameDisk(*this, from, folder, leaf(from), true);
    if (from != to) relocate(from, to, true);
    return to;
}

std::function<bool(const QString &)> Files::toTrash;
void Files::trash(const Ids &ids) {
    QSet<qint64> done;
    for (auto id : ids) {
        if (done.contains(id)) continue;
        done.insert(id);
        const auto info = file(id);
        const auto path = info["path"].toString(), absolute = place(path);
        if (info["isMissing"].toBool() || !QFileInfo(absolute).isFile()) fail("这份资料不在磁盘上");
        if (!(toTrash ? toTrash(absolute) : QFile::moveToTrash(absolute))) fail("移不到废纸篓，资料还在原处：" + path);
        relocate(path, {}, false);
    }
}
void Files::trashFolder(const QString &path) {
    if (path.isEmpty()) fail("不能丢掉整个“资料”文件夹");
    const auto rel = relative(path), absolute = existingFolder(*this, rel);
    if (!(toTrash ? toTrash(absolute) : QFile::moveToTrash(absolute))) fail("移不到废纸篓，文件夹还在原处：" + rel);
    relocate(rel, {}, true);
}
