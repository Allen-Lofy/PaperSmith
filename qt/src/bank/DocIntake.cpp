#include "DocIntake.h"
#include "Core.h"
#include "Drawing.h"
#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QPainter>
#include <QRegularExpression>
#include <cmath>

bool DocIntake::handles(const QString &path) { return QStringList{"docx", "wsd", "edudoc"}.contains(QFileInfo(path).suffix().toLower()); }

std::shared_ptr<DocIntake> DocIntake::open(const QString &path, QString *error) {
    static std::shared_ptr<DocIntake> last;
    static QString key;
    const QFileInfo info(path);
    const auto now = path + "|" + QString::number(info.size()) + "|" + QString::number(info.lastModified().toMSecsSinceEpoch());
    if (last && key == now) return last;
    last.reset();
    auto fail = [&](const QString &why) { if (error) *error = why; return std::shared_ptr<DocIntake>(); };
    QFile f(path);
    if (!f.open(QFile::ReadOnly)) return fail("打不开“" + info.fileName() + "”");
    QString why;
    auto made = std::make_shared<DocIntake>();
    made->core = Core::open(f.readAll(), &why);
    if (!made->core) return fail("打不开“" + info.fileName() + "”" + (why.isEmpty() ? "" : "：" + why));
    made->core->set("question.recognize", "");
    made->name = info.completeBaseName();
    made->count = made->core->outputPages();
    const auto s = made->core->state();
    made->size = {s.pageWidth, s.pageHeight};
    last = made;
    key = now;
    return made;
}

QImage DocIntake::picture(int page, int longest) const {
    if (page < 1 || page > count || longest <= 0 || size.isEmpty()) return {};
    const double k = longest / std::max(size.width(), size.height());
    QImage image((size * k).toSize(), QImage::Format_RGB32);
    image.fill(Qt::white);
    QPainter p(&image);
    p.setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
    p.scale(k, k);
    play(core->page(page - 1, EDU_OUTPUT), p);
    return image;
}

/// 只有一张图片的图形取出图片本身，这样能重绘、能换；画出来的图形不动，空的是不用换
static QString plainPicture(Bank &bank, const QString &key, double *width) {
    QFile f(bank.pictureFile(key));
    if (!key.endsWith(".figure") || !f.open(QFile::ReadOnly)) return {};
    const auto packed = QJsonDocument::fromJson(f.readAll()).object();
    const auto figure = packed["figure"].toObject();
    const auto pictures = figure["pictures"].toArray();
    for (auto other : {"shapes", "labels", "texts"}) if (!figure.value(other).toArray().isEmpty()) return {};
    if (pictures.size() != 1 || pictures[0].toObject().contains("crop") || pictures[0].toObject().contains("transform")) return {};
    *width = figure["width"].toDouble();
    try { return bank.addPicture(QByteArray::fromBase64(packed["pictures"][pictures[0]["name"].toString()].toString().toLatin1()))["key"].toString(); }
    catch (const BankError &) { return {}; }
}
/// 自成一段的图片改放在“配图”一栏，选项里的图片也取出来
static QJsonArray settle(Bank &bank, QJsonObject &body, double room) {
    QJsonArray places, figures = body["figures"].toArray();
    static const QRegularExpression alone("(?:^|\\n\\n)!\\[\\]\\(asset:([^)]+)\\)(?=\\n\\n|$)");
    auto stem = body["stem"].toString();
    for (auto m = alone.match(stem); m.hasMatch();) {
        double width = 0;
        auto key = m.captured(1);
        const bool isFigure = key.endsWith(".figure");
        if (isFigure) key = plainPicture(bank, key, &width);
        if (key.isEmpty()) { m = alone.match(stem, m.capturedEnd()); continue; }
        if (!width) width = room * 0.45;
        places.append(QJsonObject{{"path", QJsonArray{"figures", figures.size()}}});
        figures.append(QJsonObject{{"asset", key}, {"width", std::round(std::clamp(width / room, 0.12, 1.0) * 1000) / 1000}, {"wrap", "none"}});
        stem.remove(m.capturedStart(), m.capturedLength());
        m = alone.match(stem, m.capturedStart());
    }
    if (!places.isEmpty()) { body["stem"] = stem.trimmed(); body["figures"] = figures; }
    auto options = body["options"].toArray();
    for (qsizetype i = 0; i < options.size(); ++i) {
        auto o = options[i].toObject();
        double width = 0;
        auto key = o.value("figure").toString();
        if (const auto plain = plainPicture(bank, key, &width); !plain.isEmpty()) { o["figure"] = key = plain; options[i] = o; }
        if (!key.isEmpty()) places.append(QJsonObject{{"path", QJsonArray{"options", i, "figure"}}});
    }
    if (!options.isEmpty()) body["options"] = options;
    return places;
}

QMap<int, QJsonArray> DocIntake::drafts(Bank &bank) const {
    const auto harvest = QJsonDocument::fromJson(core->query("questions")).object();
    // 识别时看到的题号和要留意的地方；本来就标好的文档没有
    const auto seen = QJsonDocument::fromJson(core->query("recognized")).array();
    QMap<int, QJsonArray> regions;
    QMap<int, int> starts;
    for (const QJsonValue p : QJsonDocument::fromJson(core->query("places")).array()) {
        const int number = p["number"].toInt() + 1, page = p["page"].toInt() + 1;
        if (!starts.contains(number)) starts[number] = page;
        auto at = [&](const char *side) { return std::clamp(p[side].toDouble() / size.height(), 0.0, 1.0); };
        regions[number].append(QJsonObject{{"page", page}, {"rect", QJsonArray{0.04, at("top"), 0.96, at("bottom")}}});
    }
    const auto title = harvest["title"].toString().simplified();
    QMap<int, QJsonArray> out;
    for (const QJsonValue q : bank.collected(harvest)) {
        const int number = q["number"].toInt();
        const auto known = seen.at(number - 1);
        QStringList notes;
        for (const QJsonValue c : known["concerns"].toArray()) notes << c.toString();
        // 没有答案的卷子很常见，不算疑问
        if (const auto c = q["concern"].toString(); !c.isEmpty() && c != "没有答案") notes << c;
        auto body = q["body"].toObject();
        // 版心按两边各留 30 毫米算，只用来定图占几成宽
        const auto figures = settle(bank, body, std::max(200.0, size.width() - 170));
        QJsonObject question{{"type_id", q["type_id"]}, {"body", body}, {"source_number", QString::number(known["number"].toInt(number))}, {"source_exam", title.isEmpty() ? name : title}};
        QJsonObject layout{{"regions", regions.value(number)}, {"section", q["section"]}, {"figures", figures}};
        if (!notes.isEmpty()) layout["unsure"] = notes.join("；");
        out[starts.value(number, 1)].append(QJsonObject{{"question", question}, {"layout", layout}});
    }
    return out;
}
