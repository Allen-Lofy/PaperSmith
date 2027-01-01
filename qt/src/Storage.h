#pragma once
#include "Core.h"
#include <QStringList>
#include <functional>

/// 程序自己的文件夹：用户存的模板和收藏、盖掉原件前的备份、没保存内容的自动备份
namespace Storage {
/// 设了才读写。检查工具和测试不设，不碰用户的文件；测试可以换到临时文件夹
void use(const QString &folder);
bool isOn();
QString path(const QString &name);
/// 启动时把用户存的东西交给核心
void load();
/// 把核心里改过的写回磁盘。写不了时返回原因
QString write(Core &core);
extern std::function<bool(const QString &)> toTrash;

/// 自动备份的一份，恢复后按保存仍写回 origin
struct Draft { QString id, origin, name; QByteArray bytes; };
QString keep(const Draft &draft);
void drop(const QString &id);
QVector<Draft> drafts();
}
