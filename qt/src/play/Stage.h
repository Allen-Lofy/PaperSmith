#pragma once
#include <QImage>
#include <QList>
#include <QRectF>
#include <QString>

/// 播放要用的内容。核心排好，播放窗口只管显示和计时。点中才出现的排在最后，免得后面自动出现的跟错了。坐标是页面上的磅，原点左上角，y 向下

/// 一次入场：一段、一行、一个填空的答案……出现之前看不到
struct PlayCue {
    enum Trigger { With, After, Click, Hit }; // 和前一个同时；前一个放完；任意点击；点中 hits 里的一块
    QRectF box;            // 它占的范围，效果按这个范围算方向和裁剪
    QList<QRectF> hits;    // Hit 时可以点的地方，空的时候用 box
    QString effect;        // play.json 里的 id
    int option = 0;        // 第几个方向
    Trigger trigger = Click;
    double delay = 0, length = 0.5; // 秒
    bool easesIn = false, easesOut = false;
    int parent = -1;       // 在哪一次入场里面，那一次还没出来时它也不能出来；-1 为不在
};

/// 换到这一页时的效果
struct PlayTurn {
    QString effect;        // play.json 里 turns 的 id，空的是直接换
    double length = 0.75;  // 秒
    double wait = -1;      // 本页的动画都放完后，等几秒自动翻到下一页；负数只等点击
};

/// 页面上的一段影音，box 是画面的位置，声音没有画面时 box 是图标的位置
struct PlayMedia {
    QRectF box;
    QString file;
    bool isVideo = true, startsItself = false, loops = false;
    int cue = -1;          // 属于第几次入场，出来以后才能放；-1 为一开始就在
};

struct PlayPage {
    QSizeF size;
    double bottom = 0;     // 内容到哪里为止，放大到屏宽时往下滚到这里；0 为整页
    PlayTurn turn;
    QList<PlayCue> cues;   // 按出现的次序
    QList<PlayMedia> media;
};

class PlaySource {
public:
    virtual ~PlaySource() = default;
    virtual int pages() const = 0;
    virtual PlayPage page(int index) const = 0;
    /// 把一层画成透明底的图：cue 是第几次入场，-1 是一开始就看得到的（带白底或页面背景）。scale 是一磅几个像素。图和整页一样大
    virtual QImage render(int page, int cue, double scale) const = 0;
};
