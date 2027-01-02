#include "Share.h"
#include "Text.h"
#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QXmlStreamReader>
#include <cmath>
#include <map>
#include <tuple>

namespace {
constexpr qint64 MiB = 1024 * 1024;
constexpr qint64 pictureLimit = 20 * MiB, picturesLimit = 256 * MiB, fileLimit = 384 * MiB;
constexpr qint64 recordLimit = 4 * MiB, recordsLimit = 64 * MiB;
constexpr qsizetype countLimit = 100000;
/// 软件原来叫 PaperSmith。这是格式名，不跟着改，两边的旧题目包才都能互相导入
const QString format = "PaperSmith Question Package";
const QString journalPrefix = ".题目包导入-";

QByteArray json(const QJsonObject &o) { return QJsonDocument(o).toJson(QJsonDocument::Compact); }
QByteArray quoted(const QString &s) { return QJsonDocument(QJsonArray{s}).toJson(QJsonDocument::Compact).sliced(1).chopped(1); }

bool pictureName(const QString &name) {
    static const QRegularExpression key("\\A[0-9a-f]{64}\\.(png|jpg|gif|webp|svg|figure)\\z");
    return key.match(name).hasMatch();
}

void nameCheck(const QString &s, qsizetype max) {
    if (s.trimmed().isEmpty() || s.size() > max || s.contains(QChar::Null) || s == "." || s == ".."
        || s.contains("../") || s.contains("..\\")) fail("名称为空、太长或含有不安全的路径符号：" + s.left(60));
}

QJsonValue cleanBody(const QJsonValue &v, bool answers, const QHash<QString, QString> &replaced = {}) {
    if (v.isArray()) {
        QJsonArray a;
        for (const QJsonValue x : v.toArray()) a << cleanBody(x, answers, replaced);
        return a;
    }
    if (v.isString() && !replaced.isEmpty()) {
        static const QRegularExpression inText("\\(asset:([^)]*)\\)");
        const auto original = v.toString();
        auto text = original;
        qsizetype delta = 0;
        for (const auto &m : inText.globalMatch(original)) {
            const auto key = replaced.value(m.captured(1).trimmed());
            if (key.isEmpty()) continue;
            text.replace(m.capturedStart(1) + delta, m.capturedLength(1), key);
            delta += key.size() - m.capturedLength(1);
        }
        return text;
    }
    if (!v.isObject()) return v;
    auto o = v.toObject();
    for (auto k : {"audio", "path", "file", "file_path", "source_path"}) o.remove(k);
    if (!answers) for (auto k : {"answer", "answers", "solution", "brief", "sample", "condition_answers"}) o.remove(k);
    for (auto it = o.begin(); it != o.end(); ++it) {
        const auto replacement = it.key() == "asset" || it.key() == "figure" ? replaced.value(it->toString()) : QString();
        if (!replacement.isEmpty()) it.value() = replacement;
        else if (it->isObject() || it->isArray() || (it->isString() && !replaced.isEmpty())) it.value() = cleanBody(it.value(), answers, replaced);
    }
    return o;
}

// 大图逐张读，题目逐条交给 Qt 验证 JSON。
class JsonInput {
public:
    explicit JsonInput(QFile &f) : file(f), base(f.pos()) {}
    qint64 position() const { return base + at; }
    char peek() {
        if (at == buffer.size()) {
            base += at;
            at = 0;
            buffer = file.read(64 * 1024);
            if (base + buffer.size() > fileLimit) fail("题目包太大了（最大 384 MB）");
            if (buffer.isEmpty()) {
                if (file.error() != QFileDevice::NoError) fail("读不出题目包：" + file.errorString());
                return 0;
            }
        }
        return buffer[at];
    }
    void space() { while (blank(peek())) ++at; }
    bool take(char c) { space(); if (peek() != c || at == buffer.size()) return false; ++at; return true; }
    void need(char c) { if (!take(c)) broken(); }
    bool ended() { space(); peek(); return at == buffer.size(); }
    QByteArray value(qint64 limit) {
        space();
        QByteArray out;
        int depth = 0;
        bool inString = false, escaped = false;
        const char first = peek();
        if (!first || first == '}' || first == ']' || first == ',') broken();
        const bool simple = first != '{' && first != '[' && first != '"';
        do {
            const char c = peek();
            if (!c) broken();
            if (simple && (blank(c) || c == '}' || c == ']' || c == ',')) break;
            ++at;
            out += c;
            if (out.size() > limit) fail(limit > recordLimit ? "单张配图太大了（最大 20 MB）" : "题目包有一项太大");
            if (inString) {
                if (escaped) escaped = false;
                else if (c == '\\') escaped = true;
                else if (c == '"') inString = false;
            } else if (c == '"') inString = true;
            else if (c == '{' || c == '[') { if (++depth > 64) fail("题目包的内容嵌套太深"); }
            else if (c == '}' || c == ']') --depth;
        } while (simple || inString || depth > 0);
        return out;
    }
    QJsonValue item(qint64 limit = recordLimit) { return parsed(value(limit)); }
    void each(char start, char finish, const std::function<void()> &one) {
        need(start);
        if (take(finish)) return;
        do { one(); } while (take(','));
        need(finish);
    }
    static QJsonValue parsed(const QByteArray &raw) {
        QJsonParseError error;
        const auto doc = QJsonDocument::fromJson("[" + raw + "]", &error);
        if (error.error != QJsonParseError::NoError || doc.array().size() != 1) broken();
        return doc.array().first();
    }
    [[noreturn]] static void broken() { fail("题目包不是完整的 JSON，可能没传完"); }
private:
    static bool blank(char c) { return c == ' ' || c == '\t' || c == '\r' || c == '\n'; }
    QFile &file;
    QByteArray buffer;
    qint64 base = 0;
    qsizetype at = 0;
};

QByteArray decodeImage(const QByteArray &raw) {
    if (!raw.startsWith('"') || !raw.endsWith('"')) fail("配图内容应该是 base64 文字");
    const auto encoded = raw.contains('\\') ? JsonInput::parsed(raw).toString().toLatin1()
        : QByteArray::fromRawData(raw.constData() + 1, raw.size() - 2);
    auto decoded = QByteArray::fromBase64Encoding(encoded, QByteArray::AbortOnBase64DecodingErrors);
    if (!decoded || decoded.decoded.isEmpty()) fail("配图的 base64 内容不对");
    if (decoded.decoded.size() > pictureLimit) fail("单张配图太大了（最大 20 MB）");
    return std::move(decoded.decoded);
}

QJsonValue field(const QJsonObject &o, const QString &key, QJsonValue::Type type, bool required = true) {
    const auto v = o.value(key);
    if (v.type() != type && (required || (!v.isUndefined() && !v.isNull()))) fail("题目包里的“" + key + "”字段类型不对");
    return v;
}
QStringList pathNames(const QJsonValue &value) {
    if (!value.isArray() || value.toArray().isEmpty() || value.toArray().size() > 64) fail("章节路径应该是 1 至 64 个名称");
    QStringList names;
    for (const QJsonValue v : value.toArray()) {
        nameCheck(v.toString().simplified(), 60);
        names << v.toString().simplified();
    }
    return names;
}

void coordinates(const QJsonValue &value, qsizetype count) {
    const auto numbers = value.toArray();
    if (numbers.size() < count) fail("可编辑图形的坐标不完整");
    for (const QJsonValue n : numbers) if (!n.isDouble() || std::abs(n.toDouble()) > 1e7) fail("可编辑图形的坐标无效");
}

QByteArray withoutMedia(const QByteArray &bytes) {
    auto packed = QJsonDocument::fromJson(bytes).object();
    auto figure = packed["figure"].toObject();
    if (!figure.contains("media")) return bytes;
    figure.remove("media");
    packed["figure"] = figure;
    return json(packed);
}

struct ImageAt { qint64 offset, length; };
struct Package {
    QList<QJsonObject> questions, types;
    QHash<QString, ImageAt> images;
    qint64 bytes = 0;
};

using PictureCheck = std::function<QByteArray(const QString &, QByteArray)>;
Package load(QFile &file, const PictureCheck &check) {
    if (!QFileInfo(file).isFile() || !file.open(QFile::ReadOnly)) fail("打不开题目包：" + file.errorString());
    Package p;
    p.bytes = file.size();
    if (p.bytes > fileLimit) fail("题目包太大了（最大 384 MB）");
    if (file.peek(3) == "\xef\xbb\xbf") file.seek(3);
    JsonInput in(file);
    QJsonObject header;
    QSet<QString> seen;
    qint64 imageBytes = 0, recordBytes = 0;
    in.each('{', '}', [&] {
        const auto key = in.item(1024).toString();
        if (seen.contains(key)) fail("题目包的字段重复了：" + key);
        seen << key;
        in.need(':');
        if (key == "questions" || key == "types") {
            auto &rows = key == "questions" ? p.questions : p.types;
            in.each('[', ']', [&] {
                const auto raw = in.value(recordLimit);
                recordBytes += raw.size();
                if (recordBytes > recordsLimit || rows.size() >= countLimit) fail("题目包里的题目或题型太多了");
                const auto row = JsonInput::parsed(raw);
                if (!row.isObject()) fail(key == "questions" ? "每道题应该是一个对象" : "每个题型应该是一个对象");
                rows << row.toObject();
            });
        } else if (key == "pictures") {
            in.each('{', '}', [&] {
                const auto name = in.item(1024).toString();
                if (!pictureName(name) || p.images.contains(name)) fail("配图名称无效或重复：" + name.left(80));
                in.need(':');
                in.space();
                const auto offset = in.position();
                const auto raw = in.value(4 * ((pictureLimit + 2) / 3) + 2);
                try { imageBytes += check(name, decodeImage(raw)).size(); }
                catch (const BankError &e) { fail("配图 " + name.left(12) + "…：" + e.text); }
                if (imageBytes > picturesLimit) fail("题目包的配图合计超过 256 MB");
                p.images.insert(name, {offset, raw.size()});
            });
        } else {
            if (!QStringList{"format", "version", "software", "count", "exported_at"}.contains(key)) fail("题目包有不认识的字段：" + key.left(60));
            const auto v = in.item(1024);
            if (key == "version" && v.toInteger() > 1) fail("题目包版本太新，请更新 EduPaper 后再导入");
            header[key] = v;
        }
    });
    if (!in.ended()) JsonInput::broken();
    if (field(header, "format", QJsonValue::String) != format) fail("这不是 EduPaper 题目包");
    if (field(header, "version", QJsonValue::Double).toInteger() != 1) fail("题目包版本无效");
    if (field(header, "software", QJsonValue::String).toString().isEmpty()) fail("题目包缺少软件名称");
    if (!QDateTime::fromString(field(header, "exported_at", QJsonValue::String).toString(), Qt::ISODate).isValid()) fail("题目包的导出时间不对");
    if (!seen.contains("questions") || !seen.contains("types") || !seen.contains("pictures")) fail("题目包缺少题目、题型或配图列表");
    if (p.questions.isEmpty() || field(header, "count", QJsonValue::Double).toInteger(-1) != p.questions.size()) fail("题目包里的题目数量不对");
    return p;
}

// 查重表的 exact 列就是 Bank 判定“同一道题”所用的指纹。
qint64 sameQuestion(sqlite3 *db, const QJsonObject &body) {
    Query q(db, "SELECT p.question_id FROM prints p JOIN questions q ON q.id = p.question_id WHERE p.exact = ? AND q.deleted_at IS NULL ORDER BY p.question_id LIMIT 1");
    return q.bind(fingerprint(body).exact).next() ? q.number(0) : 0;
}

using TopicKey = std::tuple<QString, qint64, QString>;
using TopicMap = std::map<TopicKey, qint64>;
TopicMap topicMap(const Bank &bank) {
    TopicMap map;
    for (const QJsonValue t : bank.topics()) map[{t["subject"].toString(), t["parent_id"].toInteger(), t["name"].toString()}] = t["id"].toInteger();
    return map;
}

QJsonObject questionData(const QJsonObject &row, const QList<QJsonObject> &types, const Package &pack, qsizetype i) {
    try {
        const auto t = field(row, "type", QJsonValue::Double).toInteger();
        if (t < 1 || t > types.size()) fail("题型序号不对");
        const auto parent = field(row, "variant_of", QJsonValue::Double, false);
        if (!parent.isUndefined() && (parent.toInteger() < 1 || parent.toInteger() > pack.questions.size()
            || parent.toInteger() == i + 1 || pack.questions[parent.toInteger() - 1].contains("variant_of"))) fail("变式指向的原题不对");
        const auto subject = field(row, "subject", QJsonValue::String);
        nameCheck(subject.toString(), 120);
        const auto body = field(row, "body", QJsonValue::Object).toObject();
        checkBody(types[t - 1], body);
        if (cleanBody(body, true) != body) fail("题目含有外部文件或路径字段");
        for (const auto &key : pictureKeys(body)) if (!pack.images.contains(key)) fail("缺少题目引用的配图 " + key.left(80));
        for (const QJsonValue tag : field(row, "tags", QJsonValue::Array).toArray()) {
            if (!tag.isString()) fail("标签应该是文字");
            nameCheck(tag.toString(), 240);
        }
        for (const QJsonValue chapter : field(row, "chapters", QJsonValue::Array).toArray()) {
            nameCheck(field(chapter.toObject(), "subject", QJsonValue::String).toString(), 120);
            pathNames(chapter["path"]);
        }
        QJsonObject q{{"body", body}, {"subject", subject}, {"tags", row["tags"]}, {"origin", "imported"}};
        for (auto k : {"grade", "source_region", "source_exam", "source_number"})
            if (row.contains(k)) q[k] = field(row, k, QJsonValue::String, false);
        for (auto k : {"difficulty", "source_year"}) if (row.contains(k)) {
            const auto v = field(row, k, QJsonValue::Double, false);
            const auto n = v.toInteger(-1);
            if (!v.isNull() && (k == QString("difficulty") ? n < 1 || n > 5 : n != v.toDouble())) fail("“" + QString(k) + "”的数字不对");
            q[k] = v;
        }
        return q;
    } catch (const BankError &e) { fail(QString("第 %1 道题：%2").arg(i + 1).arg(e.text)); }
}

QByteArray fromBank(const Bank &bank, const QString &key, bool bytes, qint64 &size) {
    if (!pictureName(key) || bank.picture(key).isEmpty()) fail("题库缺少配图 " + key.left(80));
    QFile file(bank.folder() + "/assets/" + key);
    if (!QFileInfo(file).isFile() || QFileInfo(file).isSymLink()) fail("找不到配图文件 " + key.left(12) + "…");
    size = file.size();
    if (size <= 0 || size > pictureLimit) fail("配图是空的或超过 20 MB");
    if (!bytes) return {};
    if (!file.open(QFile::ReadOnly)) fail("读不出配图：" + file.errorString());
    const auto out = file.read(size + 1);
    if (out.size() != size) fail("配图在导出时变了，请再试一次");
    return out;
}
}

QJsonObject Share::packageType(QJsonObject type) {
    nameCheck(field(type, "name", QJsonValue::String).toString(), 120);
    field(type, "base", QJsonValue::String);
    for (auto k : {"label_style", "custom_labels"}) field(type, k, QJsonValue::String, false);
    for (auto k : {"multiple", "shuffle", "statements"}) field(type, k, QJsonValue::Bool, false);
    for (auto k : {"option_count", "min_answers"}) {
        const auto v = field(type, k, QJsonValue::Double, false);
        if (v.isDouble() && (v.toInteger(-1) < 0 || v.toInteger() > 1000)) fail("题型里的数量不对");
    }
    for (const auto &[key, names] : {std::pair{QString("layout"), QStringList{"option_columns", "answer_lines", "section_title"}},
                                     {QString("scoring"), QStringList{"full", "partial", "partial_score", "per_blank"}}}) {
        QJsonObject out;
        const auto o = field(type, key, QJsonValue::Object, false).toObject();
        for (const auto &name : names) if (o.contains(name)) {
            const auto v = field(o, name, name == "section_title" || name == "partial" ? QJsonValue::String : QJsonValue::Double);
            if (v.isDouble() && (v.toDouble() < 0 || v.toDouble() > 3000)) fail("题型里的分值或版式数字不对");
            out[name] = v;
        }
        type[key] = out;
    }
    QJsonObject kept;
    for (auto k : {"name", "base", "label_style", "custom_labels", "multiple", "shuffle", "statements",
                   "option_count", "min_answers", "layout", "scoring"}) if (type.contains(k)) kept[k] = type[k];
    return Bank::checkedType(kept);
}

QByteArray Share::checkedPicture(const QString &key, QByteArray bytes) {
    if (Bank::checkedPictureKey(bytes) != key) fail("内容与配图名称不符，图片可能被改过");
    if (key.endsWith(".svg")) {
        QXmlStreamReader xml(bytes);
        bool svg = false;
        while (!xml.atEnd()) {
            const auto token = xml.readNext();
            if (token == QXmlStreamReader::DTD || token == QXmlStreamReader::EntityReference) fail("SVG 配图含有外部声明");
            if (!xml.isStartElement()) continue;
            if (!svg) {
                if (xml.name() != QStringLiteral("svg")) fail("SVG 配图的根元素不对");
                svg = true;
            }
            for (const auto &a : xml.attributes()) if (a.name() == QStringLiteral("href")) {
                const auto v = a.value();
                if (!v.startsWith('#') && !v.startsWith(QStringLiteral("data:image/"))) fail("SVG 配图引用了外部文件");
            }
        }
        if (!svg || xml.hasError()) fail("SVG 配图内容不完整");
    }
    if (key.endsWith(".figure")) {
        const auto o = QJsonDocument::fromJson(bytes).object();
        const auto figure = o["figure"].toObject();
        if (!figure["media"].isUndefined() && !figure["media"].isNull()) fail("可编辑图形引用了外部音视频");
        const auto shapes = field(figure, "shapes", QJsonValue::Array).toArray();
        const auto labels = field(figure, "labels", QJsonValue::Array).toArray();
        const auto pictures = field(figure, "pictures", QJsonValue::Array, false).toArray();
        const auto texts = field(figure, "texts", QJsonValue::Array, false).toArray();
        const auto links = field(figure, "links", QJsonValue::Array, false).toArray();
        if (shapes.size() + labels.size() + pictures.size() + texts.size() + links.size() > 10000
            || shapes.size() * (pictures.size() + texts.size()) > 1000000) fail("可编辑图形的元素太多");
        auto optional = [](const QJsonObject &part, const QString &key, qsizetype n) {
            const auto v = field(part, key, QJsonValue::Array, false);
            if (v.isArray()) coordinates(v, n);
        };
        optional(figure, "offset", 2);
        for (const QJsonValue s : shapes) {
            for (const QJsonValue p : field(s.toObject(), "points", QJsonValue::Array).toArray()) coordinates(p, 2);
            optional(s.toObject(), "phase", 2);
        }
        for (const QJsonValue label : labels) { coordinates(label["anchor"], 2); coordinates(label["offset"], 2); }
        for (const QJsonValue text : texts) {
            const auto part = text.toObject();
            coordinates(text["frame"], text["pin"].isArray() ? 2 : 3);
            for (auto k : {"pin", "padding", "anchor"}) optional(part, k, 2);
            optional(part, "transform", 4);
        }
        for (const QJsonValue link : links) {
            coordinates(link["origin"], 2);
            for (const QJsonValue p : link["part"]["points"].toArray()) coordinates(p, 2);
        }
        const auto images = field(o, "pictures", QJsonValue::Object).toObject();
        for (const QJsonValue pic : pictures) {
            const auto name = pic["name"].toString();
            if (name.isEmpty() || !images.value(name).isString()) fail("可编辑图形缺少内嵌图片");
            coordinates(pic["frame"], 4);
            optional(pic.toObject(), "crop", 4);
            optional(pic.toObject(), "transform", 4);
        }
        for (auto it = images.begin(); it != images.end(); ++it) {
            auto data = QByteArray::fromBase64Encoding(it->toString().toLatin1(), QByteArray::AbortOnBase64DecodingErrors);
            if (!data) fail("可编辑图形的内嵌图片编码不对");
            const auto inner = Bank::checkedPictureKey(data.decoded);
            if (inner.endsWith(".figure")) fail("可编辑图形不能套在另一个图形里");
            if (inner.endsWith(".svg")) checkedPicture(inner, std::move(data.decoded));
        }
    }
    return bytes;
}

qint64 Share::estimate(const Bank &bank, const Bank::Ids &ids, ExportOptions options) { return output(bank, ids, {}, options); }
void Share::write(const Bank &bank, const Bank::Ids &ids, const QString &path, ExportOptions options) {
    if (QFileInfo(path).suffix().compare("psq", Qt::CaseInsensitive)) fail("题目包的文件名应以 .psq 结尾");
    output(bank, ids, path, options);
}

qint64 Share::output(const Bank &bank, const Bank::Ids &given, const QString &path, ExportOptions options) {
    Bank::Ids ids;
    QSet<qint64> seen;
    for (const auto id : given) if (!seen.contains(id)) { seen << id; ids << id; }
    if (ids.isEmpty()) fail("没有题目可以存进题目包");
    if (ids.size() > countLimit) fail("题目太多了，请分成几个包");
    QSaveFile file(path);
    const bool writing = !path.isEmpty();
    if (writing && !file.open(QFile::WriteOnly)) fail("题目包存不下来：" + file.errorString());
    qint64 bytes = 0, imageBytes = 0, recordBytes = 0;
    auto count = [&](qint64 n) {
        bytes += n;
        if (bytes > fileLimit) fail("题目包太大了（最大 384 MB），请分成几个包");
    };
    auto put = [&](const QByteArray &part) {
        count(part.size());
        if (writing && file.write(part) != part.size()) fail("题目包存不下来：" + file.errorString());
    };
    auto record = [&](const QJsonObject &o) {
        const auto line = json(o);
        recordBytes += line.size();
        if (line.size() > recordLimit || recordBytes > recordsLimit) fail("题目内容太大了，请分成几个包");
        put(line);
    };
    QHash<qint64, QJsonObject> topics;
    for (const QJsonValue t : bank.topics()) topics.insert(t["id"].toInteger(), t.toObject());
    QHash<QString, qsizetype> roots, first, typeNumbers;
    QList<QJsonObject> types;
    QStringList images;
    QHash<QString, QString> originals, aliases;
    for (qsizetype i = 0; i < ids.size(); ++i) {
        Query q(bank.db, "SELECT uuid, variant_of FROM questions WHERE id = ?");
        if (!q.bind(ids[i]).next()) fail("有一道题已经找不到了");
        if (q.isNull(1)) roots[q.text(0)] = i + 1;
        else if (!first.contains(q.text(1))) first[q.text(1)] = i + 1;
    }
    put("{\n  \"format\": " + quoted(format) + ",\n  \"version\": 1,\n  \"software\": \"EduPaper\",\n  \"count\": "
        + QByteArray::number(ids.size()) + ",\n  \"exported_at\": " + quoted(QDateTime::currentDateTimeUtc().toString(Qt::ISODate)) + ",\n  \"questions\": [\n");
    for (qsizetype i = 0; i < ids.size(); ++i) {
        const auto q = bank.question(ids[i]);
        const auto id = q["type_id"].toString();
        if (!typeNumbers.contains(id)) {
            types << packageType(bank.type(id));
            typeNumbers[id] = types.size();
        }
        QJsonObject row;
        for (auto k : {"subject", "grade", "difficulty", "tags"}) row[k] = q[k];
        if (options.sources) for (auto k : {"source_year", "source_region", "source_exam", "source_number"}) row[k] = q[k];
        row["type"] = typeNumbers.value(id);
        auto body = cleanBody(q["body"], options.answers);
        checkBody(types[row["type"].toInteger() - 1], body.toObject());
        QHash<QString, QString> replaced;
        for (const auto &key : pictureKeys(body)) {
            if (!aliases.contains(key)) {
                auto name = key;
                if (key.endsWith(".figure")) {
                    qint64 size = 0;
                    const auto bytes = fromBank(bank, key, true, size);
                    if (Bank::checkedPictureKey(bytes) != key) fail("题库里的可编辑图形内容不对");
                    name = Bank::checkedPictureKey(withoutMedia(bytes));
                }
                aliases[key] = name;
                if (!originals.contains(name)) { originals[name] = key; images << name; }
            }
            if (const auto name = aliases.value(key); name != key) replaced[key] = name;
        }
        if (!replaced.isEmpty()) body = cleanBody(body, true, replaced);
        row["body"] = body;
        const auto parent = q["variant_of"].toString();
        if (const auto n = roots.value(parent, first.value(parent)); n && n != i + 1) row["variant_of"] = n;
        QJsonArray chapters;
        for (const QJsonValue t : q["knowledge_points"].toArray()) {
            QJsonArray names;
            auto at = t.toInteger();
            const auto subject = topics.value(at)["subject"].toString();
            nameCheck(subject, 120);
            while (at) {
                const auto node = topics.value(at);
                const auto name = node["name"].toString();
                nameCheck(name, 60);
                names.prepend(name);
                if (names.size() > 64) fail("章节层级太深了");
                at = node["parent_id"].toInteger();
            }
            chapters << QJsonObject{{"subject", subject}, {"path", names}};
        }
        row["chapters"] = chapters;
        put(i ? ",\n    " : "    ");
        record(row);
    }
    put("\n  ],\n  \"types\": [\n");
    for (qsizetype i = 0; i < types.size(); ++i) {
        put(i ? ",\n    " : "    ");
        record(types[i]);
    }
    put("\n  ],\n  \"pictures\": {");
    for (qsizetype i = 0; i < images.size(); ++i) {
        const auto &key = images[i];
        qint64 size = 0;
        const auto original = originals.value(key);
        auto data = fromBank(bank, original, writing || original != key, size);
        if (original != key) { data = withoutMedia(data); size = data.size(); }
        imageBytes += size;
        if (imageBytes > picturesLimit) fail("题目包的配图合计超过 256 MB，请分成几个包");
        put((i ? ",\n    " : "\n    ") + quoted(key) + ": \"");
        if (writing) put(checkedPicture(key, std::move(data)).toBase64());
        else count(4 * ((size + 2) / 3));
        put("\"");
    }
    put("\n  }\n}\n");
    if (writing && !file.commit()) fail("题目包存不下来：" + file.errorString());
    return bytes;
}

Share::Preview Share::look(const QString &path, const Bank *bank) {
    QFile file(path);
    auto pack = load(file, checkedPicture);
    for (auto &type : pack.types) type = packageType(type);
    const auto topics = bank ? topicMap(*bank) : TopicMap{};
    QSet<QString> missing;
    Preview result;
    result.bytes = pack.bytes;
    result.count = pack.questions.size();
    for (qsizetype i = 0; i < pack.questions.size(); ++i) {
        const auto &row = pack.questions[i];
        const auto q = questionData(row, pack.types, pack, i);
        if (bank && sameQuestion(bank->db, q["body"].toObject())) ++result.same;
        ++result.types[pack.types[row["type"].toInteger() - 1]["name"].toString()];
        if (row["chapters"].toArray().isEmpty()) ++result.chapters["待归类"];
        QSet<QString> counted;
        for (const QJsonValue c : row["chapters"].toArray()) {
            const auto subject = c["subject"].toString().trimmed();
            const auto names = pathNames(c["path"]);
            const auto title = subject + " › " + names.join(" › ");
            if (!counted.contains(title)) { counted << title; ++result.chapters[title]; }
            qint64 at = 0;
            QStringList here{subject};
            for (const auto &name : names) {
                const auto it = topics.find({subject, at, name});
                at = at >= 0 && it != topics.end() ? it->second : -1;
                here << name;
                if (at < 0) missing << here.join(" › ");
            }
        }
    }
    result.newChapters = missing.values();
    result.newChapters.sort();
    return result;
}

void Share::recoverFiles(Bank &bank) {
    const QDir root(bank.folder());
    const auto logs = root.entryList({journalPrefix + "*"}, QDir::Files | QDir::Hidden | QDir::NoSymLinks);
    if (logs.isEmpty()) return;
    Transaction step(bank.db, true);
    static const QRegularExpression custom("\\At-[0-9a-f-]{36}\\.json\\z");
    for (const auto &name : logs) {
        QFile log(root.filePath(name));
        if (!log.open(QFile::ReadOnly)) fail("读不出上次导入题目包的记录");
        while (!log.atEnd()) {
            const auto line = log.readLine(128);
            if (!line.endsWith('\n')) break;
            const auto relative = QString::fromLatin1(line.chopped(1));
            const auto dir = relative.section('/', 0, 0), key = relative.section('/', 1);
            const bool asset = dir == "assets" && pictureName(key);
            if (!asset && !(dir == "types" && custom.match(key).hasMatch())) fail("上次导入题目包的记录有无效的文件名");
            Query used(bank.db, asset ? "SELECT 1 FROM assets WHERE file = ?" : "SELECT 1 FROM questions WHERE type_id = ? LIMIT 1");
            if (used.bind(asset ? key : key.chopped(5)).next()) continue;
            if (QFileInfo(root.filePath(dir)).isSymLink()) fail("题库的配图或题型文件夹指向了别处");
            if (const auto f = root.filePath(relative); QFileInfo::exists(f) && !QFile::remove(f)) fail("清理不了上次导入题目包留下的文件：" + key);
        }
        log.close();
        if (!log.remove()) fail("清理不了上次导入题目包的记录");
    }
    step.commit();
}

Share::Result Share::read(Bank &bank, const QString &path, const ImportOptions &options, const Progress &progress) {
    QFile file(path);
    auto pack = load(file, checkedPicture);
    for (auto &type : pack.types) type = packageType(type);
    const auto tag = options.tag.trimmed();
    if (!tag.isEmpty()) nameCheck(tag, 240);
    const auto revision = bank.changes;
    QStringList made;
    QFile journal(bank.folder() + "/" + journalPrefix + newUuid());
    auto remember = [&](const QString &relative) {
        if (!journal.isOpen() && !journal.open(QFile::WriteOnly | QFile::NewOnly)) fail("存不下题目包的导入记录");
        const auto line = relative.toLatin1() + '\n';
        if (journal.write(line) != line.size() || !journal.flush()) fail("存不下题目包的导入记录");
        made << bank.folder() + "/" + relative;
    };
    Transaction step(bank.db, true);
    try {
        Transaction changes(bank.db);
        auto topics = options.chapters ? topicMap(bank) : TopicMap{};
        auto known = bank.types();
        QHash<qsizetype, QString> types;
        QList<qint64> ids(pack.questions.size(), 0);
        QList<bool> inserted(pack.questions.size(), false);
        QSet<QString> images;
        Result result;
        if (progress) progress(0, pack.questions.size());
        for (qsizetype i = 0; i < pack.questions.size(); ++i) {
            const auto &row = pack.questions[i];
            auto q = questionData(row, pack.types, pack, i);
            const auto body = q["body"].toObject();
            if (const auto same = options.skipSame ? sameQuestion(bank.db, body) : 0) {
                ids[i] = same;
                ++result.skipped;
                if (progress) progress(i + 1, pack.questions.size());
                continue;
            }
            const auto number = row["type"].toInteger();
            if (!types.contains(number)) {
                auto type = pack.types[number - 1];
                const auto name = type["name"].toString();
                for (int n = 1;; ++n) {
                    if (n > 1) {
                        const auto suffix = QString("（%1）").arg(n);
                        type["name"] = name.left(120 - suffix.size()) + suffix;
                    }
                    QJsonValue match;
                    for (const QJsonValue t : known) if (t["name"] == type["name"]) { match = t; break; }
                    if (match.isNull()) {
                        const auto dir = bank.folder() + "/types";
                        if (QFileInfo(dir).isSymLink()) fail("题库的题型文件夹指向了别处");
                        QString id, file;
                        do { id = "t-" + newUuid(); file = dir + "/" + id + ".json"; }
                        while (QFileInfo::exists(file) || QFileInfo(file).isSymLink());
                        type["id"] = id;
                        remember("types/" + id + ".json");
                        bank.writeType(type);
                        known << type;
                        types[number] = id;
                        break;
                    }
                    if (packageType(match.toObject()) == type) {
                        types[number] = match["id"].toString();
                        break;
                    }
                }
            }
            q["type_id"] = types.value(number);
            for (const auto &key : pictureKeys(body)) if (!images.contains(key)) {
                const auto location = pack.images.value(key);
                if (!file.seek(location.offset)) fail("读不出题目包里的配图");
                auto data = checkedPicture(key, decodeImage(file.read(location.length)));
                const auto dir = bank.folder() + "/assets", target = dir + "/" + key;
                if (QFileInfo(dir).isSymLink() || QFileInfo(target).isSymLink()) fail("题库的配图文件指向了别处");
                if (QFileInfo::exists(target)) {
                    QFile existing(target);
                    if (!existing.open(QFile::ReadOnly) || existing.size() != data.size() || existing.read(data.size()) != data)
                        fail("题库里已有的配图内容不对：" + key.left(12) + "…");
                } else remember("assets/" + key);
                bank.addPicture(data);
                images << key;
            }
            QJsonArray chapters;
            if (options.chapters) for (const QJsonValue c : row["chapters"].toArray()) {
                const auto subject = c["subject"].toString().trimmed();
                qint64 at = 0;
                for (const auto &name : pathNames(c["path"])) {
                    auto &id = topics[{subject, at, name}];
                    if (!id) id = bank.addTopic(subject, at, name);
                    at = id;
                }
                chapters << at;
            }
            q["knowledge_points"] = chapters;
            auto tags = q["tags"].toArray();
            if (!tag.isEmpty()) tags << tag;
            q["tags"] = tags;
            try { ids[i] = bank.store(q, false); }
            catch (const BankError &e) { fail(QString("第 %1 道题：%2").arg(i + 1).arg(e.text)); }
            inserted[i] = true;
            result.added << ids[i];
            if (progress) progress(i + 1, pack.questions.size());
        }
        for (qsizetype i = 0; i < ids.size(); ++i) {
            const auto n = pack.questions[i]["variant_of"].toInteger();
            if (!n || !inserted[i] || ids[i] == ids[n - 1]) continue;
            Query(bank.db, "UPDATE questions SET variant_of = (SELECT coalesce(variant_of, uuid) FROM questions WHERE id = ?) WHERE id = ? AND variant_of IS NULL")
                .bind(ids[n - 1]).bind(ids[i]).run();
        }
        changes.commit();
        step.commit();
        if (journal.isOpen()) journal.remove();
        bank.changes = revision + !result.added.isEmpty();
        return result;
    } catch (...) {
        bool clean = true;
        for (const auto &file : made) if (QFileInfo::exists(file) && !QFile::remove(file)) clean = false;
        if (clean && journal.isOpen()) journal.remove();
        bank.kindsRead.invalidate();
        bank.changes = revision;
        throw;
    }
}
