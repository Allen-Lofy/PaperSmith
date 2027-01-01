#include "Core.h"
#include "Fonts.h"
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>

void collect(void *sink, const void *bytes, int64_t count) { *static_cast<QByteArray *>(sink) = QByteArray(static_cast<const char *>(bytes), count); }
QString textFrom(const QByteArray &units) { return QString::fromUtf16(reinterpret_cast<const char16_t *>(units.constData()), units.size() / 2); }

QByteArrayView PageDrawing::bytes() const {
    if (!raw) return {};
    int64_t count = 0;
    auto p = edu_drawing_bytes(raw, &count);
    return {static_cast<const char *>(p), count};
}
QByteArray PageDrawing::picture(qint64 id) const { QByteArray out; if (raw) edu_drawing_picture(raw, id, &out, collect); return out; }

void Core::start() {
    static const EduHost host = makeHost();
    edu_host(&host);
    for (const auto &file : QDir(":/config").entryInfoList({"*.json"})) {
        // 键位、功能区、公式收藏由界面自己用
        if (QStringList{"keymap", "ribbon", "library"}.contains(file.baseName())) continue;
        QFile f(file.filePath());
        if (!f.open(QFile::ReadOnly)) continue;
        const auto json = f.readAll();
        if (!edu_config(file.baseName().toUtf8().constData(), json.constData(), json.size())) qWarning() << "规则读不懂" << file.fileName();
    }
}
std::unique_ptr<Core> Core::open(const QByteArray &bytes, QString *error) {
    QByteArray reason;
    auto e = edu_open(bytes.constData(), bytes.size(), &reason, collect);
    if (!e) { if (error) *error = textFrom(reason); return nullptr; }
    return std::unique_ptr<Core>(new Core(e));
}
std::unique_ptr<Core> Core::paper(const QByteArray &json, QString *error) {
    QByteArray reason;
    auto e = edu_paper(json.constData(), json.size(), &reason, collect);
    if (!e) { if (error) *error = textFrom(reason); return nullptr; }
    return std::unique_ptr<Core>(new Core(e));
}
PageDrawing Core::question(const QByteArray &json, QSizeF *size) {
    double box[2] = {0, 0};
    PageDrawing out(edu_question(json.constData(), json.size(), box));
    *size = QSizeF(box[0], box[1]);
    return out;
}
static QJsonObject runScript(QJsonObject req, double width) {
    if (width > 0) req["width"] = width;
    const auto payload = QJsonDocument(req).toJson(QJsonDocument::Compact);
    QByteArray out;
    edu_script(payload.constData(), payload.size(), &out, collect);
    return QJsonDocument::fromJson(out).object();
}
QJsonObject Core::script(const QString &script, double width) { return runScript({{"script", script}}, width); }
QJsonObject Core::scripts(const QStringList &scripts, double width) { return runScript({{"scripts", QJsonArray::fromStringList(scripts)}}, width); }
QString Core::scriptGuide() {
    QByteArray out;
    edu_script_guide(&out, collect);
    return QString::fromUtf8(out);
}
QByteArray Core::save(int kind, QString *error) const {
    QByteArray out;
    if (edu_save(editor.get(), kind, &out, collect)) return out;
    if (error) *error = textFrom(out);
    return {};
}
QVector<QRectF> Core::rects(int what, int page) const {
    QByteArray raw;
    edu_rects(editor.get(), what, page, &raw, collect);
    QVector<QRectF> out;
    auto r = reinterpret_cast<const EduRect *>(raw.constData());
    for (qsizetype i = 0; i < raw.size() / qsizetype(sizeof(EduRect)); ++i) out.append(QRectF(r[i].x, r[i].y, r[i].width, r[i].height));
    return out;
}
PageDrawing Core::snippet(const QString &markup, double points, const QString &color, QSizeF *size) {
    double box[2] = {0, 0};
    PageDrawing out(edu_snippet(reinterpret_cast<const uint16_t *>(markup.utf16()), int(markup.size()), points, color.toUtf8().constData(), box));
    *size = QSizeF(box[0], box[1]);
    return out;
}
Core::Surrounding Core::surrounding() const {
    QByteArray raw;
    int32_t place[2] = {0, 0};
    edu_surrounding(editor.get(), place, &raw, collect);
    return {textFrom(raw), place[0], place[1]};
}
QString Core::selectedText() const { QByteArray raw; edu_copy(editor.get(), &raw, collect); return textFrom(raw); }
