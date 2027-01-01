#pragma once
#include <QImage>
#include <QWidget>
#include <memory>

/// 放一段视频或声音。用系统自带的解码，不带额外的库：Mac 是 AVFoundation，Windows 是 Media Foundation
class MediaView : public QWidget {
    Q_OBJECT
public:
    explicit MediaView(QWidget *parent = nullptr);
    ~MediaView() override;
    /// 打开本地文件。能不能放要等 opened 或 failed
    void open(const QString &file);
    void play();
    void pause();
    void stop();                    // 回到开头并停住，显示第一帧
    void seek(double seconds);
    void setVolume(double volume);  // 0 到 1
    void setLoops(bool loops);
    bool isPlaying() const;
    double position() const;        // 秒
    double duration() const;        // 秒，不知道时是 0
    QSize videoSize() const;        // 像素，只有声音时是空的

    /// 不开窗口取一帧做封面，和文件的信息。读不了时 error 不空
    struct Info { QImage cover; QSize size; double duration = 0; bool hasVideo = false, hasAudio = false; QString error; };
    static Info inspect(const QString &file, double at = 0);
    /// 选文件时用的过滤，两个系统各自能放的后缀
    static QStringList videoTypes();
    static QStringList audioTypes();
signals:
    void opened();
    void failed(const QString &reason);   // 中文，给用户看
    void finished();
    void changed();                       // 播放、暂停、位置变了（放的时候每秒至少 5 次）
protected:
    void resizeEvent(QResizeEvent *) override;
    void paintEvent(QPaintEvent *) override;
private:
    struct Native;
    std::unique_ptr<Native> native;
};
