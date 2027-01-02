#include "Web.h"

#import <Foundation/Foundation.h>

#include <QMetaObject>
#include <QThread>
#include <algorithm>
#include <memory>
#include <mutex>
#include <unordered_map>

namespace {

// 计算协议默认端口，用于判断同主机跳转
int defaultPortForScheme(NSString *scheme) {
    if ([scheme caseInsensitiveCompare:@"https"] == NSOrderedSame) return 443;
    if ([scheme caseInsensitiveCompare:@"http"] == NSOrderedSame) return 80;
    return -1;
}

int effectivePort(NSURL *url) {
    if (url.port != nil) return url.port.intValue;
    return defaultPortForScheme(url.scheme);
}

// 只允许同一主机跳转，且禁止从 https 降级到 http
bool allowRedirect(NSURL *orig, NSURL *next) {
    if (!orig || !next) return false;
    NSString *os = orig.scheme;
    NSString *ns = next.scheme;
    NSString *oh = orig.host;
    NSString *nh = next.host;
    if (!os || !ns || !oh || !nh) return false;
    bool nextHttp = [ns caseInsensitiveCompare:@"http"] == NSOrderedSame;
    bool nextHttps = [ns caseInsensitiveCompare:@"https"] == NSOrderedSame;
    if (!nextHttp && !nextHttps) return false;
    bool origHttps = [os caseInsensitiveCompare:@"https"] == NSOrderedSame;
    if (origHttps && nextHttp) return false;
    if ([oh caseInsensitiveCompare:nh] != NSOrderedSame) return false;
    int op = effectivePort(orig);
    int np = effectivePort(next);
    if (op == np) return true;
    // 允许同主机从默认 http(80) 升级到默认 https(443)
    return !origHttps && nextHttps && op == 80 && np == 443;
}

QString mapNsError(NSError *err, bool timedOut, bool redirectBlocked) {
    if (redirectBlocked) return QStringLiteral("不允许跨主机跳转");
    if (timedOut) return QStringLiteral("请求超时");
    if (!err) return QStringLiteral("连不上服务器");
    if ([err.domain isEqualToString:NSURLErrorDomain]) {
        switch (err.code) {
        case NSURLErrorTimedOut:
            return QStringLiteral("请求超时");
        case NSURLErrorCancelled:
            return QStringLiteral("已取消");
        case NSURLErrorSecureConnectionFailed:
        case NSURLErrorServerCertificateHasBadDate:
        case NSURLErrorServerCertificateUntrusted:
        case NSURLErrorServerCertificateHasUnknownRoot:
        case NSURLErrorServerCertificateNotYetValid:
        case NSURLErrorClientCertificateRejected:
        case NSURLErrorClientCertificateRequired:
            return QStringLiteral("证书不对");
        case NSURLErrorBadURL:
        case NSURLErrorUnsupportedURL:
            return QStringLiteral("网址无效");
        default:
            return QStringLiteral("连不上服务器");
        }
    }
    return QStringLiteral("连不上服务器");
}

struct ReqState : std::enable_shared_from_this<ReqState> {
    std::mutex mu;
    bool cancelled = false;
    bool finished = false;
    bool timedOut = false;
    bool redirectBlocked = false;
    int idleSec = 0;
    int status = 0;
    QString retryAfter, location;
    qsizetype told = 0; // 上次告诉对方时收到了多少

    QObject *owner = nullptr;
    QThread *ownerThread = nullptr;
    QMetaObject::Connection destroyConn;
    std::function<void(const Web::Reply &)> done;
    std::function<void(const QByteArray &)> progress;
    QByteArray body;

    NSURL *origUrl = nil;
    NSURLSessionDataTask *task = nil;
    dispatch_source_t timer = nil;

    // 必须在持有 mu 时调用
    void stopTimerLocked() {
        if (timer) {
            dispatch_source_cancel(timer);
            timer = nil;
        }
    }

    // 必须在持有 mu 时调用；每次收发有动静就重设空闲超时
    void resetTimerLocked() {
        if (idleSec <= 0 || cancelled || finished) return;
        if (!timer) {
            std::weak_ptr<ReqState> weak = shared_from_this();
            dispatch_source_t src = dispatch_source_create(
                DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0));
            dispatch_source_set_event_handler(src, ^{
                auto self = weak.lock();
                if (!self) return;
                NSURLSessionDataTask *toCancel = nil;
                {
                    std::lock_guard lk(self->mu);
                    if (self->cancelled || self->finished) return;
                    self->timedOut = true;
                    self->stopTimerLocked();
                    toCancel = self->task;
                }
                if (toCancel) [toCancel cancel];
            });
            timer = src;
            dispatch_source_set_timer(
                timer,
                dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(idleSec) * NSEC_PER_SEC),
                DISPATCH_TIME_FOREVER,
                50 * NSEC_PER_MSEC);
            dispatch_resume(timer);
        } else {
            dispatch_source_set_timer(
                timer,
                dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(idleSec) * NSEC_PER_SEC),
                DISPATCH_TIME_FOREVER,
                50 * NSEC_PER_MSEC);
        }
    }

    // 取消请求并停止后续回调
    void cancel(bool ownerDying) {
        NSURLSessionDataTask *toCancel = nil;
        QMetaObject::Connection conn;
        QThread *targetThread = nullptr;
        std::function<void(const Web::Reply &)> dropDone;
        std::function<void(const QByteArray &)> dropProg;
        {
            std::lock_guard lk(mu);
            cancelled = true;
            if (ownerDying) owner = nullptr;
            stopTimerLocked();
            toCancel = task;
            task = nil;
            dropDone = std::move(done);
            dropProg = std::move(progress);
            targetThread = ownerThread;
            if (!ownerDying && QThread::currentThread() == targetThread) {
                conn = std::exchange(destroyConn, {});
            }
        }
        if (conn) QObject::disconnect(conn);
        if (toCancel) [toCancel cancel];
    }

    // 收到增量数据时在 owner 线程回调 progress
    void appendAndNotify(const void *bytes, size_t len) {
        std::lock_guard lk(mu);
        if (cancelled || finished || redirectBlocked) return;
        resetTimerLocked();
        if (len > 0) body.append(static_cast<const char *>(bytes), static_cast<qsizetype>(len));
        if (!progress || !owner || !Web::isWorthTelling(body.size(), told)) return;
        told = body.size();
        QByteArray snap = body;
        auto self = shared_from_this();
        QMetaObject::invokeMethod(owner, [self, snap = std::move(snap)]() {
            std::function<void(const QByteArray &)> cb;
            {
                std::lock_guard lk(self->mu);
                if (self->cancelled) return;
                cb = self->progress;
            }
            if (cb) cb(snap);
        }, Qt::QueuedConnection);
    }

    // 投递最终结果到 owner 线程，保证至多一次
    void finish(Web::Reply reply) {
        std::lock_guard lk(mu);
        if (finished) return;
        finished = true;
        stopTimerLocked();
        task = nil;
        if (cancelled || !owner) {
            done = {};
            progress = {};
            return;
        }
        auto self = shared_from_this();
        QMetaObject::invokeMethod(owner, [self, reply = std::move(reply)]() {
            std::function<void(const Web::Reply &)> cb;
            QMetaObject::Connection conn;
            {
                std::lock_guard lk(self->mu);
                conn = std::exchange(self->destroyConn, {});
                self->progress = {};
                if (self->cancelled) {
                    self->done = {};
                } else {
                    cb = std::move(self->done);
                }
            }
            if (conn) QObject::disconnect(conn);
            if (cb) cb(reply);
        }, Qt::QueuedConnection);
    }
};

} // namespace

@interface WebSessionDelegate : NSObject <NSURLSessionDataDelegate>
@end

@implementation WebSessionDelegate {
    std::mutex _mapMu;
    std::unordered_map<NSUInteger, std::shared_ptr<ReqState>> _tasks;
}

- (void)registerTask:(NSURLSessionDataTask *)task state:(std::shared_ptr<ReqState>)state {
    std::lock_guard lk(_mapMu);
    _tasks[task.taskIdentifier] = std::move(state);
}

- (std::shared_ptr<ReqState>)stateForTask:(NSURLSessionTask *)task remove:(BOOL)remove {
    std::lock_guard lk(_mapMu);
    auto it = _tasks.find(task.taskIdentifier);
    if (it == _tasks.end()) return {};
    auto st = it->second;
    if (remove) _tasks.erase(it);
    return st;
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
   didSendBodyData:(int64_t)bytesSent
    totalBytesSent:(int64_t)totalBytesSent
totalBytesExpectedToSend:(int64_t)totalBytesExpectedToSend {
    (void)session; (void)bytesSent; (void)totalBytesSent; (void)totalBytesExpectedToSend;
    auto st = [self stateForTask:task remove:NO];
    if (!st) return;
    std::lock_guard lk(st->mu);
    st->resetTimerLocked();
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    (void)session; (void)response;
    auto st = [self stateForTask:task remove:NO];
    if (!st) {
        completionHandler(nil);
        return;
    }
    bool ok = false;
    {
        std::lock_guard lk(st->mu);
        if (st->cancelled || st->finished) {
            completionHandler(nil);
            return;
        }
        NSString *rawLoc = response ? [response valueForHTTPHeaderField:@"Location"] : nil;
        NSURL *targetUrl = rawLoc ? [NSURL URLWithString:rawLoc relativeToURL:response.URL ?: st->origUrl] : request.URL;
        ok = allowRedirect(st->origUrl, targetUrl ?: request.URL);
        if (ok) {
            st->resetTimerLocked();
        } else {
            st->redirectBlocked = true;
            NSString *loc = targetUrl ? targetUrl.absoluteString : (rawLoc ?: request.URL.absoluteString);
            st->location = loc ? QString::fromNSString(loc) : QString();
            st->stopTimerLocked();
        }
    }
    if (ok) {
        completionHandler(request);
    } else {
        completionHandler(nil);
        [task cancel];
    }
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    (void)session;
    auto st = [self stateForTask:dataTask remove:NO];
    if (!st) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    bool allow = true;
    {
        std::lock_guard lk(st->mu);
        if (st->cancelled || st->finished || st->redirectBlocked) {
            allow = false;
        } else {
            st->resetTimerLocked();
            if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
                auto *http = static_cast<NSHTTPURLResponse *>(response);
                st->status = static_cast<int>(http.statusCode);
                st->retryAfter = QString::fromNSString([http valueForHTTPHeaderField:@"Retry-After"]);
                if (NSString *loc = [http valueForHTTPHeaderField:@"Location"]) {
                    NSURL *resolved = [NSURL URLWithString:loc relativeToURL:http.URL ?: st->origUrl];
                    st->location = QString::fromNSString(resolved ? resolved.absoluteString : loc);
                } else {
                    st->location.clear();
                }
            }
        }
    }
    completionHandler(allow ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    (void)session;
    auto st = [self stateForTask:dataTask remove:NO];
    if (!st) return;
    st->appendAndNotify(data.bytes, data.length);
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    (void)session;
    auto st = [self stateForTask:task remove:YES];
    if (!st) return;

    Web::Reply reply;
    bool alreadyCancelled = false;
    {
        std::lock_guard lk(st->mu);
        alreadyCancelled = st->cancelled;
        if (!alreadyCancelled) {
            if (st->redirectBlocked) {
                reply.status = 0;
                reply.error = QStringLiteral("不允许跨主机跳转");
                reply.location = st->location;
            } else if (!error) {
                reply.status = st->status;
                reply.body = std::move(st->body);
                reply.retryAfter = st->retryAfter;
                reply.location = st->location;
            } else {
                reply.status = 0;
                reply.error = mapNsError(error, st->timedOut, st->redirectBlocked);
            }
        }
    }
    if (!alreadyCancelled) st->finish(std::move(reply));
}

@end

namespace {

struct SharedSession {
    WebSessionDelegate *delegate = nil;
    NSURLSession *session = nil;

    SharedSession() {
        delegate = [[WebSessionDelegate alloc] init];
        // 无痕配置：不写磁盘缓存、不存 cookie，沿用系统代理与证书验证
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        cfg.HTTPCookieStorage = nil;
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        cfg.HTTPShouldSetCookies = NO;
        cfg.HTTPMaximumConnectionsPerHost = 64;
        cfg.timeoutIntervalForRequest = 86400;
        cfg.timeoutIntervalForResource = 7 * 86400;
        session = [NSURLSession sessionWithConfiguration:cfg delegate:delegate delegateQueue:nil];
    }
};

SharedSession &sharedSession() {
    static SharedSession s;
    return s;
}

class MacRequest final : public Web::Request {
public:
    explicit MacRequest(std::shared_ptr<ReqState> st) : state_(std::move(st)) {}
    ~MacRequest() override {
        if (state_) state_->cancel(false);
    }
private:
    std::shared_ptr<ReqState> state_;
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

    @autoreleasepool {
        auto state = std::make_shared<ReqState>();
        state->idleSec = idle;
        state->owner = owner;
        state->ownerThread = owner ? owner->thread() : nullptr;
        state->done = std::move(done);
        state->progress = std::move(progress);

        if (!owner) {
            state->cancelled = true;
            return std::make_unique<MacRequest>(std::move(state));
        }

        // owner 析构时同步拦截后续投递并取消底层任务
        std::weak_ptr<ReqState> weak = state;
        state->destroyConn = QObject::connect(owner, &QObject::destroyed, [weak]() {
            if (auto s = weak.lock()) s->cancel(true);
        });

        NSString *urlStr = url.toNSString();
        NSURL *nsUrl = [NSURL URLWithString:urlStr];
        bool validScheme = nsUrl && nsUrl.scheme &&
            ([nsUrl.scheme caseInsensitiveCompare:@"http"] == NSOrderedSame ||
             [nsUrl.scheme caseInsensitiveCompare:@"https"] == NSOrderedSame);
        if (!validScheme || nsUrl.host.length == 0) {
            state->finish(Reply{0, {}, QStringLiteral("网址无效")});
            return std::make_unique<MacRequest>(std::move(state));
        }

        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:nsUrl];
        req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        req.HTTPShouldHandleCookies = NO;
        req.timeoutInterval = 86400;
        req.HTTPMethod = body.isEmpty() ? @"GET" : @"POST";

        for (const auto &[k, v] : headers) {
            if (k.isEmpty()) continue;
            NSString *nk = [[NSString alloc] initWithBytes:k.constData() length:k.size() encoding:NSUTF8StringEncoding];
            NSString *nv = [[NSString alloc] initWithBytes:v.constData() length:v.size() encoding:NSUTF8StringEncoding];
            if (nk && nv) [req setValue:nv forHTTPHeaderField:nk];
        }

        if (!body.isEmpty()) {
            req.HTTPBody = [NSData dataWithBytes:body.constData() length:body.size()];
        }

        auto &ss = sharedSession();
        NSURLSessionDataTask *task = [ss.session dataTaskWithRequest:req];
        {
            std::lock_guard lk(state->mu);
            state->origUrl = nsUrl;
            state->task = task;
            state->resetTimerLocked();
        }
        [ss.delegate registerTask:task state:state];
        [task resume];

        return std::make_unique<MacRequest>(std::move(state));
    }
}

} // namespace Web
