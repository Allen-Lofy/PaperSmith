#include "Layout.h"

#include <QElapsedTimer>
#include <QPainter>
#include <QtTest>
#include <algorithm>
#include <cmath>
#include <cstring>

namespace Layout {
QVector<std::optional<QRectF>> refineRegions(const Page &, const QVector<std::optional<QRectF>> &,
                                             const QVector<QVector<QRectF>> &, std::pair<double, double>);
}

using namespace Layout;

namespace {
QRectF box(double x0, double y0, double x1, double y1)
{
    return {QPointF(x0, y0), QPointF(x1, y1)};
}

QRectF line(double x0, double y, double x1)
{
    return box(x0, y, x1, y + 14);
}

Page layout(QVector<QRectF> lines)
{
    Page p;
    p.width = 1000;
    p.height = 800;
    p.left = 50;
    p.right = 950;
    p.lines = std::move(lines);
    return p;
}

QImage sample(bool noise)
{
    QImage img(800, 600, QImage::Format_Grayscale8);
    img.fill(noise ? 225 : 255);
    const auto ink = [&](int x, int y) { img.scanLine(y)[x] = 30; };
    for (int line = 0; line < 6; ++line)
        for (int k = 0; k < 20; ++k)
            for (int dy = 0; dy < 14; ++dy)
                for (int dx = 0; dx < 12; ++dx)
                    if ((dx + dy) % 3 != 0)
                        ink(40 + k * 22 + dx, 40 + line * 30 + dy);
    for (int x = 560; x < 760; ++x)
        ink(x, 240);
    for (int y = 60; y < 260; ++y)
        ink(580, y);
    for (int k = 0; k < 150; ++k)
        ink(590 + k, 230 - k);
    for (int dy = 0; dy < 12; ++dy)
        for (int dx = 0; dx < 8; ++dx)
            ink(765 + dx, 236 + dy);
    if (noise)
        for (int k = 0; k < 400; ++k)
            img.scanLine((k * 53) % 600)[(k * 37) % 800] = 120;
    return img;
}
}

class LayoutTests : public QObject {
    Q_OBJECT

private slots:
    void findsFigureAndLabel()
    {
        for (bool noise : {false, true}) {
            const auto p = analyze(sample(noise));
            QCOMPARE(p.figures.size(), 1);
            QCOMPARE(p.lines.size(), 6);
            QCOMPARE(rows(p).size(), 6);
            const auto f = p.figures[0];
            QVERIFY2(f.left() <= 562 && f.right() >= 772 && f.top() <= 62 && f.bottom() >= 246,
                     "配图框应包含坐标轴、斜线和字母");
            QVERIFY2(f.left() > 480, "左边的字应留在配图外");
        }
    }

    void matchesRoughModelBoxes()
    {
        const auto p = analyze(sample(false));
        auto got = match(p, {{box(600, 20, 700, 120), true}}, {});
        QVERIFY(got[0][0].bottom() >= 246);
        got = match(p, {{box(10, 500, 60, 560), true}}, {});
        QVERIFY(got[0][0].left() < 20 && got[0][0].bottom() > 550);
    }

    void calibratesShrunkModelCoordinates()
    {
        const auto p = analyze(sample(false));
        const auto m = box(560 * 0.8, 60 * 0.8, 772 * 0.8, 246 * 0.8);
        const auto [sx, sy] = calibrate(p, {m});
        const auto fixed = box(m.left() * sx, m.top() * sy, m.right() * sx, m.bottom() * sy);
        const auto f = p.figures.front();
        const auto common = fixed.intersected(f);
        const double intersection = common.width() * common.height();
        QVERIFY(intersection / (fixed.width() * fixed.height() + f.width() * f.height() - intersection) > 0.8);
        QCOMPARE(calibrate(p, {f}), (std::pair{1.0, 1.0}));
    }

    void refinesShiftedRegionsToTextLines()
    {
        auto p = layout({line(50, 100, 500), line(50, 130, 500), line(50, 160, 500),
                         line(50, 300, 500), line(50, 330, 500), line(50, 360, 500)});
        p.width = 600;
        p.right = 500;
        constexpr double k = 0.95;
        const auto got = refineRegions(p, {box(40*k, 95*k, 520*k, 190*k), box(40*k, 290*k, 520*k, 390*k)},
                                       {{}, {}}, {1, 1});
        const auto a = got[0].value(), b = got[1].value();
        QVERIFY(a.top() < 100 && a.bottom() > 174 && a.bottom() < 200);
        QVERIFY(b.top() > 280 && b.top() < 300 && b.bottom() > 374);
        QVERIFY(a.right() >= 500 && a.right() < 520);
    }

    void snapsRegionsShiftedByALine()
    {
        auto p = layout({line(50, 60, 500), line(50, 100, 500), line(50, 125, 500),
                         line(50, 170, 500), line(50, 195, 500)});
        p.width = 600;
        p.right = 500;
        const auto got = refineRegions(p, {box(45, 58, 505, 128), box(45, 130, 505, 186)}, {{}, {}}, {1, 1});
        const auto a = got[0].value(), b = got[1].value();
        QVERIFY(a.top() > 75 && a.top() < 100 && a.bottom() > 139 && a.bottom() < 170);
        QVERIFY(b.top() > 150 && b.top() < 170 && b.bottom() > 209);
    }

    void oneModelBoxAroundSeveralFigures()
    {
        Page p;
        p.width = 800;
        p.height = 600;
        p.right = 800;
        p.figures = {box(300, 100, 400, 200), box(100, 100, 200, 200), box(100, 300, 200, 400)};
        p.captioned = {true, true, true};
        const auto all = box(90, 90, 410, 410);
        auto got = match(p, {{all, true}}, {});
        QCOMPARE(got[0].size(), 3);
        QCOMPARE(got[0][0].left(), 100.0);
        QCOMPARE(got[0][1].left(), 300.0);
        QCOMPARE(got[0][2].top(), 300.0);

        auto close = p;
        const auto one = box(100, 100, 200, 200), two = box(220, 100, 320, 200);
        close.figures = {one, two, box(100, 500, 200, 580)};
        QCOMPARE(match(close, {{one, true}}, {})[0].size(), 2);
        got = match(close, {{one, false}, {two, false}}, {});
        QCOMPARE(got[0].size(), 1);
        QCOMPARE(got[1].size(), 1);

        p.captioned = {false, false, false};
        got = match(p, {{all, true}}, {});
        QCOMPARE(got[0].size(), 1);
        QCOMPARE(got[0][0], box(100, 100, 400, 400));
    }

    void cleansGreyScansOnly()
    {
        QImage scan(20, 20, QImage::Format_RGB32);
        scan.fill(qRgb(215, 212, 205));
        for (int x = 2; x < 5; ++x)
            scan.setPixel(x, 3, qRgb(40, 40, 40));
        scan.setPixel(12, 12, qRgb(60, 60, 60));
        scan.setPixel(5, 5, qRgb(190, 190, 190));
        clean(scan);
        QCOMPARE(scan.pixel(0, 0), qRgb(255, 255, 255));
        QCOMPARE(scan.pixel(5, 5), qRgb(255, 255, 255));
        QVERIFY(qRed(scan.pixel(3, 3)) < 80);
        QCOMPARE(scan.pixel(12, 12), qRgb(255, 255, 255));
        QImage white(10, 10, QImage::Format_RGB32);
        white.fill(Qt::white);
        white.setPixel(1, 1, qRgb(230, 30, 30));
        clean(white);
        QCOMPARE(white.pixel(1, 1), qRgb(230, 30, 30));
    }

    void twoColumnsInReadingOrder()
    {
        const auto p = layout({line(50, 100, 450), line(550, 100, 950), line(50, 130, 300),
                               line(320, 131, 440), line(550, 130, 900)});
        QCOMPARE(columns(p).size(), 2);
        const auto rr = rows(p);
        QCOMPARE(rr.size(), 4);
        QCOMPARE(rr[0].column, 0);
        QCOMPARE(rr[1].column, 0);
        QCOMPARE(rr[2].column, 1);
        QCOMPARE(rr[1].rect.right(), 440.0);
        const auto regs = regions(p, rr, 2, 3, {});
        QCOMPARE(regs.size(), 2);
        QVERIFY(regs[0].right() < 500 && regs[1].left() > 500);
        QVERIFY(regions(p, rr, 3, 9, {}).isEmpty());
    }

    void pageHeaderAndFooterAreNotRows()
    {
        const auto p = layout({line(50, 20, 400), line(50, 100, 900), line(450, 770, 520),
                               box(50, 200, 900, 202)});
        QCOMPARE(rows(p).size(), 1);
    }

    void zonesReachDownToTheNextQuestion()
    {
        const auto p = layout({line(50, 100, 900), line(50, 130, 900), line(50, 400, 900)});
        const auto rr = rows(p);
        const auto z = zones(p, rr, 1, 2, 3);
        QCOMPARE(z.size(), 1);
        QVERIFY(z[0].bottom() > 380 && z[0].bottom() < 400);
        QVERIFY(zones(p, rr, 3, 3, 0)[0].bottom() > 700);
    }

    void splitsRowsByGapsAndLengths()
    {
        QVector<QRectF> lines;
        double y = 100;
        for (bool full : {true, false, false, true, true, false}) {
            lines.append(line(50, y, full ? 950 : 600));
            y += 20;
            if (lines.size() == 2 || lines.size() == 3)
                y += 16;
        }
        const auto p = layout(lines);
        const auto rr = rows(p);
        QCOMPARE(rr.size(), 6);
        const QVector<Range> hints{std::pair{1, 1}, std::pair{2, 2}, std::pair{3, 3}};
        const QVector<Range> want{std::pair{1, 2}, std::pair{3, 3}, std::pair{4, 6}};
        QCOMPARE(assign(p, rr, {1, 2, 3}, hints), want);
    }

    void splitsARealTwoColumnPage()
    {
        constexpr double raw[][4] = {
            {126, 148, 412, 187},
            {126, 242, 1065, 264},
            {126, 306, 1044, 330},
            {126, 364, 798, 388},
            {126, 420, 1065, 444},
            {124, 459, 464, 481},
            {124, 515, 1065, 539},
            {126, 554, 760, 577},
            {126, 611, 881, 648},
            {124, 668, 893, 692},
            {126, 726, 1063, 750},
            {126, 762, 806, 787},
            {124, 821, 1063, 845},
            {126, 859, 481, 883},
            {124, 917, 1063, 940},
            {126, 954, 507, 978},
            {126, 1012, 611, 1036},
            {126, 1053, 524, 1078},
            {126, 1097, 571, 1122},
            {126, 1139, 667, 1165},
            {126, 1184, 429, 1209},
            {126, 1242, 1063, 1264},
            {124, 1279, 190, 1303},
            {173, 1316, 961, 1340},
            {173, 1354, 833, 1378},
            {173, 1391, 639, 1415},
            {126, 1434, 883, 1458},
            {126, 1480, 1063, 1522},
            {1315, 153, 2165, 177},
            {1316, 182, 2094, 226},
            {1316, 259, 2253, 282},
            {1316, 294, 1733, 320},
            {1364, 333, 1636, 359},
            {1364, 372, 2109, 396},
            {1316, 1105, 2253, 1129},
            {1315, 1145, 1544, 1167},
            {1364, 1180, 1660, 1206},
            {1364, 1219, 2097, 1243},
        };
        Page p;
        p.width = 2381;
        p.height = 1684;
        p.left = 120;
        p.right = 2260;
        p.text = 22.1;
        for (const auto &[x0, y0, x1, y1] : raw)
            p.lines.append(box(x0, y0, x1, y1));
        const auto rr = rows(p);
        QCOMPARE(rr.size(), 38);
        const QVector<double> estimated{1, 1, 2, 2, 1, 1, 2, 2, 2, 5, 7, 3, 4, 4};
        const QVector<Range> want{
            std::pair{3, 3}, std::pair{4, 4}, std::pair{5, 6}, std::pair{7, 8}, std::pair{9, 9},
            std::pair{10, 10}, std::pair{11, 12}, std::pair{13, 14}, std::pair{15, 16}, std::pair{17, 21},
            std::pair{22, 27}, std::pair{28, 30}, std::pair{31, 34}, std::pair{35, 38}
        };
        QCOMPARE(assign(p, rr, estimated, want), want);
        QVector<Range> drifted;
        for (int k = 0; k < 14; ++k)
            drifted.append(std::pair{k + 3, k + 3});
        QCOMPARE(assign(p, rr, estimated, drifted), want);
        QCOMPARE(assign(p, rr, estimated, QVector<Range>(14)), want);
    }

    void estimatesRows()
    {
        QVERIFY(std::abs(widthOf(QStringLiteral("正三棱锥$60^\\circ$")) - (4.0 + 1.1 + 0.8)) < 1e-9);
        QCOMPARE(rowsNeeded(30, {2, 2, 2, 2}, {}, {}, 40), 2.0);
        QCOMPARE(rowsNeeded(30, {25, 25, 25, 25}, {}, {}, 40), 5.0);
    }

    void oneColumnPage()
    {
        QCOMPARE(columns(layout({line(50, 100, 950), line(50, 130, 900)})).size(), 1);
    }

    void drawsLabelsLeftOfRows()
    {
        const auto p = layout({line(100, 100, 450)});
        const auto rr = rows(p);
        QImage img(500, 300, QImage::Format_RGB32);
        img.fill(qRgb(240, 240, 240));
        number(img, rr, 14, 1);
        qsizetype red = 0;
        for (int y = 0; y < img.height(); ++y)
            for (int x = 0; x < img.width(); ++x)
                if (img.pixel(x, y) == qRgb(215, 30, 30)) {
                    ++red;
                    QVERIFY(x < 100);
                }
        QVERIFY(red > 10);
    }

    void drawsThreeDigitLabel()
    {
        const auto rr = rows(layout({line(100, 100, 450)}));
        QImage img(500, 300, QImage::Format_Grayscale8);
        img.fill(240);
        number(img, rr, 14, 1, 999);
        constexpr int x0 = 49, y0 = 100;
        const QRgb red = qRgb(215, 30, 30), white = qRgb(255, 255, 255);
        for (int digit = 0; digit < 3; ++digit) {
            const int x = x0 + 12 * digit;
            for (int dy = 0; dy < 5; ++dy)
                for (int dx = 0; dx < 3; ++dx)
                    QCOMPARE(img.pixel(x + 3 * dx, y0 + 3 * dy),
                             ((dy == 1 && dx == 1) || (dy == 3 && dx < 2)) ? white : red);
        }
    }

    void detectsRules()
    {
        QImage img(800, 600, QImage::Format_Grayscale8);
        img.fill(255);
        const auto fill = [&](int x, int y, int w, int h) {
            for (int dy = 0; dy < h; ++dy)
                std::memset(img.scanLine(y + dy) + x, 20, w);
        };
        for (int i = 0; i < 24; ++i)
            fill(40 + 20 * i, 70, 12, 20);
        fill(80, 125, 50, 5);
        fill(160, 125, 49, 5);
        fill(240, 125, 50, 6);
        fill(80, 165, 24, 3);
        fill(114, 171, 24, 3);
        fill(160, 165, 24, 3);
        fill(195, 165, 24, 3);
        fill(240, 165, 24, 3);
        fill(274, 172, 24, 3);
        for (int x = 80; x < 440; ++x) {
            const auto tilt = int(std::round((x - 80) * std::tan(2 * std::acos(-1.0) / 180)));
            if (!(x >= 210 && x < 218))
                fill(x, 220 + tilt, 1, 5);
            fill(x, 300 - tilt, 1, 5);
        }

        auto p = analyze(img);
        QCOMPARE(p.text, 20.0);
        auto r = p.rules;
        const auto order = [](const QRectF &a, const QRectF &b) {
            return std::pair(a.top(), a.left()) < std::pair(b.top(), b.left());
        };
        std::sort(r.begin(), r.end(), order);
        QCOMPARE(r, (QVector<QRectF>{QRectF(80, 125, 50, 5), QRectF(80, 165, 58, 9), QRectF(80, 220, 360, 18),
                                     QRectF(80, 287, 360, 18)}));

        p = analyze(img.scaled(1600, 1200, Qt::IgnoreAspectRatio, Qt::FastTransformation));
        QVERIFY(std::any_of(p.rules.begin(), p.rules.end(), [](const auto &rule) {
            return rule == QRectF(160, 330, 116, 18);
        }));
    }

    void extremeImages()
    {
        for (const auto &size : {QSize(1, 1), QSize(4300, 3300), QSize(4300, 1)}) {
            QImage image(size, QImage::Format_Grayscale8);
            for (int color : {0, 255}) {
                image.fill(color);
                const auto p = analyze(image);
                QCOMPARE(p.width, double(size.width()));
                QCOMPARE(p.height, double(size.height()));
                QVERIFY(p.lines.isEmpty() && p.figures.isEmpty() && p.rules.isEmpty());
            }
        }
        const auto empty = analyze(QImage());
        QCOMPARE(empty.width, 0);
        QCOMPARE(empty.height, 0);
        QVERIFY(rows(empty).isEmpty() && empty.figures.isEmpty() && empty.rules.isEmpty());

        QImage noise(1320, 1260, QImage::Format_Grayscale8);
        noise.fill(255);
        for (int i = 0; i < 100000; ++i) {
            const int x = 5 + 4 * (i % 320), y = 2 + 4 * (i / 320);
            std::memset(noise.scanLine(y) + x, 0, 2);
            std::memset(noise.scanLine(y + 1) + x, 0, 2);
        }
        QElapsedTimer timer;
        timer.start();
        const auto p = analyze(noise);
        qInfo().noquote() << "十万个墨迹块耗时（毫秒）" << timer.nsecsElapsed() / 1e6;
        QVERIFY(p.figures.isEmpty());
    }

    void largeScanSpeed()
    {
        QImage scan(4300, 3300, QImage::Format_RGB32);
        scan.fill(qRgb(223, 221, 217));
        {
            QPainter painter(&scan);
            const QColor ink(30, 28, 25);
            for (int row = 0; row < 49; ++row)
                for (int col = 0; col < 2; ++col)
                    for (int k = 0; k < 32; ++k)
                        painter.fillRect(150 + col * 2180 + k * 54, 275 + row * 56, 28, 30, ink);
            for (int i = 0; i < 9; ++i) {
                const int x = 1890 + i % 2 * 2200, y = 350 + i * 300;
                painter.fillRect(x, y, 150, 8, ink);
                painter.fillRect(x, y, 8, 150, ink);
            }
            for (int i = 0; i < 5000; ++i) {
                const int y = (59 * i) % 3300;
                if (std::abs(y - 3100) > 20)
                    painter.fillRect((41 * i) % 4300, y, 1, 1, QColor(110, 110, 110));
            }
            painter.fillRect(400, 3100, 600, 1, ink);
        }
        QVector<double> elapsed;
        for (int i = 0; i < 5; ++i) {
            QElapsedTimer timer;
            timer.start();
            const auto p = analyze(scan);
            elapsed.append(timer.nsecsElapsed() / 1e6);
            QCOMPARE(p.figures.size(), 9);
            QCOMPARE(rows(p).size(), 98);
            QVERIFY(p.rules.contains(QRectF(400, 3100, 600, 1)));
        }
        qInfo().noquote() << "4300×3300 整页五次耗时（毫秒）" << elapsed;
        QVERIFY2(*std::max_element(elapsed.begin(), elapsed.end()) < 300, "整页分析须在 300 毫秒内完成");
    }
};

QTEST_MAIN(LayoutTests)
#include "LayoutTests.moc"
