#pragma once
#include <QByteArray>
#include <QRectF>
#include <QString>
#include <QVector>
#include <edu.h>
#include <memory>

/// 收下核心从 EduGive 交来的字节
void collect(void *sink, const void *bytes, int64_t count);
QString textFrom(const QByteArray &units);

/// 一页的绘图指令
class PageDrawing {
public:
    explicit PageDrawing(EduDrawing *drawing) : own(drawing, edu_drawing_free), raw(drawing) {}
    /// 核心临时借来用一下的，不负责释放
    static PageDrawing borrowed(const EduDrawing *drawing) { PageDrawing d; d.raw = drawing; return d; }
    PageDrawing() = default;
    QByteArrayView bytes() const;
    QByteArray picture(qint64 id) const;
    explicit operator bool() const { return raw; }
private:
    std::shared_ptr<EduDrawing> own;
    const EduDrawing *raw = nullptr;
};

/// 一份打开的文档。内容和编辑规则都在核心里，这里只转一手
class Core {
public:
    /// 设好量字的函数，读入规则。程序启动时调一次
    static void start();
    static std::unique_ptr<Core> blank() { return std::unique_ptr<Core>(new Core(edu_new())); }
    static std::unique_ptr<Core> open(const QByteArray &bytes, QString *error);

    EduState state() const { EduState s; edu_state(editor.get(), &s); return s; }
    /// 失败时返回空，error 是原因
    QByteArray save(int kind, QString *error) const;
    void markSaved() { edu_saved(editor.get()); }

    PageDrawing page(int index, int options) const { return PageDrawing(edu_page(editor.get(), index, options)); }
    int outputPages() const { return edu_output_pages(editor.get()); }
    QVector<QRectF> rects(int what, int page) const;

    bool command(const QByteArray &name, bool extend = false) { return edu_command(editor.get(), name.constData(), extend); }
    void type(const QString &text) { edu_type(editor.get(), reinterpret_cast<const uint16_t *>(text.utf16()), int(text.size())); }
    /// 插入公式模板，写法如 $\frac{\slot}{\slot}$
    void insert(const QString &markup) { edu_insert(editor.get(), reinterpret_cast<const uint16_t *>(markup.utf16()), int(markup.size())); }
    void compose(const QString &text, int caret) { edu_compose(editor.get(), reinterpret_cast<const uint16_t *>(text.utf16()), int(text.size()), caret); }
    void click(int page, QPointF p, int kind) { edu_click(editor.get(), page, p.x(), p.y(), kind); }
    struct Surrounding { QString text; int caret, anchor; };
    Surrounding surrounding() const;
    QString selectedText() const;
private:
    explicit Core(EduEditor *e) : editor(e, edu_close) {}
    std::unique_ptr<EduEditor, void (*)(EduEditor *)> editor;
};
