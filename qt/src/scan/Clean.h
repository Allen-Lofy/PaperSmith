#pragma once
#include "Layout.h"

/// 送去识别以前在本机做的几件事：把横放的一张分成左右两版、去掉红笔蓝笔、找出姓名栏。姓名栏盖住以后才发出去
namespace Clean {
/// 一张里的几版，从左到右。竖着的一张、中间没有空白的只有一版
QVector<QRect> panels(const QImage &page);
/// 去掉彩色的笔迹（批改、订正），留下黑色的字。只用在送去识别的图上，裁配图用原图
void dropInk(QImage &panel);
/// 姓名栏：靠近上边、几条横线和“班级”“姓名”这样的短字排成一行的地方，整行都算。没有返回空的
QRectF nameBar(const Layout::Page &panel);
/// 答题纸：一个大框占了大半版。没有题目，不用送去识别
bool isAnswerSheet(const Layout::Page &panel);
/// 这张是扫描件、照片（不是电子版）：底色有深有浅
bool isScan(const QImage &page);
}
