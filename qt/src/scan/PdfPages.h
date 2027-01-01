#pragma once
#include <QImage>
#include <QString>

/// PDF 一页页变成图片，用系统自带的：Mac 是 Core Graphics，Windows 是 Windows.Data.Pdf
class PdfPages {
public:
    /// 打不开时 error() 是中文原因（坏文件、加了密码）
    explicit PdfPages(const QString &file);
    ~PdfPages();
    PdfPages(const PdfPages &) = delete;
    PdfPages &operator=(const PdfPages &) = delete;
    int count() const;
    /// 第 index 页（0 起），白底，长边 longest 像素，算上页面自己的旋转，只取裁剪框里的。画不出给空图。可以在后台线程里调
    QImage page(int index, int longest) const;
    QString error() const;
private:
    struct Own;
    Own *own;
};
