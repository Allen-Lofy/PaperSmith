#include "PdfPages.h"
#include "Web.h"

#include <QCoreApplication>
#include <QEventLoop>
#include <QFile>
#include <QTemporaryDir>
#include <QTest>
#include "Wine.h"
#include <QThread>
#include <QTimer>

#include <atomic>
#include <chrono>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
using SockFd = SOCKET;
constexpr SockFd kInvalidSock = INVALID_SOCKET;
static void closeSock(SockFd s) { closesocket(s); }
static int sendChunk(SockFd s, const char *p, int n) { return send(s, p, n, 0); }
#else
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <unistd.h>
using SockFd = int;
constexpr SockFd kInvalidSock = -1;
static void closeSock(SockFd s) { close(s); }
static int sendChunk(SockFd s, const char *p, int n) {
#ifdef MSG_NOSIGNAL
    return static_cast<int>(send(s, p, static_cast<size_t>(n), MSG_NOSIGNAL));
#else
    return static_cast<int>(send(s, p, static_cast<size_t>(n), 0));
#endif
}
#endif

namespace {

bool sendAll(SockFd s, const char *data, size_t len) {
    size_t off = 0;
    while (off < len) {
        int n = sendChunk(s, data + off, static_cast<int>(std::min<size_t>(len - off, 65536)));
        if (n <= 0) return false;
        off += static_cast<size_t>(n);
    }
    return true;
}

bool sendStr(SockFd s, const std::string &str) {
    return sendAll(s, str.data(), str.size());
}

// 本地 127.0.0.1 测试 HTTP 服务器
class LocalServer {
public:
    LocalServer() {
#ifdef _WIN32
        WSADATA wsa{};
        WSAStartup(MAKEWORD(2, 2), &wsa);
#else
        signal(SIGPIPE, SIG_IGN);
#endif
        listenFd_ = socket(AF_INET, SOCK_STREAM, 0);
        int yes = 1;
        setsockopt(listenFd_, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char *>(&yes), sizeof(yes));

        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = 0;
        if (bind(listenFd_, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) != 0) return;
        socklen_t len = sizeof(addr);
        getsockname(listenFd_, reinterpret_cast<sockaddr *>(&addr), &len);
        port_ = ntohs(addr.sin_port);
        listen(listenFd_, 64);

        acceptThread_ = std::thread([this]() { acceptLoop(); });
    }

    ~LocalServer() {
        stop_.store(true);
        if (listenFd_ != kInvalidSock) {
#ifdef _WIN32
            shutdown(listenFd_, SD_BOTH);
#else
            shutdown(listenFd_, SHUT_RDWR);
#endif
            closeSock(listenFd_);
            listenFd_ = kInvalidSock;
        }
        if (acceptThread_.joinable()) acceptThread_.join();
        std::vector<std::thread> toJoin;
        {
            std::lock_guard lk(mu_);
            toJoin.swap(workers_);
        }
        for (auto &t : toJoin) {
            if (t.joinable()) t.join();
        }
#ifdef _WIN32
        WSACleanup();
#endif
    }

    uint16_t port() const { return port_; }
    QString url(const QString &path) const {
        return QStringLiteral("http://127.0.0.1:%1%2").arg(port_).arg(path);
    }

    std::atomic<int> forbiddenHits{0};

private:
    void acceptLoop() {
        while (!stop_.load()) {
            sockaddr_in peer{};
            socklen_t plen = sizeof(peer);
            SockFd client = accept(listenFd_, reinterpret_cast<sockaddr *>(&peer), &plen);
            if (client == kInvalidSock) break;
#ifdef SO_NOSIGPIPE
            int one = 1;
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
            std::lock_guard lk(mu_);
            workers_.emplace_back([this, client]() { handleClient(client); });
        }
    }

    void handleClient(SockFd c) {
        std::string buf;
        char tmp[8192];
        size_t hdrEnd = std::string::npos;
        while (hdrEnd == std::string::npos) {
            int n = recv(c, tmp, sizeof(tmp), 0);
            if (n <= 0) { closeSock(c); return; }
            buf.append(tmp, static_cast<size_t>(n));
            hdrEnd = buf.find("\r\n\r\n");
            if (buf.size() > 65536) { closeSock(c); return; }
        }

        std::string head = buf.substr(0, hdrEnd);
        size_t sp1 = head.find(' ');
        size_t sp2 = (sp1 == std::string::npos) ? std::string::npos : head.find(' ', sp1 + 1);
        std::string method = (sp1 == std::string::npos) ? "" : head.substr(0, sp1);
        std::string path = (sp1 == std::string::npos || sp2 == std::string::npos)
            ? "/" : head.substr(sp1 + 1, sp2 - sp1 - 1);

        // 读取 Content-Length 并收完请求体
        size_t contentLen = 0;
        {
            std::string lower = head;
            for (char &ch : lower) if (ch >= 'A' && ch <= 'Z') ch = static_cast<char>(ch - 'A' + 'a');
            size_t pos = lower.find("content-length:");
            if (pos != std::string::npos) {
                pos += 15;
                while (pos < lower.size() && (lower[pos] == ' ' || lower[pos] == '\t')) ++pos;
                contentLen = std::strtoull(lower.c_str() + pos, nullptr, 10);
            }
        }

        size_t bodyStart = hdrEnd + 4;
        uint64_t bodySum = 0;
        size_t bodyGot = 0;
        if (buf.size() > bodyStart) {
            size_t take = std::min(contentLen, buf.size() - bodyStart);
            for (size_t i = 0; i < take; ++i) {
                bodySum += static_cast<unsigned char>(buf[bodyStart + i]);
            }
            bodyGot = take;
        }
        while (bodyGot < contentLen) {
            int n = recv(c, tmp, sizeof(tmp), 0);
            if (n <= 0) { closeSock(c); return; }
            size_t take = std::min(contentLen - bodyGot, static_cast<size_t>(n));
            for (size_t i = 0; i < take; ++i) {
                bodySum += static_cast<unsigned char>(tmp[i]);
            }
            bodyGot += take;
        }

        if (path == "/hello") {
            std::string body = "你好世界";
            sendStr(c, "HTTP/1.1 200 OK\r\nContent-Length: " + std::to_string(body.size()) +
                       "\r\nConnection: close\r\n\r\n" + body);
        } else if (path == "/gzip") {
            // "gzip-ok-你好世界" 的标准 gzip 压缩数据
            static const unsigned char kGz[] = {
                0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xff,
                0x4b, 0xaf, 0xca, 0x2c, 0xd0, 0xcd, 0xcf, 0xd6, 0x7d, 0xb2,
                0x77, 0xc1, 0xd3, 0xa5, 0x7b, 0x9f, 0xec, 0x98, 0xf6, 0x7c,
                0x6a, 0x0f, 0x00, 0x3c, 0x98, 0xe0, 0x54, 0x14, 0x00, 0x00, 0x00
            };
            std::string hdr = "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: " +
                              std::to_string(sizeof(kGz)) + "\r\nConnection: close\r\n\r\n";
            sendStr(c, hdr);
            sendAll(c, reinterpret_cast<const char *>(kGz), sizeof(kGz));
        } else if (path == "/upload" && method == "POST") {
            std::string body = "len=" + std::to_string(bodyGot) + ";sum=" + std::to_string(bodySum);
            sendStr(c, "HTTP/1.1 200 OK\r\nContent-Length: " + std::to_string(body.size()) +
                       "\r\nConnection: close\r\n\r\n" + body);
        } else if (path == "/chunked") {
            sendStr(c, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
            // 5 段每段隔 450ms，总时长约 2.25s，超过 idle=1s 但持续有动静不应超时
            for (int i = 1; i <= 5 && !stop_.load(); ++i) {
                std::string part = "chunk-" + std::to_string(i) + ";";
                char hexLen[32];
                std::snprintf(hexLen, sizeof(hexLen), "%zx\r\n", part.size());
                if (!sendStr(c, std::string(hexLen) + part + "\r\n")) break;
                if (i < 5) std::this_thread::sleep_for(std::chrono::milliseconds(450));
            }
            sendStr(c, "0\r\n\r\n");
        } else if (path == "/idle") {
            sendStr(c, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
            // 一直静默等待，触发客户端空闲超时
            for (int i = 0; i < 40 && !stop_.load(); ++i) {
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            }
        } else if (path == "/notfound") {
            std::string body = "not-found-body";
            sendStr(c, "HTTP/1.1 404 Not Found\r\nContent-Length: " + std::to_string(body.size()) +
                       "\r\nConnection: close\r\n\r\n" + body);
        } else if (path == "/err500") {
            std::string body = "server-boom";
            sendStr(c, "HTTP/1.1 500 Internal Server Error\r\nContent-Length: " + std::to_string(body.size()) +
                       "\r\nConnection: close\r\n\r\n" + body);
        } else if (path == "/redir-same") {
            sendStr(c, "HTTP/1.1 302 Found\r\nLocation: /hello\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        } else if (path == "/redir-other") {
            std::string loc = "http://localhost:" + std::to_string(port_) + "/forbidden";
            sendStr(c, "HTTP/1.1 302 Found\r\nLocation: " + loc +
                       "\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        } else if (path == "/redir-https") {
            sendStr(c, "HTTP/1.1 302 Found\r\nLocation: https://objects.githubusercontent.com/test.zip\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        } else if (path == "/forbidden") {
            forbiddenHits.fetch_add(1);
            sendStr(c, "HTTP/1.1 200 OK\r\nContent-Length: 3\r\nConnection: close\r\n\r\nbad");
        } else if (path == "/slow") {
            sendStr(c, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n");
            sendStr(c, "5\r\nfirst\r\n");
            for (int i = 0; i < 40 && !stop_.load(); ++i) {
                std::this_thread::sleep_for(std::chrono::milliseconds(100));
            }
            sendStr(c, "4\r\nlast\r\n0\r\n\r\n");
        } else if (path.rfind("/conc/", 0) == 0) {
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
            std::string body = "ok-" + path.substr(6);
            sendStr(c, "HTTP/1.1 200 OK\r\nContent-Length: " + std::to_string(body.size()) +
                       "\r\nConnection: close\r\n\r\n" + body);
        } else {
            sendStr(c, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        }
        closeSock(c);
    }

    SockFd listenFd_ = kInvalidSock;
    uint16_t port_ = 0;
    std::atomic<bool> stop_{false};
    std::mutex mu_;
    std::vector<std::thread> workers_;
    std::thread acceptThread_;
};

// 构造合法的极简 PDF（含精确 xref 偏移，支持自定义页面尺寸、旋转、裁剪框与加密字典）
struct PdfPageSpec {
    double mw = 200;
    double mh = 400;
    bool hasCrop = false;
    double cx0 = 0, cy0 = 0, cx1 = 0, cy1 = 0;
    int rotate = 0;
    QByteArray content;
};

QByteArray buildPdf(const std::vector<PdfPageSpec> &pages, bool encrypted = false) {
    QByteArray out = "%PDF-1.4\n";
    std::vector<int> offsets(1, 0);
    auto addObj = [&](const QByteArray &body) -> int {
        int id = static_cast<int>(offsets.size());
        offsets.push_back(static_cast<int>(out.size()));
        out += QByteArray::number(id) + " 0 obj\n" + body + "\nendobj\n";
        return id;
    };

    // 预留 1: Catalog, 2: Pages
    offsets.resize(3, 0);
    std::vector<int> pageIds;
    std::vector<QByteArray> pageObjs;

    for (const auto &p : pages) {
        QByteArray streamObj = "<< /Length " + QByteArray::number(p.content.size()) + " >>\nstream\n" +
                               p.content + "\nendstream";
        int contentId = addObj(streamObj);

        QByteArray dict = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 " +
                          QByteArray::number(p.mw) + " " + QByteArray::number(p.mh) + "]";
        if (p.hasCrop) {
            dict += " /CropBox [" + QByteArray::number(p.cx0) + " " + QByteArray::number(p.cy0) + " " +
                    QByteArray::number(p.cx1) + " " + QByteArray::number(p.cy1) + "]";
        }
        if (p.rotate != 0) {
            dict += " /Rotate " + QByteArray::number(p.rotate);
        }
        dict += " /Contents " + QByteArray::number(contentId) + " 0 R >>";
        int pageId = addObj(dict);
        pageIds.push_back(pageId);
    }

    int encryptId = 0;
    if (encrypted) {
        // 标准 R2 加密（用户密码 "secret123"，空密码无法解锁）
        encryptId = addObj(
            "<< /Filter /Standard /V 1 /R 2 /P -4 "
            "/O <cfdff785142d7a942fb9e79c1964e60c686dd162b1e20c50720a49dd4adb4cdd> "
            "/U <0c41ccc6c56d7a9b33e26cae61e942d41190540a7a801364ebf60e34376aab36> >>");
    }

    offsets[1] = static_cast<int>(out.size());
    out += "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n";

    QByteArray kids;
    for (int id : pageIds) kids += QByteArray::number(id) + " 0 R ";
    offsets[2] = static_cast<int>(out.size());
    out += "2 0 obj\n<< /Type /Pages /Kids [ " + kids + "] /Count " +
           QByteArray::number(static_cast<int>(pageIds.size())) + " >>\nendobj\n";

    int xrefPos = static_cast<int>(out.size());
    out += "xref\n0 " + QByteArray::number(static_cast<int>(offsets.size())) + "\n";
    out += "0000000000 65535 f \n";
    for (size_t i = 1; i < offsets.size(); ++i) {
        char line[32];
        std::snprintf(line, sizeof(line), "%010d 00000 n \n", offsets[i]);
        out += line;
    }

    out += "trailer\n<< /Size " + QByteArray::number(static_cast<int>(offsets.size())) + " /Root 1 0 R";
    if (encrypted) {
        out += " /Encrypt " + QByteArray::number(encryptId) +
               " 0 R /ID [<0123456789abcdef0123456789abcdef> <0123456789abcdef0123456789abcdef>]";
    }
    out += " >>\nstartxref\n" + QByteArray::number(xrefPos) + "\n%%EOF\n";
    return out;
}

QString writeTempFile(const QTemporaryDir &dir, const QString &name, const QByteArray &data) {
    QString path = dir.filePath(name);
    QFile f(path);
    if (f.open(QIODevice::WriteOnly)) {
        f.write(data);
        f.close();
    }
    return path;
}

} // namespace

class WebTests : public QObject {
    Q_OBJECT

private slots:
    void initTestCase() {
        server_ = std::make_unique<LocalServer>();
        QVERIFY(server_->port() != 0);
        QVERIFY(tmpDir_.isValid());
    }

    void cleanupTestCase() {
        server_.reset();
    }

    void webGetAndGzip() {
        QObject owner;
        Web::Reply got;
        bool called = false;
        QEventLoop loop;
        auto req = Web::send(
            server_->url(QStringLiteral("/hello")),
            {{"X-Test", "1"}},
            {},
            5,
            &owner,
            [&](const Web::Reply &r) {
                got = r;
                called = true;
                QCOMPARE(QThread::currentThread(), owner.thread());
                loop.quit();
            });
        QTimer::singleShot(5000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(called);
        QCOMPARE(got.status, 200);
        QVERIFY(got.error.isEmpty());
        QCOMPARE(got.body, QByteArray("你好世界"));

        // gzip 响应自动解压
        Web::Reply gzGot;
        bool gzCalled = false;
        auto req2 = Web::send(
            server_->url(QStringLiteral("/gzip")),
            {},
            {},
            5,
            &owner,
            [&](const Web::Reply &r) {
                gzGot = r;
                gzCalled = true;
                loop.quit();
            });
        QTimer::singleShot(5000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(gzCalled);
        QCOMPARE(gzGot.status, 200);
        QVERIFY(gzGot.error.isEmpty());
        QCOMPARE(gzGot.body, QByteArray("gzip-ok-你好世界"));
    }

    void webPostLargeBody() {
        // 10 MB 请求体
        constexpr qsizetype kSize = 10 * 1024 * 1024;
        QByteArray big(kSize, Qt::Uninitialized);
        uint64_t expectedSum = 0;
        for (qsizetype i = 0; i < kSize; ++i) {
            unsigned char b = static_cast<unsigned char>((i * 31 + 7) & 0xFF);
            big[i] = static_cast<char>(b);
            expectedSum += b;
        }

        QObject owner;
        Web::Reply got;
        bool called = false;
        QEventLoop loop;
        auto req = Web::send(
            server_->url(QStringLiteral("/upload")),
            {{"Content-Type", "application/octet-stream"}},
            big,
            10,
            &owner,
            [&](const Web::Reply &r) {
                got = r;
                called = true;
                loop.quit();
            });
        QTimer::singleShot(15000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(called);
        QCOMPARE(got.status, 200);
        QVERIFY(got.error.isEmpty());
        QByteArray expected = "len=" + QByteArray::number(kSize) + ";sum=" + QByteArray::number(expectedSum);
        QCOMPARE(got.body, expected);
    }

    void webChunkedSlowWithProgress() {
        QObject owner;
        Web::Reply got;
        bool called = false;
        int progCount = 0;
        qsizetype lastLen = 0;
        QEventLoop loop;
        // idle=1 秒，服务器每 450ms 发一块共 5 块（总时长 > 2 秒），持续有动静不能超时
        auto req = Web::send(
            server_->url(QStringLiteral("/chunked")),
            {},
            {},
            1,
            &owner,
            [&](const Web::Reply &r) {
                got = r;
                called = true;
                loop.quit();
            },
            [&](const QByteArray &acc) {
                QCOMPARE(QThread::currentThread(), owner.thread());
                QVERIFY(acc.size() >= lastLen);
                lastLen = acc.size();
                ++progCount;
            });
        QTimer::singleShot(8000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(called);
        QCOMPARE(got.status, 200);
        QVERIFY(got.error.isEmpty());
        QCOMPARE(got.body, QByteArray("chunk-1;chunk-2;chunk-3;chunk-4;chunk-5;"));
        QVERIFY(progCount >= 2);
    }

    void webIdleTimeout() {
        if (isWine()) QSKIP("Wine 的联网组件在这里会自己断言失败");
        const QByteArray secret = "TOP-SECRET-KEY-99999";
        QObject owner;
        Web::Reply got;
        bool called = false;
        QEventLoop loop;
        auto req = Web::send(
            server_->url(QStringLiteral("/idle")),
            {{"Authorization", "Bearer " + secret}},
            {},
            1,
            &owner,
            [&](const Web::Reply &r) {
                got = r;
                called = true;
                loop.quit();
            });
        QTimer::singleShot(6000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(called);
        QCOMPARE(got.status, 0);
        QVERIFY(got.error.contains(QStringLiteral("超时")));
        QVERIFY(!got.error.contains(QString::fromUtf8(secret)));
    }

    void webStatus404And500() {
        QObject owner;
        Web::Reply got404, got500;
        bool c1 = false, c2 = false;
        QEventLoop loop;
        auto r1 = Web::send(server_->url(QStringLiteral("/notfound")), {}, {}, 5, &owner, [&](const Web::Reply &r) {
            got404 = r; c1 = true; if (c1 && c2) loop.quit();
        });
        auto r2 = Web::send(server_->url(QStringLiteral("/err500")), {}, {}, 5, &owner, [&](const Web::Reply &r) {
            got500 = r; c2 = true; if (c1 && c2) loop.quit();
        });
        QTimer::singleShot(5000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(c1 && c2);
        QCOMPARE(got404.status, 404);
        QCOMPARE(got404.body, QByteArray("not-found-body"));
        QVERIFY(got404.error.isEmpty());
        QCOMPARE(got500.status, 500);
        QCOMPARE(got500.body, QByteArray("server-boom"));
        QVERIFY(got500.error.isEmpty());
    }

    void webRedirectPolicy() {
        const QByteArray secret = "API-SECRET-XYZ-777";
        QObject owner;
        QEventLoop loop;

        // 同主机跳转允许
        Web::Reply same;
        bool cSame = false;
        auto r1 = Web::send(server_->url(QStringLiteral("/redir-same")), {}, {}, 5, &owner, [&](const Web::Reply &r) {
            same = r; cSame = true; loop.quit();
        });
        QTimer::singleShot(5000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(cSame);
        QCOMPARE(same.status, 200);
        QCOMPARE(same.body, QByteArray("你好世界"));
        QVERIFY(same.location.isEmpty());

        // 跳转到别的主机必须拦截，且不访问目标主机、错误信息不含密钥，并带回 location
        server_->forbiddenHits.store(0);
        Web::Reply cross;
        bool cCross = false;
        auto r2 = Web::send(
            server_->url(QStringLiteral("/redir-other")),
            {{"Authorization", "Bearer " + secret}},
            {},
            5,
            &owner,
            [&](const Web::Reply &r) {
                cross = r; cCross = true; loop.quit();
            });
        QTimer::singleShot(5000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(cCross);
        QCOMPARE(cross.status, 0);
        QVERIFY(!cross.error.isEmpty());
        QVERIFY(!cross.error.contains(QString::fromUtf8(secret)));
        QCOMPARE(cross.location, QStringLiteral("http://localhost:%1/forbidden").arg(server_->port()));
        QCOMPARE(server_->forbiddenHits.load(), 0);

        // 跨主机跳转到 https 地址同样拦截，并把目标地址放进 location
        Web::Reply toHttps;
        bool cHttps = false;
        auto r3 = Web::send(
            server_->url(QStringLiteral("/redir-https")),
            {},
            {},
            5,
            &owner,
            [&](const Web::Reply &r) {
                toHttps = r; cHttps = true; loop.quit();
            });
        QTimer::singleShot(5000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(cHttps);
        QCOMPARE(toHttps.status, 0);
        QVERIFY(!toHttps.error.isEmpty());
        QCOMPARE(toHttps.location, QStringLiteral("https://objects.githubusercontent.com/test.zip"));
    }

    void webConnectRefused() {
        // 找一个当前未监听的本地端口
        SockFd fd = socket(AF_INET, SOCK_STREAM, 0);
        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = 0;
        bind(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr));
        socklen_t len = sizeof(addr);
        getsockname(fd, reinterpret_cast<sockaddr *>(&addr), &len);
        uint16_t deadPort = ntohs(addr.sin_port);
        closeSock(fd);

        const QByteArray secret = "CONN-SECRET-12345";
        QObject owner;
        Web::Reply got;
        bool called = false;
        QEventLoop loop;
        auto req = Web::send(
            QStringLiteral("http://127.0.0.1:%1/ping").arg(deadPort),
            {{"X-Api-Key", secret}},
            {},
            5,
            &owner,
            [&](const Web::Reply &r) {
                got = r; called = true; loop.quit();
            });
        QTimer::singleShot(5000, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(called);
        QCOMPARE(got.status, 0);
        QVERIFY(!got.error.isEmpty());
        QVERIFY(!got.error.contains(QString::fromUtf8(secret)));
    }

    void webCancelMidway() {
        QObject owner;
        bool doneCalled = false;
        bool progGotFirst = false;
        int progAfterCancel = 0;
        bool cancelled = false;
        QEventLoop loop;
        std::unique_ptr<Web::Request> req;
        req = Web::send(
            server_->url(QStringLiteral("/slow")),
            {},
            {},
            5,
            &owner,
            [&](const Web::Reply &) {
                doneCalled = true;
            },
            [&](const QByteArray &) {
                if (cancelled) {
                    ++progAfterCancel;
                } else {
                    progGotFirst = true;
                    cancelled = true;
                    req.reset();
                }
            });
        QTimer::singleShot(600, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(progGotFirst);
        QVERIFY(!doneCalled);
        QCOMPARE(progAfterCancel, 0);
    }

    void webOwnerDestroyedMidway() {
        auto *owner = new QObject();
        bool doneCalled = false;
        int progAfterDelete = 0;
        bool deleted = false;
        QEventLoop loop;
        auto req = Web::send(
            server_->url(QStringLiteral("/slow")),
            {},
            {},
            5,
            owner,
            [&](const Web::Reply &) {
                doneCalled = true;
            },
            [&](const QByteArray &) {
                if (deleted) {
                    ++progAfterDelete;
                } else {
                    deleted = true;
                    delete owner;
                    owner = nullptr;
                }
            });
        QTimer::singleShot(600, &loop, &QEventLoop::quit);
        loop.exec();
        QVERIFY(deleted);
        QVERIFY(!doneCalled);
        QCOMPARE(progAfterDelete, 0);
    }

    void web30Concurrent() {
        constexpr int kCount = 30;
        QObject owner;
        QEventLoop loop;
        std::vector<std::unique_ptr<Web::Request>> reqs;
        std::vector<Web::Reply> replies(kCount);
        int finished = 0;

        for (int i = 0; i < kCount; ++i) {
            reqs.push_back(Web::send(
                server_->url(QStringLiteral("/conc/%1").arg(i)),
                {},
                {},
                10,
                &owner,
                [&, i](const Web::Reply &r) {
                    replies[i] = r;
                    if (++finished == kCount) loop.quit();
                }));
        }
        QTimer::singleShot(10000, &loop, &QEventLoop::quit);
        loop.exec();

        QCOMPARE(finished, kCount);
        for (int i = 0; i < kCount; ++i) {
            QCOMPARE(replies[i].status, 200);
            QVERIFY(replies[i].error.isEmpty());
            QCOMPARE(replies[i].body, QByteArray("ok-") + QByteArray::number(i));
        }
    }

    void pdfPagesBasicAndLayout() {
        if (isWine()) QSKIP("Wine 打不开 PDF");
        // 第 0 页：竖版 200x400，上半画红块
        PdfPageSpec portrait;
        portrait.mw = 200; portrait.mh = 400;
        portrait.content = "1 0 0 rg 0 200 200 200 re f";

        // 第 1 页：横版 400x200，左半画蓝块
        PdfPageSpec landscape;
        landscape.mw = 400; landscape.mh = 200;
        landscape.content = "0 0 1 rg 0 0 200 200 re f";

        // 第 2 页：原竖版 200x400 + 顺时针旋转 90°（变成横版 400x200）
        // 在未旋转坐标的顶部（y=300..400）画纯绿块；顺时针转 90° 后应落到图像右侧
        PdfPageSpec rot90;
        rot90.mw = 200; rot90.mh = 400;
        rot90.rotate = 90;
        rot90.content = "0 1 0 rg 0 300 200 100 re f";

        // 第 3 页：MediaBox 400x400，外部铺红，CropBox [100 100 300 200]（宽 200 高 100）内铺蓝
        PdfPageSpec cropped;
        cropped.mw = 400; cropped.mh = 400;
        cropped.hasCrop = true;
        cropped.cx0 = 100; cropped.cy0 = 100; cropped.cx1 = 300; cropped.cy1 = 200;
        cropped.content = "1 0 0 rg 0 0 400 400 re f 0 0 1 rg 100 100 200 100 re f";

        QString path = writeTempFile(tmpDir_, QStringLiteral("multi.pdf"),
                                     buildPdf({portrait, landscape, rot90, cropped}));
        PdfPages pdf(path);
        QVERIFY2(pdf.error().isEmpty(), qPrintable(pdf.error()));
        QCOMPARE(pdf.count(), 4);

        // 竖版尺寸与白底检查
        QImage p0 = pdf.page(0, 400);
        QCOMPARE(p0.width(), 200);
        QCOMPARE(p0.height(), 400);
        QRgb topPx = p0.pixel(100, 50);
        QRgb botPx = p0.pixel(100, 350);
        QVERIFY(qRed(topPx) > 200 && qGreen(topPx) < 50 && qBlue(topPx) < 50);
        QVERIFY(qRed(botPx) > 240 && qGreen(botPx) > 240 && qBlue(botPx) > 240);

        // 横版尺寸检查
        QImage p1 = pdf.page(1, 300);
        QCOMPARE(p1.width(), 300);
        QCOMPARE(p1.height(), 150);
        QRgb leftPx = p1.pixel(50, 75);
        QVERIFY(qBlue(leftPx) > 200 && qRed(leftPx) < 50);

        // 旋转 90°：竖变横，顶部绿块转到右侧
        QImage p2 = pdf.page(2, 400);
        QCOMPARE(p2.width(), 400);
        QCOMPARE(p2.height(), 200);
        QRgb rightPx = p2.pixel(350, 100);
        QRgb leftWhite = p2.pixel(50, 100);
        QVERIFY(qGreen(rightPx) > 200 && qRed(rightPx) < 50 && qBlue(rightPx) < 50);
        QVERIFY(qRed(leftWhite) > 240 && qGreen(leftWhite) > 240 && qBlue(leftWhite) > 240);

        // 裁剪框：宽高 2:1，且全图都是裁剪框内的蓝色（外部红色被裁掉）
        QImage p3 = pdf.page(3, 200);
        QCOMPARE(p3.width(), 200);
        QCOMPARE(p3.height(), 100);
        QRgb midPx = p3.pixel(100, 50);
        QRgb cornerPx = p3.pixel(5, 5);
        QVERIFY(qBlue(midPx) > 200 && qRed(midPx) < 50);
        QVERIFY(qBlue(cornerPx) > 200 && qRed(cornerPx) < 50);

        // 越界页码返回空图
        QVERIFY(pdf.page(-1, 200).isNull());
        QVERIFY(pdf.page(4, 200).isNull());
        QVERIFY(pdf.page(0, 0).isNull());
    }

    void pdfPagesBadAndEncrypted() {
        if (isWine()) QSKIP("Wine 打不开 PDF");
        QString badPath = writeTempFile(tmpDir_, QStringLiteral("bad.pdf"), "not a valid pdf file");
        PdfPages bad(badPath);
        QCOMPARE(bad.count(), 0);
        QVERIFY(!bad.error().isEmpty());
        QVERIFY(bad.page(0, 200).isNull());

        PdfPages missing(tmpDir_.filePath(QStringLiteral("missing.pdf")));
        QCOMPARE(missing.count(), 0);
        QVERIFY(!missing.error().isEmpty());

        PdfPageSpec simple;
        simple.mw = 200; simple.mh = 200;
        simple.content = "";
        QString encPath = writeTempFile(tmpDir_, QStringLiteral("enc.pdf"), buildPdf({simple}, true));
        PdfPages enc(encPath);
        QCOMPARE(enc.count(), 0);
        QVERIFY2(enc.error().contains(QStringLiteral("加密")) || enc.error().contains(QStringLiteral("密码")),
                 qPrintable(enc.error()));
        QVERIFY(enc.page(0, 200).isNull());
    }

    void pdfPagesBackgroundThread() {
        if (isWine()) QSKIP("Wine 打不开 PDF");
        PdfPageSpec p0{200, 300, false, 0, 0, 0, 0, 0, "1 0 0 rg 0 0 200 300 re f"};
        PdfPageSpec p1{300, 200, false, 0, 0, 0, 0, 0, "0 0 1 rg 0 0 300 200 re f"};
        QString path = writeTempFile(tmpDir_, QStringLiteral("bg.pdf"), buildPdf({p0, p1}));
        PdfPages pdf(path);
        QCOMPARE(pdf.count(), 2);

        QImage img0, img1;
        std::thread t1([&]() { img0 = pdf.page(0, 300); });
        std::thread t2([&]() { img1 = pdf.page(1, 300); });
        t1.join();
        t2.join();

        QCOMPARE(img0.width(), 200);
        QCOMPARE(img0.height(), 300);
        QVERIFY(qRed(img0.pixel(100, 150)) > 200);

        QCOMPARE(img1.width(), 300);
        QCOMPARE(img1.height(), 200);
        QVERIFY(qBlue(img1.pixel(150, 100)) > 200);
    }

private:
    std::unique_ptr<LocalServer> server_;
    QTemporaryDir tmpDir_;
};

QTEST_MAIN(WebTests)
#include "WebTests.moc"
