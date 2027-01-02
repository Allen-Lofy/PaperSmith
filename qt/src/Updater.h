#pragma once
#include "Web.h"
#include <QList>
#include <QLockFile>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QUrl>
#include <functional>
#include <memory>

/// 自动更新：查新版、比版本、下载、核对校验值、解压验签、替换与回滚。不碰界面
class Updater : public QObject {
    Q_OBJECT
public:
    struct Config {
        QString url;
        QString page;
        QStringList hosts;
        int intervalHours = 24;
        int delaySeconds = 5;
        /// 仅本机假服务测试用，正式配置恒为 false
        bool allowLoopbackHttp = false;
    };

    struct State {
        bool autoCheck = true;
        qint64 lastCheck = 0;
        QString skippedVersion;
    };

    struct Release {
        QString version;
        QString notes;
        QString assetName;
        QString downloadUrl;
        QString sha256;
        qint64 size = 0;
    };

    struct LaunchPlan {
        QString executable;
        QString oldTarget;
        bool isEmpty() const { return executable.isEmpty() || oldTarget.isEmpty(); }
        void clear() { executable.clear(); oldTarget.clear(); }
    };

    enum class ParseStatus { Available, UpToDate, Error };

    /// 供测试替换启动和注入中途失败
    struct ReplaceHooks {
        std::function<bool(const QString &target)> launch;
        std::function<bool(const QString &step)> failAt;
    };

    explicit Updater(QObject *parent = nullptr);
    ~Updater() override;

    static QString currentVersion();
    static Config loadConfig(const QString &path = QStringLiteral(":/update.json"));
    static QList<quint64> parseVersion(const QString &text, QString *normalized = nullptr);
    /// 逐段按数字比较；无效版本号返回 0，调用方先确认 parseVersion 非空
    static int compareVersions(const QString &a, const QString &b);
    static bool isNewer(const QString &remote, const QString &current);
    static bool isAllowedUrl(const QUrl &url, const Config &config, QString *reason = nullptr);
    static ParseStatus parseRelease(const QByteArray &json, const QString &currentVer, const Config &config,
                                    bool isMac, Release &out, QString *error = nullptr);
    static QString sha256Of(const QByteArray &bytes);
    static bool verifyPayload(const QByteArray &bytes, const Release &release, QString *error = nullptr);
    static QString currentInstallTarget();
    static bool canReplaceInPlace(const QString &targetPath, bool isMac, QString *reason = nullptr);
    static bool extractAndVerify(const QString &zipPath, const QString &destDir, const QString &expectedVersion,
                                 bool isMac, QString &stagedPath, QString *error = nullptr);
    static bool launchFinisher(const LaunchPlan &plan, QString *error = nullptr);
    static bool waitForProcessExit(qint64 pid, int timeoutMs = 30000);
    static bool performReplace(const QString &stagedPath, const QString &oldTarget, const QString &backupDir,
                               const QString &failureFile, bool isMac, QString *error = nullptr,
                               const ReplaceHooks &hooks = {});
    static int runFinishUpdate(const QStringList &args);
    static QString consumeFailureNote();
    static void cleanupStaging();

    const Config &config() const { return cfg; }
    void setConfig(const Config &c) { cfg = c; }
    QString version() const { return curVer; }
    void setCurrentVersion(const QString &v) { curVer = v; }
    void setPlatformIsMac(bool mac) { macMode = mac; }
    void setInstallTarget(const QString &path) { targetOverride = path; }
    QString installTarget() const;
    bool platformIsMac() const { return macMode; }

    State state() const { return st; }
    bool autoCheck() const { return st.autoCheck; }
    void setAutoCheck(bool on);
    void skipVersion(const QString &version);
    void reloadState();

    const Release &foundRelease() const { return latest; }
    bool hasAvailableRelease() const { return !latest.version.isEmpty(); }
    bool isBusy() const { return req != nullptr; }
    bool isDownloading() const { return downloading; }

    void checkAuto(qint64 nowEpoch = 0);
    void checkManual(qint64 nowEpoch = 0);
    void startDownload(const Release &release);
    void cancelDownload();
    /// 停下手上的事，也放开更新的锁
    void cancelAll();

signals:
    void updateAvailable(const Updater::Release &release, bool isManual);
    void upToDate();
    void checkFailed(const QString &error);
    void downloadProgress(qint64 received, qint64 total);
    void downloadStage(const QString &text);
    void readyToInstall(const Updater::LaunchPlan &plan);
    void downloadFailed(const QString &error);
    void downloadCancelled();

private:
    void saveState();
    void sendWithRedirects(const QString &url, const QList<QPair<QByteArray, QByteArray>> &headers,
                           int hops, int idleSec,
                           std::function<void(const Web::Reply &)> done,
                           std::function<void(const QByteArray &)> progress = {});
    void beginCheck(bool isManual, qint64 nowEpoch);

    Config cfg;
    State st;
    QString curVer;
    QString targetOverride;
    bool macMode = false;
    bool downloading = false;
    Release latest;
    std::unique_ptr<Web::Request> req;
    std::unique_ptr<QLockFile> lock;
};
