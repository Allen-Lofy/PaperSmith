#include "SystemFileParts.h"

#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <PDFKit/PDFKit.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>

#include <QFile>
#include <QFileInfo>
#include <QMetaObject>

#include <algorithm>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>

namespace SystemFile {
namespace {

constexpr int kMaxConcurrentThumbs = 4;

QImage cgImageToQImage(CGImageRef cgImg) {
    if (!cgImg) return {};
    const size_t w = CGImageGetWidth(cgImg);
    const size_t h = CGImageGetHeight(cgImg);
    if (w == 0 || h == 0) return {};

    QImage img(static_cast<int>(w), static_cast<int>(h), QImage::Format_RGBA8888_Premultiplied);
    if (img.isNull()) return {};
    img.fill(Qt::transparent);

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(
        img.bits(), w, h, 8, static_cast<size_t>(img.bytesPerLine()), cs,
        static_cast<uint32_t>(kCGImageAlphaPremultipliedLast) | static_cast<uint32_t>(kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(cs);
    if (!ctx) return {};

    CGContextDrawImage(ctx, CGRectMake(0, 0, static_cast<CGFloat>(w), static_cast<CGFloat>(h)), cgImg);
    CGContextRelease(ctx);
    return img;
}

struct ThumbTask : std::enable_shared_from_this<ThumbTask> {
    QString file;
    int pixels = 0;
    std::function<void(const QImage &)> done;

    std::mutex mu;
    QObject *owner = nullptr;
    bool canceled = false;
    QMetaObject::Connection destroyConn;
    QLThumbnailGenerationRequest *activeReq = nil;

    bool isCanceled() {
        std::lock_guard<std::mutex> lock(mu);
        return canceled || !owner;
    }

    void cancel() {
        QLThumbnailGenerationRequest *reqToCancel = nil;
        {
            std::lock_guard<std::mutex> lock(mu);
            canceled = true;
            owner = nullptr;
            reqToCancel = activeReq;
            activeReq = nil;
        }
        if (reqToCancel) {
            [[QLThumbnailGenerator sharedGenerator] cancelRequest:reqToCancel];
        }
    }

    void deliver(QImage img) {
        std::lock_guard<std::mutex> lock(mu);
        if (canceled || !owner) return;
        auto self = shared_from_this();
        // 持锁投递，防止与 owner 析构时 destroyed 信号竞态
        QMetaObject::invokeMethod(
            owner,
            [self = std::move(self), img = std::move(img)]() mutable {
                std::function<void(const QImage &)> callback;
                QMetaObject::Connection conn;
                bool active = false;
                {
                    std::lock_guard<std::mutex> innerLock(self->mu);
                    if (!self->canceled && self->owner) {
                        active = true;
                        callback = std::move(self->done);
                        conn = self->destroyConn;
                        self->destroyConn = {};
                        self->owner = nullptr;
                    }
                }
                if (conn) QObject::disconnect(conn);
                if (active && callback) callback(img);
            },
            Qt::QueuedConnection);
    }
};

class ThumbQueue {
public:
    static ThumbQueue &instance() {
        // 进程退出时不析构，避免后台 QuickLook 回调访问已销毁对象
        static auto *q = new ThumbQueue();
        return *q;
    }

    void enqueue(std::shared_ptr<ThumbTask> task) {
        std::vector<std::shared_ptr<ThumbTask>> toStart;
        {
            std::lock_guard<std::mutex> lock(mu_);
            pending_.push_back(std::move(task));
            takeReadyLocked(toStart);
        }
        startTasks(toStart);
    }

private:
    void takeReadyLocked(std::vector<std::shared_ptr<ThumbTask>> &out) {
        while (active_ < kMaxConcurrentThumbs && !pending_.empty()) {
            auto task = std::move(pending_.front());
            pending_.pop_front();
            if (task->isCanceled()) continue;
            ++active_;
            out.push_back(std::move(task));
        }
    }

    void finishOne(const std::shared_ptr<ThumbTask> &task, QImage img) {
        std::vector<std::shared_ptr<ThumbTask>> toStart;
        {
            std::lock_guard<std::mutex> lock(mu_);
            --active_;
            takeReadyLocked(toStart);
        }
        task->deliver(std::move(img));
        startTasks(toStart);
    }

    void startTasks(std::vector<std::shared_ptr<ThumbTask>> tasks) {
        while (!tasks.empty()) {
            auto batch = std::move(tasks);
            tasks.clear();
            for (const auto &task : batch) {
                if (!tryStartSingle(task)) {
                    {
                        std::lock_guard<std::mutex> lock(mu_);
                        --active_;
                        takeReadyLocked(tasks);
                    }
                    task->deliver({});
                }
            }
        }
    }

    bool tryStartSingle(std::shared_ptr<ThumbTask> task) {
        @autoreleasepool {
            if (task->isCanceled()) return false;
            if (task->pixels <= 0 || task->file.isEmpty() || !QFileInfo(task->file).isFile()) {
                return false;
            }

            NSURL *url = [NSURL fileURLWithPath:task->file.toNSString()];
            const CGSize size = CGSizeMake(task->pixels, task->pixels);
            QLThumbnailGenerationRequest *req = [[QLThumbnailGenerationRequest alloc]
                initWithFileAtURL:url
                             size:size
                            scale:1.0
              representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];

            {
                std::lock_guard<std::mutex> lock(task->mu);
                if (task->canceled || !task->owner) return false;
                task->activeReq = req;
            }

            [[QLThumbnailGenerator sharedGenerator]
                generateBestRepresentationForRequest:req
                                   completionHandler:^(QLThumbnailRepresentation *rep, NSError *err) {
                                       @autoreleasepool {
                                           bool canceled = false;
                                           {
                                               std::lock_guard<std::mutex> lock(task->mu);
                                               task->activeReq = nil;
                                               canceled = task->canceled || !task->owner;
                                           }
                                           QImage img;
                                           if (!canceled && !err && rep &&
                                               rep.type == QLThumbnailRepresentationTypeThumbnail) {
                                               img = cgImageToQImage(rep.CGImage);
                                               if (!img.isNull() &&
                                                   (img.width() > task->pixels || img.height() > task->pixels)) {
                                                   img = img.scaled(task->pixels, task->pixels, Qt::KeepAspectRatio,
                                                                    Qt::SmoothTransformation);
                                               }
                                           }
                                           finishOne(task, std::move(img));
                                       }
                                   }];
            return true;
        }
    }

    std::mutex mu_;
    std::deque<std::shared_ptr<ThumbTask>> pending_;
    int active_ = 0;
};

// 严格校验 UTF-8；truncated 为 true 时允许丢弃末尾半个多字节序列
// 将 PDFKit 在部分系统字体下输出的康熙/CJK 部首还原为标准汉字，保留公式符号不变
void normalizeCjkRadicals(QString &text) {
    for (qsizetype i = 0; i < text.size(); ++i) {
        const char16_t u = text[i].unicode();
        if (u >= 0x2F00 && u <= 0x2FD5) {
            const QString norm = QString(text[i]).normalized(QString::NormalizationForm_KC);
            if (norm.size() == 1) text[i] = norm[0];
        } else if (u >= 0x2E80 && u <= 0x2EFF) {
            switch (u) {
            case 0x2EC5: text[i] = u'见'; break;
            case 0x2EC9: text[i] = u'贝'; break;
            case 0x2ECB: text[i] = u'车'; break;
            case 0x2ED3: text[i] = u'长'; break;
            case 0x2ED4: text[i] = u'门'; break;
            case 0x2ED9: text[i] = u'韦'; break;
            case 0x2EDA: text[i] = u'页'; break;
            case 0x2EDB: text[i] = u'风'; break;
            case 0x2EDC: text[i] = u'飞'; break;
            case 0x2EE2: text[i] = u'马'; break;
            case 0x2EE5: text[i] = u'鱼'; break;
            case 0x2EE6: text[i] = u'鸟'; break;
            case 0x2EE7: text[i] = u'卤'; break;
            case 0x2EE8: text[i] = u'麦'; break;
            case 0x2EE9: text[i] = u'黄'; break;
            case 0x2EEA: text[i] = u'黾'; break;
            case 0x2EEC: text[i] = u'齐'; break;
            case 0x2EEE: text[i] = u'齿'; break;
            case 0x2EF0: text[i] = u'龙'; break;
            case 0x2EF3: text[i] = u'龟'; break;
            default: break;
            }
        }
    }
}

QString readPdfText(const QString &filePath, qsizetype limit) {
    NSURL *url = [NSURL fileURLWithPath:filePath.toNSString()];
    PDFDocument *doc = [[PDFDocument alloc] initWithURL:url];
    if (!doc || doc.isEncrypted || doc.isLocked) return {};

    QString out;
    const NSUInteger count = doc.pageCount;
    for (NSUInteger i = 0; i < count && out.size() < limit; ++i) {
        @autoreleasepool {
            PDFPage *page = [doc pageAtIndex:i];
            if (!page) continue;
            NSString *str = page.string;
            if (!str || str.length == 0) continue;
            if (!out.isEmpty()) out.append(u'\n');
            out.append(QString::fromNSString(str));
        }
    }
    normalizeCjkRadicals(out);
    truncateToLimit(out, limit);
    return out;
}

QString readAttributedText(const QString &filePath, NSAttributedStringDocumentType docType, qsizetype limit) {
    @try {
        NSURL *url = [NSURL fileURLWithPath:filePath.toNSString()];
        NSDictionary *opts = @{NSDocumentTypeDocumentOption : docType};
        NSError *err = nil;
        NSAttributedString *attr = [[NSAttributedString alloc] initWithURL:url
                                                                   options:opts
                                                        documentAttributes:nil
                                                                     error:&err];
        if (!attr || err) return {};
        QString out = QString::fromNSString(attr.string);
        truncateToLimit(out, limit);
        return out;
    } @catch (NSException *) {
        return {};
    }
}

} // namespace

QString decodeChinese(const char *data, size_t len) {
    const auto kind = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
    return QString::fromNSString([[NSString alloc] initWithBytes:data length:len encoding:kind]);
}

void thumbnail(const QString &file, int pixels, QObject *owner, std::function<void(const QImage &)> done) {
    if (!owner || !done) return;

    auto task = std::make_shared<ThumbTask>();
    task->file = file;
    task->pixels = pixels;
    task->done = std::move(done);
    task->owner = owner;
    task->destroyConn = QObject::connect(
        owner, &QObject::destroyed, owner, [task]() { task->cancel(); }, Qt::DirectConnection);

    ThumbQueue::instance().enqueue(std::move(task));
}

QString text(const QString &file, qsizetype limit) {
    @autoreleasepool {
        if (limit <= 0 || file.isEmpty()) return {};
        const QFileInfo fi(file);
        if (!fi.exists() || !fi.isFile() || fi.size() <= 0) return {};

        const QString ext = fi.suffix().toLower();
        if (ext == u"pdf") {
            return readPdfText(file, limit);
        }
        if (ext == u"txt" || ext == u"md") {
            return readPlainText(file, limit);
        }
        if (ext == u"rtf") {
            return readAttributedText(file, NSRTFTextDocumentType, limit);
        }
        if (ext == u"doc") {
            return readAttributedText(file, NSDocFormatTextDocumentType, limit);
        }
        if (ext == u"pptx") {
            return readPptxText(file, limit);
        }
        return {};
    }
}

bool open(const QString &file) {
    @autoreleasepool {
        if (file.isEmpty() || !QFileInfo::exists(file)) return false;
        NSURL *url = [NSURL fileURLWithPath:file.toNSString()];
        return [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

bool reveal(const QString &file) {
    @autoreleasepool {
        if (file.isEmpty() || !QFileInfo::exists(file)) return false;
        return [[NSWorkspace sharedWorkspace] selectFile:file.toNSString() inFileViewerRootedAtPath:@""];
    }
}

} // namespace SystemFile
