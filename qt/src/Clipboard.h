#pragma once
#include "PageView.h"
#include "Platform.h"
#include <QMimeData>

namespace Clipboard {
inline constexpr auto fragment = "application/x-papersmith";

inline QMimeData *copied(const Core &core) {
    auto data = new QMimeData;
    data->setText(core.selectedText());
    data->setData(fragment, core.query("copy.fragment"));
    if (const auto rtf = core.query("copy.rtf"); !rtf.isEmpty()) data->setData(Platform::rtfType, rtf);
    return data;
}

/// 题库有独立的临时文档，保留选区，等目标程序要 RTF 时再画图。
class QuestionMimeData : public QMimeData {
public:
    explicit QuestionMimeData(std::unique_ptr<Core> source) : core(std::move(source)) {
        setText(core->selectedText());
        setData(fragment, core->query("copy.questions"));
    }
    QStringList formats() const override { return QMimeData::formats() + QStringList{Platform::rtfType}; }
    bool hasFormat(const QString &type) const override { return type == Platform::rtfType || QMimeData::hasFormat(type); }
protected:
    QVariant retrieveData(const QString &type, QMetaType preferred) const override {
        if (type != Platform::rtfType) return QMimeData::retrieveData(type, preferred);
        if (core) { rtf = core->query("copy.rtf"); core.reset(); }
        return rtf;
    }
private:
    mutable std::unique_ptr<Core> core;
    mutable QByteArray rtf;
};

/// 读不出来，或者只有普通文字时返回 false，接着按图片、文字粘贴
inline bool pasteRtf(PageView &page, const QMimeData &data, bool isOriginal = false) {
    if (page.isOutput || !page.core() || !data.hasFormat(Platform::rtfType)) return false;
    const auto bytes = data.data(Platform::rtfType);
    if (bytes.isEmpty() || bytes.size() > (24 << 20)) return false;
    if (!page.core()->set(isOriginal ? "paste.rtf.original" : "paste.rtf", "base64:" + QString::fromLatin1(bytes.toBase64()))) return false;
    page.refresh(true);
    return true;
}
}
