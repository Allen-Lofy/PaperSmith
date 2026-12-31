#pragma once
#include <QFont>
#include <QGlyphRun>
#include <QHash>
#include <QPainterPath>
#include <QRawFont>
#include <edu.h>

/// 核心要的字体，照 EduFont 的意思
struct FontKey {
    QString name;
    bool isBold = false, isItalic = false;
    bool operator==(const FontKey &) const = default;
};
inline size_t qHash(const FontKey &k, size_t seed = 0) { return qHashMulti(seed, k.name, k.isBold, k.isItalic); }

/// 选到的系统字体
struct Face {
    QFont font;
    QString family;
    bool isBold = false, isItalic = false, isExact = false;
};

/// 一行字排好的样子。按 unit 像素的字号排，用时按比例缩小，这样不受屏幕取整影响
struct Shaped {
    QVector<QGlyphRun> runs;
    /// 每个字符前面的横向位置，比字符数多一个
    QVector<double> carets;
    double width = 0;
};

class Fonts {
public:
    static constexpr int unit = 1000;
    static Fonts &shared();
    const Face &face(const FontKey &key);
    const Shaped &shape(const FontKey &key, const QString &text);
    /// 字形轮廓，原点在基线左端，y 向下，字号 unit
    const QPainterPath &glyph(const QRawFont &font, quint32 index);
    /// 一行字的轮廓，还没缩小
    QPainterPath outline(const Shaped &line);
private:
    Fonts();
    Face pick(const FontKey &key) const;
    struct Alias { QString family, style, bold; bool isItalic = false; };
    QHash<QString, Alias> aliases;
    QString fallback, symbols;
    QHash<FontKey, Face> faces;
    QHash<QPair<FontKey, QString>, Shaped> lines;
    QHash<QPair<QString, quint32>, QPainterPath> glyphs;
};

/// 交给核心的量字、读图片函数
EduHost makeHost();
