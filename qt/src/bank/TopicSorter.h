#pragma once
#include "Ai.h"
#include "Imports.h"
#include <QObject>
#include <QTimer>
#include <map>

/// 一份卷子认完以后，十几道题问一次，把它们归到章节里。只发文字，不发图。归哪些、结果怎么用在 Imports 里
class TopicSorter : public QObject {
    Q_OBJECT
public:
    TopicSorter(Bank &, Imports &, QObject *parent = nullptr);
    ~TopicSorter() override;
    void wake();
    void setSettings(const Ai::Settings &);
    void stop(qint64 job);
    QString problem() const { return trouble; }
    int running() const { return int(active.size()); }

    using Done = std::function<void(const Ai::Answer &)>;
    std::function<std::unique_ptr<QObject>(const QString &prompt, Done)> askHook;
    /// 检查工具用：问的什么、回了什么
    static inline std::function<void(const QString &prompt, const QString &answer)> watch;
    QString message(const Imports::Sorting &) const;
    /// 读回答，和题目一一对应。有一道没答就算没答好
    static bool read(const QString &answer, qsizetype count, QList<QJsonArray> &out);

signals:
    /// savedToo 是已经入库的题也补上了章节
    void changed(qint64 job, bool savedToo);

private:
    struct Work { Imports::Sorting sorting; int badReplies = 0, retries = 0; bool isAsking = false; std::unique_ptr<QObject> fake; std::unique_ptr<Web::Request> real; };
    void schedule();
    void fill();
    void ask(qint64 ticket);
    void received(qint64 ticket, const Ai::Answer &);
    void halt(const QString &error);
    void release(const std::function<bool(const Imports::Sorting &)> &);
    Bank &bank;
    Imports &imports;
    Ai::Settings settings;
    std::map<qint64, Work> active;
    QTimer cooldown;
    QString trouble;
    bool scheduled = false;
};
