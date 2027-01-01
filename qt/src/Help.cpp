#include "Help.h"
#include "Platform.h"
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>

static const QJsonObject &all() {
    static const auto made = [] { QFile f(":/help.json"); return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject(); }();
    return made;
}
QString Help::say(const QString &id) { return all()["commands"][id]["say"].toString(); }
QString Help::words(const QString &id) { return all()["commands"][id]["find"].toString(); }
QJsonObject Help::math() { return all()["math"].toObject(); }
QString Help::filled(QString text) { return text.replace("{alt}", Platform::name == "mac" ? "左边的 ⌥ " : "左边的 Alt "); }
QString Help::outputWhy() { return all()["output"].toString(); }
QString Help::why(const QString &id, bool isDrawing) {
    QString best;
    qsizetype length = 0;
    // 写得最具体的算；以点结尾的管一类
    for (const QJsonValue r : all()["reasons"].toArray()) for (const QJsonValue v : r["ids"].toArray()) {
        const auto name = v.toString();
        if ((name == id || (name.endsWith('.') && id.startsWith(name))) && name.size() > length) { length = name.size(); best = r["why"].toString(); }
    }
    return best.isEmpty() && isDrawing ? all()["drawing"].toString() : best;
}
QString Help::tip(const QJsonObject &tip) {
    auto text = filled(all()["tips"][tip["at"].toString()].toString());
    text.replace("{letter}", tip["letter"].toString());
    text.replace("{key}", tip["isSpace"].toBool() ? "空格" : " Tab ");
    return text.replace("{next}", all()["nexts"][tip["next"].toString()].toString().replace("{letter}", tip["letter"].toString()));
}
