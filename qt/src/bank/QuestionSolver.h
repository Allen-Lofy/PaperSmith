#pragma once
#include "Ai.h"
#include <QJsonObject>
#include <QObject>
#include <memory>
class Core;

/// 编辑页的“AI 写解析”：给文档里的题补上答案和解析。问法和入库时一样（见 Solving），写好放回那道题，已经写了的不动
class QuestionSolver : public QObject {
    Q_OBJECT
public:
    explicit QuestionSolver(QObject *parent = nullptr);
    ~QuestionSolver() override;
    /// 光标所在的题，选着几道时是这几道。返回新开始的道数；why 是没开始的原因
    int start(const std::shared_ptr<Core> &core, const Ai::Settings &settings, QString *why = nullptr);
    void stop();
    int running() const { return int(jobs.size()); }
    /// 正在写第几题，给状态栏用
    QString progress() const;

    using Done = std::function<void(const Ai::Answer &)>;
    /// 测试时换掉，不联网
    std::function<void(const QString &prompt, const QList<QImage> &, const QString &effort, Done)> askHook;
    /// 正在画图、组字时隔多久再试，毫秒
    int pause = 500;
signals:
    void changed();
    /// 一道题写完或者没写成。core 是哪份文档
    void finished(Core *core, const QString &text, bool isDone);
private:
    struct Job;
    void next();
    void ask(Job &);
    void received(quint64 ticket, const Ai::Answer &);
    void put(quint64 ticket);
    void finish(quint64 ticket, const QString &text, bool isDone = false);
    Job *find(quint64 ticket) const;
    std::vector<std::unique_ptr<Job>> jobs;
    quint64 sequence = 0;
};
