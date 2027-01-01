#include "Bank.h"
#include <QFile>

// 把题目和试卷整理成核心排版要的样子，写法见 bank/README.md 的“交给核心的试卷”

QJsonObject Bank::layout(const QJsonObject &question, int number) const {
    const auto type = this->type(question["type_id"].toString()), look = type["layout"].toObject();
    return {{"body", question["body"]}, {"number", number}, {"columns", look["option_columns"]}, {"lines", look["answer_lines"]}};
}
void Bank::addPictures(QJsonObject &sheet) const {
    QJsonObject out;
    for (const QJsonValue s : sheet["sections"].toArray()) for (const QJsonValue q : s["questions"].toArray()) for (const auto &key : pictureKeys(q["body"])) {
        if (QFile f(pictureFile(key)); !out.contains(key) && f.open(QFile::ReadOnly)) out[key] = QString::fromLatin1(f.readAll().toBase64());
    }
    sheet["pictures"] = out;
}
QJsonObject Bank::sheet(const QJsonObject &question, const QJsonObject &how) const {
    QJsonObject out = how;
    out.remove("number");
    out["sections"] = QJsonArray{QJsonObject{{"questions", QJsonArray{layout(question, how["number"].toInt())}}}};
    addPictures(out);
    return out;
}

QJsonObject Bank::sheet(const QJsonObject &paper, const QJsonObject &output, bool isForScreen) const {
    const auto place = output["place"].toString("none");
    const bool hasScores = output["scores"].toBool(true), hasRoom = output["room"].toBool(true);
    QJsonArray sections;
    int n = 0;
    for (const QJsonValue s : paper["sections"].toArray()) {
        QJsonArray questions;
        for (const QJsonValue i : s["items"].toArray()) {
            auto q = layout(question(i["question_id"].toInteger()), ++n);
            if (!hasRoom) q.remove("lines");
            // 分值怎么写在卷面上由核心定
            if (const double score = total(i["score"].toObject()); hasScores && score > 0) q["score"] = score;
            questions << q;
        }
        sections << QJsonObject{{"title", s["title"]}, {"note", s["note"]}, {"questions", questions}};
    }
    QJsonObject out{{"title", paper["title"]}, {"sections", sections}, {"answers", QJsonObject{{"place", place}, {"detail", output["detail"].toString("full")}}}};
    if (output.contains("subtitle")) out["subtitle"] = output["subtitle"]; else if (place == "only") out["subtitle"] = "参考答案";
    if (isForScreen) out["width"] = 180;
    addPictures(out);
    return out;
}
