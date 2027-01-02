#pragma once
#include <QByteArray>
#include <QObject>
#include <QPair>
#include <QString>
#include <functional>
#include <memory>

/// 联网发一次请求，用系统自带的：Mac 是 NSURLSession，Windows 是 WinHTTP。证书由系统核对，跟着系统的代理设置走
namespace Web {
/// status 是 0 表示没连上，error 是中文原因（连不上、超时、证书不对、取消了）；跨主机跳转被拦下时 location 是目标地址
struct Reply { int status = 0; QByteArray body; QString error, retryAfter, location; };
/// 放手（析构）就取消，之后不再回调
class Request { public: virtual ~Request() = default; };
/// body 为空发 GET，不空发 POST。idle 是多少秒一点动静都没有就算超时（回复可能要等几分钟，期间服务器会发空行保持连接）。
/// progress 收到一点内容就调，给已收到的全部内容，可以为空。都在 owner 的线程里回调；owner 没了就不回调。
/// 不跟着跳转到别的主机，免得把密钥带过去
/// 每次都给全部内容，所以下载大文件时隔一段才告诉一次，不然复制的量比文件大几百倍
inline bool isWorthTelling(qsizetype size, qsizetype told) { return size < 256 * 1024 || size >= told + told / 32; }
[[nodiscard]] std::unique_ptr<Request> send(const QString &url, const QList<QPair<QByteArray, QByteArray>> &headers, const QByteArray &body, int idle, QObject *owner, std::function<void(const Reply &)> done, std::function<void(const QByteArray &)> progress = {});
}
