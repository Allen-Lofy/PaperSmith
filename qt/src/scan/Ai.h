#pragma once
#include "Web.h"
#include <QImage>
#include <QJsonObject>
#include <QStringList>

/// 识别用的 AI 服务：选哪家、密钥、发一次请求。服务商列表在 ai.json 里，加一家只改数据
namespace Ai {
struct Model { QString id, name; bool seesPictures = false; };
struct Service { QString id, name, url, help; QList<Model> models; bool isAnthropic = false; };
/// 内置的服务商，最后一个是自定义地址
const QList<Service> &services();

/// 设置。存在 file（默认是“应用程序支持/PaperSmith/AI.json”，和旧 PaperSmith 同一个文件、同样的字段），只有自己能读（0600）。密钥不写日志、不进错误信息
struct Settings {
    QString service, url, model, effort, key;
    /// 新放进来的卷子要不要自动写解析、自动重绘配图。不分服务商
    bool solves = false, redraws = false;
    /// 认完后归章节：known 只归到已有的，new 没有合适的就新建，空的不归
    QString sorts;
    /// 界面上只显示末四位
    QString tail() const;
    bool isReady() const { return !key.trimmed().isEmpty() && !url.trimmed().isEmpty() && !model.trimmed().isEmpty(); }
    static Settings load(const QString &file = {});
    static Settings load(const QString &file, const QString &service);
    bool save(const QString &file = {}) const;
    /// GeoSketch 里填过的，能用就拿来；没有返回空的。file 默认是“应用程序支持/GeoSketch/AI.json”
    static Settings fromGeoSketch(const QString &file = {});
};

/// 只拦已知不能看图的模型，手填的模型由服务判断
bool supportsImages(const Settings &settings);

/// 比 effort 高一档的
QString better(const QString &effort);

struct Answer {
    QString text;
    /// 中文原因：密钥不对、余额不足、太频繁、没连上、模型不能看图、回答被截断……
    QString error;
    /// 过一会儿再试可能就好（429、5xx、断网），seconds 是服务器要求等多久，没说是 0
    bool canRetry = false; int seconds = 0;
    qint64 input = 0, output = 0;
    bool isService = false;
};
/// 问一次，附几张图。图按灰度 PNG 发（彩色的图发彩色）。isJson 要求只回 JSON。放手就取消
[[nodiscard]] std::unique_ptr<Web::Request> ask(const Settings &settings, const QString &prompt, const QList<QImage> &pictures, bool isJson, QObject *owner, std::function<void(const Answer &)> done);
/// 试一下密钥和地址对不对，error 为空就是通了
[[nodiscard]] std::unique_ptr<Web::Request> test(const Settings &settings, QObject *owner, std::function<void(const Answer &)> done);
}
