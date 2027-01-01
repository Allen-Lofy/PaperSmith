#pragma once
#include "Bank.h"
#include <QFile>
#include <QHash>
#include <QJsonDocument>

/// 用示例题库.json 造一个题库，测试和截图共用。都是自编的题
inline Bank::Ids demoBank(const QString &folder) {
    Bank bank(folder);
    QFile o(":/bank/outlines/高中数学（人教A版）.json");
    if (o.open(QFile::ReadOnly)) bank.addOutline(QJsonDocument::fromJson(o.readAll()).object());
    QFile file(BANK_TESTS "/示例题库.json");
    if (!file.open(QFile::ReadOnly)) fail("找不到示例题库");
    const auto all = QJsonDocument::fromJson(file.readAll()).object();
    QList<QJsonObject> list;
    for (const QJsonValue v : all["questions"].toArray()) {
        QStringList path;
        for (const QJsonValue p : v["topic"].toArray()) path << p.toString();
        auto body = v["body"].toObject();
        if (v["figure"].isString()) body["figures"] = QJsonArray{QJsonObject{{"asset", bank.addPicture(v["figure"].toString().toUtf8())["key"]}, {"width", 0.24}, {"wrap", "right"}, {"at", 0}}};
        list << QJsonObject{{"subject", "数学"}, {"type_id", v["type"]}, {"difficulty", v["difficulty"]}, {"body", body}, {"knowledge_points", path.isEmpty() ? QJsonArray() : QJsonArray{bank.topicAt("数学", path)}}};
    }
    const auto ids = bank.saveAll(list);
    for (const QJsonValue v : all["papers"].toArray()) {
        Bank::Ids inside;
        QHash<qint64, double> score;
        for (const QJsonValue i : v["items"].toArray()) { const auto id = ids[i.toArray().at(0).toInt()]; inside << id; score[id] = i.toArray().at(1).toDouble(); }
        auto p = bank.addToPaper(bank.savePaper({{"title", v["title"]}, {"kind", v["kind"]}, {"grade", v["grade"]}, {"held_on", v["held_on"]}})["id"].toInteger(), inside);
        auto sections = p["sections"].toArray();
        for (qsizetype s = 0; s < sections.size(); ++s) { auto x = sections[s].toObject(); auto items = x["items"].toArray(); for (qsizetype i = 0; i < items.size(); ++i) { auto y = items[i].toObject(); y["score"] = QJsonObject{{"total", score[y["question_id"].toInteger()]}}; items[i] = y; } x["items"] = items; sections[s] = x; }
        p["sections"] = sections;
        bank.savePaper(p);
    }
    return ids;
}
