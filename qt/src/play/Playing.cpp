#include "Playing.h"
#include "Drawing.h"
#include "Media.h"
#include "MediaBar.h"
#include <QBuffer>
#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPainter>
#include <cmath>

static QRectF rect(const QJsonValue &v) { return {v[0].toDouble(), v[1].toDouble(), v[2].toDouble(), v[3].toDouble()}; }

PlayPage DocumentSource::page(int index) const {
    const auto o = QJsonDocument::fromJson(core->query("play " + QByteArray::number(index))).object();
    PlayPage page;
    page.size = {o["size"][0].toDouble(), o["size"][1].toDouble()};
    page.bottom = o["bottom"].toDouble();
    const auto turn = o["turn"].toObject();
    page.turn = {turn["effect"].toString(), turn["length"].toDouble(0.75), turn["wait"].toDouble(-1)};
    for (const QJsonValue v : o["steps"].toArray()) {
        PlayCue cue;
        cue.box = rect(v["box"]);
        for (const QJsonValue hit : v["hits"].toArray()) cue.hits.append(rect(hit));
        cue.effect = v["effect"].toString();
        cue.option = v["option"].toInt();
        cue.trigger = PlayCue::Trigger(qMax(0, QStringList{"with", "after", "click", "hit"}.indexOf(v["trigger"].toString())));
        cue.delay = v["delay"].toDouble();
        cue.length = v["length"].toDouble();
        cue.easesIn = v["easesIn"].toBool();
        cue.easesOut = v["easesOut"].toBool();
        cue.parent = v["parent"].toInt(-1);
        page.cues.append(cue);
    }
    for (const QJsonValue v : o["media"].toArray()) {
        PlayMedia media{rect(v["box"]), v["file"].toString(), v["isVideo"].toBool(), v["startsItself"].toBool(), v["loops"].toBool(), v["step"].toInt(-1)};
        // 另一个系统写的路径，分隔符可能不一样
        const QString name = QString(media.file).replace('\\', '/').section('/', -1);
        if (!QFileInfo::exists(media.file) && !folder.isEmpty() && QFileInfo::exists(QDir(folder).filePath(name))) media.file = QDir(folder).filePath(name);
        page.media.append(media);
    }
    return page;
}

QImage DocumentSource::render(int page, int cue, double scale) const {
    EduState s = core->state();
    QImage image(qMax(1, int(std::lround(s.pageWidth * scale))), qMax(1, int(std::lround(s.pageHeight * scale))), cue < 0 ? QImage::Format_RGB32 : QImage::Format_ARGB32_Premultiplied);
    image.fill(cue < 0 ? Qt::white : Qt::transparent);
    QPainter p(&image);
    p.setRenderHints(QPainter::Antialiasing | QPainter::TextAntialiasing | QPainter::SmoothPixmapTransform);
    p.scale(scale, scale);
    ::play(core->step(page, cue), p);
    return image;
}

QWidget *mediaWidget(const PlayMedia &media, QWidget *parent) {
    auto view = new MediaView(parent);
    new MediaBar(view, media.loops);
    // 读不出时在原位写明原因，不弹窗口
    QObject::connect(view, &MediaView::failed, view, [view, name = QFileInfo(QString(media.file).replace('\\', '/')).fileName()](const QString &reason) { view->setProperty("problem", name + "\n" + reason); view->update(); });
    view->open(media.file);
    if (media.startsItself) view->play();
    return view;
}

QString mediaValue(const QString &file, bool isVideo, QString *error) {
    const auto info = MediaView::inspect(file);
    if (!info.error.isEmpty()) { *error = info.error; return {}; }
    if (isVideo && !info.hasVideo) { *error = "这个文件里没有画面，用“音频”插入"; return {}; }
    QJsonObject o{{"file", file}, {"isVideo", isVideo}};
    if (isVideo) {
        o["width"] = info.size.width();
        o["height"] = info.size.height();
        // 封面只在纸上看，最长的一边 1280 点就够
        auto cover = info.cover;
        if (qMax(cover.width(), cover.height()) > 1280) cover = cover.scaled(1280, 1280, Qt::KeepAspectRatio, Qt::SmoothTransformation);
        QByteArray png;
        QBuffer buffer(&png);
        buffer.open(QBuffer::WriteOnly);
        if (!cover.isNull() && cover.save(&buffer, "PNG")) o["cover"] = QString::fromLatin1(png.toBase64());
    }
    return QString::fromUtf8(QJsonDocument(o).toJson(QJsonDocument::Compact));
}
