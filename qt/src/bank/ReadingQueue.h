#pragma once
#include "Files.h"
#include "Imports.h"
#include "Reading.h"
#include <QObject>
#include <QTimer>
#include "QueueRetry.h"
#include <map>

/// 一页一页地识别：从 Imports 里拿还没认的页，同时认几页，认好存回去。关掉程序再打开接着来
class ReadingQueue : public QObject {
    Q_OBJECT
public:
    ReadingQueue(Bank &bank, Files &files, Imports &imports, QObject *parent = nullptr);
    ~ReadingQueue() override;
    /// AI 服务的设置、每份卷的识别选项变了也用它：有空位就接着认
    void wake();
    void setSettings(const Ai::Settings &settings);
    const Ai::Settings &current() const { return settings; }
    /// 同时认几页，默认 6
    void setLimit(int pages);
    /// 正在认的这一份的页都停下（暂停、拿掉、重认时用），停下的页回到“没认”
    void stop(qint64 job);
    void stopAll();
    /// 整个停下来的原因，给界面显示：没填密钥、密钥不对、余额不足、没连上。空的是没事。setSettings、wake 之后清掉重试
    QString problem() const { return trouble; }
    int running() const;
    /// 这次打开程序以来用掉的字数（token）
    qint64 input() const { return usedInput; }
    qint64 output() const { return usedOutput; }
    /// 资料里的一份卷子有几页、第 page 页（1 起）的图。PDF 按 longest 渲染，图片只有一页，按拍照方向摆正。界面画原卷也用它。
    /// Word 这类文档（DocIntake::handles）只能在界面线程里画
    static int count(const QString &path, QString *error = nullptr);
    static QImage picture(const QString &path, int page, int longest);
    /// 一份卷的识别设置里，第 page 页怎么清、遮住哪些地方
    static Reader::Options options(const QJsonObject &reading, int page);
    /// 测试用：换掉真的识别
    using Start = std::function<std::unique_ptr<QObject>(const QImage &page, const Reader::Options &, Reading::Done done)>;
    Start startHook;
signals:
    /// 一份卷的某页有了结果、开始认、停下
    void changed(qint64 job, int page);
    /// 同时认的页数、problem 变了
    void stateChanged();
    void documentStarted(const QString &name);
private:
    friend class QueueTests;
    static inline auto &retryDelaysMs = QueueRetry::delays;
    using Page = std::pair<qint64, int>;
    struct Work {
        QString path;
        Reader::Options options;
        bool careful = true;
        bool pending = true;
        int pageRetries = 0, serviceRetries = 0;
        quint64 ticket = 0;
        QString pictureError;
        std::unique_ptr<QObject> reader;
    };
    struct Renderer;
    void schedule();
    void fill();
    void readDocument(qint64 job, const QString &path);
    void openScan(qint64 job);
    void renderNext();
    void rendered(Page page, quint64 ticket, const QImage &image, const QString &error);
    void finished(Page page, quint64 ticket, const Reading::Result &result);
    QList<Page> cancel(const std::function<bool(Page)> &select);
    void notify(const QList<Page> &pages);
    void halt(const QString &error);
    Bank &bank;
    Files &files;
    Imports &imports;
    Ai::Settings settings;
    int limit = 6;
    QString trouble;
    qint64 usedInput = 0, usedOutput = 0;
    std::map<Page, Work> active;
    std::shared_ptr<Renderer> renderer;
    QTimer cooldown;
    quint64 sequence = 0;
    bool isRendering = false, scheduled = false, enabled = true, openingDocument = false;
};
