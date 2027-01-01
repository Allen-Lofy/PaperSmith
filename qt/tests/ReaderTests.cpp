#include "Clean.h"
#include "FakeServer.h"
#include "Reader.h"
#include "Reading.h"

#include <QElapsedTimer>
#include <QEventLoop>
#include <QFont>
#include <QFontDatabase>
#include <QFontMetrics>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <QPen>
#include <QThreadPool>
#include <QTimer>
#include <QtTest>

#include <algorithm>
#include <cmath>
#include <memory>

namespace {

// 找一个系统里能画常用中文的字体，找不到返回空
QString findChineseFont() {
    const QStringList preferred = {
        QStringLiteral("PingFang SC"),
        QStringLiteral("Songti SC"),
        QStringLiteral("Heiti SC"),
        QStringLiteral("Hiragino Sans GB"),
        QStringLiteral("STSong"),
        QStringLiteral("STHeiti"),
        QStringLiteral("Microsoft YaHei"),
        QStringLiteral("SimSun"),
        QStringLiteral("SimHei"),
        QStringLiteral("DengXian"),
        QStringLiteral("Noto Sans CJK SC"),
        QStringLiteral("Noto Serif CJK SC"),
        QStringLiteral("Source Han Sans SC"),
        QStringLiteral("WenQuanYi Micro Hei"),
    };
    const auto hasChinese = [](const QString &family) {
        QFont f(family);
        f.setPixelSize(40);
        const QFontMetrics fm(f);
        return fm.inFont(QChar(0x73ED)) && fm.inFont(QChar(0x59D3)) && fm.inFont(QChar(0x9898));
    };
    const QStringList all = QFontDatabase::families();
    for (const QString &name : preferred) {
        if (all.contains(name) && hasChinese(name)) return name;
    }
    for (const QString &name : QFontDatabase::families(QFontDatabase::SimplifiedChinese)) {
        if (hasChinese(name)) return name;
    }
    return {};
}

QFont makeFont(const QString &family, int pixelSize = 44, bool bold = false) {
    QFont f = family.isEmpty() ? QFont(QStringLiteral("Arial")) : QFont(family);
    f.setPixelSize(pixelSize);
    f.setBold(bold);
    return f;
}

// 在给定区域内画一行英文/数字或中文印刷字，返回大致墨迹框
QRect drawLine(QPainter &p, const QFont &font, int x, int baselineY, const QString &text, QColor color = QColor(20, 20, 20)) {
    p.setFont(font);
    p.setPen(color);
    p.drawText(x, baselineY, text);
    const QFontMetrics fm(font);
    const QRect br = fm.tightBoundingRect(text);
    return QRect(x + br.left(), baselineY + br.top(), br.width(), br.height());
}

// 画一条横线（下划线/答题线）
QRect drawRule(QPainter &p, int x, int y, int width, int thick = 4, QColor color = QColor(20, 20, 20)) {
    p.fillRect(x, y, width, thick, color);
    return QRect(x, y, width, thick);
}

// 画一个几何配图（外框或坐标轴+图形）
void drawGeometryFigure(QPainter &p, const QRect &box, QColor color = QColor(25, 25, 25)) {
    p.setPen(QPen(color, 4));
    p.setBrush(Qt::NoBrush);
    const int x0 = box.left(), y0 = box.top(), x1 = box.right(), y1 = box.bottom();
    const int cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
    p.drawLine(x0 + 10, cy, x1 - 10, cy);
    p.drawLine(cx, y0 + 10, cx, y1 - 10);
    p.drawRect(x0 + 24, y0 + 24, box.width() - 48, box.height() - 48);
    p.drawLine(x0 + 24, y1 - 24, x1 - 24, y0 + 24);
    p.drawEllipse(QPoint(cx, cy), std::min(box.width(), box.height()) / 4, std::min(box.width(), box.height()) / 4);
}

// 生成一张带 12 行英文/数字题目的版面，用于不依赖中文字体的测试
void paintEnglishPanel(QPainter &p, int offsetX, int panelW, int startY = 300, int rowCount = 12) {
    const QFont f = makeFont({}, 44);
    for (int i = 0; i < rowCount; ++i) {
        const int y = startY + i * 160;
        const QString text = QStringLiteral("%1. Let f(x) = x^2 + %2x + 1, find the minimum value of f(x) on [0, 4].")
            .arg(i + 1).arg(i + 2);
        drawLine(p, f, offsetX + 180, y, text);
        if (offsetX + 180 + 1700 > offsetX + panelW - 120) {
            // 窄版面画较短文本
            p.fillRect(offsetX, y - 55, panelW, 75, Qt::white);
            const QString shortText = QStringLiteral("%1. Let f(x) = x^2 + %2x, find f(2).")
                .arg(i + 1).arg(i + 2);
            drawLine(p, f, offsetX + 160, y, shortText);
        }
    }
}

// 检查图片某个区域是否全是白色（允许极小抗锯齿误差）
bool isRegionWhite(const QImage &img, const QRect &rect, int minChannel = 248) {
    const QRect r = rect.intersected(img.rect());
    if (r.isEmpty()) return false;
    for (int y = r.top(); y <= r.bottom(); ++y) {
        for (int x = r.left(); x <= r.right(); ++x) {
            const QRgb px = img.pixel(x, y);
            if (qRed(px) < minChannel || qGreen(px) < minChannel || qBlue(px) < minChannel) return false;
        }
    }
    return true;
}

// 检查图片某区域是否含红色像素（用于检查行号）
bool hasRedPixel(const QImage &img, const QRect &rect) {
    const QRect r = rect.intersected(img.rect());
    for (int y = r.top(); y <= r.bottom(); ++y) {
        for (int x = r.left(); x <= r.right(); ++x) {
            const QRgb px = img.pixel(x, y);
            if (qRed(px) > 180 && qGreen(px) < 80 && qBlue(px) < 80) return true;
        }
    }
    return false;
}

// 递归检查 JSON 中不能出现 null 字段
bool containsJsonNull(const QJsonValue &v, QString *where = nullptr, const QString &path = QStringLiteral("body")) {
    if (v.isNull()) {
        if (where) *where = path;
        return true;
    }
    if (v.isObject()) {
        const QJsonObject obj = v.toObject();
        for (auto it = obj.begin(); it != obj.end(); ++it) {
            if (containsJsonNull(it.value(), where, path + QLatin1Char('.') + it.key())) return true;
        }
    } else if (v.isArray()) {
        const QJsonArray arr = v.toArray();
        for (qsizetype i = 0; i < arr.size(); ++i) {
            if (containsJsonNull(arr[i], where, QStringLiteral("%1[%2]").arg(path).arg(i))) return true;
        }
    }
    return false;
}

Reply::Question makeChoice(const QString &num, const QString &stem, const QStringList &opts, int first = 0, int last = 0) {
    Reply::Question q;
    q.number = num;
    q.type = QStringLiteral("single_choice");
    q.first = first;
    q.last = last;
    QJsonArray arr;
    const char *labels[] = {"A", "B", "C", "D"};
    for (int i = 0; i < opts.size() && i < 4; ++i) {
        arr.append(QJsonObject{{QStringLiteral("label"), QString::fromLatin1(labels[i])},
                               {QStringLiteral("text"), opts[i]}});
    }
    q.body = QJsonObject{
        {QStringLiteral("kind"), QStringLiteral("choice")},
        {QStringLiteral("stem"), stem},
        {QStringLiteral("options"), arr},
        {QStringLiteral("answer"), QJsonArray{}},
        {QStringLiteral("solution"), QStringLiteral("")},
    };
    return q;
}

QByteArray openAiChatJson(const QJsonObject &contentObj, qint64 inTok = 100, qint64 outTok = 50) {
    const QString text = QString::fromUtf8(QJsonDocument(contentObj).toJson(QJsonDocument::Compact));
    const QJsonObject resp{
        {QStringLiteral("choices"), QJsonArray{QJsonObject{
            {QStringLiteral("message"), QJsonObject{{QStringLiteral("content"), text}}},
            {QStringLiteral("finish_reason"), QStringLiteral("stop")},
        }}},
        {QStringLiteral("usage"), QJsonObject{
            {QStringLiteral("prompt_tokens"), inTok},
            {QStringLiteral("completion_tokens"), outTok},
        }},
    };
    return QJsonDocument(resp).toJson(QJsonDocument::Compact);
}

// 构造一张 300 dpi A4 答题纸（3 个大方框）
QImage makeAnswerSheetImage(const QString &zhFont) {
    QImage img(2480, 3508, QImage::Format_RGB32);
    img.fill(Qt::white);
    QPainter p(&img);
    if (!zhFont.isEmpty()) {
        drawLine(p, makeFont(zhFont, 52, true), 1020, 220, QStringLiteral("数学答题纸"));
    } else {
        drawLine(p, makeFont({}, 52, true), 900, 220, QStringLiteral("ANSWER SHEET"));
    }
    p.setPen(QPen(QColor(20, 20, 20), 4));
    p.setBrush(Qt::NoBrush);
    for (int i = 0; i < 3; ++i) {
        const int y = 340 + i * 990;
        p.drawRect(220, y, 2040, 860);
        drawLine(p, makeFont(zhFont, 40), 260, y + 65, QStringLiteral("%1.").arg(15 + i));
    }
    return img;
}

// 构造一张简单的 300 dpi A4 卷子（用于 Reading 流程测试）
QImage makeSimplePaper(const QString &zhFont) {
    QImage img(2480, 3508, QImage::Format_RGB32);
    img.fill(Qt::white);
    QPainter p(&img);
    const QFont f = makeFont(zhFont, 44);
    if (!zhFont.isEmpty()) {
        drawLine(p, f, 220, 420, QStringLiteral("1. 已知函数 f(x) = x^2 - 2x + 3，求 f(x) 在区间 [0, 3] 上的最大值。"));
        drawLine(p, f, 300, 520, QStringLiteral("A. 1          B. 2          C. 3          D. 6"));
        drawLine(p, f, 220, 740, QStringLiteral("2. 已知三角形三边分别为 3, 4, 5，求该三角形的面积。"));
        drawLine(p, f, 300, 840, QStringLiteral("A. 5          B. 6          C. 7          D. 8"));
    } else {
        drawLine(p, f, 220, 420, QStringLiteral("1. Given f(x) = x^2 - 2x + 3, find the maximum value on [0, 3]."));
        drawLine(p, f, 300, 520, QStringLiteral("A. 1          B. 2          C. 3          D. 6"));
        drawLine(p, f, 220, 740, QStringLiteral("2. Given triangle sides 3, 4, 5, find the area of the triangle."));
        drawLine(p, f, 300, 840, QStringLiteral("A. 5          B. 6          C. 7          D. 8"));
    }
    return img;
}

} // namespace

class ReaderTests : public QObject {
    Q_OBJECT

private:
    QString zhFont_;

private slots:
    void initTestCase() {
        zhFont_ = findChineseFont();
        qInfo().noquote() << "检测到中文字体：" << (zhFont_.isEmpty() ? QStringLiteral("无") : zhFont_);
        QVERIFY(!Reader::prompt({}).isEmpty());
    }

    // 1. Clean::panels：横放分左右两版、竖放不分、横放但只有一版有字
    void testCleanPanels() {
        // 横放 A3 两版（4300×3300）
        QImage landscapeTwo(4300, 3300, QImage::Format_RGB32);
        landscapeTwo.fill(Qt::white);
        {
            QPainter p(&landscapeTwo);
            paintEnglishPanel(p, 0, 2150, 320, 12);
            paintEnglishPanel(p, 2150, 2150, 320, 12);
        }
        const auto two = Clean::panels(landscapeTwo);
        QCOMPARE(two.size(), 2);
        QCOMPARE(two[0].left(), 0);
        QCOMPARE(two[0].height(), 3300);
        QCOMPARE(two[1].height(), 3300);
        QCOMPARE(two[0].right() + 1, two[1].left());
        QCOMPARE(two[1].right(), 4299);
        QVERIFY2(two[0].width() > 1750 && two[0].width() < 2550, "分缝应落在左右两版中间空白带");

        // 竖放 A4 不分（2480×3508）
        QImage portrait(2480, 3508, QImage::Format_RGB32);
        portrait.fill(Qt::white);
        {
            QPainter p(&portrait);
            paintEnglishPanel(p, 0, 2480, 320, 12);
        }
        const auto onePortrait = Clean::panels(portrait);
        QCOMPARE(onePortrait.size(), 1);
        QCOMPARE(onePortrait[0], portrait.rect());

        // 横放 A3 但只有左版有字
        QImage landscapeLeftOnly(4300, 3300, QImage::Format_RGB32);
        landscapeLeftOnly.fill(Qt::white);
        {
            QPainter p(&landscapeLeftOnly);
            paintEnglishPanel(p, 0, 2150, 320, 12);
        }
        const auto leftOnly = Clean::panels(landscapeLeftOnly);
        QCOMPARE(leftOnly.size(), 1);
        QVERIFY(leftOnly[0].left() <= 160 && leftOnly[0].right() >= 1900);

        // 横放 A3 但只有右版有字
        QImage landscapeRightOnly(4300, 3300, QImage::Format_RGB32);
        landscapeRightOnly.fill(Qt::white);
        {
            QPainter p(&landscapeRightOnly);
            paintEnglishPanel(p, 2150, 2150, 320, 12);
        }
        const auto rightOnly = Clean::panels(landscapeRightOnly);
        QCOMPARE(rightOnly.size(), 1);
        QVERIFY(rightOnly[0].left() <= 2310 && rightOnly[0].right() >= 4000);
    }

    // 2. Clean::dropInk：红、蓝笔迹变白，黑字和灰度图不变
    void testCleanDropInk() {
        QImage img(2480, 3508, QImage::Format_RGB32);
        img.fill(Qt::white);
        const QRect blackZone(200, 300, 1500, 120);
        const QRect grayZone(200, 600, 600, 500);
        const QRect redZone(1000, 600, 600, 500);
        const QRect blueZone(200, 1300, 1200, 400);

        {
            QPainter p(&img);
            p.setRenderHint(QPainter::Antialiasing, true);
            // 黑字
            drawLine(p, makeFont(zhFont_, 44), 220, 380, QStringLiteral("1. Given x^2 + y^2 = 1, compute x + y."));
            // 灰度图（渐变灰块 + 灰线图形）
            p.fillRect(260, 650, 200, 180, QColor(128, 128, 128));
            p.fillRect(480, 650, 200, 180, QColor(185, 185, 185));
            drawGeometryFigure(p, QRect(260, 860, 420, 200), QColor(90, 90, 90));
            // 红色批改笔迹
            p.setPen(QPen(QColor(220, 28, 28), 8));
            p.drawLine(1050, 820, 1180, 960);
            p.drawLine(1180, 960, 1480, 660);
            p.drawEllipse(QRect(1100, 650, 360, 320));
            // 蓝色手写笔迹
            p.setPen(QPen(QColor(25, 65, 225), 8));
            p.drawLine(250, 1450, 650, 1550);
            p.drawLine(650, 1550, 1250, 1380);
            p.drawArc(QRect(300, 1360, 700, 260), 0, 180 * 16);
        }

        const QImage before = img;
        Clean::dropInk(img);

        // 红、蓝笔迹全部变白
        QVERIFY2(isRegionWhite(img, redZone, 245), "红色笔迹应全部变白");
        QVERIFY2(isRegionWhite(img, blueZone, 245), "蓝色笔迹应全部变白");

        // 黑字与灰度图逐像素不变
        QCOMPARE(img.copy(blackZone), before.copy(blackZone));
        QCOMPARE(img.copy(grayZone), before.copy(grayZone));
    }

    /// Windows 屏幕截图里的黑字边上带红蓝两色，不能当成笔迹擦掉；旁边细细的红线照样擦
    void testCleanScreenText() {
        for (const int size : {14, 18, 30}) {
            QImage wide(1800, 120, QImage::Format_Grayscale8);
            wide.fill(255);
            {
                QPainter p(&wide);
                p.scale(3, 1);
                p.setFont(makeFont({}, size));
                p.drawText(10, 50, "1. Solve y = x + 27 and mill");
            }
            QImage img(600, 120, QImage::Format_RGB32);
            for (int y = 0; y < 120; ++y) for (int x = 0; x < 600; ++x) {
                // 每个像素的红、绿、蓝各管三分之一，再和左右各两格平均，就是屏幕上的画法
                auto part = [&](int k) { int sum = 0; for (int d = -2; d <= 2; ++d) sum += qGray(wide.pixel(std::clamp(x * 3 + k + d, 0, 1799), y)); return sum / 5; };
                img.setPixel(x, y, qRgb(part(0), part(1), part(2)));
            }
            { QPainter p(&img); p.fillRect(20, 90, 500, 2, QColor(220, 28, 28)); p.fillRect(560, 10, 2, 100, QColor(25, 65, 225)); }
            const QImage before = img;
            Clean::dropInk(img);
            const QRect words(0, 0, 550, 80);
            QCOMPARE(img.copy(words), before.copy(words));
            QVERIFY(isRegionWhite(img, QRect(10, 86, 530, 12), 245));
            QVERIFY(isRegionWhite(img, QRect(555, 5, 12, 110), 245));
        }
    }

    // 3. Clean::nameBar：姓名栏检测与误判防护
    void testCleanNameBar() {
        if (zhFont_.isEmpty()) QSKIP("系统没有可用的中文字体，跳过姓名栏中文测试");

        const auto makeBaseHeaderPaper = [&](bool withNameBar, bool withHandwriting, QRect *titleBox = nullptr,
                                             QRect *nameRowBox = nullptr, QRect *q1Box = nullptr) {
            QImage img(2480, 3508, QImage::Format_RGB32);
            img.fill(Qt::white);
            QPainter p(&img);
            const QRect t = drawLine(p, makeFont(zhFont_, 56, true), 860, 240, QStringLiteral("高一数学期末测试卷"));
            if (titleBox) *titleBox = t;

            if (withNameBar) {
                const QFont nf = makeFont(zhFont_, 44);
                const int ny = 370;
                QRect nr = drawLine(p, nf, 380, ny, QStringLiteral("班级"));
                nr |= drawRule(p, 500, ny + 6, 300, 5);
                nr |= drawLine(p, nf, 860, ny, QStringLiteral("姓名"));
                nr |= drawRule(p, 980, ny + 6, 300, 5);
                nr |= drawLine(p, nf, 1340, ny, QStringLiteral("学号"));
                nr |= drawRule(p, 1460, ny + 6, 300, 5);
                if (withHandwriting) {
                    // 在横线上写粗黑手写字，刻意让笔画压到横线上
                    p.setPen(QPen(QColor(15, 15, 15), 8));
                    const QFont hw = makeFont(zhFont_, 48, true);
                    drawLine(p, hw, 520, ny + 4, QStringLiteral("高一三班"), QColor(15, 15, 15));
                    drawLine(p, hw, 1010, ny + 4, QStringLiteral("张小明"), QColor(15, 15, 15));
                    drawLine(p, hw, 1480, ny + 4, QStringLiteral("202601"), QColor(15, 15, 15));
                    // 模拟连笔压住横线
                    p.drawLine(530, ny - 25, 760, ny + 10);
                    p.drawLine(1020, ny - 20, 1230, ny + 9);
                    p.drawLine(1490, ny - 22, 1720, ny + 10);
                }
                if (nameRowBox) *nameRowBox = nr;
            }

            const QFont bf = makeFont(zhFont_, 44);
            const int q1y = withNameBar ? 540 : 400;
            const QRect q1 = drawLine(p, bf, 220, q1y, QStringLiteral("1. 已知集合 A = {1, 2, 3}，求集合 A 的所有子集个数。"));
            if (q1Box) *q1Box = q1;
            for (int i = 2; i <= 10; ++i) {
                drawLine(p, bf, 220, q1y + (i - 1) * 140,
                         QStringLiteral("%1. 已知实数 x 满足 x^2 - %2x + 1 = 0，求 x 的值。").arg(i).arg(i + 1));
            }
            return img;
        };

        // 3a. 正常姓名栏能盖住，且不碰标题和第一题
        {
            QRect titleBox, nameBox, q1Box;
            const QImage img = makeBaseHeaderPaper(true, false, &titleBox, &nameBox, &q1Box);
            const Layout::Page layout = Layout::analyze(img);
            const QRectF bar = Clean::nameBar(layout);
            QVERIFY2(!bar.isEmpty(), "应识别出卷头下面的姓名栏");
            QVERIFY2(bar.top() <= nameBox.top() + 5 && bar.bottom() >= nameBox.bottom() - 2,
                     "姓名栏盖住范围应覆盖姓名栏整行");
            QVERIFY2(bar.top() > titleBox.bottom(), "姓名栏盖住范围不能碰到卷头标题");
            QVERIFY2(bar.bottom() < q1Box.top(), "姓名栏盖住范围不能碰到第一题");
        }

        // 3a2. 横线很短的姓名栏，写着字也一样；题目里两条短横线的不算
        {
            QImage img(2480, 3508, QImage::Format_RGB32);
            img.fill(Qt::white);
            QPainter p(&img);
            const QRect t = drawLine(p, makeFont(zhFont_, 56, true), 960, 240, QStringLiteral("课堂练习"));
            const QFont nf = makeFont(zhFont_, 44);
            QRect name;
            int x = 700;
            for (const auto &word : {QStringLiteral("班级"), QStringLiteral("姓名"), QStringLiteral("学号"), QStringLiteral("得分")}) {
                name |= drawLine(p, nf, x, 400, word);
                name |= drawRule(p, x + 95, 406, 128, 4);
                x += 275;
            }
            drawLine(p, nf, 805, 398, QStringLiteral("一班"));
            const QRect q1 = drawLine(p, nf, 220, 560, QStringLiteral("1. 已知集合 A = {1, 2, 3}，求集合 A 的所有子集个数。"));
            for (int i = 2; i <= 10; ++i) drawLine(p, nf, 220, 560 + (i - 1) * 140, QStringLiteral("%1. 已知实数 x 满足 x^2 - 2x + 1 = 0，求 x 的值。").arg(i));
            p.end();
            const auto bar = Clean::nameBar(Layout::analyze(img));
            QVERIFY(!bar.isEmpty());
            QVERIFY(bar.top() > t.bottom() && bar.top() <= name.top() + 5 && bar.bottom() >= name.bottom() - 2 && bar.bottom() < q1.top());
            // 给界面看的和识别时盖的是同一块
            const auto shown = Reader::nameBar(img, {});
            QCOMPARE(Reader::prepare(img, {}).hidden, QList<QRectF>{shown});

            QImage blanks(2480, 3508, QImage::Format_RGB32);
            blanks.fill(Qt::white);
            QPainter b(&blanks);
            drawLine(b, nf, 220, 300, QStringLiteral("1. 若 a ="));
            drawRule(b, 430, 306, 128, 4);
            drawLine(b, nf, 580, 300, QStringLiteral("则 b ="));
            drawRule(b, 740, 306, 128, 4);
            for (int i = 2; i <= 10; ++i) drawLine(b, nf, 220, 300 + (i - 1) * 140, QStringLiteral("%1. 已知实数 x 满足 x^2 - 2x + 1 = 0，求 x 的值。").arg(i));
            b.end();
            QVERIFY(Clean::nameBar(Layout::analyze(blanks)).isEmpty());
        }

        // 3b. 第一行就是填空题（有分数线、几条横线）不能当成姓名栏
        {
            QImage img(2480, 3508, QImage::Format_RGB32);
            img.fill(Qt::white);
            {
                QPainter p(&img);
                const QFont bf = makeFont(zhFont_, 44);
                const QFont sm = makeFont(zhFont_, 32);
                const int y = 290;
                drawLine(p, bf, 220, y, QStringLiteral("1. 方程组"));
                // 画一个分式（含分数线、分子、分母）
                drawLine(p, sm, 460, y - 22, QStringLiteral("x + 1"));
                drawRule(p, 445, y - 10, 120, 4);
                drawLine(p, sm, 470, y + 26, QStringLiteral("x - 2"));
                drawLine(p, bf, 590, y, QStringLiteral("= 0 的解集为"));
                drawRule(p, 890, y + 6, 240, 4);
                drawLine(p, bf, 1150, y, QStringLiteral("，且其正根为"));
                drawRule(p, 1440, y + 6, 240, 4);
                drawLine(p, bf, 1700, y, QStringLiteral("。"));
                for (int i = 2; i <= 10; ++i) {
                    drawLine(p, bf, 220, y + (i - 1) * 140,
                             QStringLiteral("%1. 若函数 f(x) = %2x + 1 为增函数，求参数范围。").arg(i).arg(i));
                }
            }
            const Layout::Page layout = Layout::analyze(img);
            const QRectF bar = Clean::nameBar(layout);
            QVERIFY2(bar.isEmpty(), qPrintable(QStringLiteral("第一行填空题被误判为姓名栏: %1..%2").arg(bar.top()).arg(bar.bottom())));
        }

        // 3b2. 第一行是只有一条长横线的短填空题也不能当成姓名栏
        {
            QImage img(2480, 3508, QImage::Format_RGB32);
            img.fill(Qt::white);
            {
                QPainter p(&img);
                const QFont bf = makeFont(zhFont_, 44);
                const int y = 290;
                drawLine(p, bf, 220, y, QStringLiteral("1. 解集为"));
                drawRule(p, 440, y + 6, 360, 5);
                drawLine(p, bf, 820, y, QStringLiteral("。"));
                for (int i = 2; i <= 8; ++i) {
                    drawLine(p, bf, 220, y + (i - 1) * 140,
                             QStringLiteral("%1. 已知函数 f(x) = %2x + 1，求 f(2)。").arg(i).arg(i));
                }
            }
            QVERIFY2(Clean::nameBar(Layout::analyze(img)).isEmpty(), "单条横线的短填空题不能当成姓名栏");
        }

        // 3c. 没有姓名栏返回空
        {
            const QImage img = makeBaseHeaderPaper(false, false);
            const Layout::Page layout = Layout::analyze(img);
            QVERIFY2(Clean::nameBar(layout).isEmpty(), "没有姓名栏时应返回空");
        }

        // 3d. 横线上写着粗黑手写字时仍能找到
        {
            QRect titleBox, nameBox, q1Box;
            const QImage img = makeBaseHeaderPaper(true, true, &titleBox, &nameBox, &q1Box);
            const Layout::Page layout = Layout::analyze(img);
            const QRectF bar = Clean::nameBar(layout);
            QVERIFY2(!bar.isEmpty(), "横线上写着粗黑手写字时仍应找到姓名栏");
            QVERIFY2(bar.top() > titleBox.bottom(), "带手写字的姓名栏不能碰到卷头标题");
            QVERIFY2(bar.bottom() < q1Box.top(), "带手写字的姓名栏不能碰到第一题");
        }
    }

    // 4. Clean::isAnswerSheet：几个大方框的答题纸为真，普通卷子、带一张大图的卷子为假
    void testCleanIsAnswerSheet() {
        // 几个大方框的答题纸
        const QImage sheet = makeAnswerSheetImage(zhFont_);
        QVERIFY2(Clean::isAnswerSheet(Layout::analyze(sheet)), "几个大方框的答题纸应判为真");

        // 普通卷子
        QImage normal(2480, 3508, QImage::Format_RGB32);
        normal.fill(Qt::white);
        {
            QPainter p(&normal);
            paintEnglishPanel(p, 0, 2480, 300, 16);
        }
        QVERIFY2(!Clean::isAnswerSheet(Layout::analyze(normal)), "普通卷子应判为假");

        // 带一张大图的卷子（宽占 > 60%，高约 40%，周围有正常题目）
        QImage bigFigPaper(2480, 3508, QImage::Format_RGB32);
        bigFigPaper.fill(Qt::white);
        {
            QPainter p(&bigFigPaper);
            const QFont f = makeFont(zhFont_, 44);
            for (int i = 0; i < 6; ++i) {
                drawLine(p, f, 220, 300 + i * 110, QStringLiteral("%1. Given curve C in the figure below, find the tangent line.").arg(i + 1));
            }
            // 一张占版面宽 64%、高 40% 的大图
            drawGeometryFigure(p, QRect(440, 1020, 1600, 1400));
            for (int i = 0; i < 6; ++i) {
                drawLine(p, f, 220, 2560 + i * 110, QStringLiteral("%1. Prove that the area enclosed by curve C is bounded.").arg(i + 7));
            }
        }
        QVERIFY2(!Clean::isAnswerSheet(Layout::analyze(bigFigPaper)), "带一张大图的卷子应判为假");
    }

    // 5. Reader::prepare：行号跨版接着编、slices 切口不穿字、masks 与姓名栏发出去变白、手写连成一片仍各有行号
    void testReaderPrepare() {
        // 5a. 横放 A3 两版（带姓名栏、自定义 mask、每版 2 块）
        {
            QImage page(4300, 3300, QImage::Format_RGB32);
            page.fill(Qt::white);
            QRect nameRowBox;
            const QRect maskPx(2380, 740, 1560, 150);
            {
                QPainter p(&page);
                const QFont bf = makeFont(zhFont_, 44);
                if (!zhFont_.isEmpty()) {
                    drawLine(p, makeFont(zhFont_, 54, true), 520, 240, QStringLiteral("高一数学练习"));
                    const int ny = 370;
                    nameRowBox = drawLine(p, bf, 240, ny, QStringLiteral("班级"));
                    nameRowBox |= drawRule(p, 360, ny + 6, 260, 5);
                    nameRowBox |= drawLine(p, bf, 680, ny, QStringLiteral("姓名"));
                    nameRowBox |= drawRule(p, 800, ny + 6, 260, 5);
                    nameRowBox |= drawLine(p, bf, 1120, ny, QStringLiteral("学号"));
                    nameRowBox |= drawRule(p, 1240, ny + 6, 260, 5);
                }
                // 左版 12 行
                for (int i = 0; i < 12; ++i) {
                    drawLine(p, bf, 240, 580 + i * 190,
                             QStringLiteral("%1. Let f(x) = x^2 + %2x + 1, find f(2).").arg(i + 1).arg(i + 1));
                }
                // 右版 12 行
                for (int i = 0; i < 12; ++i) {
                    drawLine(p, bf, 2380, 420 + i * 200,
                             QStringLiteral("%1. Let g(x) = 2x - %2, solve g(x) = 0.").arg(i + 13).arg(i + 1));
                }
            }

            Reader::Options opt;
            opt.isMarked = false;
            opt.hidesName = true;
            opt.slices = 2;
            const QRectF maskRatio(double(maskPx.left()) / page.width(), double(maskPx.top()) / page.height(),
                                   double(maskPx.width()) / page.width(), double(maskPx.height()) / page.height());
            opt.masks = {maskRatio};

            const Reader::Prepared prep = Reader::prepare(page, opt);
            QCOMPARE(prep.panels.size(), 2);
            QCOMPARE(prep.panels[0].firstRow, 1);
            QVERIFY(prep.panels[0].rows.size() >= 10);
            QCOMPARE(prep.panels[1].firstRow, 1 + int(prep.panels[0].rows.size()));
            QVERIFY(prep.panels[1].rows.size() >= 8);

            // 每版切成 slices 块
            QCOMPARE(prep.slices.size(), 4);
            QCOMPARE(prep.images.size(), 4);
            int p0Slices = 0, p1Slices = 0;
            for (const auto &s : prep.slices) {
                if (s.panel == 0) ++p0Slices;
                else if (s.panel == 1) ++p1Slices;
            }
            QCOMPARE(p0Slices, 2);
            QCOMPARE(p1Slices, 2);

            // 切口不穿过字
            for (int si = 0; si < prep.slices.size(); ++si) {
                const auto &s = prep.slices[si];
                const auto &panel = prep.panels[s.panel];
                if (s.place.top() > 0) {
                    const double cutY = s.place.top();
                    for (const auto &r : panel.rows) {
                        QVERIFY2(!(r.rect.top() < cutY && r.rect.bottom() > cutY),
                                 qPrintable(QStringLiteral("切口 %1 穿过了文字行 [%2, %3]").arg(cutY).arg(r.rect.top()).arg(r.rect.bottom())));
                    }
                }
            }

            // 每行左侧在发出去的图里都有红色行号
            for (int pi = 0; pi < prep.panels.size(); ++pi) {
                const auto &panel = prep.panels[pi];
                const double scale = std::min(1.0, 2400.0 / std::max(panel.place.width(), panel.place.height()));
                for (const auto &r : panel.rows) {
                    bool foundRed = false;
                    for (int si = 0; si < prep.slices.size(); ++si) {
                        if (prep.slices[si].panel != pi) continue;
                        const QRect &sp = prep.slices[si].place;
                        if (r.rect.center().y() < sp.top() || r.rect.center().y() > sp.bottom()) continue;
                        const int localY = int((r.rect.center().y() - sp.top()) * scale);
                        const int leftX = int(r.rect.left() * scale);
                        const QRect probe(std::max(0, leftX - 120), std::max(0, localY - 30),
                                          std::min(120, leftX), 60);
                        if (hasRedPixel(prep.images[si], probe)) {
                            foundRed = true;
                            break;
                        }
                    }
                    QVERIFY2(foundRed, "每行左侧应印有红色行号");
                }
            }

            // masks 盖住的地方发出去是白的
            {
                const auto &p1 = prep.panels[1];
                const double scale = std::min(1.0, 2400.0 / std::max(p1.place.width(), p1.place.height()));
                const QRect localMask = maskPx.translated(-p1.place.topLeft()).intersected(QRect(QPoint(), p1.place.size()));
                bool checkedAny = false;
                for (int si = 0; si < prep.slices.size(); ++si) {
                    if (prep.slices[si].panel != 1) continue;
                    const QRect inter = localMask.intersected(prep.slices[si].place);
                    if (inter.isEmpty()) continue;
                    checkedAny = true;
                    const QRect inImg(int((inter.left() - prep.slices[si].place.left()) * scale) + 2,
                                      int((inter.top() - prep.slices[si].place.top()) * scale) + 2,
                                      std::max(1, int(inter.width() * scale) - 4),
                                      std::max(1, int(inter.height() * scale) - 4));
                    QVERIFY2(isRegionWhite(prep.images[si], inImg, 250), "masks 盖住的区域发出去应为白色");
                }
                QVERIFY(checkedAny);
            }

            // 姓名栏发出去是白的（有中文字体时验证）
            if (!zhFont_.isEmpty()) {
                QVERIFY2(!prep.hidden.isEmpty(), "开启 hidesName 时应记录自动盖住的姓名栏");
                const auto &p0 = prep.panels[0];
                const double scale = std::min(1.0, 2400.0 / std::max(p0.place.width(), p0.place.height()));
                const QRect inImg(int(nameRowBox.left() * scale), int(nameRowBox.top() * scale),
                                  int(nameRowBox.width() * scale), int(nameRowBox.height() * scale));
                QVERIFY2(isRegionWhite(prep.images[0], inImg, 250), "姓名栏区域发出去应为白色");
            }
        }

        // 5b. 两行字被一大片手写连成一片时仍各有行号
        {
            QImage page(2480, 3508, QImage::Format_RGB32);
            page.fill(Qt::white);
            QVector<QRect> drawnRows;
            {
                QPainter p(&page);
                const QFont bf = makeFont(zhFont_, 44);
                for (int i = 0; i < 12; ++i) {
                    const int y = 420 + i * 115;
                    const QString line = QStringLiteral("%1. Let f(x) = x^2 + %2x + 3, solve f(x) = 0 for x in R.").arg(i + 1).arg(i + 2);
                    drawnRows.append(drawLine(p, bf, 240, y, line));
                }
                // 用黑色手写把第 5 行（下标 4）和第 6 行（下标 5）的中右侧彻底连成一片
                p.setPen(QPen(QColor(20, 20, 20), 6));
                const int yTop = drawnRows[4].top() - 5;
                const int yBot = drawnRows[5].bottom() + 5;
                for (int x = 680; x <= 1880; x += 35) {
                    p.drawLine(x, yTop, x + 20, yBot);
                    p.drawLine(x + 20, yTop, x, yBot);
                }
                p.drawRect(680, yTop, 1200, yBot - yTop);
            }
            Reader::Options opt;
            opt.isMarked = true;
            opt.hidesName = false;
            opt.slices = 2;
            const Reader::Prepared prep = Reader::prepare(page, opt);
            QCOMPARE(prep.panels.size(), 1);
            const auto &rows = prep.panels[0].rows;
            auto hasRowCovering = [&](const QRect &target) {
                const double cy = target.center().y();
                for (const auto &r : rows) {
                    if (r.rect.top() <= cy && r.rect.bottom() >= cy && r.rect.height() < 110) return true;
                }
                return false;
            };
            QVERIFY2(hasRowCovering(drawnRows[4]), "被手写连成一片的第 5 行仍应有独立行号");
            QVERIFY2(hasRowCovering(drawnRows[5]), "被手写连成一片的第 6 行仍应有独立行号");
            // 并且这两行不能对应到同一条 row
            int idx4 = -1, idx5 = -1;
            for (int i = 0; i < rows.size(); ++i) {
                if (rows[i].rect.top() <= drawnRows[4].center().y() && rows[i].rect.bottom() >= drawnRows[4].center().y()) idx4 = i;
                if (rows[i].rect.top() <= drawnRows[5].center().y() && rows[i].rect.bottom() >= drawnRows[5].center().y()) idx5 = i;
            }
            QVERIFY2(idx4 >= 0 && idx5 >= 0 && idx4 != idx5, "两行字被手写连成一片时应各自拥有不同行号");
        }
    }

    // 6. Reader::essence：等价写法相等，实质差异不等
    void testReaderEssence() {
        auto qWith = [](const QString &stem) {
            Reply::Question q;
            q.type = QStringLiteral("solution");
            q.body = QJsonObject{{QStringLiteral("kind"), QStringLiteral("solution")},
                                 {QStringLiteral("stem"), stem}};
            return q;
        };

        // 等价写法相等
        QCOMPARE(Reader::essence(qWith(QStringLiteral("$x \\leqslant 1$"))),
                 Reader::essence(qWith(QStringLiteral("$x \\le 1$"))));
        QCOMPARE(Reader::essence(qWith(QStringLiteral("$x \\in \\mathbf{R}$"))),
                 Reader::essence(qWith(QStringLiteral("$x \\in \\mathbb{R}$"))));
        QCOMPARE(Reader::essence(qWith(QStringLiteral("$x^{2} + 1$"))),
                 Reader::essence(qWith(QStringLiteral("$x^2 + 1$"))));
        QCOMPARE(Reader::essence(qWith(QStringLiteral("已知，函数 $f(x)$：求值。"))),
                 Reader::essence(qWith(QStringLiteral("已知, 函数$f(x)$: 求值."))));
        QCOMPARE(Reader::essence(qWith(QStringLiteral("若  $x + 1 = 2$ ， 则 $x = 1$"))),
                 Reader::essence(qWith(QStringLiteral("若$x+1=2$,则$x=1$"))));

        // 实质差异不等
        QVERIFY(Reader::essence(qWith(QStringLiteral("解集为 $[0,1)$")))
                != Reader::essence(qWith(QStringLiteral("解集为 $[0,1]$"))));
        QVERIFY(Reader::essence(qWith(QStringLiteral("$x^{\\frac{1}{2}}$")))
                != Reader::essence(qWith(QStringLiteral("$\\frac{1}{x^2}$"))));
        QVERIFY(Reader::essence(qWith(QStringLiteral("求函数的最大值")))
                != Reader::essence(qWith(QStringLiteral("求函数的最小值"))));
        QVERIFY(Reader::essence(qWith(QStringLiteral("$\\overline{A}$")))
                != Reader::essence(qWith(QStringLiteral("$A$"))));
    }

    // 7. Reader::difference、merge、judge
    void testReaderDifferenceMergeJudge() {
        // difference 展示前后文和差异标记
        const QString diff = Reader::difference(QStringLiteral("求函数的最小值是多少"), QStringLiteral("求函数的最大值是多少"));
        QVERIFY(diff.contains(QStringLiteral("【小｜大】")));
        QVERIFY(Reader::difference(QStringLiteral("完全一样"), QStringLiteral("完全一样")).isEmpty());

        // 分数指数容易两遍都认错，认成这种分式就提醒；普通分式不提醒
        {
            Reply::Sheet a, b;
            a.questions = {makeChoice("1", R"(求 $\frac{1}{x^2}$)", {"1", "2"}), makeChoice("2", R"(求 $\frac{1}{x+2}$)", {"1", "2"})};
            b.questions = a.questions;
            QVERIFY(Reader::merge(a, b).isEmpty());
            QCOMPARE(a.questions[0].notes.size(), 1);
            QVERIFY(a.questions[1].notes.isEmpty());
        }

        // 7a. 不一样的题留下说明并按第三遍定夺
        {
            Reply::Sheet first, second, judged;
            first.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("求函数的最小值"), {QStringLiteral("1"), QStringLiteral("2"), QStringLiteral("3"), QStringLiteral("4")}),
                makeChoice(QStringLiteral("2"), QStringLiteral("求三角形面积"), {QStringLiteral("5"), QStringLiteral("6"), QStringLiteral("7"), QStringLiteral("8")}),
            };
            second.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("求函数的最大值"), {QStringLiteral("1"), QStringLiteral("2"), QStringLiteral("3"), QStringLiteral("4")}),
                makeChoice(QStringLiteral("2"), QStringLiteral("求三角形面积"), {QStringLiteral("5"), QStringLiteral("6"), QStringLiteral("7"), QStringLiteral("8")}),
            };
            const auto disputes = Reader::merge(first, second);
            QCOMPARE(disputes.size(), 1);
            QCOMPARE(disputes[0].index, 0);

            judged.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("求函数的最大值"), {QStringLiteral("1"), QStringLiteral("2"), QStringLiteral("3"), QStringLiteral("4")}),
            };
            Reader::judge(first, disputes, judged);
            QCOMPARE(first.questions[0].body[QStringLiteral("stem")].toString(), QStringLiteral("求函数的最大值"));
            QVERIFY(first.questions[0].notes.join(QLatin1Char(';')).contains(QStringLiteral("两遍认得不一样")));
            QVERIFY(first.questions[0].notes.join(QLatin1Char(';')).contains(QStringLiteral("【小｜大】")));
            QVERIFY(first.questions[1].notes.isEmpty());
        }

        // 7b. 两个选项一样要重看，定夺后还一样要写说明
        {
            Reply::Sheet first, second, judgedStillTwin, judgedFixed;
            const auto twinQ = makeChoice(QStringLiteral("3"), QStringLiteral("选出正确项"),
                                          {QStringLiteral("$x$"), QStringLiteral("$y$"), QStringLiteral("$z$"), QStringLiteral("$x$")});
            first.questions = {twinQ};
            second.questions = {twinQ};
            const auto disputes = Reader::merge(first, second);
            QCOMPARE(disputes.size(), 1);
            QCOMPARE(disputes[0].index, 0);

            // 定夺后仍然一样 -> 写说明
            Reply::Sheet copyStill = first;
            judgedStillTwin.questions = {twinQ};
            Reader::judge(copyStill, disputes, judgedStillTwin);
            const QString note = copyStill.questions[0].notes.join(QLatin1Char(';'));
            QVERIFY2(note.contains(QStringLiteral("A、D")) && note.contains(QStringLiteral("一样")), qPrintable(note));

            // 定夺后改对了 -> 更新内容且不再报重复选项
            Reply::Sheet copyFixed = first;
            judgedFixed.questions = {makeChoice(QStringLiteral("3"), QStringLiteral("选出正确项"),
                                                {QStringLiteral("$x$"), QStringLiteral("$y$"), QStringLiteral("$z$"), QStringLiteral("$-x$")})};
            Reader::judge(copyFixed, disputes, judgedFixed);
            QCOMPARE(copyFixed.questions[0].body[QStringLiteral("options")].toArray()[3].toObject()[QStringLiteral("text")].toString(),
                     QStringLiteral("$-x$"));
            QVERIFY(!copyFixed.questions[0].notes.join(QLatin1Char(';')).contains(QStringLiteral("一样")));
        }

        // 7c. 第二遍少一道题时按题号对
        {
            Reply::Sheet first, second;
            first.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("题一"), {QStringLiteral("1"), QStringLiteral("2")}),
                makeChoice(QStringLiteral("2"), QStringLiteral("题二"), {QStringLiteral("1"), QStringLiteral("2")}),
                makeChoice(QStringLiteral("3"), QStringLiteral("题三原版"), {QStringLiteral("1"), QStringLiteral("2")}),
            };
            second.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("题一"), {QStringLiteral("1"), QStringLiteral("2")}),
                makeChoice(QStringLiteral("3"), QStringLiteral("题三不同"), {QStringLiteral("1"), QStringLiteral("2")}),
            };
            const auto disputes = Reader::merge(first, second);
            QCOMPARE(disputes.size(), 1);
            QCOMPARE(disputes[0].index, 2);
            QVERIFY(first.questions[0].notes.isEmpty());
            QVERIFY(first.questions[1].notes.join(QLatin1Char(';')).contains(QStringLiteral("没有核对")));
        }

        // 7d. 第三遍没给出来保留第一遍
        {
            Reply::Sheet first, second, judged;
            first.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("原题一"), {QStringLiteral("1"), QStringLiteral("2")}),
                makeChoice(QStringLiteral("2"), QStringLiteral("原题二"), {QStringLiteral("1"), QStringLiteral("2")}),
            };
            second.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("改题一"), {QStringLiteral("1"), QStringLiteral("2")}),
                makeChoice(QStringLiteral("2"), QStringLiteral("改题二"), {QStringLiteral("1"), QStringLiteral("2")}),
            };
            const auto disputes = Reader::merge(first, second);
            QCOMPARE(disputes.size(), 2);
            // 第三遍只给了题 1，没给题 2
            judged.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("改题一"), {QStringLiteral("1"), QStringLiteral("2")}),
            };
            Reader::judge(first, disputes, judged);
            QCOMPARE(first.questions[0].body[QStringLiteral("stem")].toString(), QStringLiteral("改题一"));
            QCOMPARE(first.questions[1].body[QStringLiteral("stem")].toString(), QStringLiteral("原题二"));
            QVERIFY(first.questions[1].notes.join(QLatin1Char(';')).contains(QStringLiteral("两遍认得不一样")));
        }
    }

    // 8. Reader::drafts：题框、偏移纠错、补最后一行、配图裁剪、四选项共框平分、0-1 范围、无 null 字段
    /// 小分数放大后再认：认成分式的、漏负号的改过来，归错到旁边那道的也找得到，对不上的请人看，手写的不理
    void testReaderSmalls() {
        // 印的是 x 的二分之一次方，旁边有普通分式
        QImage page(2480, 3508, QImage::Format_RGB32);
        page.fill(Qt::white);
        {
            QPainter p(&page);
            const QString face = "Times New Roman";
            for (int n = 0; n < 6; ++n) {
                const int y = 400 + n * 220;
                drawLine(p, makeFont(face, 46), 240, y, QString("%1. Solve the equation y = x").arg(n + 1));
                if (n != 2) continue;
                const int x = 240 + QFontMetrics(makeFont(face, 46)).horizontalAdvance("3. Solve the equation y = x") + 4;
                drawLine(p, makeFont(face, 24), x + 5, y - 38, "1");
                p.fillRect(x, y - 33, 22, 2, Qt::black);
                drawLine(p, makeFont(face, 24), x + 5, y - 12, "2");
                drawLine(p, makeFont(face, 46), 1300, y - 26, "3");
                p.fillRect(1290, y - 18, 46, 3, Qt::black);
                drawLine(p, makeFont(face, 46), 1300, y + 22, "4");
            }
        }
        const auto prepared = Reader::prepare(page, {});
        Reply::Sheet sheet;
        for (int n = 0; n < 6; ++n) { auto q = makeChoice(QString::number(n + 1), "x", {"1", "2"}); q.first = q.last = n + 1; sheet.questions.append(q); }
        const auto found = Reader::smalls(prepared, page, {}, sheet);
        QCOMPARE(found.size(), 1);
        QVERIFY(std::abs(found[0].index - 2) <= 1);
        QVERIFY(found[0].image.height() >= 400);

        auto stem = [](const Reply::Sheet &s, int n) { return s.questions[n].body["stem"].toString(); };
        auto fresh = [&] { Reply::Sheet s; s.questions = {makeChoice("1", "求值", {"1", "2"}), makeChoice("2", R"(已知 $f=\frac{1}{x^2}$，$y=x^{\frac{1}{4}}$)", {R"($a^{\frac{3}{2}}$)", R"($\frac{1}{2}$)"})}; return s; };
        const QImage dot(1, 1, QImage::Format_RGB32);
        auto s = fresh();
        Reader::mend(s, {{0, dot}, {1, dot}, {1, dot}, {1, dot}}, {R"($x^{\frac{1}{2}}$)", R"(x^{-\frac14})", R"(x^{-\frac{1}{4}})", ""});
        QCOMPARE(stem(s, 1), QString(R"(已知 $f=x^{\frac{1}{2}}$，$y=x^{-\frac{1}{4}}$)"));
        QCOMPARE(s.questions[1].notes.size(), 2);
        QVERIFY(s.questions[0].notes.isEmpty());
        // 数字对不上：不改，只提醒
        s = fresh();
        Reader::mend(s, {{1, dot}}, {R"($a^{\frac{3}{5}}$)"});
        QCOMPARE(s.questions[1].body, fresh().questions[1].body);
        QCOMPARE(s.questions[1].notes.size(), 1);
        // 本来就对的、题里根本没有的底数、个数不对、乱答的：都不动
        for (const auto &given : QList<QStringList>{{R"($a^{\frac{3}{2}}$)"}, {R"($e^{\frac{5}{2}}$)"}, {"甲", "乙"}, {R"(\frac{1}{2})"}, {}}) {
            s = fresh();
            Reader::mend(s, {{1, dot}}, given);
            QCOMPARE(s.questions[1].body, fresh().questions[1].body);
            QVERIFY(s.questions[1].notes.isEmpty());
        }
    }
    void testReaderDrafts() {
        // 绘制 300 dpi A4 卷子：4 道题 + 1 个题干配图 + 1 个四选项共用大图
        QImage page(2480, 3508, QImage::Format_RGB32);
        page.fill(Qt::white);

        // 记录每道题各行绘制位置
        struct QSpan { int firstY = 0; int lastY = 0; int firstRow = 0; int lastRow = 0; };
        QVector<QRect> allLines;
        const QRect stemFigBox(1760, 820, 440, 300);
        const QRect opt4FigBox(300, 1520, 1760, 260);
        {
            QPainter p(&page);
            const QFont f = makeFont({}, 44);
            // 题 1（2 行，首行靠左 220，第二行缩进 340）
            allLines.append(drawLine(p, f, 220, 420, QStringLiteral("1. Given real numbers a and b with a + b = 4, find ab.")));
            allLines.append(drawLine(p, f, 340, 510, QStringLiteral("A. 1          B. 2          C. 3          D. 4")));

            // 题 2（2 行 + 右侧配图 stemFigBox）
            allLines.append(drawLine(p, f, 220, 870, QStringLiteral("2. As shown in the figure, find the area of OAB.")));
            allLines.append(drawLine(p, f, 340, 960, QStringLiteral("A. 2          B. 4          C. 6          D. 8")));
            drawGeometryFigure(p, stemFigBox);

            // 题 3（2 行 + 下方四选项共用一整个图形块 opt4FigBox）
            allLines.append(drawLine(p, f, 220, 1340, QStringLiteral("3. Which of the following four graphs represents y = x^2?")));
            allLines.append(drawLine(p, f, 340, 1430, QStringLiteral("Choose one of the four diagrams shown below.")));
            // 用一根底线把四个子图连成一个连通块，确保 Layout 标为单个蓝框
            p.setPen(QPen(QColor(25, 25, 25), 4));
            p.drawRect(opt4FigBox);
            for (int k = 0; k < 4; ++k) {
                const QRect sub(opt4FigBox.left() + k * 440 + 30, opt4FigBox.top() + 30, 380, 200);
                drawGeometryFigure(p, sub);
            }

            // 题 4（3 行，模拟长题干解答题）
            allLines.append(drawLine(p, f, 220, 2020, QStringLiteral("4. Consider the sequence {a_n} satisfying a_1 = 1 and a_{n+1} = 2a_n + 1 for all n >= 1.")));
            allLines.append(drawLine(p, f, 340, 2110, QStringLiteral("(1) Find the explicit general formula for a_n in terms of n.")));
            allLines.append(drawLine(p, f, 340, 2200, QStringLiteral("(2) Compute the sum S_n = a_1 + a_2 + ... + a_n and prove S_n < 2^{n+1}.")));
        }

        Reader::Options opt;
        opt.isMarked = false;
        opt.hidesName = false;
        opt.slices = 2;
        const Reader::Prepared prep = Reader::prepare(page, opt);
        QCOMPARE(prep.panels.size(), 1);
        const auto &panel = prep.panels[0];
        QCOMPARE(panel.rows.size(), 9);
        QVERIFY2(panel.marks.size() >= 2, "应识别出题干配图和四选项共用图两个蓝框");

        // 找出两个蓝框各自对应的 mark 编号（1 起）
        int stemMark = 0, optMark = 0;
        for (int i = 0; i < panel.marks.size(); ++i) {
            if (panel.marks[i].intersects(stemFigBox)) stemMark = panel.firstMark + i;
            if (panel.marks[i].intersects(opt4FigBox)) optMark = panel.firstMark + i;
        }
        QVERIFY(stemMark > 0 && optMark > 0 && stemMark != optMark);

        auto buildSheet = [&](int shift, bool dropLastRowOfQ4) {
            Reply::Sheet sh;
            sh.kind = QStringLiteral("paper");
            auto q1 = makeChoice(QStringLiteral("1"), QStringLiteral("Given real numbers a and b with a + b = 4, find ab."),
                                 {QStringLiteral("1"), QStringLiteral("2"), QStringLiteral("3"), QStringLiteral("4")},
                                 1 + shift, 2 + shift);
            auto q2 = makeChoice(QStringLiteral("2"), QStringLiteral("As shown in the figure, find the area of OAB."),
                                 {QStringLiteral("2"), QStringLiteral("4"), QStringLiteral("6"), QStringLiteral("8")},
                                 3 + shift, 4 + shift);
            q2.figures.append({QJsonArray{QStringLiteral("figures"), 0}, stemMark, 0, {}, QString(), QStringLiteral("right")});

            auto q3 = makeChoice(QStringLiteral("3"), QStringLiteral("Which of the following four graphs represents y = x^2?"),
                                 {QString(), QString(), QString(), QString()},
                                 5 + shift, 6 + shift);
            for (int k = 0; k < 4; ++k) {
                q3.figures.append({QJsonArray{QStringLiteral("options"), k, QStringLiteral("figure")}, optMark, 0, {}, QString(), {}});
            }

            Reply::Question q4;
            q4.number = QStringLiteral("4");
            q4.type = QStringLiteral("solution");
            q4.first = 7 + shift;
            q4.last = (dropLastRowOfQ4 ? 8 : 9) + shift;
            q4.body = QJsonObject{
                {QStringLiteral("kind"), QStringLiteral("solution")},
                {QStringLiteral("stem"), QStringLiteral("Consider the sequence {a_n} satisfying a_1 = 1 and a_{n+1} = 2a_n + 1 for all n >= 1.")},
                {QStringLiteral("parts"), QJsonArray{
                    QJsonObject{{QStringLiteral("stem"), QStringLiteral("Find the explicit general formula for a_n in terms of n.")},
                                {QStringLiteral("answer"), QStringLiteral("")},
                                {QStringLiteral("solution"), QStringLiteral("")}},
                    QJsonObject{{QStringLiteral("stem"), QStringLiteral("Compute the sum S_n = a_1 + a_2 + ... + a_n and prove S_n < 2^{n+1}.")},
                                {QStringLiteral("answer"), QStringLiteral("")},
                                {QStringLiteral("solution"), QStringLiteral("")}},
                }},
                {QStringLiteral("answer"), QStringLiteral("")},
                {QStringLiteral("solution"), QStringLiteral("")},
            };
            sh.questions = {q1, q2, q3, q4};
            return sh;
        };

        auto checkAllBounds01AndNoNull = [&](const QJsonArray &drafts) {
            for (const QJsonValue &dv : drafts) {
                const QJsonObject d = dv.toObject();
                const QJsonObject layout = d[QStringLiteral("layout")].toObject();
                for (const QJsonValue &rv : layout[QStringLiteral("regions")].toArray()) {
                    const QJsonArray a = rv.toObject()[QStringLiteral("rect")].toArray();
                    QCOMPARE(a.size(), 4);
                    const double x0 = a[0].toDouble(), y0 = a[1].toDouble(), x1 = a[2].toDouble(), y1 = a[3].toDouble();
                    QVERIFY2(x0 >= 0 && x0 < x1 && x1 <= 1 && y0 >= 0 && y0 < y1 && y1 <= 1, "题框应在 0-1 之间");
                }
                for (const QJsonValue &fv : layout[QStringLiteral("figures")].toArray()) {
                    const QJsonArray a = fv.toObject()[QStringLiteral("rect")].toArray();
                    QCOMPARE(a.size(), 4);
                    const double x0 = a[0].toDouble(), y0 = a[1].toDouble(), x1 = a[2].toDouble(), y1 = a[3].toDouble();
                    QVERIFY2(x0 >= 0 && x0 < x1 && x1 <= 1 && y0 >= 0 && y0 < y1 && y1 <= 1, "图框应在 0-1 之间");
                }
                QString where;
                const QJsonObject body = d[QStringLiteral("question")].toObject()[QStringLiteral("body")].toObject();
                QVERIFY2(!containsJsonNull(body, &where), qPrintable(QStringLiteral("body 中出现 null 字段：%1").arg(where)));
            }
        };

        auto regionPx = [&](const QJsonObject &draft) {
            const QJsonArray a = draft[QStringLiteral("layout")].toObject()[QStringLiteral("regions")].toArray()[0].toObject()[QStringLiteral("rect")].toArray();
            return QRectF(a[0].toDouble() * page.width(), a[1].toDouble() * page.height(),
                          (a[2].toDouble() - a[0].toDouble()) * page.width(),
                          (a[3].toDouble() - a[1].toDouble()) * page.height());
        };

        // 8a. 正常行号：题框、配图裁剪、四选项共框平分、范围 0-1、无 null
        {
            QList<QByteArray> keptPngs;
            int seq = 0;
            const auto keep = [&](const QByteArray &png) {
                keptPngs.append(png);
                return QStringLiteral("img_%1.png").arg(++seq);
            };
            const QJsonArray drafts = Reader::drafts(prep, page, buildSheet(0, false), keep);
            QCOMPARE(drafts.size(), 4);
            checkAllBounds01AndNoNull(drafts);

            const double lineTol = 90.0; // 一行之内
            const QVector<std::pair<int, int>> expectedIdx = {{0, 1}, {2, 3}, {4, 5}, {6, 8}};
            for (int i = 0; i < 4; ++i) {
                const QRectF r = regionPx(drafts[i].toObject());
                const double expectTop = panel.rows[expectedIdx[i].first].rect.top();
                const double expectBot = panel.rows[expectedIdx[i].second].rect.bottom();
                QVERIFY2(std::abs(r.top() - expectTop) < lineTol, "题框上边应落在对应首行的一行之内");
                if (i != 1 && i != 2) {
                    QVERIFY2(std::abs(r.bottom() - expectBot) < lineTol, "题框下边应落在对应末行的一行之内");
                } else {
                    QVERIFY2(r.bottom() >= expectBot - 10, "带配图的题框应至少盖到末行");
                }
            }

            // 配图按蓝框编号裁出来（共 1 + 4 = 5 张图）
            QCOMPARE(keptPngs.size(), 5);
            for (const QByteArray &png : keptPngs) {
                const QImage decoded = QImage::fromData(png, "PNG");
                QVERIFY2(!decoded.isNull() && decoded.width() > 20 && decoded.height() > 20, "裁出的配图应是有效 PNG");
            }
            const QJsonObject q2Body = drafts[1].toObject()[QStringLiteral("question")].toObject()[QStringLiteral("body")].toObject();
            QCOMPARE(q2Body[QStringLiteral("figures")].toArray().size(), 1);
            QCOMPARE(q2Body[QStringLiteral("figures")].toArray()[0].toObject()[QStringLiteral("asset")].toString(), QStringLiteral("img_1.png"));

            // 四个选项共用一个蓝框平分成四块
            const QJsonObject q3Draft = drafts[2].toObject();
            const QJsonArray q3Opts = q3Draft[QStringLiteral("question")].toObject()[QStringLiteral("body")].toObject()[QStringLiteral("options")].toArray();
            const QJsonArray q3Figs = q3Draft[QStringLiteral("layout")].toObject()[QStringLiteral("figures")].toArray();
            QCOMPARE(q3Opts.size(), 4);
            QCOMPARE(q3Figs.size(), 4);
            QVector<QRectF> optBoxes;
            for (int k = 0; k < 4; ++k) {
                QVERIFY(!q3Opts[k].toObject()[QStringLiteral("figure")].toString().isEmpty());
                const QJsonArray a = q3Figs[k].toObject()[QStringLiteral("rect")].toArray();
                optBoxes.append(QRectF(a[0].toDouble() * page.width(), a[1].toDouble() * page.height(),
                                       (a[2].toDouble() - a[0].toDouble()) * page.width(),
                                       (a[3].toDouble() - a[1].toDouble()) * page.height()));
            }
            for (int k = 0; k < 4; ++k) {
                // 每块宽约为总蓝框宽的 1/4（加了少量边距 em*0.8）
                QVERIFY2(std::abs(optBoxes[k].width() - (opt4FigBox.width() / 4.0 + panel.layout.text * 0.8)) < 60.0,
                         "四选项共用蓝框时每块宽度应约为四分之一");
                if (k > 0) {
                    QVERIFY2(optBoxes[k].center().x() > optBoxes[k - 1].center().x() + 200,
                             "四选项图框应从左到右依次排开");
                }
            }
        }

        // 选项用了的图，题目又说一遍：只算选项的，还是平分成四块
        {
            auto sheet = buildSheet(0, false);
            sheet.questions[2].figures.append({QJsonArray{"figures", 0}, optMark, 0, {}, QString(), {}});
            int count = 0;
            const auto got = Reader::drafts(prep, page, sheet, [&](const QByteArray &) { return QString("i%1.png").arg(++count); });
            QCOMPARE(count, 5);
            const auto figures = got[2].toObject()["layout"].toObject()["figures"].toArray();
            QCOMPARE(figures.size(), 4);
            for (const auto &f : figures) { const auto r = f.toObject()["rect"].toArray(); QVERIFY(std::abs((r[2].toDouble() - r[0].toDouble()) * page.width() - (opt4FigBox.width() / 4.0 + panel.layout.text * 0.8)) < 60); }
        }
        // 模型估的框整个偏到图的上面，框里是空的：改用旁边那张图
        {
            auto sheet = buildSheet(0, false);
            auto &f = sheet.questions[1].figures[0];
            const auto &slice = prep.slices[0];
            const QRectF above(stemFigBox.x() + 40, stemFigBox.y() - 330, stemFigBox.width(), stemFigBox.height());
            f.mark = 0, f.image = 1;
            const auto at = above.translated(-prep.panels[slice.panel].place.topLeft()).translated(-slice.place.topLeft());
            f.box = QRectF(at.x() * 1000 / slice.place.width(), at.y() * 1000 / slice.place.height(), at.width() * 1000 / slice.place.width(), at.height() * 1000 / slice.place.height());
            const auto got = Reader::drafts(prep, page, sheet, [](const QByteArray &) { return QString("x.png"); });
            const auto r = got[1].toObject()["layout"].toObject()["figures"].toArray()[0].toObject()["rect"].toArray();
            const QRectF box(QPointF(r[0].toDouble() * page.width(), r[1].toDouble() * page.height()), QPointF(r[2].toDouble() * page.width(), r[3].toDouble() * page.height()));
            QVERIFY2(box.adjusted(-20, -20, 20, 20).contains(stemFigBox), qPrintable(QString("%1 %2 %3 %4").arg(box.x()).arg(box.y()).arg(box.width()).arg(box.height())));
        }

        // 8b. 模型报的行号整体差一行（整体 +1）时题框仍然对（必须真正包住首行，不能错落到下一行）
        {
            const auto keep = [](const QByteArray &) { return QStringLiteral("k.png"); };
            const QJsonArray drafts = Reader::drafts(prep, page, buildSheet(+1, false), keep);
            QCOMPARE(drafts.size(), 4);
            const QVector<int> expectFirstRow = {0, 2, 4, 6};
            for (int i = 0; i < 4; ++i) {
                const QRectF r = regionPx(drafts[i].toObject());
                const QRectF firstLine = panel.rows[expectFirstRow[i]].rect;
                QVERIFY2(r.top() <= firstLine.top() + 8 && r.top() >= firstLine.top() - 80,
                         qPrintable(QStringLiteral("整体多报一行时第 %1 题题框上边未纠回首行：got=%2 firstLine=[%3, %4]")
                                    .arg(i + 1).arg(r.top()).arg(firstLine.top()).arg(firstLine.bottom())));
            }
        }

        // 8b2. 模型报的行号整体少一行（-1，前面多一行居中标题占第 1 行）时题框仍然对
        {
            QImage shiftedPage(2480, 3508, QImage::Format_RGB32);
            shiftedPage.fill(Qt::white);
            {
                QPainter p(&shiftedPage);
                const QFont f = makeFont({}, 44);
                drawLine(p, makeFont({}, 50, true), 920, 320, QStringLiteral("MATH QUIZ"));
                drawLine(p, f, 220, 540, QStringLiteral("1. Given a + b = 4, find the maximum of ab."));
                drawLine(p, f, 340, 630, QStringLiteral("A. 1          B. 2          C. 3          D. 4"));
                drawLine(p, f, 220, 860, QStringLiteral("2. Given triangle sides 3, 4, 5, find its area."));
                drawLine(p, f, 340, 950, QStringLiteral("A. 5          B. 6          C. 7          D. 8"));
                drawLine(p, f, 220, 1180, QStringLiteral("3. Solve x^2 - 5x + 6 = 0 for real x."));
                drawLine(p, f, 340, 1270, QStringLiteral("A. 2          B. 3          C. 2 or 3     D. 1"));
            }
            const Reader::Prepared sp = Reader::prepare(shiftedPage, opt);
            QCOMPARE(sp.panels.size(), 1);
            QCOMPARE(sp.panels[0].rows.size(), 7);
            Reply::Sheet minusOne;
            minusOne.kind = QStringLiteral("paper");
            // 实际是 [2,3], [4,5], [6,7]，模型整体少报一行写成 [1,2], [3,4], [5,6]
            minusOne.questions = {
                makeChoice(QStringLiteral("1"), QStringLiteral("Given a + b = 4, find the maximum of ab."),
                           {QStringLiteral("1"), QStringLiteral("2"), QStringLiteral("3"), QStringLiteral("4")}, 1, 2),
                makeChoice(QStringLiteral("2"), QStringLiteral("Given triangle sides 3, 4, 5, find its area."),
                           {QStringLiteral("5"), QStringLiteral("6"), QStringLiteral("7"), QStringLiteral("8")}, 3, 4),
                makeChoice(QStringLiteral("3"), QStringLiteral("Solve x^2 - 5x + 6 = 0 for real x."),
                           {QStringLiteral("2"), QStringLiteral("3"), QStringLiteral("2 or 3"), QStringLiteral("1")}, 5, 6),
            };
            const auto keep = [](const QByteArray &) { return QStringLiteral("k.png"); };
            const QJsonArray drafts = Reader::drafts(sp, shiftedPage, minusOne, keep);
            QCOMPARE(drafts.size(), 3);
            const QVector<std::pair<int, int>> expect = {{1, 2}, {3, 4}, {5, 6}};
            for (int i = 0; i < 3; ++i) {
                const QJsonArray a = drafts[i].toObject()[QStringLiteral("layout")].toObject()[QStringLiteral("regions")].toArray()[0].toObject()[QStringLiteral("rect")].toArray();
                const double topPx = a[1].toDouble() * shiftedPage.height();
                const QRectF firstLine = sp.panels[0].rows[expect[i].first].rect;
                QVERIFY2(topPx <= firstLine.top() + 8 && topPx > sp.panels[0].rows[expect[i].first - 1].rect.bottom() - 8,
                         "整体少报一行时题框上边应纠回到对应首行");
                // 末行照报的写：真卷子上跟着开头一起挪反而更不准，少的行靠字数补
            }
        }

        // 8c. 少报最后一行能补上
        {
            const auto keep = [](const QByteArray &) { return QStringLiteral("k.png"); };
            const QJsonArray drafts = Reader::drafts(prep, page, buildSheet(0, true), keep);
            const QRectF r4 = regionPx(drafts[3].toObject());
            QVERIFY2(r4.bottom() >= panel.rows[8].rect.bottom() - 10,
                     qPrintable(QStringLiteral("少报最后一行时应补上第 9 行：got=%1 row9.bottom=%2")
                                .arg(r4.bottom()).arg(panel.rows[8].rect.bottom())));
        }

        // 8d. 经 Reply::read 解析出的多种题型（含无答案判断、无答案填空、解答、选择）进 drafts 后 body 中不能出现 null
        {
            const QString rawJson = QStringLiteral(R"({
                "kind": "paper",
                "questions": [
                    {"number": "1", "lines": [1, 2], "kind": "judge", "stem": "任意质数都是奇数"},
                    {"number": "2", "lines": [3, 4], "kind": "fill", "stem": "方程 $x^2=4$ 的正根为 {{blank:1}}"},
                    {"number": "3", "lines": [5, 6], "kind": "choice", "stem": "选一项",
                     "options": [{"label": "A", "text": "1"}, {"label": "B", "text": "2"}],
                     "figures": [{"mark": "F1"}]},
                    {"number": "4", "lines": [7, 9], "kind": "solution", "stem": "求值", "parts": ["求 $x$"]}
                ]
            })");
            const Reply::Sheet sh = Reply::read(rawJson);
            QVERIFY2(sh.error.isEmpty(), qPrintable(sh.error));
            const auto keep = [](const QByteArray &) { return QStringLiteral("asset.png"); };
            const QJsonArray drafts = Reader::drafts(prep, page, sh, keep);
            QCOMPARE(drafts.size(), 4);
            checkAllBounds01AndNoNull(drafts);
        }
    }

    // 9. Reading 整个流程
    void testReadingFlow() {
        const QImage paper = makeSimplePaper(zhFont_);
        const QImage sheet = makeAnswerSheetImage(zhFont_);

        auto makeSettings = [](const QString &url) {
            Ai::Settings s;
            s.service = QStringLiteral("custom");
            s.url = url;
            s.model = QStringLiteral("vision-test");
            s.key = QStringLiteral("sk-test-reader-key");
            s.effort = QStringLiteral("low");
            return s;
        };
        auto runReading = [](const Ai::Settings &s, const QImage &img, const Reader::Options &opt, bool careful,
                             Reading::Result &out, int timeoutMs = 8000) -> bool {
            QEventLoop loop;
            bool called = false;
            Reading reader(s, img, opt, careful,
                           [](const QByteArray &) { return QStringLiteral("k.png"); },
                           [&](const Reading::Result &r) {
                               out = r;
                               called = true;
                               loop.quit();
                           });
            QTimer::singleShot(timeoutMs, &loop, &QEventLoop::quit);
            if (!called) loop.exec();
            return called;
        };

        const QJsonObject fullPageJson{
            {QStringLiteral("kind"), QStringLiteral("paper")},
            {QStringLiteral("title"), QStringLiteral("高一数学测试")},
            {QStringLiteral("questions"), QJsonArray{
                QJsonObject{
                    {QStringLiteral("number"), QStringLiteral("1")},
                    {QStringLiteral("lines"), QJsonArray{1, 2}},
                    {QStringLiteral("kind"), QStringLiteral("choice")},
                    {QStringLiteral("stem"), QStringLiteral("求函数最小值")},
                    {QStringLiteral("options"), QJsonArray{
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("A")}, {QStringLiteral("text"), QStringLiteral("1")}},
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("B")}, {QStringLiteral("text"), QStringLiteral("2")}},
                    }},
                },
                QJsonObject{
                    {QStringLiteral("number"), QStringLiteral("2")},
                    {QStringLiteral("lines"), QJsonArray{3, 4}},
                    {QStringLiteral("kind"), QStringLiteral("choice")},
                    {QStringLiteral("stem"), QStringLiteral("求三角形面积")},
                    {QStringLiteral("options"), QJsonArray{
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("A")}, {QStringLiteral("text"), QStringLiteral("5")}},
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("B")}, {QStringLiteral("text"), QStringLiteral("6")}},
                    }},
                },
            }},
        };

        const QJsonObject closeUpJson{
            {QStringLiteral("kind"), QStringLiteral("paper")},
            {QStringLiteral("questions"), QJsonArray{
                QJsonObject{
                    {QStringLiteral("number"), QStringLiteral("1")},
                    {QStringLiteral("kind"), QStringLiteral("choice")},
                    {QStringLiteral("stem"), QStringLiteral("求函数最大值")},
                    {QStringLiteral("options"), QJsonArray{
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("A")}, {QStringLiteral("text"), QStringLiteral("1")}},
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("B")}, {QStringLiteral("text"), QStringLiteral("2")}},
                    }},
                },
                QJsonObject{
                    {QStringLiteral("number"), QStringLiteral("2")},
                    {QStringLiteral("kind"), QStringLiteral("choice")},
                    {QStringLiteral("stem"), QStringLiteral("求三角形面积")},
                    {QStringLiteral("options"), QJsonArray{
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("A")}, {QStringLiteral("text"), QStringLiteral("5")}},
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("B")}, {QStringLiteral("text"), QStringLiteral("6")}},
                    }},
                },
            }},
        };

        const QJsonObject judgeJson{
            {QStringLiteral("kind"), QStringLiteral("paper")},
            {QStringLiteral("questions"), QJsonArray{
                QJsonObject{
                    {QStringLiteral("number"), QStringLiteral("1")},
                    {QStringLiteral("kind"), QStringLiteral("choice")},
                    {QStringLiteral("stem"), QStringLiteral("求函数最大值")},
                    {QStringLiteral("options"), QJsonArray{
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("A")}, {QStringLiteral("text"), QStringLiteral("1")}},
                        QJsonObject{{QStringLiteral("label"), QStringLiteral("B")}, {QStringLiteral("text"), QStringLiteral("2")}},
                    }},
                },
            }},
        };

        Reader::Options opt;
        opt.isMarked = false;
        opt.hidesName = false;
        opt.slices = 1;

        // 9a. 整页 -> 逐题 -> 定夺三次
        {
            LocalServer srv([&](const CapturedRequest &, int idx) -> FakeResponse {
                if (idx == 0) return {200, "application/json", openAiChatJson(fullPageJson, 100, 40)};
                if (idx == 1) return {200, "application/json", openAiChatJson(closeUpJson, 60, 30)};
                return {200, "application/json", openAiChatJson(judgeJson, 40, 20)};
            });
            Reading::Result res;
            QVERIFY(runReading(makeSettings(srv.baseUrl()), paper, opt, true, res));
            QVERIFY2(res.error.isEmpty(), qPrintable(res.error));
            QVERIFY(!res.isEmpty);
            QCOMPARE(res.title, QStringLiteral("高一数学测试"));
            QCOMPARE(res.drafts.size(), 2);
            QCOMPARE(res.input, 200);
            QCOMPARE(res.output, 90);

            const auto reqs = srv.requests();
            QCOMPARE(reqs.size(), 3);
            // 定夺那次 effort 应提升为 high
            const QJsonObject thirdReq = QJsonDocument::fromJson(reqs[2].body).object();
            QCOMPARE(thirdReq[QStringLiteral("reasoning_effort")].toString(), QStringLiteral("high"));

            // 第 1 题应采用定夺结果并留差异说明
            const QJsonObject d0 = res.drafts[0].toObject();
            QCOMPARE(d0[QStringLiteral("question")].toObject()[QStringLiteral("body")].toObject()[QStringLiteral("stem")].toString(),
                     QStringLiteral("求函数最大值"));
            QVERIFY(d0[QStringLiteral("layout")].toObject()[QStringLiteral("unsure")].toString().contains(QStringLiteral("两遍认得不一样")));
        }

        // 9b. 逐题那次失败时仍交出结果并写明没核对
        {
            LocalServer srv([&](const CapturedRequest &, int idx) -> FakeResponse {
                if (idx == 0) return {200, "application/json", openAiChatJson(fullPageJson, 100, 40)};
                return {200, "application/json", openAiChatJson(QJsonObject{{"kind", "paper"}}, 10, 5)};
            });
            Reading::Result res;
            QVERIFY(runReading(makeSettings(srv.baseUrl()), paper, opt, true, res));
            QVERIFY2(res.error.isEmpty(), qPrintable(res.error));
            QCOMPARE(srv.requests().size(), 2);
            QCOMPARE(res.drafts.size(), 2);
            for (const QJsonValue &dv : res.drafts) {
                const QString unsure = dv.toObject()[QStringLiteral("layout")].toObject()[QStringLiteral("unsure")].toString();
                QVERIFY2(unsure.contains(QStringLiteral("没有核对")), qPrintable(unsure));
            }
        }

        // 9c. 整页那次失败时给出错误
        {
            LocalServer srv([&](const CapturedRequest &, int) -> FakeResponse {
                return {500, "application/json", R"({"error":{"message":"upstream down"}})"};
            });
            Reading::Result res;
            QVERIFY(runReading(makeSettings(srv.baseUrl()), paper, opt, true, res));
            QCOMPARE(srv.requests().size(), 1);
            QVERIFY(!res.error.isEmpty());
            QVERIFY(res.canRetry);
            QVERIFY(res.drafts.isEmpty());
        }

        // 9d. isCareful 为假只问一次
        {
            LocalServer srv([&](const CapturedRequest &, int) -> FakeResponse {
                return {200, "application/json", openAiChatJson(fullPageJson, 100, 40)};
            });
            Reading::Result res;
            QVERIFY(runReading(makeSettings(srv.baseUrl()), paper, opt, false, res));
            QVERIFY2(res.error.isEmpty(), qPrintable(res.error));
            QCOMPARE(srv.requests().size(), 1);
            QCOMPARE(res.drafts.size(), 2);
        }

        // 9e. 答题纸一次也不问
        {
            LocalServer srv([&](const CapturedRequest &, int) -> FakeResponse {
                return {200, "application/json", openAiChatJson(fullPageJson, 100, 40)};
            });
            Reading::Result res;
            QVERIFY(runReading(makeSettings(srv.baseUrl()), sheet, opt, true, res));
            QVERIFY2(res.error.isEmpty(), qPrintable(res.error));
            QVERIFY(res.isEmpty);
            QVERIFY(res.drafts.isEmpty());
            QCOMPARE(srv.requests().size(), 0);
        }

        // 9f. 对象提前删掉不再回调（后台 prepare 阶段删 + 请求途中删）
        {
            // 刚创建就删
            bool calledEarly = false;
            {
                LocalServer srv([&](const CapturedRequest &, int) -> FakeResponse {
                    return {200, "application/json", openAiChatJson(fullPageJson)};
                });
                auto r = std::make_unique<Reading>(makeSettings(srv.baseUrl()), paper, opt, true,
                                                   [](const QByteArray &) { return QStringLiteral("k.png"); },
                                                   [&](const Reading::Result &) { calledEarly = true; });
                r.reset();
                QThreadPool::globalInstance()->waitForDone();
                QTest::qWait(80);
                QVERIFY(!calledEarly);
                QCOMPARE(srv.requests().size(), 0);
            }

            // 请求发出后、响应回来前删掉
            bool calledMid = false;
            LocalServer srv([&](const CapturedRequest &, int) -> FakeResponse {
                return {200, "application/json", openAiChatJson(fullPageJson), 250};
            });
            auto r = std::make_unique<Reading>(makeSettings(srv.baseUrl()), paper, opt, true,
                                               [](const QByteArray &) { return QStringLiteral("k.png"); },
                                               [&](const Reading::Result &) { calledMid = true; });
            QElapsedTimer waitReq;
            waitReq.start();
            while (srv.requests().isEmpty() && waitReq.elapsed() < 3000) QTest::qWait(15);
            QCOMPARE(srv.requests().size(), 1);
            r.reset();
            QTest::qWait(350);
            QVERIFY(!calledMid);
        }
    }
};

QTEST_MAIN(ReaderTests)
#include "ReaderTests.moc"
