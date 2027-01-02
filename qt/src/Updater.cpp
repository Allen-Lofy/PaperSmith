#include "Updater.h"
#include "Storage.h"
#include "SystemFileParts.h"
#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QDirIterator>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>
#include <QProcess>
#include <QSaveFile>
#include <QThread>
#include <QUuid>
#include <algorithm>
#include <cerrno>
#include <cstring>
#ifdef Q_OS_WIN
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <csignal>
#include <cstdio>
#include <unistd.h>
#endif

namespace {

constexpr int kMaxRedirects = 3;
constexpr int kCheckIdleSec = 20;
constexpr int kDownloadIdleSec = 30;

QList<QPair<QByteArray, QByteArray>> apiHeaders() {
    return {{"User-Agent", "EduPaper"}, {"Accept", "application/vnd.github+json"}};
}

QList<QPair<QByteArray, QByteArray>> downloadHeaders() {
    return {{"User-Agent", "EduPaper"}, {"Accept", "application/octet-stream"}};
}

bool hostMatchesRule(const QString &host, const QString &rule) {
    const QString h = host.toLower();
    const QString r = rule.trimmed().toLower();
    if (h.isEmpty() || r.isEmpty()) return false;
    if (r.startsWith("*.")) {
        const QString suffix = r.mid(1); // 包含前导点 ".githubusercontent.com"
        return h.size() > suffix.size() && h.endsWith(suffix);
    }
    return h == r;
}

bool probeWritableDir(const QString &dirPath) {
    const QFileInfo info(dirPath);
    if (!info.exists() || !info.isDir()) return false;
    const QString probe = QDir(dirPath).filePath(".edupaper-write-" + QUuid::createUuid().toString(QUuid::WithoutBraces));
    QFile f(probe);
    if (!f.open(QIODevice::WriteOnly | QIODevice::NewOnly)) return false;
    const bool wrote = f.write("1", 1) == 1;
    f.close();
    QFile::remove(probe);
    return wrote;
}

/// 正在更新时别的窗口不清理、也不再更新一次。程序没了锁自动失效
std::unique_ptr<QLockFile> lockUpdate(int waitMs) {
    QDir().mkpath(Storage::path(""));
    auto lock = std::make_unique<QLockFile>(Storage::path("更新.lock"));
    lock->setStaleLockTime(0);
    return lock->tryLock(waitMs) ? std::move(lock) : nullptr;
}

bool writeTextFile(const QString &path, const QString &text) {
    QDir().mkpath(QFileInfo(path).path());
    QSaveFile f(path);
    const QByteArray bytes = text.toUtf8();
    return f.open(QIODevice::WriteOnly) && f.write(bytes) == bytes.size() && f.commit();
}

bool removePath(const QString &path) {
    const QFileInfo info(path);
    if (!info.exists() && !info.isSymLink()) return true;
    if (info.isDir() && !info.isSymLink()) return QDir(path).removeRecursively();
    return QFile::remove(path);
}

bool moveFileCross(const QString &from, const QString &to, QString *error) {
    if (!QDir().mkpath(QFileInfo(to).path())) {
        if (error) *error = "建不出备份目录";
        return false;
    }
    if (QFile::exists(to) && !QFile::remove(to)) {
        if (error) *error = "清理旧备份失败";
        return false;
    }
    // Windows 上旧进程刚退出时句柄可能短暂未释放
    for (int attempt = 0; attempt < 20; ++attempt) {
        if (QFile::rename(from, to)) return true;
        if (QFile::copy(from, to)) {
            if (QFile::remove(from)) return true;
            QFile::remove(to);
        }
        QThread::msleep(100);
    }
    if (error) *error = "移动文件失败：" + QFileInfo(from).fileName();
    return false;
}

bool copyFileWithRetry(const QString &from, const QString &to, QString *error) {
    if (!QDir().mkpath(QFileInfo(to).path())) {
        if (error) *error = "建不出目标目录";
        return false;
    }
    const qint64 want = QFileInfo(from).size();
    for (int attempt = 0; attempt < 20; ++attempt) {
        if (QFile::exists(to)) QFile::remove(to);
        if (QFile::copy(from, to) && QFileInfo(to).size() == want) return true;
        QThread::msleep(100);
    }
    if (error) *error = "复制文件失败：" + QFileInfo(from).fileName();
    return false;
}

bool moveMacBundle(const QString &from, const QString &to, QString *error) {
    if (!QDir().mkpath(QFileInfo(to).path())) {
        if (error) *error = "建不出目标目录";
        return false;
    }
    if (QFileInfo::exists(to) && !removePath(to)) {
        if (error) *error = "清理目标位置失败";
        return false;
    }
#ifndef Q_OS_WIN
    const QByteArray src = QFile::encodeName(from);
    const QByteArray dst = QFile::encodeName(to);
    if (::rename(src.constData(), dst.constData()) == 0) return true;
    if (errno == EXDEV) {
        QProcess proc;
        proc.start("/usr/bin/ditto", {from, to});
        if (proc.waitForFinished(120000) && proc.exitStatus() == QProcess::NormalExit && proc.exitCode() == 0) {
            removePath(from);
            return true;
        }
        removePath(to);
    }
#else
    if (QDir().rename(from, to)) return true;
#endif
    if (error) *error = "移动程序包失败";
    return false;
}

bool defaultLaunchTarget(const QString &target, bool isMac) {
    if (isMac) {
#ifdef Q_OS_MACOS
        if (QProcess::startDetached("/usr/bin/open", {"-n", target})) return true;
#endif
        return QProcess::startDetached(target + "/Contents/MacOS/EduPaper", {});
    }
    return QProcess::startDetached(QDir(target).filePath("EduPaper.exe"), {}, target);
}

QString macBundleFromExecutable(const QString &exePath) {
    QDir dir(QFileInfo(exePath).absolutePath());
    if (dir.dirName() == "MacOS" && dir.cdUp() && dir.dirName() == "Contents" && dir.cdUp() && dir.dirName().endsWith(".app")) {
        return dir.absolutePath();
    }
    return {};
}

bool parseMacPlist(const QString &plistPath, QString &bundleId, QString &shortVersion, QString *error) {
    QProcess proc;
    proc.start("/usr/bin/plutil", {"-convert", "json", "-o", "-", plistPath});
    if (!proc.waitForFinished(15000) || proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
        if (error) *error = "读不出新版的 Info.plist";
        return false;
    }
    const auto doc = QJsonDocument::fromJson(proc.readAllStandardOutput());
    if (!doc.isObject()) {
        if (error) *error = "新版的 Info.plist 格式不对";
        return false;
    }
    const auto obj = doc.object();
    bundleId = obj["CFBundleIdentifier"].toString();
    shortVersion = obj["CFBundleShortVersionString"].toString();
    return true;
}

} // namespace

Updater::Updater(QObject *parent)
    : QObject(parent), cfg(loadConfig()), curVer(currentVersion()) {
#ifdef Q_OS_MACOS
    macMode = true;
#else
    macMode = false;
#endif
    reloadState();
}

Updater::~Updater() {
    cancelAll();
}

QString Updater::currentVersion() {
#ifdef EDUPAPER_VERSION
    return QStringLiteral(EDUPAPER_VERSION);
#else
    return QStringLiteral("0.1.0");
#endif
}

Updater::Config Updater::loadConfig(const QString &path) {
    Config out;
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return out;
    const auto obj = QJsonDocument::fromJson(f.readAll()).object();
    out.url = obj["url"].toString();
    out.page = obj["page"].toString();
    for (const QJsonValue v : obj["hosts"].toArray()) {
        const auto h = v.toString().trimmed();
        if (!h.isEmpty()) out.hosts << h;
    }
    out.intervalHours = std::max(1, obj["intervalHours"].toInt(24));
    out.delaySeconds = std::max(0, obj["delaySeconds"].toInt(5));
    return out;
}

QList<quint64> Updater::parseVersion(const QString &text, QString *normalized) {
    QString s = text.trimmed();
    if (s.startsWith('v') || s.startsWith('V')) s.remove(0, 1);
    if (s.isEmpty()) return {};
    const auto parts = s.split('.');
    if (parts.isEmpty() || parts.size() > 8) return {};
    QList<quint64> nums;
    nums.reserve(parts.size());
    for (const auto &p : parts) {
        if (p.isEmpty()) return {};
        for (const QChar c : p) {
            if (c < '0' || c > '9') return {};
        }
        bool ok = false;
        const quint64 v = p.toULongLong(&ok);
        if (!ok) return {};
        nums << v;
    }
    if (normalized) *normalized = s;
    return nums;
}

int Updater::compareVersions(const QString &a, const QString &b) {
    const auto va = parseVersion(a);
    const auto vb = parseVersion(b);
    if (va.isEmpty() || vb.isEmpty()) return 0;
    const qsizetype n = std::max(va.size(), vb.size());
    for (qsizetype i = 0; i < n; ++i) {
        const quint64 x = i < va.size() ? va[i] : 0;
        const quint64 y = i < vb.size() ? vb[i] : 0;
        if (x < y) return -1;
        if (x > y) return 1;
    }
    return 0;
}

bool Updater::isNewer(const QString &remote, const QString &current) {
    if (parseVersion(remote).isEmpty() || parseVersion(current).isEmpty()) return false;
    return compareVersions(remote, current) > 0;
}

bool Updater::isAllowedUrl(const QUrl &url, const Config &config, QString *reason) {
    auto fail = [&](const QString &msg) { if (reason) *reason = msg; return false; };
    if (!url.isValid() || url.isRelative()) return fail("下载地址无效");
    const QString scheme = url.scheme().toLower();
    const QString host = url.host().toLower();
    if (host.isEmpty()) return fail("下载地址缺少主机名");
    const bool isLoopback = (host == "127.0.0.1" || host == "localhost");
    if (scheme != "https") {
        if (!(config.allowLoopbackHttp && scheme == "http" && isLoopback)) {
            return fail("只允许通过 HTTPS 下载");
        }
    }
    for (const auto &rule : config.hosts) {
        if (hostMatchesRule(host, rule)) return true;
    }
    return fail("不允许跳转到该主机：" + host);
}

Updater::ParseStatus Updater::parseRelease(const QByteArray &json, const QString &currentVer,
                                           const Config &config, bool isMac, Release &out, QString *error) {
    out = {};
    auto fail = [&](const QString &msg) { if (error) *error = msg; return ParseStatus::Error; };
    QJsonParseError pe;
    const auto doc = QJsonDocument::fromJson(json, &pe);
    if (pe.error != QJsonParseError::NoError || !doc.isObject()) return fail("更新信息格式看不懂");

    const auto obj = doc.object();
    if (obj["draft"].toBool() || obj["prerelease"].toBool()) return ParseStatus::UpToDate;

    const QString tag = obj["tag_name"].toString();
    QString normVer;
    if (parseVersion(tag, &normVer).isEmpty()) return fail("更新信息里的版本号无效");
    if (!isNewer(normVer, currentVer)) return ParseStatus::UpToDate;

    const QString plat = isMac ? QStringLiteral("Mac") : QStringLiteral("Windows");
    const QString wantName = QString("EduPaper-%1-%2.zip").arg(normVer, plat);
    const QString wantAlt = normVer.count('.') == 1 ? QString("EduPaper-%1.0-%2.zip").arg(normVer, plat) : QString();

    const QJsonArray assets = obj["assets"].toArray();
    QJsonObject matched;
    for (const QJsonValue v : assets) {
        const auto a = v.toObject();
        const QString name = a["name"].toString();
        if (name == wantName || (!wantAlt.isEmpty() && name == wantAlt)) {
            matched = a;
            break;
        }
    }
    if (matched.isEmpty()) return fail(QString("新版 %1 没有提供当前系统的安装包").arg(normVer));

    const QString dlUrl = matched["browser_download_url"].toString();
    QString urlErr;
    if (!isAllowedUrl(QUrl(dlUrl), config, &urlErr)) return fail("安装包地址不可信：" + urlErr);

    const qint64 size = matched["size"].toInteger(0);
    if (size <= 0) return fail("安装包大小信息无效");

    const QString digest = matched["digest"].toString().trimmed();
    if (!digest.startsWith("sha256:", Qt::CaseInsensitive)) return fail("新版缺少校验值，不能自动安装");
    const QString hex = digest.mid(7).toLower();
    if (hex.size() != 64) return fail("新版校验值格式不对，不能自动安装");
    for (const QChar c : hex) {
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return fail("新版校验值格式不对，不能自动安装");
    }

    out.version = normVer;
    out.notes = obj["body"].toString();
    out.assetName = matched["name"].toString();
    out.downloadUrl = dlUrl;
    out.sha256 = hex;
    out.size = size;
    return ParseStatus::Available;
}

QString Updater::sha256Of(const QByteArray &bytes) {
    return QString::fromLatin1(QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex()).toLower();
}

bool Updater::verifyPayload(const QByteArray &bytes, const Release &release, QString *error) {
    auto fail = [&](const QString &msg) { if (error) *error = msg; return false; };
    if (release.sha256.size() != 64) return fail("缺少校验值，不能安装");
    if (release.size <= 0) return fail("安装包大小无效，不能安装");
    if (bytes.size() != release.size) return fail("下载的文件大小对不上，已取消安装");
    if (sha256Of(bytes) != release.sha256.toLower()) return fail("下载的文件校验值对不上，已取消安装");
    return true;
}

QString Updater::currentInstallTarget() {
#ifdef Q_OS_MACOS
    return macBundleFromExecutable(QCoreApplication::applicationFilePath());
#else
    return QCoreApplication::applicationDirPath();
#endif
}

bool Updater::canReplaceInPlace(const QString &targetPath, bool isMac, QString *reason) {
    auto fail = [&](const QString &msg) { if (reason) *reason = msg; return false; };
    if (targetPath.isEmpty()) return fail("当前运行位置不支持原地更新，请手动下载新版。");
    if (isMac) {
        if (targetPath.contains("/AppTranslocation/")) {
            return fail("程序正在压缩包临时位置运行，请先移到“应用程序”文件夹后再更新，或手动下载新版。");
        }
        const QFileInfo info(targetPath);
        if (!targetPath.endsWith(".app") || !info.exists() || !info.isDir()) {
            return fail("当前运行位置不支持原地更新，请手动下载新版。");
        }
        const QString parentDir = info.absolutePath();
        if (!probeWritableDir(parentDir)) {
            return fail("程序所在位置没有写入权限（或在只读位置），无法原地更新，请手动下载新版。");
        }
#ifndef Q_OS_WIN
        if (::access(QFile::encodeName(targetPath).constData(), W_OK) != 0) {
            return fail("没有修改当前程序的权限，无法原地更新，请手动下载新版。");
        }
#endif
        return true;
    }
    const QFileInfo info(targetPath);
    if (!info.exists() || !info.isDir() || !probeWritableDir(targetPath)) {
        return fail("程序所在文件夹写不进去，无法原地更新，请手动下载新版。");
    }
    return true;
}

bool Updater::extractAndVerify(const QString &zipPath, const QString &destDir, const QString &expectedVersion,
                               bool isMac, QString &stagedPath, QString *error) {
    stagedPath.clear();
    auto fail = [&](const QString &msg) { if (error) *error = msg; return false; };
    if (!QFileInfo::exists(zipPath)) return fail("找不到下载的压缩包");

    removePath(destDir);
    if (!QDir().mkpath(destDir)) return fail("建不出解压目录");

    if (isMac) {
        // 先核对压缩包条目路径，防止路径越界
        if (!SystemFile::checkZipPaths(zipPath, false, error)) return false;
        QProcess ditto;
        ditto.start("/usr/bin/ditto", {"-x", "-k", zipPath, destDir});
        if (!ditto.waitForFinished(120000) || ditto.exitStatus() != QProcess::NormalExit || ditto.exitCode() != 0) {
            return fail("解压新版失败");
        }
        QString appPath = QDir(destDir).filePath("EduPaper.app");
        if (!QFileInfo(appPath).isDir()) appPath = QDir(destDir).filePath("EduPaper/EduPaper.app");
        if (!QFileInfo(appPath).isDir()) return fail("压缩包里找不到 EduPaper.app");
        if (!QFileInfo(appPath + "/Contents/MacOS/EduPaper").isFile()) return fail("新版程序不完整");

        QProcess sign;
        sign.start("/usr/bin/codesign", {"--verify", "--deep", "--strict", appPath});
        if (!sign.waitForFinished(60000) || sign.exitStatus() != QProcess::NormalExit || sign.exitCode() != 0) {
            return fail("新版签名验证未通过，已取消安装");
        }

        QString bundleId, plistVer;
        if (!parseMacPlist(appPath + "/Contents/Info.plist", bundleId, plistVer, error)) return false;
        if (bundleId != "app.edupaper") return fail("新版程序标识不对，已取消安装");
        if (parseVersion(plistVer).isEmpty() || compareVersions(plistVer, expectedVersion) != 0) {
            return fail("新版版本号与发布信息不一致，已取消安装");
        }
        stagedPath = appPath;
        return true;
    }

    if (!SystemFile::extractZip(zipPath, destDir, error)) return false;
    QString payloadDir = destDir;
    if (!QFileInfo(QDir(payloadDir).filePath("EduPaper.exe")).isFile()) {
        const QString nested = QDir(destDir).filePath("EduPaper");
        if (QFileInfo(QDir(nested).filePath("EduPaper.exe")).isFile()) payloadDir = nested;
    }
    for (const auto &rel : {"EduPaper.exe", "CoreAPI.dll", "platforms/qwindows.dll"}) {
        const QFileInfo fi(QDir(payloadDir).filePath(rel));
        if (!fi.exists() || !fi.isFile() || fi.isSymLink()) {
            return fail(QString("新版缺少必需文件：%1").arg(rel));
        }
    }
    stagedPath = payloadDir;
    return true;
}

bool Updater::launchFinisher(const LaunchPlan &plan, QString *error) {
    if (plan.isEmpty()) {
        if (error) *error = "缺少新程序路径";
        return false;
    }
    const QStringList args{"--finish-update", plan.oldTarget, QString::number(QCoreApplication::applicationPid())};
    if (!QProcess::startDetached(plan.executable, args, QFileInfo(plan.executable).absolutePath())) {
        if (error) *error = "无法启动新程序完成安装";
        return false;
    }
    return true;
}

bool Updater::waitForProcessExit(qint64 pid, int timeoutMs) {
    if (pid <= 0) return true;
#ifdef Q_OS_WIN
    HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, static_cast<DWORD>(pid));
    if (!h) return GetLastError() == ERROR_INVALID_PARAMETER;
    const DWORD r = WaitForSingleObject(h, static_cast<DWORD>(std::max(0, timeoutMs)));
    CloseHandle(h);
    return r == WAIT_OBJECT_0;
#else
    QElapsedTimer timer;
    timer.start();
    for (;;) {
        if (::kill(static_cast<pid_t>(pid), 0) != 0 && errno == ESRCH) return true;
        if (timer.elapsed() >= timeoutMs) return false;
        QThread::msleep(50);
    }
#endif
}

bool Updater::performReplace(const QString &stagedPath, const QString &oldTarget, const QString &backupDir,
                             const QString &failureFile, bool isMac, QString *error, const ReplaceHooks &hooks) {
    auto launch = [&](const QString &target) {
        return hooks.launch ? hooks.launch(target) : defaultLaunchTarget(target, isMac);
    };
    auto shouldFail = [&](const QString &step) {
        return hooks.failAt && hooks.failAt(step);
    };
    auto recordFail = [&](const QString &msg) {
        if (error) *error = msg;
        if (!failureFile.isEmpty()) writeTextFile(failureFile, msg);
    };

    if (isMac) {
        const QString backupApp = QDir(backupDir).filePath("EduPaper.app");
        QString err;
        if (shouldFail("backup") || !moveMacBundle(oldTarget, backupApp, &err)) {
            recordFail(err.isEmpty() ? "备份旧版程序失败" : err);
            launch(oldTarget);
            return false;
        }
        if (shouldFail("place") || !moveMacBundle(stagedPath, oldTarget, &err)) {
            removePath(oldTarget);
            const QString result = moveMacBundle(backupApp, oldTarget, nullptr) ? "，已恢复旧版" : "，旧版留在 " + backupApp;
            recordFail((err.isEmpty() ? "放入新版程序失败" : err) + result);
            launch(oldTarget);
            return false;
        }
        if (shouldFail("launch") || !launch(oldTarget)) {
            removePath(oldTarget);
            const QString result = moveMacBundle(backupApp, oldTarget, nullptr) ? "，已恢复旧版" : "，旧版留在 " + backupApp;
            recordFail("启动新版程序失败" + result);
            launch(oldTarget);
            return false;
        }
        return true;
    }

    // Windows：只替换压缩包里有的文件，用户自己的文件不动不删
    QStringList files;
    QDirIterator it(stagedPath, QDir::Files | QDir::NoDotAndDotDot, QDirIterator::Subdirectories);
    const QDir stagedRoot(stagedPath);
    while (it.hasNext()) {
        it.next();
        files << stagedRoot.relativeFilePath(it.filePath());
    }
    std::sort(files.begin(), files.end());
    if (files.isEmpty()) {
        recordFail("新版程序目录是空的");
        launch(oldTarget);
        return false;
    }

    removePath(backupDir);
    if (!QDir().mkpath(backupDir)) {
        recordFail("建不出备份目录");
        launch(oldTarget);
        return false;
    }

    QStringList backedUp;
    QStringList placed;
    QStringList createdDirs;

    auto ensureDirTracked = [&](const QString &dirPath) -> bool {
        if (QDir(dirPath).exists()) return true;
        // 记下新建的空目录，回滚时只删空目录，不碰用户原有目录
        QStringList toCreate;
        QString cur = QDir::cleanPath(dirPath);
        const QString base = QDir::cleanPath(oldTarget);
        while (!QDir(cur).exists() && cur.startsWith(base + "/")) {
            toCreate.prepend(cur);
            cur = QFileInfo(cur).path();
        }
        if (!QDir().mkpath(dirPath)) return false;
        for (const auto &d : toCreate) createdDirs << d;
        return true;
    };

    auto rollback = [&](const QString &msg) {
        bool restored = true;
        for (const auto &rel : placed) QFile::remove(QDir(oldTarget).filePath(rel));
        for (qsizetype i = backedUp.size() - 1; i >= 0; --i) {
            const QString &rel = backedUp[i];
            if (!moveFileCross(QDir(backupDir).filePath(rel), QDir(oldTarget).filePath(rel), nullptr)) restored = false;
        }
        for (qsizetype i = createdDirs.size() - 1; i >= 0; --i) QDir().rmdir(createdDirs[i]);
        recordFail(msg + (restored ? "，已恢复旧版" : "，旧版的文件留在 " + backupDir));
        launch(oldTarget);
    };

    QString err;
    for (const auto &rel : files) {
        const QString oldFile = QDir(oldTarget).filePath(rel);
        if (!QFileInfo::exists(oldFile)) continue;
        // 同名的是文件夹，只能是用户自己放的，不动它
        if (QFileInfo(oldFile).isDir()) {
            rollback("有个文件夹和新版的文件同名：" + rel);
            return false;
        }
        if (shouldFail("backup:" + rel) || shouldFail("backup") ||
            !moveFileCross(oldFile, QDir(backupDir).filePath(rel), &err)) {
            rollback((err.isEmpty() ? "备份旧文件失败" : err));
            return false;
        }
        backedUp << rel;
    }

    for (const auto &rel : files) {
        const QString srcFile = QDir(stagedPath).filePath(rel);
        const QString dstFile = QDir(oldTarget).filePath(rel);
        if (shouldFail("place:" + rel) || shouldFail("place") ||
            !ensureDirTracked(QFileInfo(dstFile).path()) ||
            !copyFileWithRetry(srcFile, dstFile, &err)) {
            rollback((err.isEmpty() ? "写入新文件失败" : err));
            return false;
        }
        placed << rel;
    }

    if (shouldFail("launch") || !launch(oldTarget)) {
        rollback("启动新版程序失败");
        return false;
    }
    return true;
}

int Updater::runFinishUpdate(const QStringList &args) {
    if (args.size() < 4 || args[1] != "--finish-update") return 1;
    const QString oldTarget = args[2];
    const qint64 oldPid = args[3].toLongLong();
    const QString failureFile = Storage::isOn() ? Storage::path("更新/失败.txt") : QString();
    const QString backupDir = Storage::isOn() ? Storage::path("更新/备份") : QDir::tempPath() + "/EduPaper-更新备份";
#ifdef Q_OS_MACOS
    const bool isMac = true;
    const QString stagedPath = macBundleFromExecutable(QCoreApplication::applicationFilePath());
#else
    const bool isMac = false;
    const QString stagedPath = QCoreApplication::applicationDirPath();
#endif
    if (stagedPath.isEmpty() || oldTarget.isEmpty()) {
        if (!failureFile.isEmpty()) writeTextFile(failureFile, "更新参数不完整");
        return 1;
    }
    if (!waitForProcessExit(oldPid, 30000)) {
        if (!failureFile.isEmpty()) writeTextFile(failureFile, "旧程序等待退出超时，未替换");
        return 1;
    }
    const auto lock = Storage::isOn() ? lockUpdate(5000) : nullptr;
    if (Storage::isOn() && !lock) {
        writeTextFile(failureFile, "另一个 EduPaper 窗口正在更新");
        defaultLaunchTarget(oldTarget, isMac);
        return 1;
    }
    QString err;
    return performReplace(stagedPath, oldTarget, backupDir, failureFile, isMac, &err) ? 0 : 1;
}

QString Updater::consumeFailureNote() {
    if (!Storage::isOn()) return {};
    const QString file = Storage::path("更新/失败.txt");
    QFile f(file);
    if (!f.exists()) return {};
    QString text;
    if (f.open(QIODevice::ReadOnly)) text = QString::fromUtf8(f.readAll()).trimmed();
    f.close();
    QFile::remove(file);
    return text;
}

void Updater::cleanupStaging() {
    if (!Storage::isOn()) return;
    const QString dirPath = Storage::path("更新");
    if (!QFileInfo::exists(dirPath)) return;
    const auto lock = lockUpdate(0);
    if (!lock) return;
    QDir dir(dirPath);
    if (!dir.exists()) return;
    for (const auto &info : dir.entryInfoList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden)) {
        if (info.fileName() == "失败.txt") continue;
        removePath(info.filePath());
    }
    // 空了就顺手删掉目录
    if (dir.entryList(QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden).isEmpty()) {
        QDir().rmdir(dirPath);
    }
}

QString Updater::installTarget() const {
    return targetOverride.isEmpty() ? currentInstallTarget() : targetOverride;
}

void Updater::reloadState() {
    st = State{};
    if (!Storage::isOn()) return;
    QFile f(Storage::path("更新.json"));
    if (!f.open(QIODevice::ReadOnly)) return;
    const auto obj = QJsonDocument::fromJson(f.readAll()).object();
    if (obj["autoCheck"].isBool()) st.autoCheck = obj["autoCheck"].toBool();
    if (obj["lastCheck"].isDouble()) st.lastCheck = obj["lastCheck"].toInteger(0);
    if (obj["skippedVersion"].isString()) st.skippedVersion = obj["skippedVersion"].toString();
}

void Updater::saveState() {
    if (!Storage::isOn()) return;
    const QJsonObject obj{
        {"autoCheck", st.autoCheck},
        {"lastCheck", st.lastCheck},
        {"skippedVersion", st.skippedVersion},
    };
    const QString file = Storage::path("更新.json");
    QDir().mkpath(QFileInfo(file).path());
    QSaveFile f(file);
    const QByteArray bytes = QJsonDocument(obj).toJson();
    if (f.open(QIODevice::WriteOnly) && f.write(bytes) == bytes.size()) f.commit();
}

void Updater::setAutoCheck(bool on) {
    st.autoCheck = on;
    saveState();
}

void Updater::skipVersion(const QString &version) {
    st.skippedVersion = version;
    saveState();
    if (latest.version == version) latest = {};
}

void Updater::sendWithRedirects(const QString &url, const QList<QPair<QByteArray, QByteArray>> &headers,
                                int hops, int idleSec,
                                std::function<void(const Web::Reply &)> done,
                                std::function<void(const QByteArray &)> progress) {
    QString urlErr;
    const QUrl parsed(url);
    if (!isAllowedUrl(parsed, cfg, &urlErr)) {
        done(Web::Reply{0, {}, urlErr});
        return;
    }
    req = Web::send(
        url, headers, {}, idleSec, this,
        [this, url, headers, hops, idleSec, done = std::move(done), progress](const Web::Reply &reply) mutable {
            req.reset();
            const bool isCrossBlocked = (reply.status == 0 && !reply.location.isEmpty());
            const bool isHttpRedir = (reply.status == 301 || reply.status == 302 || reply.status == 303 ||
                                      reply.status == 307 || reply.status == 308) && !reply.location.isEmpty();
            if (isCrossBlocked || isHttpRedir) {
                if (hops >= kMaxRedirects) {
                    done(Web::Reply{0, {}, QStringLiteral("跳转次数过多")});
                    return;
                }
                const QUrl next = QUrl(url).resolved(QUrl(reply.location));
                QString reason;
                if (!isAllowedUrl(next, cfg, &reason)) {
                    done(Web::Reply{0, {}, reason});
                    return;
                }
                sendWithRedirects(QString::fromLatin1(next.toEncoded()), headers, hops + 1, idleSec, std::move(done), std::move(progress));
                return;
            }
            done(reply);
        },
        progress);
}

void Updater::checkAuto(qint64 nowEpoch) {
    if (!Storage::isOn() || downloading) return;
    reloadState();
    if (!st.autoCheck) return;
    const qint64 now = nowEpoch > 0 ? nowEpoch : QDateTime::currentSecsSinceEpoch();
    const qint64 intervalSec = qint64(cfg.intervalHours) * 3600;
    if (st.lastCheck > 0 && now >= st.lastCheck && now - st.lastCheck < intervalSec) return;
    beginCheck(false, now);
}

void Updater::checkManual(qint64 nowEpoch) {
    if (downloading) return;
    reloadState();
    const qint64 now = nowEpoch > 0 ? nowEpoch : QDateTime::currentSecsSinceEpoch();
    beginCheck(true, now);
}

void Updater::beginCheck(bool isManual, qint64 nowEpoch) {
    if (!Storage::isOn()) return;
    req.reset();
    if (cfg.url.isEmpty()) {
        if (isManual) emit checkFailed("未配置更新地址");
        return;
    }
    sendWithRedirects(cfg.url, apiHeaders(), 0, kCheckIdleSec, [this, isManual, nowEpoch](const Web::Reply &reply) {
        if (reply.status == 0) {
            if (isManual) emit checkFailed(reply.error.isEmpty() ? "连不上服务器" : reply.error);
            return;
        }
        // 连上了才算查过，没网时下次打开再查
        st.lastCheck = nowEpoch;
        saveState();
        if (reply.status == 404) {
            if (isManual) emit upToDate();
            return;
        }
        if (reply.status != 200) {
            if (isManual) emit checkFailed(QString("服务器返回状态 %1").arg(reply.status));
            return;
        }
        Release parsed;
        QString err;
        const auto status = parseRelease(reply.body, curVer, cfg, macMode, parsed, &err);
        if (status == ParseStatus::Error) {
            if (isManual) emit checkFailed(err);
            return;
        }
        if (status == ParseStatus::UpToDate) {
            latest = {};
            if (isManual) emit upToDate();
            return;
        }
        if (!isManual && !st.skippedVersion.isEmpty() && compareVersions(parsed.version, st.skippedVersion) <= 0) {
            return;
        }
        latest = parsed;
        emit updateAvailable(parsed, isManual);
    });
}

void Updater::startDownload(const Release &release) {
    if (downloading) return;
    if (!Storage::isOn()) {
        emit downloadFailed("当前模式不保存更新文件");
        return;
    }
    if (release.sha256.size() != 64 || release.size <= 0) {
        emit downloadFailed("新版缺少校验值，不能安装");
        return;
    }
    QString placeErr;
    const QString target = installTarget();
    if (!canReplaceInPlace(target, macMode, &placeErr)) {
        emit downloadFailed(placeErr);
        return;
    }

    if (!lock) lock = lockUpdate(0);
    if (!lock) {
        emit downloadFailed("另一个 EduPaper 窗口正在更新");
        return;
    }
    req.reset();
    downloading = true;
    emit downloadStage("正在下载新版…");
    emit downloadProgress(0, release.size);

    sendWithRedirects(
        release.downloadUrl, downloadHeaders(), 0, kDownloadIdleSec,
        [this, release, target](const Web::Reply &reply) {
            if (!downloading) return;
            downloading = false;
            auto fail = [&](const QString &why) { lock.reset(); emit downloadFailed(why); };
            if (reply.status == 0) {
                fail(reply.error.isEmpty() ? "下载失败" : reply.error);
                return;
            }
            if (reply.status != 200) {
                fail(QString("下载失败（状态 %1）").arg(reply.status));
                return;
            }
            emit downloadStage("正在核对校验值…");
            QString err;
            if (!verifyPayload(reply.body, release, &err)) {
                fail(err);
                return;
            }

            const QString stagingRoot = Storage::path("更新");
            if (!QDir().mkpath(stagingRoot)) {
                fail("建不出更新缓存目录");
                return;
            }
            const QString zipPath = QDir(stagingRoot).filePath(release.assetName);
            {
                QFile out(zipPath);
                if (!out.open(QIODevice::WriteOnly | QIODevice::Truncate) || out.write(reply.body) != reply.body.size()) {
                    QFile::remove(zipPath);
                    fail("保存安装包失败");
                    return;
                }
            }

            emit downloadStage("正在解压并验证…");
            const QString extractDir = QDir(stagingRoot).filePath(release.version);
            QString stagedPath;
            if (!extractAndVerify(zipPath, extractDir, release.version, macMode, stagedPath, &err)) {
                QFile::remove(zipPath);
                removePath(extractDir);
                fail(err);
                return;
            }

            const QString exe = macMode ? (stagedPath + "/Contents/MacOS/EduPaper")
                                        : QDir(stagedPath).filePath("EduPaper.exe");
            emit readyToInstall(LaunchPlan{exe, target});
        },
        [this, total = release.size](const QByteArray &data) {
            if (downloading) emit downloadProgress(data.size(), total);
        });
}

void Updater::cancelDownload() {
    if (!downloading) return;
    cancelAll();
    emit downloadCancelled();
}

void Updater::cancelAll() {
    downloading = false;
    req.reset();
    lock.reset();
}
