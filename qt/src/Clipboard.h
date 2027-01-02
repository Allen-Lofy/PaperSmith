#pragma once
#include "PageView.h"
#include "Platform.h"
#include <QMimeData>
#include <QRegularExpression>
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

/// Word、WPS、Excel 的 HTML 都带自己的标记，它们另给的 RTF 更全，不走 HTML
inline bool isOffice(const QString &html) {
    static const QRegularExpression marks(
        R"(urn:schemas-(?:microsoft-com:office|kingsoft-com)|\bxmlns:wps\s*=)"
        R"(|\bmso-[\w-]+\s*:|\.mso[\w-]+\s*[{,]|\bclass\s*=\s*(?:["'][^"'>]*)?\bmso[\w-]+)"
        R"(|\bprogid\s*=\s*["']?\s*(?:word|excel)\b)"
        R"(|<meta\b[^>]*(?:\bprogid\b[^>]*\b(?:word|excel)\b|WPS\s+(?:Office|Writer|Spreadsheets)|Kingsoft))",
        QRegularExpression::CaseInsensitiveOption);
    return html.contains(marks);
}
/// 网页上选中复制的那一段；太大、或者是办公软件的，返回空
inline QString webPart(const QMimeData &data) {
    const auto bytes = data.hasHtml() ? data.data("text/html") : QByteArray();
    if (bytes.isEmpty() || bytes.size() > Platform::clipboardLimit) return {};
    const auto html = QString::fromUtf8(bytes);
    if (isOffice(html)) return {};
    static const QRegularExpression part(R"(<!--\s*StartFragment\s*-->)", QRegularExpression::CaseInsensitiveOption), stop(R"(<!--\s*EndFragment\s*-->)", QRegularExpression::CaseInsensitiveOption);
    const auto first = part.match(html), last = stop.match(html, first.hasMatch() ? first.capturedEnd() : 0);
    return first.hasMatch() && last.hasMatch() ? html.mid(first.capturedEnd(), last.capturedStart() - first.capturedEnd()) : html;
}

/// EduEditer、Word 复制的内容，Markdown 和网页上的表格。读不出来，或者只有普通文字时返回 false，接着按图片、文字粘贴
inline bool pasteRich(Core &core, const QMimeData &data, bool isOriginal = false) {
    const auto take = [&](const QString &type, QByteArray command, const QString &head) {
        if (!data.hasFormat(type)) return false;
        const auto bytes = data.data(type);
        if (bytes.isEmpty() || bytes.size() > Platform::clipboardLimit) return false;
        if (isOriginal) command += ".original";
        return core.set(command, head + QString::fromLatin1(bytes.toBase64()));
    };
    if (take(Platform::wsdType, "paste.wsd", "")) return true;
    // 有的程序复制 AI 的回复时也带 RTF，里面的竖线还是竖线，所以先看文字
    if (!isOriginal && data.hasText() && core.set("paste.tables", data.text())) return true;
    if (!isOriginal) if (const auto html = webPart(data); !html.isEmpty() && core.set("paste.html", html)) return true;
    return take(Platform::rtfType, "paste.rtf", "base64:");
}
inline bool pasteRich(PageView &page, const QMimeData &data, bool isOriginal = false) {
    if (page.isOutput || !page.core() || !pasteRich(*page.core(), data, isOriginal)) return false;
    page.refresh(true);
    return true;
}
}
