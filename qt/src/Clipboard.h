#pragma once
#include "PageView.h"
#include "Platform.h"
#include <QMimeData>
#include <optional>

namespace Clipboard {
inline constexpr auto fragment = "application/x-papersmith";

inline QMimeData *copied(const Core &core) {
    auto data = new QMimeData;
    data->setText(core.selectedText());
    data->setData(fragment, core.query("copy.fragment"));
    if (const auto rtf = core.query("copy.rtf"); !rtf.isEmpty()) data->setData(Platform::rtfType, rtf);
    if (const auto wsd = core.query("copy.wsd"); !wsd.isEmpty()) data->setData(Platform::wsdType, wsd);
    return data;
}

/// 题库有独立的临时文档，保留选区，等目标程序要 Word、EduEditer 的格式时再转
class QuestionMimeData : public QMimeData {
public:
    explicit QuestionMimeData(std::unique_ptr<Core> source) : core(std::move(source)) {
        setText(core->selectedText());
        setData(fragment, core->query("copy.questions"));
    }
    QStringList formats() const override { return QMimeData::formats() + QStringList{Platform::rtfType, Platform::wsdType}; }
    bool hasFormat(const QString &type) const override { return type == Platform::rtfType || type == Platform::wsdType || QMimeData::hasFormat(type); }
protected:
    QVariant retrieveData(const QString &type, QMetaType preferred) const override {
        if (type != Platform::rtfType && type != Platform::wsdType) return QMimeData::retrieveData(type, preferred);
        auto &made = type == Platform::rtfType ? rtf : wsd;
        if (!made) made = core->query(type == Platform::rtfType ? "copy.rtf" : "copy.questions.wsd");
        return *made;
    }
private:
    const std::unique_ptr<Core> core;
    mutable std::optional<QByteArray> rtf, wsd;
};

/// EduEditer 和 Word 复制的内容，和文字里的 Markdown 表格。读不出来，或者只有普通文字时返回 false，接着按图片、文字粘贴
inline bool pasteRich(PageView &page, const QMimeData &data, bool isOriginal = false) {
    if (page.isOutput || !page.core()) return false;
    const auto take = [&](const QString &type, QByteArray command, const QString &head) {
        if (!data.hasFormat(type)) return false;
        const auto bytes = data.data(type);
        if (bytes.isEmpty() || bytes.size() > Platform::clipboardLimit) return false;
        if (isOriginal) command += ".original";
        if (!page.core()->set(command, head + QString::fromLatin1(bytes.toBase64()))) return false;
        page.refresh(true);
        return true;
    };
    if (take(Platform::wsdType, "paste.wsd", "")) return true;
    // 有的程序复制 AI 的回复时也带 RTF，里面的竖线还是竖线，所以先看文字
    if (!isOriginal && data.hasText() && page.core()->set("paste.tables", data.text())) { page.refresh(true); return true; }
    return take(Platform::rtfType, "paste.rtf", "base64:");
}
}
