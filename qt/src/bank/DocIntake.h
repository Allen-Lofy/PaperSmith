#pragma once
#include "Bank.h"
#include <QImage>
class Core;

/// 从 Word、EE、本软件的文档里取题入库。识别试题靠核心的规则，不联网。画面、题框都按我们自己的排版，不是 Word 里的样子。
/// 核心只能在界面线程里用，这个类也一样
class DocIntake {
public:
    /// 认不认得这种文件，看后缀
    static bool handles(const QString &path);
    /// 打开一份并认出试题。最近一份留着，再要时不用重开
    static std::shared_ptr<DocIntake> open(const QString &path, QString *error = nullptr);
    int pages() const { return count; }
    /// 第 page 页（1 起），长边 longest 像素
    QImage picture(int page, int longest) const;
    /// 一页上开头的那些题，写法和 Imports::store 收的一样
    QMap<int, QJsonArray> drafts(Bank &bank) const;

private:
    std::shared_ptr<Core> core;
    QString name;
    QSizeF size;
    int count = 0;
};
