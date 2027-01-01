#pragma once
#include "Ai.h"
#include "Imports.h"
#include <QObject>
#include <QTimer>
#include <map>

/// 识别完一份卷子以后，按待办补解析、重绘配图。
class DraftHelper : public QObject {
    Q_OBJECT
public:
    DraftHelper(Bank &, Files &, Imports &, QObject *parent = nullptr);
    ~DraftHelper() override;
    void wake();
    void setSettings(const Ai::Settings &);
    void setLimit(int);
    void stop(qint64 job);
    void stopAll();
    QString problem() const { return trouble; }
    int running() const { return int(active.size()); }
    qint64 input() const { return usedInput; }
    qint64 output() const { return usedOutput; }

    using Done = std::function<void(const Ai::Answer &)>;
    std::function<std::unique_ptr<QObject>(const QString &, const QList<QImage> &, const QString &, Done)> askHook;
    /// 检查工具用：每问一次告诉它问的什么、发了什么图、回了什么
    static inline std::function<void(const QString &prompt, const QList<QImage> &, const QString &answer)> watch;
    /// 一张图一个脚本，返回 {"figures": [...]} 或 {"errors": [...]}
    std::function<QJsonObject(const QStringList &, double width)> scriptHook;
    std::function<QImage(const QByteArray &)> drawHook;
    /// 题库里的图形画成白底的图片
    static QImage picture(const QByteArray &packed);

signals:
    void changed(qint64 job, qint64 draft);
    void stateChanged();

private:
    struct Work;
    using Key = std::pair<qint64, QString>;
    void schedule();
    void fill();
    void start(Work &);
    void received(const Key &, quint64, const Ai::Answer &);
    void solved(Work &, const QJsonObject &);
    void redrawn(Work &, const QJsonObject &);
    void render(Work &, const QStringList &);
    void nextGroup(Work &, const QString &note, const QStringList &assets = {});
    void paper(Work &, const QJsonObject &draft);
    void invalid(Work &, const QString &);
    void finish(const Imports::Help &, const QJsonObject &, const QString &error = {});
    void cancel(const std::function<bool(const Imports::Help &)> &, bool notify = true);
    void halt(const QString &);

    Bank &bank;
    Files &files;
    Imports &imports;
    /// 刚用过的一页原卷，同一页的几道题不用反复打开
    struct Pages;
    std::shared_ptr<Pages> pages;
    Ai::Settings settings;
    int limit = 4;
    QString trouble;
    std::map<Key, std::unique_ptr<Work>> active;
    QTimer cooldown;
    qint64 usedInput = 0, usedOutput = 0;
    quint64 sequence = 0;
    bool enabled = true, scheduled = false;
};
