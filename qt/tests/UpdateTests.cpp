// 自动更新全流程测试：版本比较、接口容错、跳转限制、校验与解压安全、状态持久化、替换与回滚、主窗口关闭取消
#include "FakeServer.h"
#include "MainWindow.h"
#include "PageView.h"
#include "Storage.h"
#include "SystemFileParts.h"
#include "UpdateSheet.h"
#include "Updater.h"

#include <QApplication>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLabel>
#include <QLockFile>
#include <QMessageBox>
#include <QPlainTextEdit>
#include <QProcess>
#include <QPushButton>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>
#include <QToolButton>
#include <cstdint>
#include <vector>

namespace {

void putU16(QByteArray &b, uint16_t v) {
    b.append(char(v & 0xFF));
    b.append(char((v >> 8) & 0xFF));
}

void putU32(QByteArray &b, uint32_t v) {
    b.append(char(v & 0xFF));
    b.append(char((v >> 8) & 0xFF));
    b.append(char((v >> 16) & 0xFF));
    b.append(char((v >> 24) & 0xFF));
}

uint32_t crc32(const QByteArray &data) {
    uint32_t c = 0xFFFFFFFFu;
    for (unsigned char ch : data) {
        c ^= ch;
        for (int i = 0; i < 8; ++i) c = (c & 1u) ? ((c >> 1) ^ 0xEDB88320u) : (c >> 1);
    }
    return ~c;
}

struct ZipItem {
    QByteArray name;
    QByteArray payload;     // 写入的数据（STORE 时为原文，DEFLATE 时为压缩后字节）
    uint16_t method = 0;    // 0=STORE, 8=DEFLATE
    uint16_t flags = 0x0800; // UTF-8
    uint16_t madeBy = 20;
    uint32_t extAttr = 0;
    uint32_t uncompSize = 0;
    uint32_t crc = 0;
    bool customMeta = false;
};

QByteArray makeZip(const std::vector<ZipItem> &items) {
    QByteArray out, cd;
    for (const auto &it : items) {
        const uint32_t off = static_cast<uint32_t>(out.size());
        const uint32_t comp = static_cast<uint32_t>(it.payload.size());
        const uint32_t uncomp = it.customMeta ? it.uncompSize : comp;
        const uint32_t sum = it.customMeta ? it.crc : crc32(it.payload);

        putU32(out, 0x04034B50u);
        putU16(out, 20);
        putU16(out, it.flags);
        putU16(out, it.method);
        putU16(out, 0);
        putU16(out, 0);
        putU32(out, sum);
        putU32(out, comp);
        putU32(out, uncomp);
        putU16(out, static_cast<uint16_t>(it.name.size()));
        putU16(out, 0);
        out.append(it.name);
        out.append(it.payload);

        putU32(cd, 0x02014B50u);
        putU16(cd, it.madeBy);
        putU16(cd, 20);
        putU16(cd, it.flags);
        putU16(cd, it.method);
        putU16(cd, 0);
        putU16(cd, 0);
        putU32(cd, sum);
        putU32(cd, comp);
        putU32(cd, uncomp);
        putU16(cd, static_cast<uint16_t>(it.name.size()));
        putU16(cd, 0);
        putU16(cd, 0);
        putU16(cd, 0);
        putU16(cd, 0);
        putU32(cd, it.extAttr);
        putU32(cd, off);
        cd.append(it.name);
    }
    const uint32_t cdOff = static_cast<uint32_t>(out.size());
    out.append(cd);
    putU32(out, 0x06054B50u);
    putU16(out, 0);
    putU16(out, 0);
    putU16(out, static_cast<uint16_t>(items.size()));
    putU16(out, static_cast<uint16_t>(items.size()));
    putU32(out, static_cast<uint32_t>(cd.size()));
    putU32(out, cdOff);
    putU16(out, 0);
    return out;
}

bool writeFile(const QString &path, const QByteArray &data) {
    QDir().mkpath(QFileInfo(path).path());
    QFile f(path);
    return f.open(QIODevice::WriteOnly | QIODevice::Truncate) && f.write(data) == data.size();
}

QByteArray readFile(const QString &path) {
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? f.readAll() : QByteArray();
}

QByteArray makeReleaseJson(const QString &tag, const QString &assetName, const QString &dlUrl,
                           qint64 size, const QString &digest, const QString &body = "修复若干问题",
                           bool draft = false, bool prerelease = false) {
    QJsonObject asset{
        {"name", assetName},
        {"browser_download_url", dlUrl},
        {"size", size},
    };
    if (!digest.isNull()) asset["digest"] = digest;
    QJsonObject root{
        {"tag_name", tag},
        {"draft", draft},
        {"prerelease", prerelease},
        {"body", body},
        {"assets", QJsonArray{asset}},
    };
    return QJsonDocument(root).toJson(QJsonDocument::Compact);
}

QByteArray makeValidWindowsZip() {
    // 包含必需文件、中文文件名和 DEFLATE 压缩条目（"gzip-ok-你好世界"）
    static const unsigned char kDeflate[] = {
        0x4b, 0xaf, 0xca, 0x2c, 0xd0, 0xcd, 0xcf, 0xd6, 0x7d, 0xb2,
        0x77, 0xc1, 0xd3, 0xa5, 0x7b, 0x9f, 0xec, 0x98, 0xf6, 0x7c,
        0x6a, 0x0f, 0x00
    };
    const QByteArray deflated(reinterpret_cast<const char *>(kDeflate), sizeof(kDeflate));
    const QByteArray plain = "gzip-ok-你好世界";
    return makeZip({
        ZipItem{"EduPaper/EduPaper.exe", "NEW-EXE-0.2.0"},
        ZipItem{"EduPaper/CoreAPI.dll", "NEW-CORE-0.2.0"},
        ZipItem{"EduPaper/platforms/qwindows.dll", "NEW-QWIN-0.2.0"},
        ZipItem{QString("EduPaper/先看这里.txt").toUtf8(), deflated, 8, 0x0800, 20, 0,
                static_cast<uint32_t>(plain.size()), crc32(plain), true},
    });
}

#ifdef Q_OS_MACOS
QString makeFakeMacApp(const QString &parentDir, const QString &bundleId, const QString &version,
                       const QByteArray &marker, bool sign) {
    const QString app = QDir(parentDir).filePath("EduPaper.app");
    const QString exe = app + "/Contents/MacOS/EduPaper";
    const QString plist = app + "/Contents/Info.plist";
    const QByteArray script = "#!/bin/sh\n# " + marker + "\nexit 0\n";
    if (!writeFile(exe, script)) return {};
    QFile::setPermissions(exe, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner | QFile::ReadGroup | QFile::ExeGroup);
    const QByteArray plistXml = QString(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
        "<plist version=\"1.0\"><dict>\n"
        "<key>CFBundleExecutable</key><string>EduPaper</string>\n"
        "<key>CFBundleIdentifier</key><string>%1</string>\n"
        "<key>CFBundleShortVersionString</key><string>%2</string>\n"
        "<key>CFBundleVersion</key><string>%2</string>\n"
        "</dict></plist>\n").arg(bundleId, version).toUtf8();
    if (!writeFile(plist, plistXml)) return {};
    if (sign) {
        QProcess cs;
        cs.start("/usr/bin/codesign", {"--force", "--deep", "--sign", "-", app});
        if (!cs.waitForFinished(15000) || cs.exitCode() != 0) return {};
    }
    return app;
}

QByteArray zipWithDitto(const QString &sourceDir, const QString &outZip) {
    QProcess ditto;
    ditto.start("/usr/bin/ditto", {"-c", "-k", "--keepParent", sourceDir, outZip});
    if (!ditto.waitForFinished(30000) || ditto.exitCode() != 0) return {};
    return readFile(outZip);
}
#endif

} // namespace

class UpdateTests : public QObject {
    Q_OBJECT
    QTemporaryDir storageDir;

    Updater::Config testConfig(const QString &url, const QStringList &hosts = {"127.0.0.1", "localhost"}) {
        Updater::Config c;
        c.url = url;
        c.page = "https://github.com/Allen-Lofy/EduPaper/releases/latest";
        c.hosts = hosts;
        c.intervalHours = 24;
        c.delaySeconds = 0;
        c.allowLoopbackHttp = true;
        return c;
    }

private slots:
    void initTestCase() {
        QVERIFY(storageDir.isValid());
        Storage::use(storageDir.path());
        Core::start();
    }

    void init() {
        Storage::use(storageDir.path());
        QFile::remove(Storage::path("更新.json"));
        Updater::consumeFailureNote();
        Updater::cleanupStaging();
    }

    void configAndVersionCompare() {
        const auto prod = Updater::loadConfig();
        QCOMPARE(prod.url, QString("https://api.github.com/repos/Allen-Lofy/EduPaper/releases/latest"));
        QCOMPARE(prod.page, QString("https://github.com/Allen-Lofy/EduPaper/releases/latest"));
        QVERIFY(!prod.allowLoopbackHttp);
        QCOMPARE(prod.intervalHours, 24);
        QVERIFY(Updater::isAllowedUrl(QUrl("https://api.github.com/repos/Allen-Lofy/EduPaper/releases/latest"), prod));
        QVERIFY(Updater::isAllowedUrl(QUrl("https://github.com/Allen-Lofy/EduPaper/releases/download/v0.2.0/a.zip"), prod));
        QVERIFY(Updater::isAllowedUrl(QUrl("https://objects.githubusercontent.com/pkg.zip"), prod));
        QVERIFY(Updater::isAllowedUrl(QUrl("https://release-assets.githubusercontent.com/pkg.zip"), prod));
        QVERIFY(!Updater::isAllowedUrl(QUrl("http://github.com/a.zip"), prod));
        QVERIFY(!Updater::isAllowedUrl(QUrl("https://evil.com/a.zip"), prod));
        QVERIFY(!Updater::isAllowedUrl(QUrl("https://github.com.evil.com/a.zip"), prod));
        QVERIFY(!Updater::isAllowedUrl(QUrl("https://evilgithubusercontent.com/a.zip"), prod));
        QVERIFY(!Updater::isAllowedUrl(QUrl("file:///tmp/a.zip"), prod));

        QCOMPARE(Updater::currentVersion(), QStringLiteral(EDUPAPER_VERSION));

        // 数字逐段比较，带 v 前缀，缺最后一段，只升不降
        QVERIFY(Updater::isNewer("0.1.10", "0.1.9"));
        QVERIFY(!Updater::isNewer("0.1.9", "0.1.10"));
        QVERIFY(Updater::isNewer("v0.2.0", "0.1.9"));
        QVERIFY(Updater::isNewer("V0.2", "0.1.10"));
        QCOMPARE(Updater::compareVersions("v0.2", "0.2.0"), 0);
        QVERIFY(!Updater::isNewer("v0.2", "0.2.0"));
        QVERIFY(!Updater::isNewer("0.1.0", "0.2.0")); // 不降级
        QVERIFY(Updater::parseVersion("0.2.0-beta.1").isEmpty());
        QVERIFY(Updater::parseVersion("abc").isEmpty());
        QVERIFY(Updater::parseVersion("").isEmpty());
        QVERIFY(Updater::parseVersion("0..1").isEmpty());
    }

    void parseBadRepliesAndMissingAssetOrDigest() {
        const auto cfg = testConfig("http://127.0.0.1:9/latest");
        const QString goodSha = Updater::sha256Of("abc");
        Updater::Release r;
        QString err;

        // 坏 JSON / 空 / 非对象 / 坏版本号
        QCOMPARE(Updater::parseRelease("not json", "0.1.0", cfg, false, r, &err), Updater::ParseStatus::Error);
        QCOMPARE(Updater::parseRelease("[]", "0.1.0", cfg, false, r, &err), Updater::ParseStatus::Error);
        QCOMPARE(Updater::parseRelease("{}", "0.1.0", cfg, false, r, &err), Updater::ParseStatus::Error);
        QCOMPARE(Updater::parseRelease(R"({"tag_name":"v1.0-rc1"})", "0.1.0", cfg, false, r, &err), Updater::ParseStatus::Error);

        // 草稿和预发布不算新版
        const auto draftJson = makeReleaseJson("v0.9.0", "EduPaper-0.9.0-Windows.zip",
                                               "http://127.0.0.1:9/w.zip", 3, "sha256:" + goodSha, "x", true, false);
        QCOMPARE(Updater::parseRelease(draftJson, "0.1.0", cfg, false, r, &err), Updater::ParseStatus::UpToDate);
        const auto preJson = makeReleaseJson("v0.9.0", "EduPaper-0.9.0-Windows.zip",
                                             "http://127.0.0.1:9/w.zip", 3, "sha256:" + goodSha, "x", false, true);
        QCOMPARE(Updater::parseRelease(preJson, "0.1.0", cfg, false, r, &err), Updater::ParseStatus::UpToDate);

        // 旧版本不降级
        const auto olderJson = makeReleaseJson("v0.1.0", "EduPaper-0.1.0-Windows.zip",
                                               "http://127.0.0.1:9/w.zip", 3, "sha256:" + goodSha);
        QCOMPARE(Updater::parseRelease(olderJson, "0.2.0", cfg, false, r, &err), Updater::ParseStatus::UpToDate);

        // 没有本系统的文件（只有 Mac 包，要求 Windows）
        const auto wrongPlat = makeReleaseJson("v0.2.0", "EduPaper-0.2.0-Mac.zip",
                                               "http://127.0.0.1:9/m.zip", 3, "sha256:" + goodSha);
        QCOMPARE(Updater::parseRelease(wrongPlat, "0.1.0", cfg, false, r, &err), Updater::ParseStatus::Error);
        QVERIFY(err.contains("安装包"));

        // digest 缺失
        const auto noDigest = makeReleaseJson("v0.2.0", "EduPaper-0.2.0-Windows.zip",
                                              "http://127.0.0.1:9/w.zip", 3, QString());
        QCOMPARE(Updater::parseRelease(noDigest, "0.1.0", cfg, false, r, &err), Updater::ParseStatus::Error);
        QVERIFY(err.contains("校验值"));

        // digest 格式不对
        const auto badDigest = makeReleaseJson("v0.2.0", "EduPaper-0.2.0-Windows.zip",
                                               "http://127.0.0.1:9/w.zip", 3, "md5:12345");
        QCOMPARE(Updater::parseRelease(badDigest, "0.1.0", cfg, false, r, &err), Updater::ParseStatus::Error);

        // 校验函数本身也会拒绝缺少 digest、大小不对、digest 对不上
        Updater::Release manual;
        manual.version = "0.2.0";
        manual.size = 3;
        manual.sha256 = "";
        QVERIFY(!Updater::verifyPayload("abc", manual, &err));
        manual.sha256 = goodSha;
        manual.size = 99;
        QVERIFY(!Updater::verifyPayload("abc", manual, &err));
        QVERIFY(err.contains("大小"));
        manual.size = 3;
        QVERIFY(!Updater::verifyPayload("abd", manual, &err));
        QVERIFY(err.contains("校验值"));
        QVERIFY(Updater::verifyPayload("abc", manual, &err));
    }

    void headersPrivacyAndStorageOff() {
        const QByteArray zip = makeValidWindowsZip();
        const QString sha = Updater::sha256Of(zip);
        LocalServer srv([&](const CapturedRequest &req, int) -> FakeResponse {
            if (req.path == "/latest") {
                return {200, "application/json",
                        makeReleaseJson("v0.2.0", "EduPaper-0.2.0-Windows.zip",
                                        "http://127.0.0.1:1/zip", zip.size(), "sha256:" + sha)};
            }
            return {404, "text/plain", ""};
        });

        // Storage::isOn() 为 false 时完全不查
        Storage::use({});
        Updater off;
        off.setConfig(testConfig(srv.baseUrl() + "/latest"));
        off.setPlatformIsMac(false);
        off.setCurrentVersion("0.1.0");
        off.checkAuto(100000);
        off.checkManual(100000);
        QTest::qWait(150);
        QCOMPARE(srv.requests().size(), 0);

        // 恢复 Storage，验证请求头只带 User-Agent: EduPaper 和 Accept
        Storage::use(storageDir.path());
        Updater u;
        u.setConfig(testConfig(srv.baseUrl() + "/latest"));
        u.setPlatformIsMac(false);
        u.setCurrentVersion("0.1.0");
        QSignalSpy found(&u, &Updater::updateAvailable);
        u.checkManual(100000);
        QTRY_COMPARE(found.size(), 1);
        const auto reqs = srv.requests();
        QCOMPARE(reqs.size(), 1);
        QCOMPARE(reqs[0].headers.value("user-agent"), QByteArray("EduPaper"));
        QVERIFY(reqs[0].headers.contains("accept"));
        QVERIFY(!reqs[0].headers.contains("authorization"));
        QVERIFY(!reqs[0].headers.contains("cookie"));
    }

    void oncePerDayAndSkipVersion() {
        const QByteArray zip = makeValidWindowsZip();
        const QString sha = Updater::sha256Of(zip);
        LocalServer srv([&](const CapturedRequest &, int) -> FakeResponse {
            return {200, "application/json",
                    makeReleaseJson("v0.2.0", "EduPaper-0.2.0-Windows.zip",
                                    "http://127.0.0.1:1/zip", zip.size(), "sha256:" + sha)};
        });

        Updater u;
        u.setConfig(testConfig(srv.baseUrl() + "/latest"));
        u.setPlatformIsMac(false);
        u.setCurrentVersion("0.1.0");

        // 第一次自动查：发请求并提示新版
        QSignalSpy found(&u, &Updater::updateAvailable);
        const qint64 day1 = 1'700'000'000;
        u.checkAuto(day1);
        QTRY_COMPARE(found.size(), 1);
        QCOMPARE(srv.requests().size(), 1);

        // 同一天再查：不发请求
        u.checkAuto(day1 + 3600);
        QTest::qWait(120);
        QCOMPARE(srv.requests().size(), 1);
        QCOMPARE(found.size(), 1);

        // 跳过 0.2.0 后，过了一天自动查也不再提示
        u.skipVersion("0.2.0");
        u.checkAuto(day1 + 25 * 3600);
        QTRY_COMPARE(srv.requests().size(), 2);
        QTest::qWait(100);
        QCOMPARE(found.size(), 1);

        // 手动查仍然能看到被跳过的版本
        u.checkManual(day1 + 25 * 3600);
        QTRY_COMPARE(found.size(), 2);
        QCOMPARE(found.last()[1].toBool(), true);
    }

    void redirectsDigestSizeAndCancel() {
        const QByteArray goodZip = makeValidWindowsZip();
        const QString goodSha = Updater::sha256Of(goodZip);
        QTemporaryDir fakeTarget;
        QVERIFY(fakeTarget.isValid());

        LocalServer srv([&](const CapturedRequest &req, int) -> FakeResponse {
            if (req.path == "/hop1") {
                return {302, "text/plain", "", 0,
                        "Location: http://localhost:" + QByteArray::number(QUrl(srv.baseUrl()).port()) + "/hop2\r\n"};
            }
            if (req.path == "/hop2") {
                return {302, "text/plain", "", 0,
                        "Location: http://127.0.0.1:" + QByteArray::number(QUrl(srv.baseUrl()).port()) + "/hop3\r\n"};
            }
            if (req.path == "/hop3") {
                return {302, "text/plain", "", 0,
                        "Location: http://localhost:" + QByteArray::number(QUrl(srv.baseUrl()).port()) + "/final\r\n"};
            }
            if (req.path == "/four1") {
                return {302, "text/plain", "", 0,
                        "Location: http://localhost:" + QByteArray::number(QUrl(srv.baseUrl()).port()) + "/four2\r\n"};
            }
            if (req.path == "/four2") {
                return {302, "text/plain", "", 0,
                        "Location: http://127.0.0.1:" + QByteArray::number(QUrl(srv.baseUrl()).port()) + "/four3\r\n"};
            }
            if (req.path == "/four3") {
                return {302, "text/plain", "", 0,
                        "Location: http://localhost:" + QByteArray::number(QUrl(srv.baseUrl()).port()) + "/four4\r\n"};
            }
            if (req.path == "/four4") {
                return {302, "text/plain", "", 0,
                        "Location: http://127.0.0.1:" + QByteArray::number(QUrl(srv.baseUrl()).port()) + "/final\r\n"};
            }
            if (req.path == "/redir-evil") {
                return {302, "text/plain", "", 0, "Location: https://evil.example/a.zip\r\n"};
            }
            if (req.path == "/redir-http") {
                return {302, "text/plain", "", 0, "Location: http://github.com/a.zip\r\n"};
            }
            if (req.path == "/bad-bytes") {
                QByteArray tampered = goodZip;
                tampered[0] = char(tampered[0] ^ 0xFF);
                return {200, "application/octet-stream", tampered};
            }
            if (req.path == "/wrong-size") {
                return {200, "application/octet-stream", "short"};
            }
            if (req.path == "/slow") {
                return {200, "application/octet-stream", goodZip, 2500};
            }
            if (req.path == "/final") {
                return {200, "application/octet-stream", goodZip};
            }
            return {404, "text/plain", ""};
        });

        Updater u;
        u.setConfig(testConfig(srv.baseUrl() + "/latest", {"127.0.0.1", "localhost", "github.com"}));
        u.setPlatformIsMac(false);
        u.setInstallTarget(fakeTarget.path());

        auto makeRel = [&](const QString &path) {
            Updater::Release r;
            r.version = "0.2.0";
            r.assetName = "EduPaper-0.2.0-Windows.zip";
            r.downloadUrl = srv.baseUrl() + path;
            r.size = goodZip.size();
            r.sha256 = goodSha;
            return r;
        };

        // 3 次跨主机跳转（127.0.0.1 -> localhost -> 127.0.0.1 -> localhost）允许并成功解压校验
        QSignalSpy ready(&u, &Updater::readyToInstall);
        QSignalSpy failed(&u, &Updater::downloadFailed);
        u.startDownload(makeRel("/hop1"));
        QTRY_COMPARE(ready.size(), 1);
        QCOMPARE(failed.size(), 0);

        // 4 次跨主机跳转（超过 3 次）拒绝
        failed.clear();
        u.startDownload(makeRel("/four1"));
        QTRY_COMPARE(failed.size(), 1);
        QVERIFY(failed[0][0].toString().contains("跳转次数"));

        // 跳转到不允许的主机拒绝
        failed.clear();
        u.startDownload(makeRel("/redir-evil"));
        QTRY_COMPARE(failed.size(), 1);
        QVERIFY(failed[0][0].toString().contains("主机"));

        // 跳转到非回环 http 拒绝
        failed.clear();
        u.startDownload(makeRel("/redir-http"));
        QTRY_COMPARE(failed.size(), 1);
        QVERIFY(failed[0][0].toString().contains("HTTPS"));

        // digest 对不上拒绝
        failed.clear();
        u.startDownload(makeRel("/bad-bytes"));
        QTRY_COMPARE(failed.size(), 1);
        QVERIFY(failed[0][0].toString().contains("校验值"));

        // 大小对不上拒绝
        failed.clear();
        u.startDownload(makeRel("/wrong-size"));
        QTRY_COMPARE(failed.size(), 1);
        QVERIFY(failed[0][0].toString().contains("大小"));

        // 下载中取消
        QSignalSpy cancelled(&u, &Updater::downloadCancelled);
        failed.clear();
        ready.clear();
        u.startDownload(makeRel("/slow"));
        QTest::qWait(80);
        u.cancelDownload();
        QCOMPARE(cancelled.size(), 1);
        QTest::qWait(150);
        QCOMPARE(failed.size(), 0);
        QCOMPARE(ready.size(), 0);
    }

    void zipSafetyAndChineseNames() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QString err;

        // 越界路径一律拒绝：..、绝对路径、盘符、反斜杠越界、符号链接
        const QList<QByteArray> badPaths = {
            "../evil.txt",
            "a/../../evil.txt",
            "/etc/passwd",
            "\\Windows\\System32\\x.dll",
            "C:/evil.txt",
            "C:evil.txt",
            "a\\..\\..\\evil.txt",
        };
        for (int i = 0; i < badPaths.size(); ++i) {
            const QString zp = dir.filePath(QString("bad-%1.zip").arg(i));
            QVERIFY(writeFile(zp, makeZip({ZipItem{badPaths[i], "x"}})));
            QVERIFY2(!SystemFile::extractZip(zp, dir.filePath(QString("out-%1").arg(i)), &err),
                     qPrintable(QString::fromUtf8(badPaths[i])));
            QVERIFY(!SystemFile::checkZipPaths(zp, true, &err));
        }

        // 符号链接在 Windows 解压中拒绝
        {
            const QString zp = dir.filePath("sym.zip");
            ZipItem sym{"link", "/etc/passwd", 0, 0x0800, uint16_t(3u << 8), uint32_t(0xA1FFu << 16)};
            QVERIFY(writeFile(zp, makeZip({sym})));
            QVERIFY(!SystemFile::extractZip(zp, dir.filePath("out-sym"), &err));
        }

        // 中文文件名（UTF-8 和 GBK）正常解压
        {
            const QString zp = dir.filePath("cn.zip");
            // "中文.txt" 的 GBK 字节：D6 D0 CE C4 2E 74 78 74
            const QByteArray gbkName("\xD6\xD0\xCE\xC4.txt", 8);
            const QByteArray utfName = QString("目录/使用说明.txt").toUtf8();
            QVERIFY(writeFile(zp, makeZip({
                ZipItem{utfName, "内容一", 0, 0x0800},
                ZipItem{gbkName, "内容二", 0, 0x0000},
            })));
            const QString outDir = dir.filePath("out-cn");
            QVERIFY2(SystemFile::extractZip(zp, outDir, &err), qPrintable(err));
            QCOMPARE(readFile(outDir + "/目录/使用说明.txt"), QByteArray("内容一"));
            QCOMPARE(readFile(outDir + "/中文.txt"), QByteArray("内容二"));
        }

        // Windows 解包验证：缺文件拒绝
        {
            const QString zp = dir.filePath("win-incomplete.zip");
            QVERIFY(writeFile(zp, makeZip({ZipItem{"EduPaper/EduPaper.exe", "exe"}})));
            QString staged;
            QVERIFY(!Updater::extractAndVerify(zp, dir.filePath("win-inc-out"), "0.2.0", false, staged, &err));
            QVERIFY(err.contains("CoreAPI.dll"));
        }
    }

#ifdef Q_OS_MACOS
    void macBundleVerificationAndReplace() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        QString err;

        // 1. 合法签名且标识和版本一致的 .app 通过
        const QString srcRoot = dir.filePath("src/EduPaper");
        QDir().mkpath(srcRoot);
        const QString goodApp = makeFakeMacApp(srcRoot, "app.edupaper", "0.2.0", "NEW-0.2.0", true);
        QVERIFY(!goodApp.isEmpty());
        const QString goodZipPath = dir.filePath("EduPaper-0.2.0-Mac.zip");
        QVERIFY(!zipWithDitto(srcRoot, goodZipPath).isEmpty());

        QString staged;
        QVERIFY2(Updater::extractAndVerify(goodZipPath, dir.filePath("ext-good"), "0.2.0", true, staged, &err),
                 qPrintable(err));
        QVERIFY(staged.endsWith("EduPaper.app"));

        // 2. 版本不对拒绝
        QVERIFY(!Updater::extractAndVerify(goodZipPath, dir.filePath("ext-badver"), "0.3.0", true, staged, &err));
        QVERIFY(err.contains("版本号"));

        // 3. 标识不对拒绝
        const QString wrongIdRoot = dir.filePath("src-id/EduPaper");
        QDir().mkpath(wrongIdRoot);
        QVERIFY(!makeFakeMacApp(wrongIdRoot, "com.other.app", "0.2.0", "X", true).isEmpty());
        const QString wrongIdZip = dir.filePath("wrong-id.zip");
        QVERIFY(!zipWithDitto(wrongIdRoot, wrongIdZip).isEmpty());
        QVERIFY(!Updater::extractAndVerify(wrongIdZip, dir.filePath("ext-badid"), "0.2.0", true, staged, &err));
        QVERIFY(err.contains("标识"));

        // 4. 篡改已签名包导致 codesign 验证失败
        const QString tamRoot = dir.filePath("src-tam/EduPaper");
        QDir().mkpath(tamRoot);
        const QString tamApp = makeFakeMacApp(tamRoot, "app.edupaper", "0.2.0", "X", true);
        QVERIFY(!tamApp.isEmpty());
        QVERIFY(writeFile(tamApp + "/Contents/MacOS/EduPaper", "#!/bin/sh\necho tampered\n"));
        const QString tamZip = dir.filePath("tam.zip");
        QVERIFY(!zipWithDitto(tamRoot, tamZip).isEmpty());
        QVERIFY(!Updater::extractAndVerify(tamZip, dir.filePath("ext-tam"), "0.2.0", true, staged, &err));
        QVERIFY(err.contains("签名"));

        // 5. Mac 替换成功 & 中途失败回滚
        const QString installDir = dir.filePath("install");
        QDir().mkpath(installDir);
        const QString oldApp = makeFakeMacApp(installDir, "app.edupaper", "0.1.0", "OLD-0.1.0", false);
        const QString newStage = makeFakeMacApp(dir.filePath("stage1"), "app.edupaper", "0.2.0", "NEW-0.2.0", false);
        const QString backupDir = dir.filePath("backup");
        const QString failFile = Storage::path("更新/失败.txt");

        // 中途 place 失败：旧版必须恢复，且记录失败原因并重新打开旧版
        QStringList launched;
        Updater::ReplaceHooks failHooks;
        failHooks.launch = [&](const QString &t) { launched << t; return true; };
        failHooks.failAt = [](const QString &step) { return step == "place"; };
        QVERIFY(!Updater::performReplace(newStage, oldApp, backupDir, failFile, true, &err, failHooks));
        QVERIFY(readFile(oldApp + "/Contents/MacOS/EduPaper").contains("OLD-0.1.0"));
        QCOMPARE(launched, QStringList{oldApp});
        const QString note = Updater::consumeFailureNote();
        QVERIFY(!note.isEmpty());
        QVERIFY(Updater::consumeFailureNote().isEmpty());

        // 正常替换成功
        launched.clear();
        Updater::ReplaceHooks okHooks;
        okHooks.launch = [&](const QString &t) { launched << t; return true; };
        QVERIFY2(Updater::performReplace(newStage, oldApp, backupDir, failFile, true, &err, okHooks), qPrintable(err));
        QVERIFY(readFile(oldApp + "/Contents/MacOS/EduPaper").contains("NEW-0.2.0"));
        QCOMPARE(launched, QStringList{oldApp});
    }
#endif

    void windowsReplaceKeepsUserFilesAndRollbacks() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString oldDir = dir.filePath("old");
        const QString stageDir = dir.filePath("stage");
        const QString backupDir = Storage::path("更新/备份");
        const QString failFile = Storage::path("更新/失败.txt");

        // 旧程序文件夹里既有程序文件，也有用户自己的文件、子目录和自定义字体
        QVERIFY(writeFile(oldDir + "/EduPaper.exe", "OLD-EXE"));
        QVERIFY(writeFile(oldDir + "/CoreAPI.dll", "OLD-CORE"));
        QVERIFY(writeFile(oldDir + "/platforms/qwindows.dll", "OLD-QWIN"));
        QVERIFY(writeFile(oldDir + "/我的期末卷.edudoc", "USER-DOC"));
        QVERIFY(writeFile(oldDir + "/题库/math.db", "USER-BANK"));
        QVERIFY(writeFile(oldDir + "/fonts/我的字体.ttf", "USER-FONT"));

        // 新版本解压目录
        QVERIFY(writeFile(stageDir + "/EduPaper.exe", "NEW-EXE"));
        QVERIFY(writeFile(stageDir + "/CoreAPI.dll", "NEW-CORE"));
        QVERIFY(writeFile(stageDir + "/platforms/qwindows.dll", "NEW-QWIN"));
        QVERIFY(writeFile(stageDir + "/fonts/STIXTwo.otf", "NEW-FONT"));

        QString err;
        QStringList launched;

        // 1. 中途写入 CoreAPI.dll 失败：必须完整回滚旧文件，不删用户文件，记录失败原因并重开旧版
        Updater::ReplaceHooks failHooks;
        failHooks.launch = [&](const QString &t) { launched << t; return true; };
        failHooks.failAt = [](const QString &step) { return step == "place:CoreAPI.dll"; };
        QVERIFY(!Updater::performReplace(stageDir, oldDir, backupDir, failFile, false, &err, failHooks));
        QCOMPARE(readFile(oldDir + "/EduPaper.exe"), QByteArray("OLD-EXE"));
        QCOMPARE(readFile(oldDir + "/CoreAPI.dll"), QByteArray("OLD-CORE"));
        QCOMPARE(readFile(oldDir + "/platforms/qwindows.dll"), QByteArray("OLD-QWIN"));
        QCOMPARE(readFile(oldDir + "/我的期末卷.edudoc"), QByteArray("USER-DOC"));
        QCOMPARE(readFile(oldDir + "/题库/math.db"), QByteArray("USER-BANK"));
        QCOMPARE(readFile(oldDir + "/fonts/我的字体.ttf"), QByteArray("USER-FONT"));
        QVERIFY(!QFile::exists(oldDir + "/fonts/STIXTwo.otf"));
        QCOMPARE(launched, QStringList{oldDir});
        QVERIFY(!Updater::consumeFailureNote().isEmpty());

        // 2. 替换成功：程序文件全部更新，用户自己的文件完好无损
        launched.clear();
        Updater::ReplaceHooks okHooks;
        okHooks.launch = [&](const QString &t) { launched << t; return true; };
        QVERIFY2(Updater::performReplace(stageDir, oldDir, backupDir, failFile, false, &err, okHooks), qPrintable(err));
        QCOMPARE(readFile(oldDir + "/EduPaper.exe"), QByteArray("NEW-EXE"));
        QCOMPARE(readFile(oldDir + "/CoreAPI.dll"), QByteArray("NEW-CORE"));
        QCOMPARE(readFile(oldDir + "/platforms/qwindows.dll"), QByteArray("NEW-QWIN"));
        QCOMPARE(readFile(oldDir + "/fonts/STIXTwo.otf"), QByteArray("NEW-FONT"));
        QCOMPARE(readFile(oldDir + "/我的期末卷.edudoc"), QByteArray("USER-DOC"));
        QCOMPARE(readFile(oldDir + "/题库/math.db"), QByteArray("USER-BANK"));
        QCOMPARE(readFile(oldDir + "/fonts/我的字体.ttf"), QByteArray("USER-FONT"));
        QCOMPARE(launched, QStringList{oldDir});

        // 3. 下次打开清理更新目录和备份
        QVERIFY(QDir(backupDir).exists());
        Updater::cleanupStaging();
        QVERIFY(!QDir(backupDir).exists());
    }

    void inPlaceChecksAndSheetUi() {
        QString reason;
        // Mac AppTranslocation 路径不允许原地替换
        QVERIFY(!Updater::canReplaceInPlace("/private/var/folders/xx/AppTranslocation/ABC/d/EduPaper.app", true, &reason));
        QVERIFY(reason.contains("临时位置"));

        // 不存在的目录不允许原地替换（双平台）
        QVERIFY(!Updater::canReplaceInPlace("/nonexistent/edupaper/path", false, &reason));
        QVERIFY(!reason.isEmpty());

#ifndef Q_OS_WIN
        // 只读目录不允许原地替换（POSIX 权限）
        QTemporaryDir roDir;
        QVERIFY(roDir.isValid());
        const QString locked = roDir.filePath("locked");
        QVERIFY(QDir().mkpath(locked));
        QFile::setPermissions(locked, QFile::ReadOwner | QFile::ExeOwner);
        const bool canWriteLocked = Updater::canReplaceInPlace(locked, false, &reason);
        QFile::setPermissions(locked, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        if (QFileInfo(locked).ownerId() != 0) {
            QVERIFY(!canWriteLocked);
            QVERIFY(!reason.isEmpty());
        }
#endif

        // UpdateSheet 在不能原地替换时显示原因和“打开下载页”，不显示“更新并重新打开”
        Updater u;
        u.setPlatformIsMac(true);
        u.setInstallTarget("/private/var/folders/xx/AppTranslocation/ABC/d/EduPaper.app");
        UpdateSheet sheet(&u);
        QUrl opened;
        sheet.openUrl = [&](const QUrl &url) { opened = url; };
        Updater::Release r;
        r.version = "0.2.0";
        r.notes = "![img](https://evil.example/track.png)\n修复问题";
        r.size = 1024;
        sheet.showRelease(r);
        auto installBtn = sheet.findChild<QToolButton *>("installUpdate");
        auto pageBtn = sheet.findChild<QToolButton *>("openDownloadPage");
        auto notesEdit = sheet.findChild<QPlainTextEdit *>("updateNotes");
        QVERIFY(installBtn && installBtn->isHidden());
        QVERIFY(pageBtn && !pageBtn->isHidden());
        QVERIFY(notesEdit && notesEdit->toPlainText().contains("修复问题"));
        pageBtn->click();
        QCOMPARE(opened, QUrl("https://github.com/Allen-Lofy/EduPaper/releases/latest"));
    }

    /// 下到一半按 Esc：停下来，不会过一会儿自己关掉程序去装
    void escapeStopsDownload() {
        const QByteArray zip = makeValidWindowsZip();
        LocalServer srv([&](const CapturedRequest &, int) -> FakeResponse { QThread::msleep(300); return {200, "application/octet-stream", zip}; });
        QTemporaryDir target;
        Updater u;
        u.setConfig(testConfig(srv.baseUrl() + "/latest"));
        u.setPlatformIsMac(false);
        u.setInstallTarget(target.path());
        Updater::Release r{"0.2.0", "", "EduPaper-0.2.0-Windows.zip", srv.baseUrl() + "/pkg.zip", Updater::sha256Of(zip), zip.size()};
        QSignalSpy ready(&u, &Updater::readyToInstall);
        UpdateSheet sheet(&u);
        sheet.setAttribute(Qt::WA_DontShowOnScreen);
        sheet.showRelease(r);
        sheet.show();
        sheet.findChild<QToolButton *>("installUpdate")->click();
        QVERIFY(u.isDownloading());
        QTest::keyClick(&sheet, Qt::Key_Escape);
        QVERIFY(!sheet.isVisible());
        QVERIFY(!u.isDownloading());
        QTest::qWait(700);
        QCOMPARE(ready.size(), 0);
    }

    /// 没连上不算查过，下次打开再查
    void offlineIsNotCounted() {
        Updater u;
        u.setConfig(testConfig("http://127.0.0.1:1/latest"));
        QSignalSpy failed(&u, &Updater::checkFailed);
        u.checkAuto(1'700'000'000);
        QVERIFY(u.isBusy());
        QTRY_VERIFY(!u.isBusy());
        QCOMPARE(failed.size(), 0);
        u.reloadState();
        QCOMPARE(u.state().lastCheck, 0);
    }

    /// 下载地址里的签名要一字不差地带到跳转后的主机
    void redirectKeepsEncoding() {
        const QByteArray query = "/file?sig=a%2Bb%3D%3D&name=attachment%3B%20filename%3DEdu%2FPaper.zip";
        LocalServer to([&](const CapturedRequest &, int) -> FakeResponse { return {404, "text/plain", ""}; });
        LocalServer from([&](const CapturedRequest &, int) -> FakeResponse {
            return {302, "text/plain", "", 0, "Location: " + QString(to.baseUrl()).replace("127.0.0.1", "localhost").toUtf8() + query + "\r\n"};
        });
        Updater u;
        auto c = testConfig(from.baseUrl() + "/latest");
        c.hosts << "localhost";
        u.setConfig(c);
        u.checkManual();
        QTRY_COMPARE(to.requests().size(), 1);
        QCOMPARE(to.requests()[0].path, query);
    }

    /// 别的窗口正在更新：不清理它的东西，也不再下一份
    void oneUpdateAtATime() {
        QDir().mkpath(Storage::path("更新/备份"));
        auto other = std::make_unique<QLockFile>(Storage::path("更新.lock"));
        QVERIFY(other->tryLock(0));
        Updater::cleanupStaging();
        QVERIFY(QFileInfo::exists(Storage::path("更新/备份")));
        QTemporaryDir target;
        Updater u;
        u.setPlatformIsMac(false);
        u.setInstallTarget(target.path());
        QSignalSpy failed(&u, &Updater::downloadFailed);
        u.startDownload({"0.2.0", "", "a.zip", "http://127.0.0.1:1/a.zip", QString(64, 'a'), 10});
        QCOMPARE(failed.size(), 1);
        QVERIFY(failed[0][0].toString().contains("正在更新"));
        other.reset();
        Updater::cleanupStaging();
        QVERIFY(!QFileInfo::exists(Storage::path("更新")));
    }

    /// 下载大文件时只隔一段说一次进度；AI 那样的短回复每次都说
    void bigDownloadsTellLess() {
        int times = 0;
        qsizetype told = 0;
        for (qsizetype n = 8192; n <= 26 * 1024 * 1024; n += 8192) if (Web::isWorthTelling(n, told)) { told = n; ++times; }
        QVERIFY2(times < 250, qPrintable(QString::number(times)));
        QVERIFY(Web::isWorthTelling(100'001, 100'000));
    }

    /// 用户有个文件夹和新版的文件同名：不动它，退回旧版
    void folderInTheWay() {
        QTemporaryDir d;
        auto put = [&](const QString &name, const QByteArray &text) {
            QDir().mkpath(QFileInfo(d.filePath(name)).path());
            QFile f(d.filePath(name));
            return f.open(QFile::WriteOnly) && f.write(text) == text.size();
        };
        auto read = [&](const QString &name) { QFile f(d.filePath(name)); return f.open(QFile::ReadOnly) ? f.readAll() : QByteArray("没有"); };
        QVERIFY(put("new/A.exe", "新") && put("new/B.txt", "新") && put("old/A.exe", "旧") && put("old/B.txt/卷子.txt", "用户的"));
        QString why;
        Updater::ReplaceHooks hooks;
        hooks.launch = [](const QString &) { return true; };
        QVERIFY(!Updater::performReplace(d.filePath("new"), d.filePath("old"), d.filePath("backup"), d.filePath("why.txt"), false, &why, hooks));
        QVERIFY2(why.contains("同名") && why.contains("已恢复旧版"), qPrintable(why));
        QCOMPARE(read("old/A.exe"), "旧");
        QCOMPARE(read("old/B.txt/卷子.txt"), "用户的");
    }

    /// 连真的 GitHub，平时跳过。EDU_UPDATE_LIVE=1：从正式发布里查到、下载、解开、验好；
    /// 写成“地址|校验值|大小”：只看这个附件能不能下来、对不对得上
    void live() {
        const auto what = qEnvironmentVariable("EDU_UPDATE_LIVE");
        if (what.isEmpty()) QSKIP("没有设 EDU_UPDATE_LIVE");
        QTemporaryDir target;
        Updater u;
        u.setCurrentVersion("0.0.1");
#ifdef Q_OS_MACOS
        const QString app = target.filePath("EduPaper.app");
        QDir().mkpath(app);
        u.setInstallTarget(app);
#else
        u.setInstallTarget(target.path());
#endif
        QSignalSpy ready(&u, &Updater::readyToInstall), failed(&u, &Updater::downloadFailed), wrong(&u, &Updater::checkFailed), found(&u, &Updater::updateAvailable);
        const auto parts = what.split('|');
        if (parts.size() == 3) u.startDownload({"9.9.9", "", "a.zip", parts[0], parts[1], parts[2].toLongLong()});
        else {
            u.checkManual();
            QTRY_VERIFY_WITH_TIMEOUT(found.size() + wrong.size() > 0, 30000);
            QVERIFY2(wrong.isEmpty(), qPrintable(wrong.value(0).value(0).toString()));
            u.startDownload(u.foundRelease());
        }
        QTRY_VERIFY_WITH_TIMEOUT(ready.size() + failed.size() > 0, 300000);
        const auto why = failed.value(0).value(0).toString();
        if (parts.size() == 3) QVERIFY2(why.contains("压缩包"), qPrintable(why)); // 下载和校验都过了，只是里面不是安装包
        else QVERIFY2(ready.size() == 1, qPrintable(why));
    }

    void mainWindowFlowAndCancelClose() {
        const QByteArray goodZip = makeValidWindowsZip();
        const QString goodSha = Updater::sha256Of(goodZip);
        QTemporaryDir fakeTarget;
        QVERIFY(fakeTarget.isValid());

        LocalServer srv([&](const CapturedRequest &req, int) -> FakeResponse {
            if (req.path == "/latest") {
                return {200, "application/json",
                        makeReleaseJson("v0.2.0", "EduPaper-0.2.0-Windows.zip",
                                        srv.baseUrl() + "/pkg.zip", goodZip.size(), "sha256:" + goodSha,
                                        "新功能说明")};
            }
            if (req.path == "/pkg.zip") {
                return {200, "application/octet-stream", goodZip};
            }
            return {404, "text/plain", ""};
        });

        MainWindow window;
        window.setAttribute(Qt::WA_DontShowOnScreen);
        window.updater()->setConfig(testConfig(srv.baseUrl() + "/latest"));
        window.updater()->setPlatformIsMac(false);
        window.updater()->setCurrentVersion("0.1.0");
        window.updater()->setInstallTarget(fakeTarget.path());
        window.show();

        // 1. 后台自动检查查到新版：不弹窗口，只在顶栏显示小按钮
        window.updater()->checkAuto(1'700'000'000);
        QTRY_VERIFY(window.updateNoticeButton()->isVisibleTo(&window));
        QCOMPARE(window.updateNoticeButton()->text(), QString("有新版 0.2.0"));
        QVERIFY(!window.updateWindow());

        // 2. 文档有未保存改动，点更新后弹出保存询问，用户点取消 -> 什么都没变，不启动新程序
        window.view()->insert("未保存内容");
        int launchCount = 0;
        Updater::LaunchPlan launchedPlan;
        window.launchUpdate = [&](const Updater::LaunchPlan &p, QString *) {
            ++launchCount;
            launchedPlan = p;
            return true;
        };

        QTimer clickCancel;
        int asked = 0;
        connect(&clickCancel, &QTimer::timeout, this, [&] {
            for (auto w : QApplication::topLevelWidgets()) {
                if (auto box = qobject_cast<QMessageBox *>(w); box && !box->isHidden()) {
                    ++asked;
                    if (auto btn = box->button(QMessageBox::Cancel)) btn->click();
                }
            }
        });
        clickCancel.start(30);

        window.updateNoticeButton()->click();
        QVERIFY(window.updateWindow() && window.updateWindow()->isVisible());
        auto installBtn = window.updateWindow()->findChild<QToolButton *>("installUpdate");
        QVERIFY(installBtn && !installBtn->isHidden());
        installBtn->click();

        QTRY_VERIFY(asked >= 1);
        clickCancel.stop();
        QTest::qWait(100);
        QCOMPARE(launchCount, 0);
        QVERIFY(window.isVisible());

        // 3. 放弃未保存改动后再次安装 -> 窗口关闭并调用 launchUpdate
        QTimer clickDiscard;
        connect(&clickDiscard, &QTimer::timeout, this, [&] {
            for (auto w : QApplication::topLevelWidgets()) {
                if (auto box = qobject_cast<QMessageBox *>(w); box && !box->isHidden()) {
                    if (auto btn = box->button(QMessageBox::Discard)) btn->click();
                }
            }
        });
        clickDiscard.start(30);

        window.updateNoticeButton()->click();
        QVERIFY(window.updateWindow());
        installBtn = window.updateWindow()->findChild<QToolButton *>("installUpdate");
        QVERIFY(installBtn);
        installBtn->click();

        QTRY_COMPARE(launchCount, 1);
        clickDiscard.stop();
        QCOMPARE(launchedPlan.oldTarget, fakeTarget.path());
        QVERIFY(launchedPlan.executable.endsWith("EduPaper.exe"));
        QVERIFY(!window.isVisible());
    }
};

QTEST_MAIN(UpdateTests)
#include "UpdateTests.moc"
