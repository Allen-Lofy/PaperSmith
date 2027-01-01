#include "PdfPages.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#include <QFileInfo>
#include <algorithm>
#include <cmath>
#include <mutex>

struct PdfPages::Own {
    CGPDFDocumentRef doc = nullptr;
    int pageCount = 0;
    QString err;
    mutable std::mutex mu;

    ~Own() {
        if (doc) CGPDFDocumentRelease(doc);
    }
};

PdfPages::PdfPages(const QString &file) : own(new Own) {
    @autoreleasepool {
        if (!QFileInfo::exists(file)) {
            own->err = QStringLiteral("文件不存在");
            return;
        }
        NSURL *url = [NSURL fileURLWithPath:file.toNSString()];
        CGPDFDocumentRef doc = CGPDFDocumentCreateWithURL((__bridge CFURLRef)url);
        if (!doc) {
            own->err = QStringLiteral("PDF 文件已损坏或无法打开");
            return;
        }
        // 带空用户密码的权限加密文档尝试空密码解锁；仍打不开说明需要用户密码
        if (CGPDFDocumentIsEncrypted(doc)) {
            CGPDFDocumentUnlockWithPassword(doc, "");
            if (!CGPDFDocumentIsUnlocked(doc)) {
                CGPDFDocumentRelease(doc);
                own->err = QStringLiteral("PDF 文件已加密，需要密码");
                return;
            }
        }
        size_t pages = CGPDFDocumentGetNumberOfPages(doc);
        if (pages == 0) {
            CGPDFDocumentRelease(doc);
            own->err = QStringLiteral("PDF 文件没有页面或已损坏");
            return;
        }
        own->doc = doc;
        own->pageCount = static_cast<int>(pages);
    }
}

PdfPages::~PdfPages() {
    delete own;
}

int PdfPages::count() const {
    return own->pageCount;
}

QString PdfPages::error() const {
    return own->err;
}

QImage PdfPages::page(int index, int longest) const {
    if (!own->doc || index < 0 || index >= own->pageCount || longest <= 0) return {};

    std::lock_guard lk(own->mu);
    CGPDFPageRef pg = CGPDFDocumentGetPage(own->doc, static_cast<size_t>(index + 1));
    if (!pg) return {};

    // 按规范裁剪框受限于媒体框
    CGRect media = CGPDFPageGetBoxRect(pg, kCGPDFMediaBox);
    CGRect crop = CGPDFPageGetBoxRect(pg, kCGPDFCropBox);
    if (!CGRectIsNull(media) && !CGRectIsEmpty(media)) {
        crop = CGRectIntersection(crop, media);
    }
    if (CGRectIsNull(crop) || CGRectIsEmpty(crop) || crop.size.width <= 0 || crop.size.height <= 0) {
        return {};
    }

    int rot = ((CGPDFPageGetRotationAngle(pg) % 360) + 360) % 360;
    bool swap = (rot == 90 || rot == 270);
    double visW = swap ? crop.size.height : crop.size.width;
    double visH = swap ? crop.size.width : crop.size.height;

    int pxW = 0;
    int pxH = 0;
    if (visW >= visH) {
        pxW = longest;
        pxH = std::max(1, static_cast<int>(std::lround(longest * (visH / visW))));
    } else {
        pxH = longest;
        pxW = std::max(1, static_cast<int>(std::lround(longest * (visW / visH))));
    }

    QImage img(pxW, pxH, QImage::Format_RGBA8888_Premultiplied);
    if (img.isNull()) return {};

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(
        img.bits(),
        static_cast<size_t>(pxW),
        static_cast<size_t>(pxH),
        8,
        static_cast<size_t>(img.bytesPerLine()),
        cs,
        static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedLast) | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return {};

    // 白底，手动构造缩放+顺时针旋转+裁剪框平移，支持放大与缩小
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, pxW, pxH));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);

    CGContextScaleCTM(ctx, pxW / visW, pxH / visH);
    if (rot == 90) {
        CGContextTranslateCTM(ctx, 0, crop.size.width);
        CGContextRotateCTM(ctx, -M_PI_2);
    } else if (rot == 180) {
        CGContextTranslateCTM(ctx, crop.size.width, crop.size.height);
        CGContextRotateCTM(ctx, M_PI);
    } else if (rot == 270) {
        CGContextTranslateCTM(ctx, crop.size.height, 0);
        CGContextRotateCTM(ctx, M_PI_2);
    }
    CGContextTranslateCTM(ctx, -crop.origin.x, -crop.origin.y);
    CGContextClipToRect(ctx, crop);
    CGContextDrawPDFPage(ctx, pg);

    CGContextRelease(ctx);
    return img;
}
