#include "Media.h"
#include "MediaBar.h"
#include <QCoreApplication>
#include <QElapsedTimer>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QRegularExpression>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QtTest>
#ifdef Q_OS_WIN
#include <windows.h>
#endif
#include <cmath>

namespace {

QString findFfmpeg() {
    const QString brew = QStringLiteral("/opt/homebrew/bin/ffmpeg");
    if (QFileInfo::exists(brew)) return brew;
    return QStandardPaths::findExecutable(QStringLiteral("ffmpeg"));
}

bool runFfmpeg(const QString &ffmpeg, const QStringList &args) {
    QProcess p;
    p.start(ffmpeg, args);
    if (!p.waitForFinished(15000)) return false;
    return p.exitStatus() == QProcess::NormalExit && p.exitCode() == 0;
}

/// Wine 的媒体组件不报视频的旋转角度，转正的两项只能在真的系统上测
bool isWine() {
#ifdef Q_OS_WIN
    return GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version");
#else
    return false;
#endif
}

bool hasChinese(const QString &s) {
    return s.contains(QRegularExpression(QStringLiteral("[\\x{4e00}-\\x{9fff}]")));
}

bool colorNear(const QColor &actual, const QColor &expected, int tol = 30) {
    return std::abs(actual.red() - expected.red()) <= tol &&
           std::abs(actual.green() - expected.green()) <= tol &&
           std::abs(actual.blue() - expected.blue()) <= tol;
}

} // namespace

class MediaTests : public QObject {
    Q_OBJECT
private slots:
    void initTestCase();
    void testInspectVideoAndColor();
    void testInspectRotated();
    void testInspectAudioAndBad();
    void testOpenPlayPauseSeekStop();
    void testFinishedAndLoop();
    void testBadFileFailed();
    void testRotatedViewSizeAndGrab();
    void testAudioOnlyPlayback();
    void testMediaBarBehavior();
    void testCreateDestroyStress();

private:
    QTemporaryDir tmpDir;
    QString videoPath;
    QString rotatedPath;
    QString m4aPath;
    QString wavPath;
    QString badPath;
    QString refPngPath;
};

void MediaTests::initTestCase() {
    QVERIFY(tmpDir.isValid());
    // MEDIA_FILES 指定放测试影音的文件夹：先在 Mac 上跑一遍生成，再给 Wine 里的 Windows 版用
    const auto given = qEnvironmentVariable("MEDIA_FILES");
    const QDir folder(given.isEmpty() ? tmpDir.path() : given);
    videoPath = folder.filePath(QStringLiteral("video.mp4"));
    rotatedPath = folder.filePath(QStringLiteral("rotated.mp4"));
    m4aPath = folder.filePath(QStringLiteral("audio.m4a"));
    wavPath = folder.filePath(QStringLiteral("audio.wav"));
    badPath = folder.filePath(QStringLiteral("bad.mp4"));
    refPngPath = folder.filePath(QStringLiteral("ref.png"));
    if (QFileInfo::exists(badPath)) return;
    const QString ffmpeg = findFfmpeg();
    if (ffmpeg.isEmpty() || !runFfmpeg(ffmpeg, {"-version"})) QSKIP("没有 ffmpeg，跳过音视频测试");

    // 3 秒 320x240 testsrc + 正弦波 AAC
    QVERIFY(runFfmpeg(ffmpeg, {
        "-y", "-v", "error",
        "-f", "lavfi", "-i", "testsrc=duration=3:size=320x240:rate=30",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-preset", "ultrafast", "-g", "15",
        "-c:a", "aac", "-b:a", "96k",
        "-shortest", videoPath
    }));

    // 导出同一 testsrc 第 0.5 秒的参考图用于校验封面像素颜色
    QVERIFY(runFfmpeg(ffmpeg, {
        "-y", "-v", "error",
        "-f", "lavfi", "-i", "testsrc=duration=1:size=320x240:rate=30",
        "-ss", "0.5", "-frames:v", "1", refPngPath
    }));

    // 带 90 度旋转信息的 mp4（复用 videoPath，编码 320x240 + 90 度旋转矩阵，转正后 240x320）
    QVERIFY(runFfmpeg(ffmpeg, {
        "-y", "-v", "error",
        "-display_rotation:v:0", "90",
        "-i", videoPath,
        "-c", "copy", "-an",
        rotatedPath
    }));

    // 纯音频 m4a
    QVERIFY(runFfmpeg(ffmpeg, {
        "-y", "-v", "error",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
        "-c:a", "aac", "-b:a", "96k",
        m4aPath
    }));

    // 纯音频 wav
    QVERIFY(runFfmpeg(ffmpeg, {
        "-y", "-v", "error",
        "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
        "-c:a", "pcm_s16le",
        wavPath
    }));

    // 损坏文件
    QFile bad(badPath);
    QVERIFY(bad.open(QIODevice::WriteOnly));
    bad.write("not a valid mp4 file content 1234567890");
    bad.close();
}

void MediaTests::testInspectVideoAndColor() {
    const auto info = MediaView::inspect(videoPath, 0.5);
    QVERIFY2(info.error.isEmpty(), qPrintable(info.error));
    QVERIFY(info.hasVideo);
    QVERIFY(info.hasAudio);
    QCOMPARE(info.size, QSize(320, 240));
    QVERIFY2(std::abs(info.duration - 3.0) < 0.25, qPrintable(QStringLiteral("实际时长=%1").arg(info.duration)));
    QVERIFY(!info.cover.isNull());
    QCOMPARE(info.cover.size(), QSize(320, 240));

    // 用 testsrc 的红/白/蓝/绿标准区域（同时与参考图比对）验证颜色与方向
    const QImage ref(refPngPath);
    QVERIFY(!ref.isNull());
    const QList<QPoint> probes = {
        QPoint(20, 20),   // 顶部色条区域
        QPoint(100, 20),
        QPoint(200, 20),
        QPoint(290, 20),
        QPoint(40, 200),  // 底部区域，顺便验证没有上下颠倒
        QPoint(280, 200),
    };
    for (const QPoint &pt : probes) {
        const QColor actual = info.cover.pixelColor(pt);
        const QColor expected = ref.pixelColor(pt);
        QVERIFY2(colorNear(actual, expected, 35),
                 qPrintable(QStringLiteral("坐标(%1,%2) 实测RGB(%3,%4,%5) 期望RGB(%6,%7,%8)")
                                .arg(pt.x()).arg(pt.y())
                                .arg(actual.red()).arg(actual.green()).arg(actual.blue())
                                .arg(expected.red()).arg(expected.green()).arg(expected.blue())));
    }
}

void MediaTests::testInspectRotated() {
    if (isWine()) QSKIP("Wine 不报旋转角度");
    const auto info = MediaView::inspect(rotatedPath, 0.2);
    QVERIFY2(info.error.isEmpty(), qPrintable(info.error));
    QVERIFY(info.hasVideo);
    QCOMPARE(info.size, QSize(240, 320));
    QVERIFY(!info.cover.isNull());
    QCOMPARE(info.cover.size(), QSize(240, 320));
}

void MediaTests::testInspectAudioAndBad() {
    const auto m4a = MediaView::inspect(m4aPath);
    QVERIFY2(m4a.error.isEmpty(), qPrintable(m4a.error));
    QVERIFY(!m4a.hasVideo);
    QVERIFY(m4a.hasAudio);
    QVERIFY(m4a.size.isEmpty());
    QVERIFY(std::abs(m4a.duration - 2.0) < 0.25);

    const auto wav = MediaView::inspect(wavPath);
    QVERIFY2(wav.error.isEmpty(), qPrintable(wav.error));
    QVERIFY(!wav.hasVideo);
    QVERIFY(wav.hasAudio);
    QVERIFY(wav.size.isEmpty());
    QVERIFY(std::abs(wav.duration - 2.0) < 0.25);

    const auto bad = MediaView::inspect(badPath);
    QVERIFY(!bad.error.isEmpty());
    QVERIFY2(hasChinese(bad.error), qPrintable(bad.error));

    const auto missing = MediaView::inspect(tmpDir.filePath(QStringLiteral("missing.mp4")));
    QVERIFY(!missing.error.isEmpty());
    QVERIFY2(hasChinese(missing.error), qPrintable(missing.error));

    QVERIFY(!MediaView::videoTypes().isEmpty());
    QVERIFY(!MediaView::audioTypes().isEmpty());
}

void MediaTests::testOpenPlayPauseSeekStop() {
    MediaView view;
    view.setVolume(0.0);
    view.resize(320, 240);
    view.show();

    QSignalSpy openedSpy(&view, &MediaView::opened);
    QSignalSpy failedSpy(&view, &MediaView::failed);
    view.open(videoPath);
    QVERIFY(openedSpy.wait(5000));
    QCOMPARE(failedSpy.count(), 0);
    QCOMPARE(view.videoSize(), QSize(320, 240));
    QVERIFY(std::abs(view.duration() - 3.0) < 0.25);

    // 播放后位置前进，且 changed 频率 >= 5 次/秒
    QSignalSpy changedSpy(&view, &MediaView::changed);
    view.play();
    QVERIFY(view.isPlaying());
    QTest::qWait(700);
    const double posAfterPlay = view.position();
    QVERIFY2(posAfterPlay > 0.35, qPrintable(QStringLiteral("播放后位置=%1").arg(posAfterPlay)));
    QVERIFY2(changedSpy.count() >= 4, qPrintable(QStringLiteral("changed 次数=%1").arg(changedSpy.count())));

    // 暂停后不动
    view.pause();
    QVERIFY(!view.isPlaying());
    QTest::qWait(80);
    const double posPaused1 = view.position();
    QTest::qWait(350);
    const double posPaused2 = view.position();
    QVERIFY2(std::abs(posPaused2 - posPaused1) < 0.05,
             qPrintable(QStringLiteral("暂停漂移 %1 -> %2").arg(posPaused1).arg(posPaused2)));

    // seek 精度误差 0.1 秒内
    view.seek(1.5);
    QTest::qWait(250);
    const double posSeek = view.position();
    QVERIFY2(std::abs(posSeek - 1.5) <= 0.1,
             qPrintable(QStringLiteral("seek(1.5) 实际位置=%1").arg(posSeek)));

    // stop 回到开头停住
    view.play();
    QTest::qWait(150);
    view.stop();
    QVERIFY(!view.isPlaying());
    QTest::qWait(200);
    QVERIFY2(view.position() <= 0.1, qPrintable(QStringLiteral("stop 后位置=%1").arg(view.position())));
}

void MediaTests::testFinishedAndLoop() {
    MediaView view;
    view.setVolume(0.0);
    view.resize(320, 240);

    QSignalSpy openedSpy(&view, &MediaView::opened);
    view.open(videoPath);
    QVERIFY(openedSpy.wait(5000));

    // 放完发 finished
    QSignalSpy finishedSpy(&view, &MediaView::finished);
    view.seek(2.55);
    QTest::qWait(120);
    view.play();
    QVERIFY(finishedSpy.wait(2500));
    QVERIFY(!view.isPlaying());

    // 循环播放：跨过结尾后继续播放且位置回到开头附近
    view.setLoops(true);
    finishedSpy.clear();
    view.seek(2.55);
    QTest::qWait(120);
    view.play();
    QTest::qWait(1000);
    QVERIFY(view.isPlaying());
    QCOMPARE(finishedSpy.count(), 0);
    QVERIFY2(view.position() < 1.8, qPrintable(QStringLiteral("循环后位置=%1").arg(view.position())));
    view.pause();
}

void MediaTests::testBadFileFailed() {
    MediaView view;
    view.setVolume(0.0);
    QSignalSpy failedSpy(&view, &MediaView::failed);
    QSignalSpy openedSpy(&view, &MediaView::opened);
    view.open(badPath);
    QVERIFY(failedSpy.wait(5000));
    QCOMPARE(openedSpy.count(), 0);
    const QString reason = failedSpy.first().first().toString();
    QVERIFY(!reason.isEmpty());
    QVERIFY2(hasChinese(reason), qPrintable(reason));
}

void MediaTests::testRotatedViewSizeAndGrab() {
    if (isWine()) QSKIP("Wine 不报旋转角度");
    MediaView view;
    view.setVolume(0.0);
    view.resize(320, 320);
    view.show();

    QSignalSpy openedSpy(&view, &MediaView::opened);
    view.open(rotatedPath);
    QVERIFY(openedSpy.wait(5000));
    QCOMPARE(view.videoSize(), QSize(240, 320));

    // 播放一小段确保视频输出已有画面
    view.play();
    QTest::qWait(250);
    view.pause();
    QTest::qWait(60);

    const QImage shot = view.grab().toImage().convertToFormat(QImage::Format_RGB32);
    QCOMPARE(shot.size(), QSize(320, 320));

    int nonBlack = 0;
    for (int y = 0; y < shot.height(); y += 4) {
        for (int x = 0; x < shot.width(); x += 4) {
            const QRgb px = shot.pixel(x, y);
            if (qRed(px) > 15 || qGreen(px) > 15 || qBlue(px) > 15) ++nonBlack;
        }
    }
    QVERIFY2(nonBlack > 200, qPrintable(QStringLiteral("grab 非黑采样点过少=%1").arg(nonBlack)));

    // 画面按比例居中（240x320 放入 320x320，左右各留 40px 黑边）
    QCOMPARE(shot.pixelColor(5, 160), QColor(0, 0, 0));
    QCOMPARE(shot.pixelColor(314, 160), QColor(0, 0, 0));
}

void MediaTests::testAudioOnlyPlayback() {
    for (const QString &path : {m4aPath, wavPath}) {
        MediaView view;
        view.setVolume(0.0);
        QSignalSpy openedSpy(&view, &MediaView::opened);
        view.open(path);
        QVERIFY2(openedSpy.wait(5000), qPrintable(path));
        QVERIFY(view.videoSize().isEmpty());
        QVERIFY(std::abs(view.duration() - 2.0) < 0.25);
        view.play();
        QTest::qWait(350);
        QVERIFY2(view.position() > 0.1, qPrintable(QStringLiteral("%1 位置=%2").arg(path).arg(view.position())));
        view.pause();
    }
}

void MediaTests::testMediaBarBehavior() {
    MediaView view;
    view.setVolume(0.0);
    view.resize(400, 260);
    MediaBar bar(&view);
    view.show();

    // 纯音频时控制条保持显示
    QSignalSpy openedSpy(&view, &MediaView::opened);
    view.open(m4aPath);
    QVERIFY(openedSpy.wait(5000));
    QEvent leaveEv(QEvent::Leave);
    QCoreApplication::sendEvent(&view, &leaveEv);
    QVERIFY(bar.isVisible());

    // 画面单击切换播放/暂停
    openedSpy.clear();
    view.open(videoPath);
    QVERIFY(openedSpy.wait(5000));
    QVERIFY(!view.isPlaying());
    QTest::mousePress(&view, Qt::LeftButton, Qt::NoModifier, QPoint(100, 80));
    QVERIFY(view.isPlaying());
    QTest::mousePress(&view, Qt::LeftButton, Qt::NoModifier, QPoint(100, 80));
    QVERIFY(!view.isPlaying());

    // 叠放控制条抓图正常
    const QImage shot = view.grab().toImage();
    QVERIFY(!shot.isNull());

    // 鼠标离开画面 2 秒后淡出隐藏，再进入时恢复显示
    QVERIFY(bar.isVisible());
    QCoreApplication::sendEvent(&view, &leaveEv);
    QTest::qWait(1500);
    QVERIFY(bar.isVisible());
    QTest::qWait(1000);
    QVERIFY(!bar.isVisible());
    QEnterEvent enterEv(QPointF(50, 50), QPointF(50, 50), QPointF(50, 50));
    QCoreApplication::sendEvent(&view, &enterEv);
    QVERIFY(bar.isVisible());
}

void MediaTests::testCreateDestroyStress() {
    for (int i = 0; i < 20; ++i) {
        auto *view = new MediaView();
        view->setVolume(0.0);
        view->resize(200, 150);
        auto *bar = new MediaBar(view);
        Q_UNUSED(bar);
        view->open(i % 2 == 0 ? videoPath : m4aPath);
        if (i % 3 == 0) {
            QSignalSpy spy(view, &MediaView::opened);
            spy.wait(1500);
            view->play();
            QTest::qWait(30);
        } else {
            QTest::qWait(15);
        }
        delete view;
    }
    QVERIFY(true);
}

QTEST_MAIN(MediaTests)
#include "MediaTests.moc"
