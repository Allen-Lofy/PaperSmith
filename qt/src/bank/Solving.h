#pragma once
#include "DraftAnswers.h"

/// 让 AI 给一道题写答案和解析要问哪几遍：先写，再不看解析独立算一遍，答案不一样时再定夺。
/// 只管问什么、回答怎么看，不联网。入库（DraftHelper）和编辑页（QuestionSolver）共用
struct Solving {
    enum Stage { Solve, Check, Agree, Decide } stage = Solve;
    QJsonObject body, type;
    /// 发给模型看的题目，见 DraftAnswers::question
    QString question;

    /// 这一遍问的话，和要想多细
    QString message() const;
    QString effort(const QString &base) const;
    /// 比对两个答案那遍不用看图
    bool needsPictures() const { return stage != Agree; }

    struct Step { QString error; bool isDone = false; QJsonObject result; };
    /// 收到一遍回答。error 不为空是回答不合要求，可以再问一次；isDone 时 result 是要补的各项，另有 differs、note
    Step take(const QJsonObject &reply);

    /// 资源里的一段提示词，填好题目和附件说明
    static QString prompt(const QString &name, const QString &question, const QString &guide = {});
private:
    DraftAnswers::Reply first, second;
};
