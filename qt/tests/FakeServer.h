#pragma once

#include <QByteArray>
#include <QList>
#include <QMap>
#include <QString>

#include <atomic>
#include <chrono>
#include <functional>
#include <mutex>
#include <thread>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
using SockFd = SOCKET;
static constexpr SockFd kInvalidSock = INVALID_SOCKET;
static inline void closeSock(SockFd fd) {
    if (fd != kInvalidSock) closesocket(fd);
}
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
using SockFd = int;
static constexpr SockFd kInvalidSock = -1;
static inline void closeSock(SockFd fd) {
    if (fd != kInvalidSock) ::close(fd);
}
#endif

struct CapturedRequest {
    QByteArray method;
    QByteArray path;
    QMap<QByteArray, QByteArray> headers; // 键统一小写
    QByteArray body;
};

struct FakeResponse {
    int status = 200;
    QByteArray contentType = "application/json";
    QByteArray body;
    int delayMs = 0;
    QByteArray extraHeaders;
};

// 仅监听 127.0.0.1 的简易测试服务器（POSIX / Winsock 双平台可编译）
class LocalServer {
public:
    using Handler = std::function<FakeResponse(const CapturedRequest &, int index)>;

    explicit LocalServer(Handler handler) : handler_(std::move(handler)) {
#ifdef _WIN32
        WSADATA wsa{};
        WSAStartup(MAKEWORD(2, 2), &wsa);
#endif
        listenFd_ = ::socket(AF_INET, SOCK_STREAM, 0);
        int yes = 1;
        ::setsockopt(listenFd_, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char *>(&yes), sizeof(yes));

        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = 0;
        ::bind(listenFd_, reinterpret_cast<sockaddr *>(&addr), sizeof(addr));

        socklen_t len = sizeof(addr);
        ::getsockname(listenFd_, reinterpret_cast<sockaddr *>(&addr), &len);
        port_ = ntohs(addr.sin_port);
        ::listen(listenFd_, 16);

        thread_ = std::thread([this]() { serve(); });
    }

    ~LocalServer() {
        stop_ = true;
        // 主动连一次唤醒 accept
        SockFd wake = ::socket(AF_INET, SOCK_STREAM, 0);
        if (wake != kInvalidSock) {
            sockaddr_in addr{};
            addr.sin_family = AF_INET;
            addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            addr.sin_port = htons(port_);
            ::connect(wake, reinterpret_cast<sockaddr *>(&addr), sizeof(addr));
            closeSock(wake);
        }
        closeSock(listenFd_);
        listenFd_ = kInvalidSock;
        if (thread_.joinable()) thread_.join();
#ifdef _WIN32
        WSACleanup();
#endif
    }

    QString baseUrl() const {
        return QStringLiteral("http://127.0.0.1:%1").arg(port_);
    }

    QList<CapturedRequest> requests() const {
        std::lock_guard lk(mu_);
        return reqs_;
    }

private:
    static bool recvExact(SockFd fd, QByteArray &buf, qsizetype targetSize) {
        char chunk[4096];
        while (buf.size() < targetSize) {
            const auto n = ::recv(fd, chunk, sizeof(chunk), 0);
            if (n <= 0) return false;
            buf.append(chunk, static_cast<qsizetype>(n));
        }
        return true;
    }

    static bool sendAll(SockFd fd, const QByteArray &data) {
        qsizetype sent = 0;
        while (sent < data.size()) {
            const auto n = ::send(fd, data.constData() + sent, static_cast<int>(data.size() - sent), 0);
            if (n <= 0) return false;
            sent += static_cast<qsizetype>(n);
        }
        return true;
    }

    void serve() {
        while (!stop_) {
            SockFd client = ::accept(listenFd_, nullptr, nullptr);
            if (client == kInvalidSock) break;
            if (stop_) {
                closeSock(client);
                break;
            }
            handleClient(client);
            closeSock(client);
        }
    }

    void handleClient(SockFd fd) {
        QByteArray raw;
        char chunk[4096];
        qsizetype headerEnd = -1;
        while ((headerEnd = raw.indexOf("\r\n\r\n")) < 0) {
            const auto n = ::recv(fd, chunk, sizeof(chunk), 0);
            if (n <= 0) return;
            raw.append(chunk, static_cast<qsizetype>(n));
        }

        const QByteArray headerPart = raw.left(headerEnd);
        QByteArray body = raw.mid(headerEnd + 4);
        const QList<QByteArray> lines = headerPart.split('\n');
        if (lines.isEmpty()) return;

        CapturedRequest req;
        const QList<QByteArray> firstLine = lines.first().trimmed().split(' ');
        if (firstLine.size() >= 2) {
            req.method = firstLine[0];
            req.path = firstLine[1];
        }
        qsizetype contentLen = 0;
        for (int i = 1; i < lines.size(); ++i) {
            const QByteArray line = lines[i].trimmed();
            const qsizetype colon = line.indexOf(':');
            if (colon <= 0) continue;
            const QByteArray k = line.left(colon).trimmed().toLower();
            const QByteArray v = line.mid(colon + 1).trimmed();
            req.headers.insert(k, v);
            if (k == "content-length") contentLen = v.toLongLong();
        }
        if (contentLen > 0) {
            recvExact(fd, body, contentLen);
            body.truncate(contentLen);
        }
        req.body = body;

        int idx = 0;
        {
            std::lock_guard lk(mu_);
            idx = static_cast<int>(reqs_.size());
            reqs_.append(req);
        }

        const FakeResponse resp = handler_(req, idx);
        if (resp.delayMs > 0) {
            for (int slept = 0; slept < resp.delayMs && !stop_; slept += 20) {
                std::this_thread::sleep_for(std::chrono::milliseconds(20));
            }
            if (stop_) return;
        }

        const QByteArray wire = "HTTP/1.1 " + QByteArray::number(resp.status) + " OK\r\n"
            + "Content-Type: " + resp.contentType + "\r\n"
            + resp.extraHeaders
            + "Content-Length: " + QByteArray::number(resp.body.size()) + "\r\n"
            + "Connection: close\r\n\r\n"
            + resp.body;
        sendAll(fd, wire);
    }

    Handler handler_;
    SockFd listenFd_ = kInvalidSock;
    uint16_t port_ = 0;
    std::atomic<bool> stop_{false};
    std::thread thread_;
    mutable std::mutex mu_;
    QList<CapturedRequest> reqs_;
};
