#include "Storage.h"
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSaveFile>

static QString root;
std::function<bool(const QString &)> Storage::toTrash = [](const QString &path) { return QFile::moveToTrash(path); };
static QByteArray read(const QString &path) { QFile f(path); return f.open(QFile::ReadOnly) ? f.readAll() : QByteArray(); }
/// 成功时返回空
static QString save(const QString &path, const QByteArray &bytes) {
    QDir().mkpath(QFileInfo(path).path());
    QSaveFile f(path);
    return f.open(QFile::WriteOnly) && f.write(bytes) == bytes.size() && f.commit() ? QString() : f.errorString();
}

void Storage::use(const QString &folder) { root = folder; }
bool Storage::isOn() { return !root.isEmpty(); }
QString Storage::path(const QString &name) { return root + "/" + name; }

void Storage::load() {
    if (!isOn()) return;
    // 每个文件夹放一类，文件名就是名字，直接复制文件就能分享
    for (const auto &folder : {"模板", "标题装饰", "样式", "查找", "学案和试卷"}) for (const auto &file : QDir(path(folder)).entryInfoList({"*.json"}, QDir::Files)) {
        const auto json = read(file.filePath());
        edu_config(("user/" + QString(folder) + "/" + file.completeBaseName()).toUtf8().constData(), json.constData(), json.size());
    }
}
QString Storage::write(Core &core) {
    QString problem;
    for (const QJsonValue w : QJsonDocument::fromJson(core.query("writes")).array()) {
        if (!isOn()) continue;
        const auto file = path(w["path"].toString() + ".json");
        if (w["text"].isString()) problem = save(file, w["text"].toString().toUtf8());
        // 删掉的移到废纸篓，还能找回来
        else if (QFile::exists(file) && !toTrash(file)) problem = "没能移到废纸篓";
    }
    return problem;
}

QString Storage::keep(const Draft &d) {
    if (!isOn()) return {};
    const auto file = path("恢复/" + d.id);
    const auto problem = save(file + ".edudoc", d.bytes);
    return problem.isEmpty() ? save(file + ".json", QJsonDocument(QJsonObject{{"origin", d.origin}, {"name", d.name}}).toJson()) : problem;
}
void Storage::drop(const QString &id) { if (isOn()) for (auto kind : {".edudoc", ".json"}) QFile::remove(path("恢复/" + id + kind)); }
QVector<Storage::Draft> Storage::drafts() {
    QVector<Draft> out;
    if (isOn()) for (const auto &file : QDir(path("恢复")).entryInfoList({"*.edudoc"}, QDir::Files, QDir::Name)) {
        const auto about = QJsonDocument::fromJson(read(file.path() + "/" + file.completeBaseName() + ".json")).object();
        out.append({file.completeBaseName(), about["origin"].toString(), about["name"].toString("未命名"), read(file.filePath())});
    }
    return out;
}
