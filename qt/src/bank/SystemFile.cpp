#include "SystemFileParts.h"
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QImageReader>
#include <QStringDecoder>
#include <QXmlStreamReader>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <vector>

// 两个系统共用的部分：文字文件、课件里的字、图片的样子。不靠系统装了什么
namespace SystemFile {
void truncateToLimit(QString &text, qsizetype limit) {
    if (text.size() <= limit) return;
    text.truncate(limit);
    // 避免截断在 UTF-16 代理对中间
    if (!text.isEmpty() && text.back().isHighSurrogate()) {
        text.chop(1);
    }
}

namespace {
constexpr size_t kMaxZipDecodedBytes = 50ULL * 1024 * 1024;
constexpr qint64 kMaxPlainTextReadBytes = 50LL * 1024 * 1024;

/// 解开 deflate（RFC 1951）。坏数据、超过 limit 都返回 false，已经解出来的留在 out 里
class Inflate {
public:
    Inflate(const QByteArray &from, size_t limit, QByteArray &out) : in(reinterpret_cast<const uint8_t *>(from.constData())), size(size_t(from.size())), limit(limit), out(out) {}
    bool run() {
        for (bool isLast = false; !isLast;) {
            isLast = bits(1);
            const auto kind = bits(2);
            if (isBad || (kind == 0 ? !stored() : kind == 1 ? !fixed() : kind == 2 ? !dynamic() : true)) return false;
        }
        return true;
    }
private:
    struct Table { uint16_t count[16] = {}, symbol[288] = {}; };
    uint32_t bits(int n) {
        while (held < n) {
            if (at == size) { isBad = true; return 0; }
            buffer |= uint64_t(in[at++]) << held;
            held += 8;
        }
        const auto v = uint32_t(buffer & ((uint64_t(1) << n) - 1));
        buffer >>= n;
        held -= n;
        return v;
    }
    bool put(char c) { if (size_t(out.size()) >= limit) return false; out.append(c); return true; }
    bool stored() {
        buffer = 0;
        held = 0;
        if (size - at < 4) return false;
        const uint32_t n = in[at] | in[at + 1] << 8, check = in[at + 2] | in[at + 3] << 8;
        at += 4;
        if (n != (~check & 0xFFFF) || size - at < n || limit - size_t(out.size()) < n) return false;
        out.append(reinterpret_cast<const char *>(in + at), n);
        at += n;
        return true;
    }
    static bool build(Table &t, const uint8_t *length, int n) {
        t = {};
        for (int i = 0; i < n; ++i) ++t.count[length[i]];
        int left = 1;
        for (int i = 1; i < 16; ++i) if ((left = left * 2 - t.count[i]) < 0) return false;
        uint16_t from[16] = {};
        for (int i = 1; i < 15; ++i) from[i + 1] = from[i] + t.count[i];
        for (int i = 0; i < n; ++i) if (length[i]) t.symbol[from[length[i]]++] = uint16_t(i);
        return true;
    }
    int decode(const Table &t) {
        int code = 0, first = 0, index = 0;
        for (int i = 1; i < 16; ++i) {
            code |= int(bits(1));
            if (isBad) return -1;
            const int n = t.count[i];
            if (code - n < first) return t.symbol[index + code - first];
            index += n;
            first = (first + n) << 1;
            code <<= 1;
        }
        return -1;
    }
    bool codes(const Table &lengths, const Table &distances) {
        static const uint16_t base[] = {3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258};
        static const uint8_t extra[] = {0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0};
        static const uint16_t away[] = {1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577};
        for (;;) {
            const int s = decode(lengths);
            if (s < 0) return false;
            if (s < 256) { if (!put(char(s))) return false; continue; }
            if (s == 256) return true;
            if (s > 285) return false;
            const auto n = base[s - 257] + bits(extra[s - 257]);
            const int d = decode(distances);
            if (d < 0 || d > 29) return false;
            const auto back = away[d] + bits(d < 4 ? 0 : d / 2 - 1);
            if (isBad || back > size_t(out.size())) return false;
            for (uint32_t i = 0; i < n; ++i) if (!put(out[out.size() - qsizetype(back)])) return false;
        }
    }
    bool fixed() {
        uint8_t length[288];
        for (int i = 0; i < 288; ++i) length[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
        Table a, b;
        build(a, length, 288);
        std::fill_n(length, 30, uint8_t(5));
        build(b, length, 30);
        return codes(a, b);
    }
    bool dynamic() {
        static const uint8_t order[] = {16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15};
        const int n = int(bits(5)) + 257, m = int(bits(5)) + 1, k = int(bits(4)) + 4;
        if (isBad || n > 286 || m > 30) return false;
        uint8_t length[320] = {};
        for (int i = 0; i < k; ++i) length[order[i]] = uint8_t(bits(3));
        Table a, b;
        if (isBad || !build(a, length, 19)) return false;
        for (int i = 0; i < n + m;) {
            const int s = decode(a);
            if (s < 0) return false;
            if (s < 16) { length[i++] = uint8_t(s); continue; }
            if (s == 16 && !i) return false;
            const uint8_t value = s == 16 ? length[i - 1] : 0;
            const int times = s == 16 ? 3 + int(bits(2)) : s == 17 ? 3 + int(bits(3)) : 11 + int(bits(7));
            if (isBad || i + times > n + m) return false;
            std::fill_n(length + i, times, value);
            i += times;
        }
        return length[256] && build(a, length, n) && build(b, length + n, m) && codes(a, b);
    }
    const uint8_t *in;
    size_t size, limit, at = 0;
    QByteArray &out;
    uint64_t buffer = 0;
    int held = 0;
    bool isBad = false;
};
bool inflateRaw(const QByteArray &from, size_t limit, QByteArray &out) { return Inflate(from, limit, out).run(); }

bool isValidUtf8(const uint8_t *data, size_t len, bool truncated, size_t &validLen) {
    size_t i = 0;
    while (i < len) {
        const uint8_t b0 = data[i];
        size_t need = 0;
        if (b0 <= 0x7F) {
            ++i;
            continue;
        } else if (b0 >= 0xC2 && b0 <= 0xDF) {
            need = 2;
        } else if (b0 >= 0xE0 && b0 <= 0xEF) {
            need = 3;
        } else if (b0 >= 0xF0 && b0 <= 0xF4) {
            need = 4;
        } else {
            return false;
        }

        if (i + need > len) {
            if (truncated) {
                validLen = i;
                return true;
            }
            return false;
        }

        const uint8_t b1 = data[i + 1];
        if (need == 2) {
            if (b1 < 0x80 || b1 > 0xBF) return false;
        } else if (need == 3) {
            const uint8_t b2 = data[i + 2];
            if (b0 == 0xE0 && (b1 < 0xA0 || b1 > 0xBF)) return false;
            else if (b0 == 0xED && (b1 < 0x80 || b1 > 0x9F)) return false;
            else if (b0 != 0xE0 && b0 != 0xED && (b1 < 0x80 || b1 > 0xBF)) return false;
            if (b2 < 0x80 || b2 > 0xBF) return false;
        } else {
            const uint8_t b2 = data[i + 2];
            const uint8_t b3 = data[i + 3];
            if (b0 == 0xF0 && (b1 < 0x90 || b1 > 0xBF)) return false;
            else if (b0 == 0xF4 && (b1 < 0x80 || b1 > 0x8F)) return false;
            else if (b0 != 0xF0 && b0 != 0xF4 && (b1 < 0x80 || b1 > 0xBF)) return false;
            if (b2 < 0x80 || b2 > 0xBF || b3 < 0x80 || b3 > 0xBF) return false;
        }
        i += need;
    }
    validLen = len;
    return true;
}

uint16_t readU16LE(const uint8_t *p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t readU32LE(const uint8_t *p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}

bool parseSlideNumber(const char *name, size_t len, uint64_t &numOut) {
    static constexpr const char kPrefix[] = "ppt/slides/slide";
    static constexpr const char kSuffix[] = ".xml";
    constexpr size_t kPrefixLen = sizeof(kPrefix) - 1;
    constexpr size_t kSuffixLen = sizeof(kSuffix) - 1;

    if (len <= kPrefixLen + kSuffixLen) return false;
    if (std::memcmp(name, kPrefix, kPrefixLen) != 0) return false;
    if (std::memcmp(name + len - kSuffixLen, kSuffix, kSuffixLen) != 0) return false;

    uint64_t val = 0;
    for (size_t i = kPrefixLen; i < len - kSuffixLen; ++i) {
        const char c = name[i];
        if (c < '0' || c > '9') return false;
        if (val > (UINT64_MAX - 9) / 10) return false;
        val = val * 10 + static_cast<uint64_t>(c - '0');
    }
    numOut = val;
    return true;
}

struct ZipSlideEntry {
    uint64_t slideNum = 0;
    uint32_t localHeaderOffset = 0;
    uint32_t compSize = 0;
    uint16_t method = 0;
};

bool decompressZipEntry(QFile &f, qint64 fileSize, const ZipSlideEntry &entry, size_t &totalDecoded,
                        QByteArray &xmlOut) {
    xmlOut.clear();
    if (entry.localHeaderOffset > static_cast<uint64_t>(fileSize) ||
        fileSize - static_cast<qint64>(entry.localHeaderOffset) < 30) {
        return false;
    }
    if (!f.seek(static_cast<qint64>(entry.localHeaderOffset))) return false;

    uint8_t lh[30];
    if (f.read(reinterpret_cast<char *>(lh), 30) != 30) return false;
    if (readU32LE(lh) != 0x04034B50u) return false;

    const uint16_t nameLen = readU16LE(lh + 26);
    const uint16_t extraLen = readU16LE(lh + 28);
    const uint64_t dataOffset =
        static_cast<uint64_t>(entry.localHeaderOffset) + 30ULL + nameLen + extraLen;
    if (dataOffset > static_cast<uint64_t>(fileSize) ||
        static_cast<uint64_t>(entry.compSize) > static_cast<uint64_t>(fileSize) - dataOffset) {
        return false;
    }
    if (!f.seek(static_cast<qint64>(dataOffset))) return false;

    if (entry.method == 0) {
        if (entry.compSize > kMaxZipDecodedBytes - totalDecoded) {
            totalDecoded = kMaxZipDecodedBytes + 1;
            return false;
        }
        xmlOut = f.read(static_cast<qint64>(entry.compSize));
        if (xmlOut.size() != static_cast<qsizetype>(entry.compSize)) return false;
        totalDecoded += static_cast<size_t>(xmlOut.size());
        return true;
    }

    if (entry.method != 8) return false;

    const QByteArray packed = f.read(static_cast<qint64>(entry.compSize));
    if (packed.size() != static_cast<qsizetype>(entry.compSize)) return false;
    if (!inflateRaw(packed, kMaxZipDecodedBytes - totalDecoded, xmlOut)) {
        if (static_cast<size_t>(xmlOut.size()) >= kMaxZipDecodedBytes - totalDecoded) totalDecoded = kMaxZipDecodedBytes + 1;
        return false;
    }
    totalDecoded += static_cast<size_t>(xmlOut.size());
    return true;
}

void extractSlideXmlText(const QByteArray &xml, QString &out, bool &needNewline, qsizetype limit) {
    QXmlStreamReader reader(xml);
    reader.setNamespaceProcessing(false);
    bool inText = false;

    while (!reader.atEnd() && out.size() < limit) {
        const auto token = reader.readNext();
        if (token == QXmlStreamReader::StartElement) {
            if (reader.qualifiedName() == u"a:t") {
                inText = true;
            }
        } else if (token == QXmlStreamReader::EndElement) {
            if (reader.qualifiedName() == u"a:t") {
                inText = false;
            } else if (reader.qualifiedName() == u"a:p") {
                if (!out.isEmpty()) needNewline = true;
            }
        } else if (token == QXmlStreamReader::Characters && inText) {
            const QStringView txt = reader.text();
            if (!txt.isEmpty()) {
                if (needNewline && !out.isEmpty()) {
                    out.append(u'\n');
                    needNewline = false;
                }
                if (out.size() < limit) {
                    const qsizetype take = std::min(txt.size(), limit - out.size());
                    out.append(txt.left(take));
                }
            }
        }
    }
}

} // namespace

QString readPptxText(const QString &filePath, qsizetype limit) {
    QFile f(filePath);
    if (!f.open(QIODevice::ReadOnly)) return {};
    const qint64 fileSize = f.size();
    if (fileSize < 22) return {};

    // 在文件末尾搜索 EOCD 记录
    const qint64 tailSize = std::min<qint64>(fileSize, 65557);
    if (!f.seek(fileSize - tailSize)) return {};
    const QByteArray tail = f.read(tailSize);
    if (tail.size() < 22) return {};

    const auto *tb = reinterpret_cast<const uint8_t *>(tail.constData());
    qint64 eocdPos = -1;
    for (qint64 i = tail.size() - 22; i >= 0; --i) {
        if (readU32LE(tb + i) == 0x06054B50u) {
            const uint16_t commentLen = readU16LE(tb + i + 20);
            if (i + 22 + commentLen == tail.size()) {
                eocdPos = i;
                break;
            }
        }
    }
    if (eocdPos < 0) return {};

    const uint16_t entryCount = readU16LE(tb + eocdPos + 10);
    const uint32_t cdSize = readU32LE(tb + eocdPos + 12);
    const uint32_t cdOffset = readU32LE(tb + eocdPos + 16);
    if (cdOffset == 0xFFFFFFFFu || cdSize == 0xFFFFFFFFu) return {};
    if (static_cast<uint64_t>(cdOffset) + cdSize > static_cast<uint64_t>(fileSize)) return {};

    if (!f.seek(static_cast<qint64>(cdOffset))) return {};
    const QByteArray cd = f.read(static_cast<qint64>(cdSize));
    if (cd.size() != static_cast<qsizetype>(cdSize)) return {};

    const auto *cb = reinterpret_cast<const uint8_t *>(cd.constData());
    std::vector<ZipSlideEntry> slides;
    size_t pos = 0;
    for (uint16_t i = 0; i < entryCount && pos + 46 <= static_cast<size_t>(cd.size()); ++i) {
        if (readU32LE(cb + pos) != 0x02014B50u) return {};
        const uint16_t method = readU16LE(cb + pos + 10);
        const uint32_t compSize = readU32LE(cb + pos + 20);
        const uint16_t nameLen = readU16LE(cb + pos + 28);
        const uint16_t extraLen = readU16LE(cb + pos + 30);
        const uint16_t commentLen = readU16LE(cb + pos + 32);
        const uint32_t localOffset = readU32LE(cb + pos + 42);

        const size_t nextPos = pos + 46 + nameLen + extraLen + commentLen;
        if (nextPos > static_cast<size_t>(cd.size())) return {};

        uint64_t slideNum = 0;
        if ((method == 0 || method == 8) &&
            parseSlideNumber(reinterpret_cast<const char *>(cb + pos + 46), nameLen, slideNum)) {
            slides.push_back(ZipSlideEntry{slideNum, localOffset, compSize, method});
        }
        pos = nextPos;
    }

    if (slides.empty()) return {};
    std::sort(slides.begin(), slides.end(),
              [](const ZipSlideEntry &a, const ZipSlideEntry &b) { return a.slideNum < b.slideNum; });

    QString out;
    bool needNewline = false;
    size_t totalDecoded = 0;
    QByteArray xmlBuf;

    for (const auto &entry : slides) {
        if (out.size() >= limit || totalDecoded > kMaxZipDecodedBytes) break;
        if (!decompressZipEntry(f, fileSize, entry, totalDecoded, xmlBuf)) {
            if (totalDecoded > kMaxZipDecodedBytes) break;
            continue;
        }
        extractSlideXmlText(xmlBuf, out, needNewline, limit);
        if (!out.isEmpty()) needNewline = true;
    }

    truncateToLimit(out, limit);
    return out;
}

QString readPlainText(const QString &filePath, qsizetype limit) {
    QFile f(filePath);
    if (!f.open(QIODevice::ReadOnly)) return {};
    const qint64 fileSize = f.size();
    if (fileSize <= 0) return {};

    // 按字符上限估算读取字节数，防止超大文件耗尽内存
    const qint64 estimated = (limit > kMaxPlainTextReadBytes / 4)
                                 ? kMaxPlainTextReadBytes
                                 : std::min<qint64>(kMaxPlainTextReadBytes, std::max<qint64>(limit * 4 + 4096, 65536));
    const bool truncated = fileSize > estimated;
    const QByteArray raw = f.read(std::min(fileSize, estimated));
    if (raw.isEmpty()) return {};

    const auto *bytes = reinterpret_cast<const uint8_t *>(raw.constData());
    const size_t len = static_cast<size_t>(raw.size());

    QString out;
    // 先认 BOM（UTF-32 LE 必须在 UTF-16 LE 之前判断）
    if (len >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        size_t payloadLen = len - 3;
        if (truncated) {
            size_t validLen = payloadLen;
            if (isValidUtf8(bytes + 3, payloadLen, true, validLen)) payloadLen = validLen;
        }
        out = QString::fromUtf8(raw.constData() + 3, static_cast<qsizetype>(payloadLen));
    } else if (len >= 4 && bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0xFE && bytes[3] == 0xFF) {
        const size_t payloadLen = ((len - 4) / 4) * 4;
        QStringDecoder dec(QStringConverter::Utf32BE);
        out = dec.decode(QByteArrayView(raw.constData() + 4, static_cast<qsizetype>(payloadLen)));
    } else if (len >= 4 && bytes[0] == 0xFF && bytes[1] == 0xFE && bytes[2] == 0x00 && bytes[3] == 0x00) {
        const size_t payloadLen = ((len - 4) / 4) * 4;
        QStringDecoder dec(QStringConverter::Utf32LE);
        out = dec.decode(QByteArrayView(raw.constData() + 4, static_cast<qsizetype>(payloadLen)));
    } else if (len >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
        const size_t payloadLen = ((len - 2) / 2) * 2;
        QStringDecoder dec(QStringConverter::Utf16BE);
        out = dec.decode(QByteArrayView(raw.constData() + 2, static_cast<qsizetype>(payloadLen)));
    } else if (len >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
        const size_t payloadLen = ((len - 2) / 2) * 2;
        QStringDecoder dec(QStringConverter::Utf16LE);
        out = dec.decode(QByteArrayView(raw.constData() + 2, static_cast<qsizetype>(payloadLen)));
    } else {
        size_t validLen = 0;
        if (isValidUtf8(bytes, len, truncated, validLen)) {
            out = QString::fromUtf8(raw.constData(), static_cast<qsizetype>(validLen));
        } else {
            // 截在半个字上时往回退几个字节
            const size_t maxTrim = truncated ? std::min<size_t>(3, len) : 0;
            for (size_t trim = 0; trim <= maxTrim && out.isEmpty(); ++trim) out = decodeChinese(raw.constData(), len - trim);
        }
    }

    truncateToLimit(out, limit);
    return out;
}

QImage picture(const QString &file, int pixels) {
    QImageReader reader(file);
    reader.setAutoTransform(true);
    if (!reader.canRead()) return {};
    const auto size = reader.size();
    if (size.isValid() && std::max(size.width(), size.height()) > pixels) reader.setScaledSize(size.scaled(pixels, pixels, Qt::KeepAspectRatio).expandedTo({1, 1}));
    return reader.read();
}

namespace {
constexpr uint64_t kMaxExtractTotalBytes = 512ULL * 1024 * 1024;
constexpr size_t kMaxExtractEntries = 10000;

uint32_t zipCrc32(const QByteArray &data) {
    static const auto table = [] {
        std::array<uint32_t, 256> t{};
        for (uint32_t i = 0; i < 256; ++i) {
            uint32_t c = i;
            for (int b = 0; b < 8; ++b) c = (c & 1u) ? ((c >> 1) ^ 0xEDB88320u) : (c >> 1);
            t[i] = c;
        }
        return t;
    }();
    uint32_t crc = 0xFFFFFFFFu;
    for (unsigned char c : data) crc = table[(crc ^ c) & 0xFFu] ^ (crc >> 8);
    return ~crc;
}

struct ZipFileEntry {
    QString relPath;
    bool isDir = false;
    bool isSymlink = false;
    uint16_t flags = 0;
    uint16_t method = 0;
    uint32_t crc32 = 0;
    uint32_t compSize = 0;
    uint32_t uncompSize = 0;
    uint32_t localOffset = 0;
};

bool validateEntryPath(const QString &raw, QString &cleanOut, bool &isDirOut) {
    if (raw.isEmpty() || raw.contains(QChar('\0'))) return false;
    QString p = raw;
    p.replace('\\', '/');
    if (p.startsWith('/') || p.contains(':')) return false;
    isDirOut = p.endsWith('/');
    if (isDirOut) p.chop(1);
    if (p.isEmpty()) return false;
    const auto parts = p.split('/');
    for (const auto &seg : parts) {
        if (seg.isEmpty() || seg == "." || seg == "..") return false;
    }
    cleanOut = parts.join('/');
    return true;
}

bool readZipDirectory(QFile &f, qint64 &fileSize, std::vector<ZipFileEntry> &out, bool rejectSymlinks, QString *error) {
    auto fail = [&](const QString &msg) { if (error) *error = msg; return false; };
    fileSize = f.size();
    if (fileSize < 22) return fail("压缩包不完整");

    const qint64 tailSize = std::min<qint64>(fileSize, 65557);
    if (!f.seek(fileSize - tailSize)) return fail("读取压缩包失败");
    const QByteArray tail = f.read(tailSize);
    if (tail.size() < 22) return fail("压缩包不完整");

    const auto *tb = reinterpret_cast<const uint8_t *>(tail.constData());
    qint64 eocdPos = -1;
    for (qint64 i = tail.size() - 22; i >= 0; --i) {
        if (readU32LE(tb + i) == 0x06054B50u && i + 22 + readU16LE(tb + i + 20) == tail.size()) {
            eocdPos = i;
            break;
        }
    }
    if (eocdPos < 0) return fail("不是有效的压缩包");

    const uint16_t entryCount = readU16LE(tb + eocdPos + 10);
    const uint32_t cdSize = readU32LE(tb + eocdPos + 12);
    const uint32_t cdOffset = readU32LE(tb + eocdPos + 16);
    if (entryCount == 0xFFFFu || cdOffset == 0xFFFFFFFFu || cdSize == 0xFFFFFFFFu) return fail("不支持的压缩包格式");
    if (entryCount == 0 || entryCount > kMaxExtractEntries) return fail("压缩包内容异常");
    if (static_cast<uint64_t>(cdOffset) + cdSize > static_cast<uint64_t>(fileSize)) return fail("压缩包已损坏");

    if (!f.seek(static_cast<qint64>(cdOffset))) return fail("读取压缩包失败");
    const QByteArray cd = f.read(static_cast<qint64>(cdSize));
    if (cd.size() != static_cast<qsizetype>(cdSize)) return fail("压缩包已损坏");

    const auto *cb = reinterpret_cast<const uint8_t *>(cd.constData());
    out.clear();
    out.reserve(entryCount);
    size_t pos = 0;
    for (uint16_t i = 0; i < entryCount; ++i) {
        if (pos + 46 > static_cast<size_t>(cd.size()) || readU32LE(cb + pos) != 0x02014B50u) return fail("压缩包目录已损坏");
        const uint16_t madeBy = readU16LE(cb + pos + 4);
        const uint16_t flags = readU16LE(cb + pos + 8);
        const uint16_t method = readU16LE(cb + pos + 10);
        const uint32_t crc32 = readU32LE(cb + pos + 16);
        const uint32_t compSize = readU32LE(cb + pos + 20);
        const uint32_t uncompSize = readU32LE(cb + pos + 24);
        const uint16_t nameLen = readU16LE(cb + pos + 28);
        const uint16_t extraLen = readU16LE(cb + pos + 30);
        const uint16_t commentLen = readU16LE(cb + pos + 32);
        const uint32_t extAttr = readU32LE(cb + pos + 38);
        const uint32_t localOffset = readU32LE(cb + pos + 42);
        const size_t nextPos = pos + 46 + nameLen + extraLen + commentLen;
        if (nextPos > static_cast<size_t>(cd.size())) return fail("压缩包目录已损坏");

        const char *rawName = reinterpret_cast<const char *>(cb + pos + 46);
        if (nameLen == 0 || std::memchr(rawName, '\0', nameLen) != nullptr) return fail("压缩包里有不安全的文件路径");

        QString decoded;
        size_t validLen = 0;
        const bool utf8Flag = (flags & 0x0800u) != 0;
        if (utf8Flag) {
            if (!isValidUtf8(reinterpret_cast<const uint8_t *>(rawName), nameLen, false, validLen)) return fail("压缩包文件名编码无效");
            decoded = QString::fromUtf8(rawName, nameLen);
        } else if (isValidUtf8(reinterpret_cast<const uint8_t *>(rawName), nameLen, false, validLen)) {
            decoded = QString::fromUtf8(rawName, nameLen);
        } else {
            decoded = decodeChinese(rawName, nameLen);
            if (decoded.isEmpty()) return fail("压缩包文件名编码无效");
        }

        const bool isSymlink = ((madeBy >> 8) == 3) && (((extAttr >> 16) & 0xF000u) == 0xA000u);
        if (rejectSymlinks && isSymlink) return fail("压缩包里包含不允许的符号链接");

        QString clean;
        bool isDir = false;
        if (!validateEntryPath(decoded, clean, isDir)) return fail("压缩包里有不安全的文件路径");

        out.push_back(ZipFileEntry{clean, isDir, isSymlink, flags, method, crc32, compSize, uncompSize, localOffset});
        pos = nextPos;
    }
    return true;
}
} // namespace

bool checkZipPaths(const QString &zipPath, bool rejectSymlinks, QString *error) {
    QFile f(zipPath);
    if (!f.open(QIODevice::ReadOnly)) { if (error) *error = "打不开压缩包"; return false; }
    qint64 fileSize = 0;
    std::vector<ZipFileEntry> entries;
    return readZipDirectory(f, fileSize, entries, rejectSymlinks, error);
}

bool extractZip(const QString &zipPath, const QString &destDir, QString *error) {
    auto fail = [&](const QString &msg) { if (error) *error = msg; return false; };
    QFile f(zipPath);
    if (!f.open(QIODevice::ReadOnly)) return fail("打不开压缩包");

    qint64 fileSize = 0;
    std::vector<ZipFileEntry> entries;
    if (!readZipDirectory(f, fileSize, entries, true, error)) return false;

    uint64_t totalUncomp = 0;
    for (const auto &e : entries) {
        if (e.flags & 1u) return fail("不支持加密的压缩包");
        if (!e.isDir && e.method != 0 && e.method != 8) return fail("不支持的压缩方式");
        if (e.uncompSize > kMaxExtractTotalBytes - totalUncomp) return fail("压缩包解压后体积过大");
        totalUncomp += e.uncompSize;
    }

    if (!QDir().mkpath(destDir)) return fail("建不出解压目录");
    const QString base = QDir::cleanPath(QDir(destDir).absolutePath());

    for (const auto &e : entries) {
        const QString target = QDir::cleanPath(base + "/" + e.relPath);
        if (!target.startsWith(base + "/")) return fail("压缩包里有不安全的文件路径");
        if (e.isDir) {
            if (!QDir().mkpath(target)) return fail("建不出目录：" + e.relPath);
            continue;
        }
        if (e.localOffset > static_cast<uint64_t>(fileSize) || fileSize - static_cast<qint64>(e.localOffset) < 30) return fail("压缩包已损坏");
        if (!f.seek(static_cast<qint64>(e.localOffset))) return fail("读取压缩包失败");
        uint8_t lh[30];
        if (f.read(reinterpret_cast<char *>(lh), 30) != 30 || readU32LE(lh) != 0x04034B50u) return fail("压缩包已损坏");
        const uint64_t dataOffset = static_cast<uint64_t>(e.localOffset) + 30ULL + readU16LE(lh + 26) + readU16LE(lh + 28);
        if (dataOffset > static_cast<uint64_t>(fileSize) || static_cast<uint64_t>(e.compSize) > static_cast<uint64_t>(fileSize) - dataOffset) return fail("压缩包已损坏");
        if (!f.seek(static_cast<qint64>(dataOffset))) return fail("读取压缩包失败");

        QByteArray data;
        if (e.method == 0) {
            if (e.compSize != e.uncompSize) return fail("压缩包文件大小不对");
            data = f.read(static_cast<qint64>(e.compSize));
            if (data.size() != static_cast<qsizetype>(e.compSize)) return fail("读取压缩包失败");
        } else {
            const QByteArray packed = f.read(static_cast<qint64>(e.compSize));
            if (packed.size() != static_cast<qsizetype>(e.compSize)) return fail("读取压缩包失败");
            data.reserve(static_cast<qsizetype>(e.uncompSize));
            if (!inflateRaw(packed, e.uncompSize, data) || static_cast<uint32_t>(data.size()) != e.uncompSize) return fail("解压文件失败：" + e.relPath);
        }
        if (zipCrc32(data) != e.crc32) return fail("压缩包文件校验失败：" + e.relPath);

        if (!QDir().mkpath(QFileInfo(target).path())) return fail("建不出目录：" + e.relPath);
        if (QFileInfo(target).isSymLink()) return fail("压缩包里有不安全的文件路径");
        QFile out(target);
        if (!out.open(QIODevice::WriteOnly | QIODevice::Truncate) || out.write(data) != data.size()) return fail("写不出文件：" + e.relPath);
    }
    return true;
}
} // namespace SystemFile
