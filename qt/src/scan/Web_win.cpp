#include "Web.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <winhttp.h>

#include <QMetaObject>
#include <QUrl>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;

struct WinState;

QString mapWinHttpError(DWORD err) {
    switch (err) {
    case ERROR_WINHTTP_OPERATION_CANCELLED:
        return QStringLiteral("请求已取消");
    case ERROR_WINHTTP_TIMEOUT:
        return QStringLiteral("请求超时");
    case ERROR_WINHTTP_SECURE_FAILURE:
    case ERROR_WINHTTP_SECURE_CERT_DATE_INVALID:
    case ERROR_WINHTTP_SECURE_CERT_CN_INVALID:
    case ERROR_WINHTTP_SECURE_INVALID_CA:
    case ERROR_WINHTTP_SECURE_CERT_REV_FAILED:
    case ERROR_WINHTTP_SECURE_CHANNEL_ERROR:
    case ERROR_WINHTTP_SECURE_INVALID_CERT:
    case ERROR_WINHTTP_SECURE_CERT_REVOKED:
    case ERROR_WINHTTP_SECURE_CERT_WRONG_USAGE:
    case ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED:
        return QStringLiteral("证书无效或安全连接失败");
    case ERROR_WINHTTP_NAME_NOT_RESOLVED:
        return QStringLiteral("无法解析主机名");
    case ERROR_WINHTTP_CANNOT_CONNECT:
    case ERROR_WINHTTP_CONNECTION_ERROR:
    case ERROR_WINHTTP_INCORRECT_HANDLE_STATE:
        return QStringLiteral("无法连接服务器");
    case ERROR_WINHTTP_INVALID_URL:
    case ERROR_WINHTTP_UNRECOGNIZED_SCHEME:
        return QStringLiteral("无效的请求地址");
    default:
        return QStringLiteral("网络请求失败（%1）").arg(static_cast<unsigned long>(err));
    }
}

void onIdleTimeout(const std::shared_ptr<WinState> &st);

// 单线程 idle 超时看门狗，避免并发关闭定时器竞态
class IdleWatchdog {
public:
    static IdleWatchdog &instance() {
        static IdleWatchdog w;
        return w;
    }

    uint64_t nextId() { return ++seq_; }

    void arm(uint64_t id, const std::weak_ptr<WinState> &st, int idleSec) {
        if (idleSec <= 0) return;
        auto dl = Clock::now() + std::chrono::seconds(idleSec);
        {
            std::lock_guard<std::mutex> lk(mu_);
            entries_[id] = Entry{st, dl};
        }
        cv_.notify_one();
    }

    void disarm(uint64_t id) {
        if (!id) return;
        std::lock_guard<std::mutex> lk(mu_);
        entries_.erase(id);
    }

private:
    struct Entry {
        std::weak_ptr<WinState> st;
        Clock::time_point deadline;
    };

    IdleWatchdog() {
        std::thread([this]() { run(); }).detach();
    }

    void run() {
        std::unique_lock<std::mutex> lk(mu_);
        for (;;) {
            if (entries_.empty()) {
                cv_.wait(lk);
                continue;
            }
            auto now = Clock::now();
            auto soonest = Clock::time_point::max();
            std::vector<std::weak_ptr<WinState>> expired;
            for (auto it = entries_.begin(); it != entries_.end();) {
                if (it->second.deadline <= now) {
                    expired.push_back(it->second.st);
                    it = entries_.erase(it);
                } else {
                    if (it->second.deadline < soonest) soonest = it->second.deadline;
                    ++it;
                }
            }
            if (!expired.empty()) {
                lk.unlock();
                for (auto &w : expired) {
                    if (auto s = w.lock()) onIdleTimeout(s);
                }
                lk.lock();
                continue;
            }
            cv_.wait_until(lk, soonest);
        }
    }

    std::atomic<uint64_t> seq_{0};
    std::mutex mu_;
    std::condition_variable cv_;
    std::unordered_map<uint64_t, Entry> entries_;
};

HINTERNET sharedWinHttpSession() {
    static HINTERNET h = []() -> HINTERNET {
        HINTERNET s = WinHttpOpen(L"Web/1.0",
                                  WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                  WINHTTP_NO_PROXY_NAME,
                                  WINHTTP_NO_PROXY_BYPASS,
                                  WINHTTP_FLAG_ASYNC);
        if (!s) {
            s = WinHttpOpen(L"Web/1.0",
                            WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                            WINHTTP_NO_PROXY_NAME,
                            WINHTTP_NO_PROXY_BYPASS,
                            WINHTTP_FLAG_ASYNC);
        }
        return s;
    }();
    return h;
}

struct WinState {
    std::mutex mu;
    std::mutex ownerMu;

    QObject *owner = nullptr;
    QMetaObject::Connection destroyConn;

    std::function<void(const Web::Reply &)> done;
    std::function<void(const QByteArray &)> progress;

    QString origHost;
    bool origHttps = false;
    QUrl currentUrl;
    QList<QPair<QByteArray, QByteArray>> headers;
    QByteArray reqBody;
    qsizetype writeOffset = 0;

    int idle = 0;
    uint64_t timerId = 0;
    int redirectCount = 0;

    bool cancelled = false;
    bool backendDone = false;
    bool deliveredDone = false;

    int status = 0;
    QString retryAfter, location;
    qsizetype told = 0; // 上次告诉对方时收到了多少
    QByteArray respBody;
    std::vector<char> readBuf;

    HINTERNET hConnect = nullptr;
    HINTERNET hRequest = nullptr;
};

template <typename Fn>
void postToOwner(const std::shared_ptr<WinState> &st, Fn &&fn) {
    std::lock_guard<std::mutex> olk(st->ownerMu);
    if (!st->owner) return;
    QMetaObject::invokeMethod(st->owner, std::forward<Fn>(fn), Qt::QueuedConnection);
}

void deliverDone(const std::shared_ptr<WinState> &st, Web::Reply reply) {
    postToOwner(st, [st, reply = std::move(reply)]() {
        std::function<void(const Web::Reply &)> cb;
        QMetaObject::Connection conn;
        {
            std::lock_guard<std::mutex> lk(st->mu);
            if (st->cancelled || st->deliveredDone) return;
            st->deliveredDone = true;
            cb = std::move(st->done);
            st->progress = {};
            conn = st->destroyConn;
            st->destroyConn = {};
        }
        if (conn) QObject::disconnect(conn);
        if (cb) cb(reply);
    });
}

void closeHandles(HINTERNET hReq, HINTERNET hConn) {
    if (hReq) WinHttpCloseHandle(hReq);
    if (hConn) WinHttpCloseHandle(hConn);
}

void failAndFinish(const std::shared_ptr<WinState> &st, const QString &errMsg, const QString &location = {}) {
    HINTERNET hReq = nullptr;
    HINTERNET hConn = nullptr;
    uint64_t tid = 0;
    bool fire = false;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (!st->cancelled && !st->backendDone) {
            st->backendDone = true;
            fire = true;
        }
        hReq = st->hRequest;
        st->hRequest = nullptr;
        hConn = st->hConnect;
        st->hConnect = nullptr;
        tid = st->timerId;
        st->timerId = 0;
    }
    IdleWatchdog::instance().disarm(tid);
    closeHandles(hReq, hConn);
    if (fire) deliverDone(st, Web::Reply{0, {}, errMsg, {}, location});
}

void finishSuccess(const std::shared_ptr<WinState> &st) {
    HINTERNET hReq = nullptr;
    HINTERNET hConn = nullptr;
    uint64_t tid = 0;
    Web::Reply reply;
    bool fire = false;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (!st->cancelled && !st->backendDone) {
            st->backendDone = true;
            fire = true;
            reply.status = st->status;
            reply.body = std::move(st->respBody);
            reply.retryAfter = st->retryAfter;
            reply.location = st->location;
        }
        hReq = st->hRequest;
        st->hRequest = nullptr;
        hConn = st->hConnect;
        st->hConnect = nullptr;
        tid = st->timerId;
        st->timerId = 0;
    }
    IdleWatchdog::instance().disarm(tid);
    closeHandles(hReq, hConn);
    if (fire) deliverDone(st, std::move(reply));
}

void onIdleTimeout(const std::shared_ptr<WinState> &st) {
    failAndFinish(st, QStringLiteral("请求超时"));
}

void cancelState(const std::shared_ptr<WinState> &st) {
    HINTERNET hReq = nullptr;
    HINTERNET hConn = nullptr;
    uint64_t tid = 0;
    QMetaObject::Connection conn;
    std::function<void(const Web::Reply &)> dropDone;
    std::function<void(const QByteArray &)> dropProg;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (st->cancelled) return;
        st->cancelled = true;
        st->backendDone = true;
        hReq = st->hRequest;
        st->hRequest = nullptr;
        hConn = st->hConnect;
        st->hConnect = nullptr;
        tid = st->timerId;
        st->timerId = 0;
        conn = st->destroyConn;
        st->destroyConn = {};
        dropDone = std::move(st->done);
        dropProg = std::move(st->progress);
    }
    IdleWatchdog::instance().disarm(tid);
    closeHandles(hReq, hConn);
    if (conn) QObject::disconnect(conn);
}

bool startAttempt(const std::shared_ptr<WinState> &st);

void writeNextOrReceive(const std::shared_ptr<WinState> &st, HINTERNET hReq) {
    const char *ptr = nullptr;
    DWORD chunkLen = 0;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (st->cancelled || st->backendDone || st->hRequest != hReq) return;
        if (st->writeOffset < st->reqBody.size()) {
            qsizetype remain = st->reqBody.size() - st->writeOffset;
            chunkLen = static_cast<DWORD>(std::min<qsizetype>(remain, 65536));
            ptr = st->reqBody.constData() + st->writeOffset;
        }
    }
    if (chunkLen > 0) {
        if (!WinHttpWriteData(hReq, ptr, chunkLen, nullptr)) {
            failAndFinish(st, mapWinHttpError(GetLastError()));
        }
    } else {
        if (!WinHttpReceiveResponse(hReq, nullptr)) {
            failAndFinish(st, mapWinHttpError(GetLastError()));
        }
    }
}

QString queryLocationHeader(HINTERNET hReq) {
    DWORD bytes = 0;
    WinHttpQueryHeaders(hReq, WINHTTP_QUERY_LOCATION, WINHTTP_HEADER_NAME_BY_INDEX, nullptr, &bytes, WINHTTP_NO_HEADER_INDEX);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || bytes == 0) return {};
    std::wstring buf(bytes / sizeof(wchar_t) + 1, L'\0');
    if (!WinHttpQueryHeaders(hReq, WINHTTP_QUERY_LOCATION, WINHTTP_HEADER_NAME_BY_INDEX, buf.data(), &bytes, WINHTTP_NO_HEADER_INDEX)) {
        return {};
    }
    return QString::fromWCharArray(buf.c_str());
}

void CALLBACK winHttpCallback(HINTERNET hInternet,
                              DWORD_PTR dwContext,
                              DWORD dwInternetStatus,
                              LPVOID lpvStatusInformation,
                              DWORD dwStatusInformationLength) {
    auto *holder = reinterpret_cast<std::shared_ptr<WinState> *>(dwContext);
    if (!holder) return;

    // 句柄彻底关闭后再释放上下文，避免取消与回调并发 UAF
    if (dwInternetStatus == WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING) {
        delete holder;
        return;
    }

    auto st = *holder;
    uint64_t tid = 0;
    int idleSec = 0;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (st->cancelled || st->backendDone || st->hRequest != hInternet) return;
        tid = st->timerId;
        idleSec = st->idle;
    }
    if (tid && idleSec > 0) {
        IdleWatchdog::instance().arm(tid, st, idleSec);
    }

    switch (dwInternetStatus) {
    case WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE:
        writeNextOrReceive(st, hInternet);
        break;

    case WINHTTP_CALLBACK_STATUS_WRITE_COMPLETE: {
        DWORD written = (lpvStatusInformation && dwStatusInformationLength >= sizeof(DWORD))
                            ? *static_cast<const DWORD *>(lpvStatusInformation)
                            : 0;
        {
            std::lock_guard<std::mutex> lk(st->mu);
            if (st->cancelled || st->backendDone || st->hRequest != hInternet) return;
            st->writeOffset += static_cast<qsizetype>(written);
        }
        writeNextOrReceive(st, hInternet);
        break;
    }

    case WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE: {
        DWORD code = 0;
        DWORD codeSize = sizeof(code);
        if (!WinHttpQueryHeaders(hInternet,
                                 WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                 WINHTTP_HEADER_NAME_BY_INDEX,
                                 &code,
                                 &codeSize,
                                 WINHTTP_NO_HEADER_INDEX)) {
            failAndFinish(st, mapWinHttpError(GetLastError()));
            return;
        }

        // 只跟随同一主机跳转，且不允许 HTTPS 降级到 HTTP
        bool isRedir = (code == 301 || code == 302 || code == 303 || code == 307 || code == 308);
        if (isRedir) {
            QString loc = queryLocationHeader(hInternet);
            if (!loc.isEmpty()) {
                QUrl nextUrl;
                bool allowRedir = false;
                bool blockedRedir = false;
                {
                    std::lock_guard<std::mutex> lk(st->mu);
                    if (st->cancelled || st->backendDone || st->hRequest != hInternet) return;
                    nextUrl = st->currentUrl.resolved(QUrl(loc));
                    QString nextHost = nextUrl.host().toLower();
                    QString nextScheme = nextUrl.scheme().toLower();
                    bool validScheme = (nextScheme == QStringLiteral("http") || nextScheme == QStringLiteral("https"));
                    bool sameHost = !nextHost.isEmpty() && nextHost == st->origHost;
                    bool downgrade = st->origHttps && nextScheme == QStringLiteral("http");
                    int origPort = st->currentUrl.port(st->origHttps ? 443 : 80);
                    bool nextHttps = (nextScheme == QStringLiteral("https"));
                    int nextPort = nextUrl.port(nextHttps ? 443 : 80);
                    bool samePortOrUpgrade = (origPort == nextPort) || (!st->origHttps && nextHttps && origPort == 80 && nextPort == 443);
                    if (nextUrl.isValid() && validScheme && sameHost && !downgrade && samePortOrUpgrade && st->redirectCount < 10) {
                        allowRedir = true;
                        ++st->redirectCount;
                        st->currentUrl = nextUrl;
                        st->writeOffset = 0;
                        if (code == 301 || code == 302 || code == 303) {
                            st->reqBody.clear();
                        }
                    } else {
                        blockedRedir = true;
                    }
                }
                if (blockedRedir) {
                    failAndFinish(st, QStringLiteral("不允许跨主机跳转"), nextUrl.isValid() ? QString::fromLatin1(nextUrl.toEncoded()) : loc);
                    return;
                }
                if (allowRedir) {
                    if (!startAttempt(st)) {
                        failAndFinish(st, QStringLiteral("无法连接服务器"));
                    }
                    return;
                }
            }
        }

        wchar_t retry[128]{};
        DWORD retryBytes = sizeof(retry);
        const bool hasRetry = WinHttpQueryHeaders(hInternet, WINHTTP_QUERY_CUSTOM, L"Retry-After",
                                                  retry, &retryBytes, WINHTTP_NO_HEADER_INDEX);
        const QString loc = queryLocationHeader(hInternet);
        {
            std::lock_guard<std::mutex> lk(st->mu);
            if (st->cancelled || st->backendDone || st->hRequest != hInternet) return;
            st->status = static_cast<int>(code);
            st->retryAfter = hasRetry ? QString::fromWCharArray(retry) : QString();
            st->location = loc.isEmpty() ? QString() : QString::fromLatin1(st->currentUrl.resolved(QUrl(loc)).toEncoded());
        }
        if (!WinHttpQueryDataAvailable(hInternet, nullptr)) {
            failAndFinish(st, mapWinHttpError(GetLastError()));
        }
        break;
    }

    case WINHTTP_CALLBACK_STATUS_DATA_AVAILABLE: {
        DWORD avail = (lpvStatusInformation && dwStatusInformationLength >= sizeof(DWORD))
                          ? *static_cast<const DWORD *>(lpvStatusInformation)
                          : 0;
        if (avail == 0) {
            finishSuccess(st);
            return;
        }
        DWORD toRead = std::min<DWORD>(avail, 65536);
        char *dst = nullptr;
        {
            std::lock_guard<std::mutex> lk(st->mu);
            if (st->cancelled || st->backendDone || st->hRequest != hInternet) return;
            if (st->readBuf.size() < toRead) st->readBuf.resize(toRead);
            dst = st->readBuf.data();
        }
        if (!WinHttpReadData(hInternet, dst, toRead, nullptr)) {
            failAndFinish(st, mapWinHttpError(GetLastError()));
        }
        break;
    }

    case WINHTTP_CALLBACK_STATUS_READ_COMPLETE: {
        if (dwStatusInformationLength == 0) {
            finishSuccess(st);
            return;
        }
        QByteArray snapshot;
        bool hasProgress = false;
        {
            std::lock_guard<std::mutex> lk(st->mu);
            if (st->cancelled || st->backendDone || st->hRequest != hInternet) return;
            st->respBody.append(static_cast<const char *>(lpvStatusInformation),
                                static_cast<qsizetype>(dwStatusInformationLength));
            if (st->progress && Web::isWorthTelling(st->respBody.size(), st->told)) {
                st->told = st->respBody.size();
                snapshot = st->respBody;
                hasProgress = true;
            }
        }
        if (hasProgress) {
            postToOwner(st, [st, snap = std::move(snapshot)]() {
                std::function<void(const QByteArray &)> cb;
                {
                    std::lock_guard<std::mutex> lk(st->mu);
                    if (st->cancelled || st->deliveredDone || !st->progress) return;
                    cb = st->progress;
                }
                cb(snap);
            });
        }
        if (!WinHttpQueryDataAvailable(hInternet, nullptr)) {
            failAndFinish(st, mapWinHttpError(GetLastError()));
        }
        break;
    }

    case WINHTTP_CALLBACK_STATUS_REQUEST_ERROR: {
        DWORD err = ERROR_WINHTTP_CONNECTION_ERROR;
        if (lpvStatusInformation && dwStatusInformationLength >= sizeof(WINHTTP_ASYNC_RESULT)) {
            err = static_cast<const WINHTTP_ASYNC_RESULT *>(lpvStatusInformation)->dwError;
        }
        failAndFinish(st, mapWinHttpError(err));
        break;
    }

    default:
        break;
    }
}

bool startAttempt(const std::shared_ptr<WinState> &st) {
    HINTERNET hSession = sharedWinHttpSession();
    if (!hSession) return false;

    QUrl url;
    QList<QPair<QByteArray, QByteArray>> hdrs;
    DWORD bodyLen = 0;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (st->cancelled || st->backendDone) return false;
        url = st->currentUrl;
        hdrs = st->headers;
        bodyLen = static_cast<DWORD>(st->reqBody.size());
    }

    bool isHttps = (url.scheme().toLower() == QStringLiteral("https"));
    int port = url.port(isHttps ? INTERNET_DEFAULT_HTTPS_PORT : INTERNET_DEFAULT_HTTP_PORT);
    std::wstring hostW = url.host().toStdWString();

    QByteArray path = url.path(QUrl::FullyEncoded).toUtf8();
    if (path.isEmpty()) path = "/";
    QByteArray query = url.query(QUrl::FullyEncoded).toUtf8();
    if (!query.isEmpty()) {
        path.append('?');
        path.append(query);
    }
    std::wstring targetW = QString::fromUtf8(path).toStdWString();
    LPCWSTR methodW = (bodyLen == 0) ? L"GET" : L"POST";

    HINTERNET hConn = WinHttpConnect(hSession, hostW.c_str(), static_cast<INTERNET_PORT>(port), 0);
    if (!hConn) return false;

    DWORD flags = isHttps ? WINHTTP_FLAG_SECURE : 0;
    HINTERNET hReq = WinHttpOpenRequest(hConn,
                                        methodW,
                                        targetW.c_str(),
                                        nullptr,
                                        WINHTTP_NO_REFERER,
                                        WINHTTP_DEFAULT_ACCEPT_TYPES,
                                        flags);
    if (!hReq) {
        WinHttpCloseHandle(hConn);
        return false;
    }

    DWORD redir = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
    WinHttpSetOption(hReq, WINHTTP_OPTION_REDIRECT_POLICY, &redir, sizeof(redir));

    DWORD decomp = WINHTTP_DECOMPRESSION_FLAG_ALL;
    WinHttpSetOption(hReq, WINHTTP_OPTION_DECOMPRESSION, &decomp, sizeof(decomp));

    DWORD disableFeat = WINHTTP_DISABLE_COOKIES;
    WinHttpSetOption(hReq, WINHTTP_OPTION_DISABLE_FEATURE, &disableFeat, sizeof(disableFeat));

    for (const auto &kv : hdrs) {
        // 301/302/303 跳转转为 GET 后不带 Content-Length/Content-Type
        if (bodyLen == 0) {
            QByteArray lk = kv.first.toLower();
            if (lk == "content-length" || lk == "content-type") continue;
        }
        QString line = QString::fromUtf8(kv.first) + QStringLiteral(": ") + QString::fromUtf8(kv.second) + QStringLiteral("\r\n");
        std::wstring lineW = line.toStdWString();
        WinHttpAddRequestHeaders(hReq, lineW.c_str(), static_cast<DWORD>(lineW.size()), WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);
    }

    auto *ctxHolder = new std::shared_ptr<WinState>(st);
    DWORD_PTR ctxVal = reinterpret_cast<DWORD_PTR>(ctxHolder);
    if (!WinHttpSetOption(hReq, WINHTTP_OPTION_CONTEXT_VALUE, &ctxVal, sizeof(ctxVal))) {
        delete ctxHolder;
        closeHandles(hReq, hConn);
        return false;
    }

    if (WinHttpSetStatusCallback(hReq, winHttpCallback, WINHTTP_CALLBACK_FLAG_ALL_NOTIFICATIONS, 0) == WINHTTP_INVALID_STATUS_CALLBACK) {
        delete ctxHolder;
        closeHandles(hReq, hConn);
        return false;
    }

    // 回调已挂上，此后关闭 hReq 将由 HANDLE_CLOSING 负责释放 ctxHolder
    HINTERNET oldReq = nullptr;
    HINTERNET oldConn = nullptr;
    uint64_t tid = 0;
    int idleSec = 0;
    {
        std::lock_guard<std::mutex> lk(st->mu);
        if (st->cancelled || st->backendDone) {
            closeHandles(hReq, hConn);
            return false;
        }
        oldReq = st->hRequest;
        oldConn = st->hConnect;
        st->hRequest = hReq;
        st->hConnect = hConn;
        if (st->idle > 0 && st->timerId == 0) {
            st->timerId = IdleWatchdog::instance().nextId();
        }
        tid = st->timerId;
        idleSec = st->idle;
    }
    closeHandles(oldReq, oldConn);
    if (tid && idleSec > 0) {
        IdleWatchdog::instance().arm(tid, st, idleSec);
    }

    if (!WinHttpSendRequest(hReq,
                            WINHTTP_NO_ADDITIONAL_HEADERS,
                            0,
                            WINHTTP_NO_REQUEST_DATA,
                            0,
                            bodyLen,
                            ctxVal)) {
        DWORD err = GetLastError();
        failAndFinish(st, mapWinHttpError(err));
        return true; // 错误已上报
    }
    return true;
}

class WinRequest final : public Web::Request {
public:
    explicit WinRequest(std::shared_ptr<WinState> st) : st_(std::move(st)) {}
    ~WinRequest() override {
        if (st_) cancelState(st_);
    }

private:
    std::shared_ptr<WinState> st_;
};

} // namespace

namespace Web {

std::unique_ptr<Request> send(
    const QString &url,
    const QList<QPair<QByteArray, QByteArray>> &headers,
    const QByteArray &body,
    int idle,
    QObject *owner,
    std::function<void(const Reply &)> done,
    std::function<void(const QByteArray &)> progress) {
    auto st = std::make_shared<WinState>();
    st->owner = owner;
    st->done = std::move(done);
    st->progress = std::move(progress);
    st->headers = headers;
    st->reqBody = body;
    st->idle = idle;

    if (!owner) {
        return std::make_unique<WinRequest>(st);
    }

    std::weak_ptr<WinState> weakSt = st;
    st->destroyConn = QObject::connect(owner, &QObject::destroyed, owner, [weakSt]() {
        if (auto s = weakSt.lock()) {
            {
                std::lock_guard<std::mutex> olk(s->ownerMu);
                s->owner = nullptr;
            }
            cancelState(s);
        }
    }, Qt::DirectConnection);

    QUrl parsed(url);
    QString scheme = parsed.scheme().toLower();
    if (!parsed.isValid() || (scheme != QStringLiteral("http") && scheme != QStringLiteral("https")) || parsed.host().isEmpty()) {
        deliverDone(st, Reply{0, {}, QStringLiteral("无效的请求地址")});
        return std::make_unique<WinRequest>(st);
    }

    st->origHost = parsed.host().toLower();
    st->origHttps = (scheme == QStringLiteral("https"));
    st->currentUrl = parsed;

    if (!startAttempt(st)) {
        failAndFinish(st, QStringLiteral("无法连接服务器"));
    }
    return std::make_unique<WinRequest>(st);
}

} // namespace Web
