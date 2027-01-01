#pragma once
#include <QImage>
#include <QRectF>
#include <QVector>
#include <optional>

/// 一页卷子的图片里，哪里是字、哪里是图。大模型认字准、给坐标不准，所以位置都在本机找。坐标是原图的像素
namespace Layout {
struct Page {
    double width = 0, height = 0;
    /// 图形块（可能是配图，也可能是表格）；captioned 表示这块下面带着图注
    QVector<QRectF> figures;
    QVector<bool> captioned;
    /// 正文的左右边
    double left = 0, right = 0;
    /// 字高
    double text = 14;
    /// 正文的文字行，没排次序
    QVector<QRectF> lines;
    /// 细长的横线：填空的下划线、表格线、页眉线。旧版没有，这次加上
    QVector<QRectF> rules;
    bool hasCaption(const QRectF &figure) const;
};
Page analyze(const QImage &image);

/// 一行字，column 是第几栏（从左数，0 起）
struct Row { QRectF rect; int column = 0; };
QVector<std::pair<double, double>> columns(const Page &);
/// 按阅读次序：先左栏从上到下，再右栏
QVector<Row> rows(const Page &);
/// 在图上每行左边印红色行号，从 first 开始编。scale 是这张图相对原图的缩放
void number(QImage &image, const QVector<Row> &rows, double text, double scale, int first = 1);

/// 一段文字大约占几个字宽
double widthOf(const QString &text);
/// 一道题大约占几行。cap 是一行能放几个字
double rowsNeeded(double stem, const QVector<double> &options, const QVector<double> &statements, const QVector<double> &parts, double cap);
/// 第几行到第几行，1 起，含两头
using Range = std::optional<std::pair<int, int>>;
/// 把行分给各道题：主要看本机的线索，hinted（模型报的行号）只作参考
QVector<Range> assign(const Page &, const QVector<Row> &, const QVector<double> &needed, const QVector<Range> &hinted);
/// 一道题的“地盘”，找配图只在里面找。next 是下一道题的第一行，没有时是 0
QVector<QRectF> zones(const Page &, const QVector<Row> &, int from, int to, int next);
/// 行拼成题框，每栏一块；配图并进它所在那一栏的那块
QVector<QRectF> regions(const Page &, const QVector<Row> &, int from, int to, const QVector<QRectF> &figures);

/// 模型的框横竖各缩放过多少，换算回来
std::pair<double, double> calibrate(const Page &, const QVector<QRectF> &model);
/// 模型的框和本机的图形块对上。isOnly 表示模型说这个位置只有一张图：对上一簇里的一张时整簇都给它
QVector<QVector<QRectF>> match(const Page &, const QVector<std::pair<QRectF, bool>> &model, const QVector<QVector<QRectF>> &zones);

/// 裁出来的图：纸色拉成纯白、去掉孤立的噪点。本来就是白底的不动
void clean(QImage &image);
}
