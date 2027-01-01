#include "SystemFile.h"

#include <QColor>
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QEventLoop>
#include <QFile>
#include <QFont>
#include <QFontDatabase>
#include <QImage>
#include <QPageLayout>
#include <QPageSize>
#include <QPainter>
#include <QPdfWriter>
#include <QRandomGenerator>
#include <QTemporaryDir>
#include <QTest>
#include <QThread>
#include <QTimer>

#include <cmath>
#include <cstdint>
#include <utility>
#include <vector>

#ifdef Q_OS_MACOS
#include <zlib.h>
#endif
#ifdef Q_OS_WIN
#include <windows.h>
#endif

namespace {

/// Windows 上看 PDF、读 PDF 和 RTF 靠系统装的组件，不是每台都有；Wine 没有，还会拿图标充数
bool lacksParts() {
#ifdef Q_OS_WIN
    return GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version");
#else
    return false;
#endif
}

void appendU16LE(QByteArray &buf, uint16_t v) {
    buf.append(static_cast<char>(v & 0xFF));
    buf.append(static_cast<char>((v >> 8) & 0xFF));
}

void appendU32LE(QByteArray &buf, uint32_t v) {
    buf.append(static_cast<char>(v & 0xFF));
    buf.append(static_cast<char>((v >> 8) & 0xFF));
    buf.append(static_cast<char>((v >> 16) & 0xFF));
    buf.append(static_cast<char>((v >> 24) & 0xFF));
}

uint32_t calcCrc32(const QByteArray &data) {
    uint32_t crc = 0xFFFFFFFFu;
    for (unsigned char c : data) {
        crc ^= c;
        for (int b = 0; b < 8; ++b) {
            crc = (crc & 1u) ? ((crc >> 1) ^ 0xEDB88320u) : (crc >> 1);
        }
    }
    return ~crc;
}

struct ZipInputEntry {
    QByteArray name;
    QByteArray data;
    uint16_t method = 0; // 0=STORE, 8=DEFLATE
    uint32_t declaredUncompSize = 0;
    uint32_t crc32 = 0;
    bool useCustomMeta = false;
};

QByteArray buildZip(const std::vector<ZipInputEntry> &entries) {
    QByteArray out;
    QByteArray cd;
    std::vector<uint32_t> offsets;
    offsets.reserve(entries.size());

    for (const auto &e : entries) {
        const uint32_t localOffset = static_cast<uint32_t>(out.size());
        offsets.push_back(localOffset);
        const uint32_t crc = e.useCustomMeta ? e.crc32 : calcCrc32(e.data);
        const uint32_t compSize = static_cast<uint32_t>(e.data.size());
        const uint32_t uncompSize = e.useCustomMeta ? e.declaredUncompSize : compSize;

        // Local File Header
        appendU32LE(out, 0x04034B50u);
        appendU16LE(out, 20);
        appendU16LE(out, 0);
        appendU16LE(out, e.method);
        appendU16LE(out, 0);
        appendU16LE(out, 0);
        appendU32LE(out, crc);
        appendU32LE(out, compSize);
        appendU32LE(out, uncompSize);
        appendU16LE(out, static_cast<uint16_t>(e.name.size()));
        appendU16LE(out, 0);
        out.append(e.name);
        out.append(e.data);

        // Central Directory Header
        appendU32LE(cd, 0x02014B50u);
        appendU16LE(cd, 20);
        appendU16LE(cd, 20);
        appendU16LE(cd, 0);
        appendU16LE(cd, e.method);
        appendU16LE(cd, 0);
        appendU16LE(cd, 0);
        appendU32LE(cd, crc);
        appendU32LE(cd, compSize);
        appendU32LE(cd, uncompSize);
        appendU16LE(cd, static_cast<uint16_t>(e.name.size()));
        appendU16LE(cd, 0);
        appendU16LE(cd, 0);
        appendU16LE(cd, 0);
        appendU16LE(cd, 0);
        appendU32LE(cd, 0);
        appendU32LE(cd, localOffset);
        cd.append(e.name);
    }

    const uint32_t cdOffset = static_cast<uint32_t>(out.size());
    out.append(cd);

    // End of Central Directory
    appendU32LE(out, 0x06054B50u);
    appendU16LE(out, 0);
    appendU16LE(out, 0);
    appendU16LE(out, static_cast<uint16_t>(entries.size()));
    appendU16LE(out, static_cast<uint16_t>(entries.size()));
    appendU32LE(out, static_cast<uint32_t>(cd.size()));
    appendU32LE(out, cdOffset);
    appendU16LE(out, 0);
    return out;
}

#ifdef Q_OS_MACOS
QByteArray deflateRaw(const QByteArray &raw) {
    z_stream zs{};
    if (deflateInit2(&zs, Z_BEST_SPEED, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
        return {};
    }
    zs.next_in = reinterpret_cast<Bytef *>(const_cast<char *>(raw.constData()));
    zs.avail_in = static_cast<uInt>(raw.size());

    QByteArray out;
    uint8_t buf[16384];
    int ret = Z_OK;
    while (ret == Z_OK) {
        zs.next_out = buf;
        zs.avail_out = sizeof(buf);
        ret = deflate(&zs, Z_FINISH);
        const size_t have = sizeof(buf) - zs.avail_out;
        if (have > 0) out.append(reinterpret_cast<const char *>(buf), static_cast<qsizetype>(have));
    }
    deflateEnd(&zs);
    return ret == Z_STREAM_END ? out : QByteArray{};
}
#endif

bool writeBytes(const QString &path, const QByteArray &data) {
    QFile f(path);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate)) return false;
    return f.write(data) == data.size();
}

QFont pickCjkFont() {
    const QStringList families = QFontDatabase::families();
    const QStringList preferred = {
        QStringLiteral("PingFang SC"),
        QStringLiteral("Hiragino Sans GB"),
        QStringLiteral("Songti SC"),
        QStringLiteral("STHeiti"),
        QStringLiteral("Arial Unicode MS"),
        QStringLiteral("Microsoft YaHei"),
        QStringLiteral("SimSun"),
    };
    for (const QString &name : preferred) {
        if (families.contains(name)) {
            QFont f(name);
            f.setPointSize(16);
            return f;
        }
    }
    QFont f;
    f.setPointSize(16);
    return f;
}

bool createTwoPagePdf(const QString &path) {
    QPdfWriter writer(path);
    // 2:1 横向页面，方便检查缩略图比例
    writer.setPageSize(QPageSize(QSizeF(200.0, 100.0), QPageSize::Point));
    writer.setPageMargins(QMarginsF(10, 10, 10, 10), QPageLayout::Point);
    writer.setResolution(72);

    QPainter painter(&writer);
    if (!painter.isActive()) return false;

    const QFont font = pickCjkFont();
    painter.setFont(font);
    painter.fillRect(QRect(0, 0, 200, 100), QColor(245, 245, 245));
    painter.setPen(Qt::black);
    painter.drawText(QRect(10, 10, 180, 70), Qt::TextWordWrap,
                     QStringLiteral("第一页：二次方程 ax² + bx + c = 0，∑α = -b/a ≤ ∞"));

    if (!writer.newPage()) return false;
    painter.setFont(font);
    painter.fillRect(QRect(0, 0, 200, 100), QColor(245, 245, 245));
    painter.setPen(Qt::black);
    painter.drawText(QRect(10, 10, 180, 70), Qt::TextWordWrap,
                     QStringLiteral("第二页：积分公式 ∫ f(x)dx ≥ 0，π ≈ 3.14"));
    painter.end();
    return QFile::exists(path);
}

bool createTestPng(const QString &path) {
    // 240x120（2:1），上半纯红、下半纯蓝
    QImage img(240, 120, QImage::Format_RGBA8888);
    for (int y = 0; y < 120; ++y) {
        const QRgb color = (y < 60) ? qRgba(230, 30, 30, 255) : qRgba(30, 70, 230, 255);
        for (int x = 0; x < 240; ++x) {
            img.setPixel(x, y, color);
        }
    }
    return img.save(path, "PNG");
}

bool waitThumb(const QString &file, int pixels, QImage &outImg, int timeoutMs = 8000) {
    QObject owner;
    QEventLoop loop;
    bool got = false;
    QTimer timer;
    timer.setSingleShot(true);
    QObject::connect(&timer, &QTimer::timeout, &loop, &QEventLoop::quit);
    timer.start(timeoutMs);

    SystemFile::thumbnail(file, pixels, &owner, [&](const QImage &img) {
        outImg = img;
        got = true;
        loop.quit();
    });
    if (!got) loop.exec();
    return got;
}

} // namespace

class SystemFileTests : public QObject {
    Q_OBJECT

private slots:
    void initTestCase() {
        QVERIFY(dir_.isValid());

        pdfPath_ = dir_.filePath(QStringLiteral("两页资料.pdf"));
        QVERIFY(createTwoPagePdf(pdfPath_));

        pngPath_ = dir_.filePath(QStringLiteral("样图.png"));
        QVERIFY(createTestPng(pngPath_));

        utf8TxtPath_ = dir_.filePath(QStringLiteral("utf8_笔记.txt"));
        QVERIFY(writeBytes(utf8TxtPath_, QStringLiteral("UTF-8 题库笔记：函数与极限").toUtf8()));

        mdPath_ = dir_.filePath(QStringLiteral("说明.md"));
        QVERIFY(writeBytes(mdPath_, QStringLiteral("# 标题\nMarkdown 内容测试").toUtf8()));

        // GB18030 字节："中文测试GB18030"（严格非法 UTF-8）
        gb18030TxtPath_ = dir_.filePath(QStringLiteral("gb18030_资料.txt"));
        const QByteArray gbBytes("\xD6\xD0\xCE\xC4\xB2\xE2\xCA\xD4GB18030", 15);
        QVERIFY(writeBytes(gb18030TxtPath_, gbBytes));

        // UTF-16 LE 带 BOM
        utf16BomTxtPath_ = dir_.filePath(QStringLiteral("utf16_bom.txt"));
        {
            const QString content = QStringLiteral("UTF-16带BOM中文测试");
            QByteArray bytes;
            bytes.append('\xFF');
            bytes.append('\xFE');
            for (QChar ch : content) {
                appendU16LE(bytes, ch.unicode());
            }
            QVERIFY(writeBytes(utf16BomTxtPath_, bytes));
        }

        // 最小 pptx：刻意把 slide10 放在 slide2 前面，验证按数字 N 排序
        pptxPath_ = dir_.filePath(QStringLiteral("课件.pptx"));
        {
            const QByteArray slide10Xml =
                R"(<?xml version="1.0" encoding="UTF-8"?>)"
                R"(<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">)"
                R"(<p:cSld><p:spTree><p:sp><p:txBody>)"
                R"(<a:p><a:r><a:t>第十张幻灯片</a:t></a:r></a:p>)"
                R"(</p:txBody></p:sp></p:spTree></p:cSld></p:sld>)";
            const QByteArray slide2Xml =
                R"(<?xml version="1.0" encoding="UTF-8"?>)"
                R"(<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">)"
                R"(<p:cSld><p:spTree><p:sp><p:txBody>)"
                R"(<a:p><a:r><a:t>第二张</a:t></a:r><a:r><a:t>第一段</a:t></a:r></a:p>)"
                R"(<a:p><a:r><a:t>第二张第二段</a:t></a:r></a:p>)"
                R"(</p:txBody></p:sp></p:spTree></p:cSld></p:sld>)";

            std::vector<ZipInputEntry> entries;
            // slide10 故意排在前面
            entries.push_back(ZipInputEntry{"ppt/slides/slide10.xml", slide10Xml, 0, 0, 0, false});
#ifdef Q_OS_MACOS
            // slide2 用 DEFLATE 压缩且故意伪造 zip 头部未压缩大小为 1，验证不轻信声明大小
            const QByteArray deflated2 = deflateRaw(slide2Xml);
            QVERIFY(!deflated2.isEmpty());
            entries.push_back(ZipInputEntry{"ppt/slides/slide2.xml", deflated2, 8, 1, calcCrc32(slide2Xml), true});
#else
            entries.push_back(ZipInputEntry{"ppt/slides/slide2.xml", slide2Xml, 0, 0, 0, false});
#endif
            // 干扰条目不应被当作 slide
            entries.push_back(ZipInputEntry{"ppt/slides/_rels/slide2.xml.rels", "<Relationships/>", 0, 0, 0, false});
            QVERIFY(writeBytes(pptxPath_, buildZip(entries)));
        }

        // RTF 文件（含中文 Unicode 转义：\u27979? = 测，\u35797? = 试）
        rtfPath_ = dir_.filePath(QStringLiteral("讲义.rtf"));
        QVERIFY(writeBytes(
            rtfPath_,
            R"({\rtf1\ansi\ansicpg936\deff0{\fonttbl{\f0 Helvetica;}}\f0 Hello RTF \u27979?\u35797?})"));

        badPdfPath_ = dir_.filePath(QStringLiteral("损坏.pdf"));
        QVERIFY(writeBytes(badPdfPath_, "%PDF-1.7\n这不是有效的PDF内容"));

        badZipPath_ = dir_.filePath(QStringLiteral("损坏.pptx"));
        QVERIFY(writeBytes(badZipPath_, "PK\x03\x04损坏的压缩包数据"));

        emptyTxtPath_ = dir_.filePath(QStringLiteral("空文件.txt"));
        QVERIFY(writeBytes(emptyTxtPath_, {}));

        emptyPdfPath_ = dir_.filePath(QStringLiteral("空文件.pdf"));
        QVERIFY(writeBytes(emptyPdfPath_, {}));

        unsupportedPath_ = dir_.filePath(QStringLiteral("未知格式.unsupportedxyz"));
        QVERIFY(writeBytes(unsupportedPath_, "binary-unknown-format-content"));

        missingPath_ = dir_.filePath(QStringLiteral("不存在的文件.pdf"));
    }

    void testPngThumbnail() {
        QImage img;
        QVERIFY2(waitThumb(pngPath_, 128, img), "PNG 缩略图未在超时内回调");
        QVERIFY2(!img.isNull(), "图片由软件自己读，不靠系统");
        QVERIFY(qMax(img.width(), img.height()) <= 128);
        QVERIFY(qMax(img.width(), img.height()) > 0);

        const double ratio = static_cast<double>(img.width()) / static_cast<double>(img.height());
        QVERIFY2(std::abs(ratio - 2.0) < 0.15, qPrintable(QString("PNG 比例异常: %1").arg(ratio)));

        // 检查上半偏红、下半偏蓝（同时验证颜色和上下方向）
        const QColor topColor = img.pixelColor(img.width() / 2, img.height() / 4);
        const QColor botColor = img.pixelColor(img.width() / 2, img.height() * 3 / 4);
        QVERIFY2(topColor.red() > 160 && topColor.green() < 100 && topColor.blue() < 100,
                 qPrintable(QString("PNG 上半颜色不对: rgba(%1,%2,%3,%4)")
                                .arg(topColor.red())
                                .arg(topColor.green())
                                .arg(topColor.blue())
                                .arg(topColor.alpha())));
        QVERIFY2(botColor.blue() > 160 && botColor.red() < 100 && botColor.green() < 130,
                 qPrintable(QString("PNG 下半颜色不对: rgba(%1,%2,%3,%4)")
                                .arg(botColor.red())
                                .arg(botColor.green())
                                .arg(botColor.blue())
                                .arg(botColor.alpha())));
    }

    void testPdfThumbnail() {
        QImage img;
        QVERIFY2(waitThumb(pdfPath_, 160, img), "PDF 缩略图未在超时内回调");
        if (img.isNull() || lacksParts()) {
            QSKIP("当前环境的系统没有给出 PDF 缩略图（可能无图形登录会话）");
        }
        QVERIFY(qMax(img.width(), img.height()) <= 160);
        QVERIFY(qMax(img.width(), img.height()) > 0);

        const double ratio = static_cast<double>(img.width()) / static_cast<double>(img.height());
        QVERIFY2(std::abs(ratio - 2.0) < 0.2, qPrintable(QString("PDF 比例异常: %1").arg(ratio)));
    }

    void testUnsupportedAndMissingThumbnailAlwaysCallsBack() {
        QImage img1;
        QVERIFY2(waitThumb(unsupportedPath_, 128, img1), "不支持格式未回调");
        QVERIFY(img1.isNull() || lacksParts());

        QImage img2;
        QVERIFY2(waitThumb(missingPath_, 128, img2), "不存在文件未回调");
        QVERIFY(img2.isNull());

        QImage img3;
        QVERIFY2(waitThumb(badPdfPath_, 128, img3), "损坏 PDF 未回调");
        QVERIFY(img3.isNull() || lacksParts());
    }

    void testBatchThirtyThumbnails() {
        constexpr int kCount = 30;
        QObject owner;
        QEventLoop loop;
        int finished = 0;
        QThread *ownerThread = owner.thread();
        bool allOnOwnerThread = true;

        QTimer timer;
        timer.setSingleShot(true);
        QObject::connect(&timer, &QTimer::timeout, &loop, &QEventLoop::quit);
        timer.start(15000);

        for (int i = 0; i < kCount; ++i) {
            const QString target = (i % 3 == 0) ? pngPath_ : (i % 3 == 1 ? pdfPath_ : unsupportedPath_);
            SystemFile::thumbnail(target, 96, &owner, [&](const QImage &) {
                if (QThread::currentThread() != ownerThread) allOnOwnerThread = false;
                if (++finished == kCount) loop.quit();
            });
        }
        if (finished < kCount) loop.exec();

        QCOMPARE(finished, kCount);
        QVERIFY(allOnOwnerThread);
    }

    void testOwnerDestroyedMidFlight() {
        auto *victim = new QObject();
        bool destroyed = false;
        int calledAfterDestroy = 0;

        for (int i = 0; i < 20; ++i) {
            const QString target = (i % 2 == 0) ? pngPath_ : pdfPath_;
            SystemFile::thumbnail(target, 128, victim, [&](const QImage &) {
                if (destroyed) ++calledAfterDestroy;
            });
        }

        // 立刻销毁 owner，再排队若干附着在存活对象上的请求并等待其全部完成
        destroyed = true;
        delete victim;

        QObject keeper;
        QEventLoop loop;
        int keeperDone = 0;
        constexpr int kKeeperCount = 6;
        QTimer timer;
        timer.setSingleShot(true);
        QObject::connect(&timer, &QTimer::timeout, &loop, &QEventLoop::quit);
        timer.start(10000);

        for (int i = 0; i < kKeeperCount; ++i) {
            SystemFile::thumbnail(pngPath_, 64, &keeper, [&](const QImage &) {
                if (++keeperDone == kKeeperCount) loop.quit();
            });
        }
        if (keeperDone < kKeeperCount) loop.exec();

        // 再处理一轮残留事件确保不会有迟到回调
        QCoreApplication::processEvents();
        QCOMPARE(keeperDone, kKeeperCount);
        QCOMPARE(calledAfterDestroy, 0);
    }

    void testPlainTextEncodingsAndLimit() {
        QCOMPARE(SystemFile::text(utf8TxtPath_), QStringLiteral("UTF-8 题库笔记：函数与极限"));
        QCOMPARE(SystemFile::text(mdPath_), QStringLiteral("# 标题\nMarkdown 内容测试"));
        QCOMPARE(SystemFile::text(gb18030TxtPath_), QStringLiteral("中文测试GB18030"));
        QCOMPARE(SystemFile::text(utf16BomTxtPath_), QStringLiteral("UTF-16带BOM中文测试"));

        const QString limited = SystemFile::text(utf8TxtPath_, 7);
        QCOMPARE(limited, QStringLiteral("UTF-8 题"));
        QVERIFY(limited.size() <= 7);

        QVERIFY(SystemFile::text(utf8TxtPath_, 0).isEmpty());
    }

    void testPdfTextAndLimit() {
        const QString full = SystemFile::text(pdfPath_);
#ifdef Q_OS_WIN
        if (full.isEmpty()) QSKIP("这台电脑没装读 PDF 的组件");
#endif
        QVERIFY2(!full.isEmpty(), "PDF 提取结果为空");
        QVERIFY2(full.contains(QStringLiteral("第一页")), qPrintable(full));
        QVERIFY2(full.contains(QStringLiteral("第二页")), qPrintable(full));
        QVERIFY2(full.contains(QStringLiteral("ax")), qPrintable(full));
        QVERIFY2(full.contains(QStringLiteral("3.14")), qPrintable(full));
        // 验证至少包含绘制出的公式符号
        QVERIFY2(full.contains(u'∑') || full.contains(u'∫') || full.contains(u'π') || full.contains(u'≤'),
                 qPrintable(QString("PDF 未提取到公式符号: %1").arg(full)));

        const QString shortText = SystemFile::text(pdfPath_, 6);
        QVERIFY(!shortText.isEmpty());
        QVERIFY(shortText.size() <= 6);
        QVERIFY(full.startsWith(shortText));
    }

    void testPptxTextOrderAndLimit() {
        const QString txt = SystemFile::text(pptxPath_);
        const qsizetype idx2a = txt.indexOf(QStringLiteral("第二张第一段"));
        const qsizetype idx2b = txt.indexOf(QStringLiteral("第二张第二段"));
        const qsizetype idx10 = txt.indexOf(QStringLiteral("第十张幻灯片"));
        QVERIFY2(idx2a >= 0 && idx2b >= 0 && idx10 >= 0, qPrintable(QString("PPTX 文本缺失: %1").arg(txt)));
        QVERIFY2(idx2a < idx2b && idx2b < idx10, qPrintable(QString("PPTX 排序不对: %1").arg(txt)));
        QVERIFY2(txt.contains(QStringLiteral("第二张第一段\n第二张第二段")),
                 qPrintable(QString("PPTX 段落未换行: %1").arg(txt)));

        const QString limited = SystemFile::text(pptxPath_, 5);
        QCOMPARE(limited, QStringLiteral("第二张第一"));

#ifdef Q_OS_MACOS
        // 构造超过 50MB 的高压缩比 zip，验证不会 OOM 且及时停止
        const QString bombPath = dir_.filePath(QStringLiteral("超大炸弹.pptx"));
        const QByteArray fiftyOneMb(51 * 1024 * 1024, ' ');
        const QByteArray compressed = deflateRaw(fiftyOneMb);
        QVERIFY(!compressed.isEmpty());
        std::vector<ZipInputEntry> bombEntries;
        bombEntries.push_back(
            ZipInputEntry{"ppt/slides/slide1.xml", compressed, 8, 128, calcCrc32(fiftyOneMb), true});
        QVERIFY(writeBytes(bombPath, buildZip(bombEntries)));

        QElapsedTimer et;
        et.start();
        const QString bombText = SystemFile::text(bombPath);
        QVERIFY(bombText.isEmpty());
        QVERIFY2(et.elapsed() < 5000, "超大 zip 截断耗时过长");
#endif
    }

    /// 解压是自己写的：长短、乱的、重复多的、各种压缩程度，都要一字不差
    void testInflateAgainstCompressor() {
        QRandomGenerator dice(20261231);
        for (int i = 0; i < 80; ++i) {
            const int size = i < 10 ? i + 1 : int(dice.bounded(1, 60000)), kinds = i % 4 == 0 ? 3 : i % 4 == 1 ? 60 : 20000;
            QString text;
            for (int k = 0; k < size; ++k) text += QChar(0x4E00 + int(dice.bounded(kinds)));
            const QByteArray xml = "<p:sld xmlns:p='p' xmlns:a='a'><a:p><a:t>" + text.toUtf8() + "</a:t></a:p></p:sld>";
            // qCompress 前面 4 字节长度、2 字节头，后面 4 字节校验，中间就是要解的
            const QByteArray packed = qCompress(xml, i % 10).mid(6).chopped(4);
            const QString file = dir_.filePath(QStringLiteral("对照.pptx"));
            QVERIFY(writeBytes(file, buildZip({ZipInputEntry{"ppt/slides/slide1.xml", packed, 8, uint32_t(xml.size()), calcCrc32(xml), true}})));
            QVERIFY2(SystemFile::text(file) == text, qPrintable(QString("第 %1 份，%2 字").arg(i).arg(size)));
            // 缺一截的不能读过头，也不能当成好的
            QVERIFY(writeBytes(file, buildZip({ZipInputEntry{"ppt/slides/slide1.xml", packed.left(packed.size() / 2), 8, uint32_t(xml.size()), calcCrc32(xml), true}})));
            QVERIFY(SystemFile::text(file).isEmpty());
        }
    }

    void testRtfTextInBackgroundThread() {
        if (lacksParts()) QSKIP("Mac 上的 Wine 没给线程编号，Qt 会以为在等自己");
        QString result;
        QThread *worker = QThread::create([&]() { result = SystemFile::text(rtfPath_); });
        worker->start();
        QVERIFY(worker->wait(5000));
        delete worker;
#ifdef Q_OS_WIN
        if (result.isEmpty()) QSKIP("这台电脑没装读 RTF 的组件");
#endif

        QVERIFY2(result.contains(QStringLiteral("Hello RTF")), qPrintable(result));
        QVERIFY2(result.contains(QStringLiteral("测试")), qPrintable(result));

        const QString limited = SystemFile::text(rtfPath_, 5);
        QCOMPARE(limited, QStringLiteral("Hello"));
    }

    void testBadEmptyAndMissingFiles() {
        QVERIFY(SystemFile::text(badPdfPath_).isEmpty());
        QVERIFY(SystemFile::text(badZipPath_).isEmpty());
        QVERIFY(SystemFile::text(emptyTxtPath_).isEmpty());
        QVERIFY(SystemFile::text(emptyPdfPath_).isEmpty());
        QVERIFY(SystemFile::text(unsupportedPath_).isEmpty());
        QVERIFY(SystemFile::text(missingPath_).isEmpty());
    }

private:
    QTemporaryDir dir_;
    QString pdfPath_;
    QString pngPath_;
    QString utf8TxtPath_;
    QString mdPath_;
    QString gb18030TxtPath_;
    QString utf16BomTxtPath_;
    QString pptxPath_;
    QString rtfPath_;
    QString badPdfPath_;
    QString badZipPath_;
    QString emptyTxtPath_;
    QString emptyPdfPath_;
    QString unsupportedPath_;
    QString missingPath_;
};

QTEST_MAIN(SystemFileTests)
#include "SystemFileTests.moc"
