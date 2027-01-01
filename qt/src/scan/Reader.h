#pragma once
#include "Ai.h"
#include "Clean.h"
#include "Reply.h"
#include <functional>

/// 识别一页：本机先分版、盖住姓名栏、找出行和图，编上号发给模型；模型说第几行到第几行、哪张图，本机再裁图、画题框
namespace Reader {
struct Options {
    /// 学生写过、老师批过的卷子：去掉彩色的笔迹，提醒模型手写的不要抄
    bool isMarked = true;
    /// 这些地方不发出去、也不算正文，按整页宽高的比例。自动找到的姓名栏另算
    QList<QRectF> masks;
    /// 自动盖住姓名栏
    bool hidesName = true;
    /// 一版切成几块
    int slices = 2;
};
/// 一版
struct Panel {
    QRect place;
    Layout::Page layout;
    QVector<Layout::Row> rows;
    /// 这一版第一行、第一个图形块的编号
    int firstRow = 1, firstMark = 1;
    /// 画了编号的图形块
    QVector<QRectF> marks;
};
struct Prepared {
    QSize size;
    QList<Panel> panels;
    /// 发给模型的图。服务那边会把大图缩小，小指数、分数线就看不清了，所以一版切成上下几块发
    QList<QImage> images;
    /// 每张图是哪一版的哪一块
    struct Slice { int panel = 0; QRect place; };
    QList<Slice> slices;
    /// 盖住的地方，按整页的比例，给界面显示
    QList<QRectF> hidden;
    /// 答题纸，不用发
    bool isSheet = false;
};
Prepared prepare(const QImage &page, const Options &options);
/// 会自动盖住的班级姓名那一栏，按整页的比例。界面拿来画给人看
QRectF nameBar(const QImage &page, const Options &options);
QString prompt(const Options &options);

/// 两遍认得不一样的一道：第一遍里的第几道，第二遍是什么样
struct Dispute { int index; Reply::Question other; };
/// 一道题的文字，给模型看、给人看
QString plain(const Reply::Question &question);
/// 两段文字不一样的地方，带一点前后文：…最【小｜大】值是…
QString difference(const QString &a, const QString &b);
/// 比对用：去掉标点、空白和等价的 LaTeX 写法，一样就算认得一样
QString essence(const Reply::Question &question);
/// 第二遍是一道一张按次序认的。返回两遍不一样的，还有两个选项一模一样的（多半是漏了横线、负号）
QList<Dispute> merge(Reply::Sheet &first, const Reply::Sheet &second);
QString closeUpPrompt(const Options &options, const Reply::Sheet &sheet);
/// 一道题的原图，放大 zoom 倍
QImage closeUp(const Prepared &prepared, const QImage &page, const Options &options, const Reply::Question &question, double zoom = 1);
QString judgePrompt(const Options &options, const QStringList &texts);
/// 照第三遍定夺；凡是有分歧的都写一句，给人看
void judge(Reply::Sheet &sheet, const QList<Dispute> &disputes, const Reply::Sheet &judged);

/// 一道题里的小分数（多半是分数指数），放大了单独再认。整道题一起发时字太小，两遍都会认错
struct Small { int index; QImage image; };
QList<Small> smalls(const Prepared &prepared, const QImage &page, const Options &options, const Reply::Sheet &sheet);
QString smallPrompt(int count);
/// 照放大后认的改：分数指数认成了分式、漏了负号的改过来，改不了的请人看。answers 和 smalls 一一对应
void mend(Reply::Sheet &sheet, const QList<Small> &smalls, const QStringList &answers);

/// 整页，照发出去的规矩去掉彩色笔迹、盖住姓名栏和遮住的地方，不编号。要看一道题的原样时从里面裁
QImage cleaned(const QImage &page, const Options &options);
/// 存一张裁出来的图（PNG），返回配图的键
using Keep = std::function<QString(const QByteArray &)>;
/// 题目和题框，写法和 Imports::store 收的一样，页码由那边填
QJsonArray drafts(const Prepared &prepared, const QImage &page, const Reply::Sheet &sheet, const Keep &keep);
/// 按整页比例裁一块配图
QByteArray crop(const QImage &page, const QRectF &ratio);
}
