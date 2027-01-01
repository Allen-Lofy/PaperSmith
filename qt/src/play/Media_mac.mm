#include "Media.h"
#include <QFileInfo>
#include <QGuiApplication>
#include <QMetaObject>
#include <QPainter>
#include <QPointer>
#include <QTimer>
#include <QTransform>
#include <algorithm>
#include <cmath>
#include <functional>

#import <AVFoundation/AVFoundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

/// 系统的回调可能在别的线程上来，一律先转到主线程，再看控件还在不在

/// 监听 AVPlayerItem 状态变化的桥接对象，避免悬空 KVO
@interface MediaItemObserver : NSObject
- (void)attachToItem:(AVPlayerItem *)item callback:(std::function<void(AVPlayerItemStatus)>)cb;
- (void)detach;
@end

@implementation MediaItemObserver {
    AVPlayerItem *_item;
    std::function<void(AVPlayerItemStatus)> _cb;
}

- (void)attachToItem:(AVPlayerItem *)item callback:(std::function<void(AVPlayerItemStatus)>)cb {
    [self detach];
    if (!item) return;
    @synchronized(self) {
        _item = item;
        _cb = std::move(cb);
    }
    [item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew | NSKeyValueObservingOptionInitial context:nullptr];
}

- (void)detach {
    AVPlayerItem *old = nil;
    @synchronized(self) {
        old = _item;
        _item = nil;
        _cb = {};
    }
    if (old) [old removeObserver:self forKeyPath:@"status"];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary<NSKeyValueChangeKey, id> *)change context:(void *)context {
    (void)change;
    (void)context;
    if (![keyPath isEqualToString:@"status"]) return;
    std::function<void(AVPlayerItemStatus)> cb;
    AVPlayerItemStatus status = AVPlayerItemStatusUnknown;
    @synchronized(self) {
        if (object != _item) return;
        cb = _cb;
        status = _item.status;
    }
    if (cb) cb(status);
}

- (void)dealloc {
    [self detach];
}
@end

namespace {

QTransform toQTransform(CGAffineTransform t) {
    return QTransform(t.a, t.b, t.c, t.d, 0.0, 0.0);
}

bool isIdentity2x2(CGAffineTransform t) {
    constexpr double eps = 1e-4;
    return std::abs(t.a - 1.0) < eps && std::abs(t.b) < eps && std::abs(t.c) < eps && std::abs(t.d - 1.0) < eps;
}

QSize transformedSize(CGSize natural, CGAffineTransform t) {
    CGRect box = CGRectApplyAffineTransform(CGRectMake(0, 0, natural.width, natural.height), t);
    return QSize(int(std::lround(std::abs(box.size.width))), int(std::lround(std::abs(box.size.height))));
}

QImage pixelBufferToImage(CVPixelBufferRef pb, const QTransform &xf) {
    if (!pb) return {};
    if (CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return {};
    const int w = int(CVPixelBufferGetWidth(pb));
    const int h = int(CVPixelBufferGetHeight(pb));
    const int bpr = int(CVPixelBufferGetBytesPerRow(pb));
    const auto *base = static_cast<const uchar *>(CVPixelBufferGetBaseAddress(pb));
    QImage img;
    if (base && w > 0 && h > 0) img = QImage(base, w, h, bpr, QImage::Format_RGB32).copy();
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    if (!img.isNull() && !xf.isIdentity()) img = img.transformed(xf, Qt::FastTransformation);
    return img;
}

QImage cgImageToImage(CGImageRef cg) {
    if (!cg) return {};
    const size_t w = CGImageGetWidth(cg);
    const size_t h = CGImageGetHeight(cg);
    if (w == 0 || h == 0) return {};
    QImage img(int(w), int(h), QImage::Format_RGB32);
    CGColorSpaceRef srcCs = CGImageGetColorSpace(cg);
    const bool useSrc = srcCs && CGColorSpaceGetModel(srcCs) == kCGColorSpaceModelRGB;
    CGColorSpaceRef ownedCs = useSrc ? nullptr : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!useSrc && !ownedCs) ownedCs = CGColorSpaceCreateDeviceRGB();
    const CGBitmapInfo info = CGBitmapInfo(kCGBitmapByteOrder32Little) | CGBitmapInfo(kCGImageAlphaNoneSkipFirst);
    CGContextRef ctx = CGBitmapContextCreate(img.bits(), w, h, 8, size_t(img.bytesPerLine()), useSrc ? srcCs : ownedCs, info);
    if (ctx) {
        CGContextDrawImage(ctx, CGRectMake(0, 0, CGFloat(w), CGFloat(h)), cg);
        CGContextRelease(ctx);
    } else {
        img = {};
    }
    if (ownedCs) CGColorSpaceRelease(ownedCs);
    return img;
}

NSString *toNSString(const QString &s) {
    const QByteArray utf8 = s.toUtf8();
    return [[NSString alloc] initWithBytes:utf8.constData() length:NSUInteger(utf8.size()) encoding:NSUTF8StringEncoding];
}

NSArray<AVAssetTrack *> *tracksOfType(AVAsset *asset, AVMediaType type) {
    if (@available(macOS 12.0, *)) {
        __block NSArray<AVAssetTrack *> *result = nil;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [asset loadTracksWithMediaType:type completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *) {
            result = tracks;
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        return result ?: @[];
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return [asset tracksWithMediaType:type];
#pragma clang diagnostic pop
}

QImage generateFrameAt(AVAsset *asset, CMTime time) {
    AVAssetImageGenerator *gen = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    gen.appliesPreferredTrackTransform = YES;
    gen.requestedTimeToleranceBefore = kCMTimeZero;
    gen.requestedTimeToleranceAfter = kCMTimeZero;
    if (@available(macOS 13.0, *)) {
        __block QImage out;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [gen generateCGImageAsynchronouslyForTime:time completionHandler:^(CGImageRef cg, CMTime, NSError *) {
            (void)gen;
            if (cg) out = cgImageToImage(cg);
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        return out;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CGImageRef cg = [gen copyCGImageAtTime:time actualTime:nullptr error:nullptr];
#pragma clang diagnostic pop
    QImage out = cgImageToImage(cg);
    if (cg) CGImageRelease(cg);
    return out;
}

double cmTimeSeconds(CMTime t) {
    if (!CMTIME_IS_NUMERIC(t)) return 0.0;
    const double s = CMTimeGetSeconds(t);
    return std::isfinite(s) && s >= 0.0 ? s : 0.0;
}

} // namespace

struct MediaView::Native {
    MediaView *view = nullptr;
    AVPlayer *player = nil;
    AVPlayerItem *item = nil;
    AVPlayerItemVideoOutput *output = nil;
    MediaItemObserver *statusObserver = nil;
    id endObserver = nil;

    QTimer frameTimer;
    QTimer tickTimer;
    QTimer runLoopTimer;
    QImage frame;
    QSize size;
    QTransform frameTransform;

    double duration = 0.0;
    double volume = 1.0;
    double seekTarget = 0.0;
    uint64_t generation = 0;
    uint64_t seekSerial = 0;

    bool hasVideo = false;
    bool ready = false;
    bool playing = false;
    bool pendingPlay = false;
    bool loops = false;
    bool atEnd = false;
    bool seeking = false;
    bool needFrame = false;

    explicit Native(MediaView *v) : view(v) {
        statusObserver = [[MediaItemObserver alloc] init];
        frameTimer.setTimerType(Qt::PreciseTimer);
        frameTimer.setInterval(16);
        QObject::connect(&frameTimer, &QTimer::timeout, view, [this] { pullFrame(false); });

        tickTimer.setInterval(100);
        QObject::connect(&tickTimer, &QTimer::timeout, view, [this] {
            if (playing) emit view->changed();
        });

        // offscreen 插件不驱动 CFRunLoop，手动轻泵以接收 AVFoundation 主队列回调
        if (QGuiApplication::platformName() != QLatin1String("cocoa")) {
            runLoopTimer.setInterval(10);
            QObject::connect(&runLoopTimer, &QTimer::timeout, view, [] {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.0, true);
            });
            runLoopTimer.start();
        }
    }

    ~Native() {
        runLoopTimer.stop();
        resetPlayer();
        statusObserver = nil;
    }

    void resetPlayer() {
        ++generation;
        frameTimer.stop();
        tickTimer.stop();
        [statusObserver detach];
        if (endObserver) {
            [[NSNotificationCenter defaultCenter] removeObserver:endObserver];
            endObserver = nil;
        }
        if (player) {
            [player pause];
            [player replaceCurrentItemWithPlayerItem:nil];
        }
        if (item && output) [item removeOutput:output];
        output = nil;
        item = nil;
        player = nil;

        frame = {};
        size = {};
        frameTransform = {};
        duration = 0.0;
        seekTarget = 0.0;
        hasVideo = false;
        ready = false;
        playing = false;
        pendingPlay = false;
        atEnd = false;
        seeking = false;
        needFrame = false;
    }

    void applyVolume() {
        if (!player) return;
        player.volume = float(volume);
        player.muted = (volume <= 0.0) ? YES : NO;
    }

    void updateTimers() {
        if (hasVideo && (playing || needFrame)) {
            if (!frameTimer.isActive()) frameTimer.start();
        } else {
            frameTimer.stop();
        }
        if (playing) {
            if (!tickTimer.isActive()) tickTimer.start();
        } else {
            tickTimer.stop();
        }
    }

    bool pullFrame(bool force) {
        if (!output || !item) return false;
        const CMTime now = [output itemTimeForHostTime:CACurrentMediaTime()];
        const CMTime t = CMTIME_IS_NUMERIC(now) ? now : [item currentTime];
        if (!force && ![output hasNewPixelBufferForItemTime:t]) return false;
        CVPixelBufferRef pb = [output copyPixelBufferForItemTime:t itemTimeForDisplay:nullptr];
        if (!pb && force) pb = [output copyPixelBufferForItemTime:[item currentTime] itemTimeForDisplay:nullptr];
        if (!pb) return false;
        QImage img = pixelBufferToImage(pb, frameTransform);
        CVPixelBufferRelease(pb);
        if (img.isNull()) return false;
        frame = std::move(img);
        if (!playing) {
            needFrame = false;
            updateTimers();
        }
        view->update();
        return true;
    }

    void loadFirstFrameFallback(AVAsset *asset, uint64_t gen) {
        if (!asset || !hasVideo) return;
        QPointer<MediaView> guard(view);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool {
                QImage img = generateFrameAt(asset, kCMTimeZero);
                if (img.isNull()) return;
                QMetaObject::invokeMethod(qApp, [guard, gen, img = std::move(img)]() mutable {
                    if (!guard || guard->native->generation != gen) return;
                    if (guard->native->frame.isNull()) {
                        guard->native->frame = std::move(img);
                        guard->update();
                    }
                }, Qt::QueuedConnection);
            }
        });
    }

    void emitFailedAsync(uint64_t gen, const QString &reason) {
        QPointer<MediaView> guard(view);
        QMetaObject::invokeMethod(view, [guard, gen, reason] {
            if (!guard || guard->native->generation != gen) return;
            emit guard->failed(reason);
        }, Qt::QueuedConnection);
    }

    void onAssetLoaded(uint64_t gen, AVURLAsset *asset) {
        if (generation != gen) return;
        NSError *err = nil;
        const AVKeyValueStatus playableStatus = [asset statusOfValueForKey:@"playable" error:&err];
        const AVKeyValueStatus tracksStatus = [asset statusOfValueForKey:@"tracks" error:&err];
        if (playableStatus != AVKeyValueStatusLoaded || tracksStatus != AVKeyValueStatusLoaded || !asset.playable) {
            emit view->failed(QStringLiteral("无法打开媒体文件，格式不支持或文件已损坏"));
            return;
        }

        NSArray<AVAssetTrack *> *videoTracks = tracksOfType(asset, AVMediaTypeVideo);
        NSArray<AVAssetTrack *> *audioTracks = tracksOfType(asset, AVMediaTypeAudio);
        if (videoTracks.count == 0 && audioTracks.count == 0) {
            emit view->failed(QStringLiteral("文件中没有可播放的音视频轨道"));
            return;
        }

        duration = cmTimeSeconds(asset.duration);
        hasVideo = videoTracks.count > 0;
        if (hasVideo) {
            AVAssetTrack *vt = videoTracks.firstObject;
            const CGAffineTransform t = vt.preferredTransform;
            size = transformedSize(vt.naturalSize, t);
            frameTransform = isIdentity2x2(t) ? QTransform() : toQTransform(t);
        }

        item = [AVPlayerItem playerItemWithAsset:asset];
        if (hasVideo) {
            NSDictionary *attrs = @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
            output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:attrs];
            [item addOutput:output];
        }

        player = [AVPlayer playerWithPlayerItem:item];
        player.actionAtItemEnd = AVPlayerActionAtItemEndPause;
        applyVolume();

        QPointer<MediaView> guard(view);
        endObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                        object:item
                         queue:nil
                    usingBlock:^(NSNotification *) {
                        QMetaObject::invokeMethod(qApp, [guard, gen] {
                            if (!guard || guard->native->generation != gen) return;
                            guard->native->onReachedEnd(gen);
                        }, Qt::QueuedConnection);
                    }];

        [statusObserver attachToItem:item callback:[guard, gen](AVPlayerItemStatus st) {
            QMetaObject::invokeMethod(qApp, [guard, gen, st] {
                if (!guard || guard->native->generation != gen) return;
                guard->native->onItemStatus(gen, st);
            }, Qt::QueuedConnection);
        }];
    }

    void onItemStatus(uint64_t gen, AVPlayerItemStatus st) {
        if (generation != gen) return;
        if (st == AVPlayerItemStatusFailed) {
            ready = false;
            playing = false;
            updateTimers();
            emit view->failed(QStringLiteral("媒体解码失败，文件可能已损坏"));
            return;
        }
        if (st != AVPlayerItemStatusReadyToPlay || ready) return;
        ready = true;
        if (duration <= 0.0) duration = cmTimeSeconds(item.duration);
        if (hasVideo) {
            needFrame = true;
            if (!pullFrame(true)) loadFirstFrameFallback(item.asset, gen);
        }
        if (pendingPlay) {
            pendingPlay = false;
            playing = true;
            [player play];
        }
        updateTimers();
        emit view->opened();
        emit view->changed();
    }

    void onReachedEnd(uint64_t gen) {
        if (generation != gen || !player) return;
        if (loops) {
            atEnd = false;
            seeking = true;
            seekTarget = 0.0;
            const uint64_t seq = ++seekSerial;
            QPointer<MediaView> guard(view);
            [player seekToTime:kCMTimeZero
               toleranceBefore:kCMTimeZero
                toleranceAfter:kCMTimeZero
             completionHandler:^(BOOL finishedSeek) {
                 QMetaObject::invokeMethod(qApp, [guard, gen, seq, finishedSeek] {
                     if (!guard || guard->native->generation != gen) return;
                     auto *n = guard->native.get();
                     if (n->seekSerial == seq) n->seeking = false;
                     if (finishedSeek && n->playing) [n->player play];
                     n->pullFrame(true);
                     emit guard->changed();
                 }, Qt::QueuedConnection);
             }];
            emit view->changed();
            return;
        }
        playing = false;
        atEnd = true;
        [player pause];
        pullFrame(true);
        updateTimers();
        emit view->changed();
        emit view->finished();
    }
};

MediaView::MediaView(QWidget *parent) : QWidget(parent), native(std::make_unique<Native>(this)) {
    setAttribute(Qt::WA_OpaquePaintEvent);
}

MediaView::~MediaView() = default;

void MediaView::open(const QString &file) {
    native->resetPlayer();
    update();
    const uint64_t gen = native->generation;

    if (!QFileInfo::exists(file)) {
        native->emitFailedAsync(gen, QStringLiteral("找不到媒体文件"));
        return;
    }

    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:toNSString(file)];
        NSDictionary *opts = @{AVURLAssetPreferPreciseDurationAndTimingKey : @YES};
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:opts];
        QPointer<MediaView> guard(this);
        [asset loadValuesAsynchronouslyForKeys:@[@"playable", @"tracks", @"duration"]
                             completionHandler:^{
                                 QMetaObject::invokeMethod(qApp, [guard, gen, asset] {
                                     if (!guard || guard->native->generation != gen) return;
                                     guard->native->onAssetLoaded(gen, asset);
                                 }, Qt::QueuedConnection);
                             }];
    }
}

void MediaView::play() {
    if (!native->ready) {
        if (native->generation > 0) native->pendingPlay = true;
        return;
    }
    if (native->atEnd) {
        native->atEnd = false;
        seek(0.0);
    }
    native->playing = true;
    native->applyVolume();
    [native->player play];
    native->updateTimers();
    emit changed();
}

void MediaView::pause() {
    native->pendingPlay = false;
    if (!native->playing) return;
    native->playing = false;
    if (native->player) [native->player pause];
    native->updateTimers();
    emit changed();
}

void MediaView::stop() {
    native->pendingPlay = false;
    native->playing = false;
    native->atEnd = false;
    if (native->player) [native->player pause];
    seek(0.0);
    native->updateTimers();
    emit changed();
}

void MediaView::seek(double seconds) {
    if (!native->player || !native->ready) return;
    const double clamped = native->duration > 0.0 ? std::clamp(seconds, 0.0, native->duration) : std::max(0.0, seconds);
    native->atEnd = false;
    native->seeking = true;
    native->seekTarget = clamped;
    if (native->hasVideo) native->needFrame = true;
    native->updateTimers();

    const uint64_t gen = native->generation;
    const uint64_t seq = ++native->seekSerial;
    const CMTime target = CMTimeMakeWithSeconds(clamped, 600);
    QPointer<MediaView> guard(this);
    [native->player seekToTime:target
               toleranceBefore:kCMTimeZero
                toleranceAfter:kCMTimeZero
             completionHandler:^(BOOL) {
                 QMetaObject::invokeMethod(qApp, [guard, gen, seq] {
                     if (!guard || guard->native->generation != gen) return;
                     auto *n = guard->native.get();
                     if (n->seekSerial == seq) n->seeking = false;
                     if (n->hasVideo) n->pullFrame(true);
                     emit guard->changed();
                 }, Qt::QueuedConnection);
             }];
    emit changed();
}

void MediaView::setVolume(double volume) {
    native->volume = std::clamp(volume, 0.0, 1.0);
    native->applyVolume();
}

void MediaView::setLoops(bool loops) {
    native->loops = loops;
}

bool MediaView::isPlaying() const {
    return native->playing;
}

double MediaView::position() const {
    if (!native->player || !native->ready) return 0.0;
    if (native->seeking) return native->seekTarget;
    return cmTimeSeconds([native->player currentTime]);
}

double MediaView::duration() const {
    return native->duration;
}

QSize MediaView::videoSize() const {
    return native->size;
}

MediaView::Info MediaView::inspect(const QString &file, double at) {
    Info info;
    if (!QFileInfo::exists(file)) {
        info.error = QStringLiteral("找不到媒体文件");
        return info;
    }

    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:toNSString(file)];
        NSDictionary *opts = @{AVURLAssetPreferPreciseDurationAndTimingKey : @YES};
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:opts];

        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [asset loadValuesAsynchronouslyForKeys:@[@"playable", @"tracks", @"duration"]
                             completionHandler:^{ dispatch_semaphore_signal(sem); }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);

        NSError *err = nil;
        if ([asset statusOfValueForKey:@"playable" error:&err] != AVKeyValueStatusLoaded ||
            [asset statusOfValueForKey:@"tracks" error:&err] != AVKeyValueStatusLoaded ||
            !asset.playable) {
            info.error = QStringLiteral("无法读取媒体文件，格式不支持或文件已损坏");
            return info;
        }

        NSArray<AVAssetTrack *> *videoTracks = tracksOfType(asset, AVMediaTypeVideo);
        NSArray<AVAssetTrack *> *audioTracks = tracksOfType(asset, AVMediaTypeAudio);
        info.hasVideo = videoTracks.count > 0;
        info.hasAudio = audioTracks.count > 0;
        if (!info.hasVideo && !info.hasAudio) {
            info.error = QStringLiteral("文件中没有音视频轨道");
            return info;
        }
        info.duration = cmTimeSeconds(asset.duration);

        if (info.hasVideo) {
            AVAssetTrack *vt = videoTracks.firstObject;
            info.size = transformedSize(vt.naturalSize, vt.preferredTransform);

            const double targetSec = info.duration > 0.02 ? std::clamp(at, 0.0, info.duration - 0.01) : std::max(0.0, at);
            info.cover = generateFrameAt(asset, CMTimeMakeWithSeconds(targetSec, 600));
            if (info.cover.isNull() && targetSec > 0.0) {
                info.cover = generateFrameAt(asset, kCMTimeZero);
            }
            if (!info.cover.isNull()) info.size = info.cover.size();
        }
    }
    return info;
}

QStringList MediaView::videoTypes() {
    return {QStringLiteral("mp4"), QStringLiteral("m4v"), QStringLiteral("mov")};
}

QStringList MediaView::audioTypes() {
    return {QStringLiteral("mp3"), QStringLiteral("m4a"), QStringLiteral("aac"), QStringLiteral("wav"), QStringLiteral("aiff"), QStringLiteral("flac")};
}

void MediaView::resizeEvent(QResizeEvent *) {
    update();
}

void MediaView::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.fillRect(rect(), Qt::black);
    if (const auto problem = property("problem").toString(); !problem.isEmpty()) {
        p.setPen(QColor("#C8CCD4"));
        p.drawText(rect().adjusted(6, 4, -6, -4), Qt::AlignCenter | Qt::TextWordWrap, problem);
        return;
    }
    if (native->frame.isNull()) return;
    const QSize target = native->frame.size().scaled(size(), Qt::KeepAspectRatio);
    const QRect dest((width() - target.width()) / 2, (height() - target.height()) / 2, target.width(), target.height());
    p.setRenderHint(QPainter::SmoothPixmapTransform, true);
    p.drawImage(dest, native->frame);
}
