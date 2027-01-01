#include "Bank.h"
#include <QCryptographicHash>
#include <QDir>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QtEndian>
#include <cmath>
#include <optional>

// 配图存在 assets/，文件名是内容的 SHA-256 加扩展名，所以同一张图只有一份，换题库也不重名。

/// 只认“64 位十六进制加扩展名”，免得 ../ 之类跑出文件夹
static bool isKey(const QString &key) {
    static const QRegularExpression good("^[0-9a-f]{64}\\.(png|jpg|gif|webp|svg|tex|figure)$");
    return good.match(key).hasMatch();
}

using Size = std::optional<std::pair<double, double>>;
struct Kind { QString kind, extension; Size size; };

static Size svgSize(const QString &text) {
    static const QRegularExpression tag("<svg[^>]*>"), box("\\sviewBox=[\"']([^\"']*)"), width("\\swidth=[\"']([\\d.]+)"), height("\\sheight=[\"']([\\d.]+)");
    const auto head = tag.match(text).captured();
    const auto n = box.match(head).captured(1).split(QRegularExpression("[\\s,]+"), Qt::SkipEmptyParts);
    if (n.size() == 4 && n[2].toDouble() > 0 && n[3].toDouble() > 0) return std::pair{n[2].toDouble(), n[3].toDouble()};
    const double w = width.match(head).captured(1).toDouble(), h = height.match(head).captured(1).toDouble();
    return w > 0 && h > 0 ? Size({w, h}) : std::nullopt;
}
static Size jpegSize(const QByteArray &b) {
    for (qsizetype i = 2; i + 9 < b.size() && uchar(b[i]) == 0xFF;) {
        const uchar mark = uchar(b[i + 1]);
        // SOF0–SOF15，去掉不是图像头的三种
        if (mark >= 0xC0 && mark <= 0xCF && mark != 0xC4 && mark != 0xC8 && mark != 0xCC) return std::pair<double, double>{qFromBigEndian<quint16>(b.constData() + i + 7), qFromBigEndian<quint16>(b.constData() + i + 5)};
        i += 2 + qFromBigEndian<quint16>(b.constData() + i + 2);
    }
    return {};
}
static Size webpSize(const QByteArray &b) {
    const auto at = [&](int i) { return uint(uchar(b[i])); };
    if (b.size() < 30) return {};
    if (b.mid(12, 4) == "VP8X") return std::pair<double, double>{1 + (at(24) | at(25) << 8 | at(26) << 16), 1 + (at(27) | at(28) << 8 | at(29) << 16)};
    if (b.mid(12, 4) == "VP8L") { const uint n = at(21) | at(22) << 8 | at(23) << 16 | at(24) << 24; return std::pair<double, double>{1 + (n & 0x3FFF), 1 + (n >> 14 & 0x3FFF)}; }
    return std::pair<double, double>{(at(26) | at(27) << 8) & 0x3FFF, (at(28) | at(29) << 8) & 0x3FFF};
}
/// 按内容判断格式，不看扩展名
static std::optional<Kind> sniff(const QByteArray &b) {
    if (b.startsWith("\x89PNG\r\n\x1a\n") && b.size() >= 24) return Kind{"image", "png", std::pair<double, double>{qFromBigEndian<quint32>(b.constData() + 16), qFromBigEndian<quint32>(b.constData() + 20)}};
    if (b.startsWith("\xff\xd8\xff")) return Kind{"image", "jpg", jpegSize(b)};
    if ((b.startsWith("GIF87a") || b.startsWith("GIF89a")) && b.size() >= 10) return Kind{"image", "gif", std::pair<double, double>{qFromLittleEndian<quint16>(b.constData() + 6), qFromLittleEndian<quint16>(b.constData() + 8)}};
    if (b.startsWith("RIFF") && b.mid(8, 4) == "WEBP") return Kind{"image", "webp", webpSize(b)};
    if (b.left(2048).toLower().contains("<svg")) return Kind{"svg", "svg", svgSize(QString::fromUtf8(b))};
    // 编辑器里画的图形，整个存着，见 bank/README.md
    if (b.startsWith('{')) if (const auto o = QJsonDocument::fromJson(b).object(); o["papersmith"] == "figure") {
        const auto f = o["figure"].toObject();
        return Kind{"geosketch", "figure", std::pair{f["width"].toDouble(), f["height"].toDouble()}};
    }
    return {};
}

static QString keyFor(const QByteArray &bytes, const QString &extension) {
    return QString::fromLatin1(QCryptographicHash::hash(bytes, QCryptographicHash::Sha256).toHex()) + "." + extension;
}

QString Bank::checkedPictureKey(const QByteArray &bytes) {
    const auto kind = sniff(bytes);
    if (!kind) fail("不认识的配图格式");
    const auto ext = kind->extension;
    if ((ext == "png" && (bytes.size() < 45 || bytes.mid(12, 4) != "IHDR" || !bytes.endsWith("IEND\xae\x42\x60\x82")))
        || (ext == "jpg" && bytes.lastIndexOf("\xff\xd9") < 3)
        || (ext == "gif" && (bytes.size() < 14 || !bytes.endsWith(';')))
        || (ext == "webp" && (bytes.size() < 30 || qFromLittleEndian<quint32>(bytes.constData() + 4) + quint64(8) != quint64(bytes.size()))))
        fail("配图内容不完整");
    if (kind->kind != "svg" && !kind->size) fail("配图缺少尺寸");
    if (kind->size) {
        const auto [w, h] = *kind->size;
        if (w <= 0 || h <= 0 || w > 32768 || h > 32768 || w * h > 64 * 1024 * 1024) fail("配图尺寸无效或过大");
    }
    return keyFor(bytes, kind->extension);
}

QJsonObject Bank::addPicture(const QByteArray &bytes) {
    if (bytes.isEmpty()) fail("图片是空的");
    if (bytes.size() > 20 * 1024 * 1024) fail("图片太大了（最大 20 MB）");
    const auto kind = sniff(bytes);
    if (!kind) fail("不认识的图片格式，支持 PNG、JPG、GIF、WebP、SVG");
    const auto key = keyFor(bytes, kind->extension), hash = key.left(64);
    if (const auto path = root + "/assets/" + key; !QFile::exists(path)) {
        // 写完整了才换成正式的名字
        QSaveFile f(path);
        if (!f.open(QFile::WriteOnly) || f.write(bytes) != bytes.size() || !f.commit()) fail("配图存不下来：" + f.errorString());
    }
    Query q(db, "INSERT INTO assets (kind, file, hash, width, height, created_at) VALUES (?, ?, ?, ?, ?, strftime('%Y-%m-%dT%H:%M:%SZ', 'now')) ON CONFLICT(file) DO UPDATE SET width = excluded.width, height = excluded.height");
    q.bind(kind->kind).bind(key).bind(hash);
    if (kind->size) q.bind(kind->size->first).bind(kind->size->second); else q.null().null();
    q.run();
    touch();
    return picture(key);
}
QJsonObject Bank::picture(const QString &key) const {
    Query q(db, "SELECT kind, rendered, width, height FROM assets WHERE file = ?");
    if (!q.bind(key).next()) return {};
    return {{"key", key}, {"kind", q.text(0)}, {"display", q.isNull(1) ? key : q.text(1)}, {"width", q.isNull(2) ? QJsonValue() : QJsonValue(q.real(2))}, {"height", q.isNull(3) ? QJsonValue() : QJsonValue(q.real(3))}};
}
QString Bank::pictureFile(const QString &key) const {
    const auto shown = picture(key)["display"].toString();
    const auto path = root + "/assets/" + shown;
    return isKey(shown) && QFile::exists(path) ? path : QString();
}

QStringList pictureKeys(const QJsonValue &body) {
    static const QRegularExpression inText("\\(asset:([^)]*)\\)");
    QStringList out;
    if (body.isString()) {
        const auto text = body.toString();
        for (const auto &m : inText.globalMatch(text)) out << m.captured(1).trimmed();
        return out;
    }
    if (body.isArray()) for (const QJsonValue x : body.toArray()) out << pictureKeys(x);
    const auto o = body.toObject();
    for (auto it = o.begin(); it != o.end(); ++it) {
        if (it->isString() && (it.key() == "asset" || it.key() == "figure")) { if (!it->toString().isEmpty()) out << it->toString(); }
        else out << pictureKeys(it.value());
    }
    return out;
}

/// 没写大小的配图补上默认值：TikZ 按原尺寸（一栏算 425 磅），其他的高度不超过栏宽的 0.42；
/// 只有一张又不太扁的放在题干右边
void Bank::fillFigures(QJsonObject &body) const {
    auto round = [](double x) { return std::round(x * 100) / 100; };
    auto figures = body.value("figures").toArray();
    for (qsizetype i = 0; i < figures.size(); ++i) {
        auto f = figures[i].toObject();
        const auto known = picture(f["asset"].toString());
        const double w = known["width"].toDouble(), h = known["height"].toDouble();
        if (!f.contains("aspect") && w > 0 && h > 0) f["aspect"] = round(h / w);
        const double aspect = f.value("aspect").toDouble(0.75);
        if (!f.contains("width")) {
            if (known["kind"] == "tikz" && w > 0) f["natural"] = f["width"] = round(std::clamp(w / 425, 0.08, 1.0));
            else f["width"] = round(std::max(std::min({0.42 / aspect, 0.5, 0.92 / double(figures.size())}), 0.12));
        }
        if (figures.size() == 1 && !body.contains("figure_layout") && !f.contains("wrap") && !f.contains("at") && aspect >= 0.5 && f["width"].toDouble() <= 0.5) { f["wrap"] = "right"; f["at"] = 0; }
        figures[i] = f;
    }
    if (!figures.isEmpty()) body["figures"] = figures;
    for (auto it = body.begin(); it != body.end(); ++it) {
        if (!it->isArray()) continue;
        auto list = it->toArray();
        bool isChanged = false;
        for (qsizetype i = 0; i < list.size(); ++i) if (auto o = list[i].toObject(); o.contains("figures") || o.contains("parts") || o.contains("children")) { fillFigures(o); list[i] = o; isChanged = true; }
        if (isChanged) it.value() = list;
    }
}

int Bank::sweepPictures() {
    QSet<QString> used;
    {
        Query q(db, "SELECT body FROM questions UNION ALL SELECT question FROM reading_drafts "
                    "UNION ALL SELECT raw FROM reading_pages WHERE raw IS NOT NULL UNION ALL SELECT result FROM draft_help");
        const QRegularExpression key("[0-9a-f]{64}\\.[a-z]+");
        while (q.next()) for (const auto &m : key.globalMatch(q.text(0))) used << m.captured();
    }
    { Query q(db, "SELECT a.file FROM question_sources s JOIN assets a ON a.id = s.snippet_asset"); while (q.next()) used << q.text(0); }
    QStringList spare;
    { Query q(db, "SELECT file, rendered FROM assets"); while (q.next()) if (!used.contains(q.text(0))) { spare << q.text(0); if (!q.isNull(1)) spare << q.text(1); } }
    const QDir from(root + "/assets");
    from.mkpath("不用的");
    int n = 0;
    Transaction step(db);
    for (const auto &key : spare) {
        Query(db, "DELETE FROM assets WHERE file = ?").bind(key).run();
        if (isKey(key) && QFile::rename(from.filePath(key), from.filePath("不用的/" + key))) ++n;
    }
    step.commit();
    touch();
    return n;
}
