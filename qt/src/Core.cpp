#include "Core.h"
#include "Fonts.h"
#include <QDebug>
#include <QDir>
#include <QFile>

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
        // 按键手感、键位、功能区由界面自己用
        if (QStringList{"input", "keymap", "ribbon"}.contains(file.baseName())) continue;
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
Core::Surrounding Core::surrounding() const {
    QByteArray raw;
    int32_t place[2] = {0, 0};
    edu_surrounding(editor.get(), place, &raw, collect);
    return {textFrom(raw), place[0], place[1]};
}
QString Core::selectedText() const { QByteArray raw; edu_copy(editor.get(), &raw, collect); return textFrom(raw); }
