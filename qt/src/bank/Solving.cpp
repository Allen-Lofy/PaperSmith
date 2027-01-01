#include "Solving.h"
#include "Ai.h"
#include "Bank.h"
#include <QFile>
#include <QJsonDocument>

static QString json(const QJsonObject &object) { return QString::fromUtf8(QJsonDocument(object).toJson(QJsonDocument::Compact)); }

QString Solving::prompt(const QString &name, const QString &question, const QString &guide) {
    Ai::services();
    QFile f(":/" + name + ".txt");
    if (!f.open(QFile::ReadOnly)) fail("找不到帮手的提示词：" + name);
    return QString::fromUtf8(f.readAll()).replace("{GUIDE}", guide).replace("{QUESTION}", question);
}
QString Solving::message() const {
    if (stage != Agree) return prompt(stage == Check ? "answering" : "solving", question);
    // 要比的几个答案：两次算的，和印着的不一样时加上印着的
    QJsonArray answers{DraftAnswers::answersOnly(first.fields), DraftAnswers::answersOnly(second.fields)};
    if (first.differs || second.differs) answers << DraftAnswers::answersOnly(body);
    return prompt("agreeing", json({{"question", QJsonDocument::fromJson(question.toUtf8()).object()}, {"answers", answers}}));
}
// 写解析比识别细一档，定夺时再细一档。核对那遍只要答案，照设置的来
QString Solving::effort(const QString &base) const { return stage == Solve ? Ai::better(base) : stage == Decide ? Ai::better(Ai::better(base)) : base; }

Solving::Step Solving::take(const QJsonObject &reply) {
    if (stage == Agree) {
        if (!reply["same"].isBool()) return {"没说清两个答案是不是一样"};
        const bool isSame = reply["same"].toBool();
        // 两次算的一样，只是和印着的不一样：不用再算，提醒就行
        if (!isSame && first.answers != second.answers) { stage = Decide; return {}; }
        auto result = first.fields;
        result["differs"] = !isSame;
        result["note"] = first.unsure;
        return {{}, true, result};
    }
    auto read = DraftAnswers::read(reply, body, type);
    if (!read.error.isEmpty()) return {read.error};
    if (stage != Check && read.fields.isEmpty()) return {"回答里没有写出解析或答案"};
    if (stage == Solve) {
        first = std::move(read);
        stage = Check;
        return {};
    }
    // 算式、区间的写法很多，字面不同的先问是不是一回事；选择、判断一眼就分得出
    const auto kind = body["kind"].toString("solution");
    const bool isPlain = kind == "choice" || kind == "judge";
    if (stage == Check && (first.answers != read.answers || (!isPlain && (first.differs || read.differs)))) {
        second = std::move(read);
        stage = isPlain ? Decide : Agree;
        return {};
    }
    // 定夺那遍想得最细，答案和第一遍不一样就连解析一起换掉，免得解析和答案对不上。
    // 前两次已经不一样了，不管第三次怎样都要提醒
    const bool isDecided = stage == Decide;
    const auto &chosen = isDecided && read.answers != first.answers ? read : first;
    auto result = chosen.fields;
    result["note"] = chosen.unsure.isEmpty() ? first.unsure : chosen.unsure;
    result["differs"] = isDecided || first.differs || read.differs;
    return {{}, true, result};
}
