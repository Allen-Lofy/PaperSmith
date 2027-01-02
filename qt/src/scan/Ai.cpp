#include "Ai.h"
#include "../Platform.h"

#include <QBuffer>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMetaObject>
#include <QStandardPaths>
#include <QUrl>
#include <limits>

#ifdef Q_OS_WIN
#include <QSaveFile>
#else
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

// 静态库显式初始化内嵌资源（须在全局命名空间）
static void initAiResources() {
    Q_INIT_RESOURCE(aidata);
}

namespace {

const Ai::Service *findService(const QString &id) {
    for (const auto &s : Ai::services()) {
        if (s.id == id) return &s;
    }
    return nullptr;
}

const Ai::Model *findModel(const Ai::Service *svc, const QString &modelId) {
    if (!svc) return nullptr;
    for (const auto &m : svc->models) {
        if (m.id == modelId) return &m;
    }
    return nullptr;
}

QString appSupportDir() {
#ifdef Q_OS_WIN
    const QString appData = qEnvironmentVariable("APPDATA");
    if (!appData.isEmpty()) return appData;
#endif
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation);
    return dir.isEmpty() ? QDir::homePath() : dir;
}

QString defaultSettingsPath() {
    const QString env = qEnvironmentVariable("EDUPAPER_AI_CONFIG").trimmed();
    if (!env.isEmpty()) return env;
    return Platform::keepOld(appSupportDir() + "/EduPaper/AI.json", appSupportDir() + "/PaperSmith/AI.json");
}

QString defaultGeoSketchPath() {
    QString file;
    for (const auto &app : Platform::sketchApps) if (file = appSupportDir() + "/" + app + "/AI.json"; QFileInfo::exists(file)) break;
    return file;
}

bool readJsonObject(const QString &path, QJsonObject &out) {
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return false;
    QJsonParseError err;
    const QJsonDocument doc = QJsonDocument::fromJson(f.readAll(), &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject()) return false;
    out = doc.object();
    return true;
}

Ai::Settings settingsFromEntry(const QString &svcId, const QJsonObject &entry) {
    Ai::Settings s;
    const Ai::Service *svc = findService(svcId);
    s.service = svc ? svc->id : (svcId.isEmpty() ? QStringLiteral("deepseek") : svcId);
    s.key = entry.value(QStringLiteral("key")).toString().trimmed();
    s.model = entry.value(QStringLiteral("model")).toString().trimmed();
    s.url = entry.value(QStringLiteral("baseURL")).toString().trimmed();
    const QJsonValue eff = entry.value(QStringLiteral("effort"));
    s.effort = eff.toString().trimmed();
    if (s.effort.isEmpty()) s.effort = "low";

    if (svc) {
        if (s.model.isEmpty() && !svc->models.isEmpty()) s.model = svc->models.first().id;
        if (s.url.isEmpty()) s.url = svc->url;
    }
    return s;
}

bool writePrivateAtomic(const QString &path, const QByteArray &data) {
    const QFileInfo fi(path);
    if (!QDir().mkpath(fi.absolutePath())) return false;

#ifdef Q_OS_WIN
    QSaveFile f(path);
    if (!f.open(QIODevice::WriteOnly)) return false;
    if (f.write(data) != data.size()) {
        f.cancelWriting();
        return false;
    }
    return f.commit();
#else
    // 同目录建 0600 临时文件，写完落盘后再 rename 替换
    QByteArray tmpl = QFile::encodeName(fi.absoluteFilePath() + QStringLiteral(".tmp.XXXXXX"));
    const int fd = ::mkstemp(tmpl.data());
    if (fd < 0) return false;
    ::fchmod(fd, 0600);

    qsizetype written = 0;
    while (written < data.size()) {
        const ssize_t n = ::write(fd, data.constData() + written, static_cast<size_t>(data.size() - written));
        if (n < 0) {
            if (errno == EINTR) continue;
            ::close(fd);
            ::unlink(tmpl.constData());
            return false;
        }
        written += static_cast<qsizetype>(n);
    }
    ::fsync(fd);
    if (::close(fd) != 0) {
        ::unlink(tmpl.constData());
        return false;
    }
    const QByteArray dst = QFile::encodeName(fi.absoluteFilePath());
    if (::rename(tmpl.constData(), dst.constData()) != 0) {
        ::unlink(tmpl.constData());
        return false;
    }
    return true;
#endif
}

QString redactKey(QString text, const QString &key) {
    const QString k = key.trimmed();
    if (!k.isEmpty()) text.replace(k, QStringLiteral("***"));
    return text;
}

QString previewText(const QString &s, int maxChars = 200) {
    const QString t = s.trimmed();
    return t.size() > maxChars ? t.left(maxChars) : t;
}

QString hostOf(const QString &url) {
    const QUrl u(url);
    return u.host().isEmpty() ? url : u.host();
}

QString buildEndpoint(const QString &baseUrl, bool isAnthropic) {
    QString u = baseUrl.trimmed();
    while (u.endsWith(QLatin1Char('/'))) u.chop(1);
    if (isAnthropic) {
        if (u.endsWith(QStringLiteral("/v1/messages")) || u.endsWith(QStringLiteral("/messages"))) return u;
        if (u.endsWith(QStringLiteral("/v1"))) return u + QStringLiteral("/messages");
        return u + QStringLiteral("/v1/messages");
    }
    if (u.endsWith(QStringLiteral("/chat/completions"))) return u;
    return u + QStringLiteral("/chat/completions");
}

QByteArray encodePng(const QImage &img) {
    QImage out = img;
    // 灰度图按灰度 PNG 发，彩色图保持彩色
    if (out.isGrayscale() && out.format() != QImage::Format_Grayscale8) {
        out = out.convertToFormat(QImage::Format_Grayscale8);
    }
    QByteArray bytes;
    QBuffer buf(&bytes);
    buf.open(QIODevice::WriteOnly);
    out.save(&buf, "PNG");
    return bytes;
}

bool isAnthropicService(const Ai::Settings &s) {
    const Ai::Service *svc = findService(s.service.trimmed());
    return svc && svc->isAnthropic;
}

QByteArray buildOpenAiBody(const Ai::Settings &s, const QString &prompt, const QList<QByteArray> &pngs, bool withJsonFormat) {
    QJsonValue content;
    if (pngs.isEmpty()) {
        content = prompt;
    } else {
        QJsonArray parts;
        for (const QByteArray &png : pngs) {
            const QString dataUrl = QStringLiteral("data:image/png;base64,") + QString::fromLatin1(png.toBase64());
            parts.append(QJsonObject{
                {QStringLiteral("type"), QStringLiteral("image_url")},
                {QStringLiteral("image_url"), QJsonObject{{QStringLiteral("url"), dataUrl}}},
            });
        }
        parts.append(QJsonObject{
            {QStringLiteral("type"), QStringLiteral("text")},
            {QStringLiteral("text"), prompt},
        });
        content = parts;
    }

    QJsonObject body{
        {QStringLiteral("model"), s.model.trimmed()},
        {QStringLiteral("messages"), QJsonArray{QJsonObject{
            {QStringLiteral("role"), QStringLiteral("user")},
            {QStringLiteral("content"), content},
        }}},
        {QStringLiteral("temperature"), 0},
    };
    if (withJsonFormat) {
        body.insert(QStringLiteral("response_format"), QJsonObject{{QStringLiteral("type"), QStringLiteral("json_object")}});
    }
    if (!s.effort.trimmed().isEmpty()) {
        body.insert(QStringLiteral("reasoning_effort"), s.effort.trimmed());
    }
    return QJsonDocument(body).toJson(QJsonDocument::Compact);
}

QByteArray buildAnthropicBody(const Ai::Settings &s, const QString &prompt, const QList<QByteArray> &pngs) {
    QJsonValue content;
    if (pngs.isEmpty()) {
        content = prompt;
    } else {
        QJsonArray parts;
        for (const QByteArray &png : pngs) {
            parts.append(QJsonObject{
                {QStringLiteral("type"), QStringLiteral("image")},
                {QStringLiteral("source"), QJsonObject{
                    {QStringLiteral("type"), QStringLiteral("base64")},
                    {QStringLiteral("media_type"), QStringLiteral("image/png")},
                    {QStringLiteral("data"), QString::fromLatin1(png.toBase64())},
                }},
            });
        }
        parts.append(QJsonObject{
            {QStringLiteral("type"), QStringLiteral("text")},
            {QStringLiteral("text"), prompt},
        });
        content = parts;
    }

    QJsonObject body{
        {QStringLiteral("model"), s.model.trimmed()},
        {QStringLiteral("max_tokens"), 8192},
        {QStringLiteral("temperature"), 0},
        {QStringLiteral("messages"), QJsonArray{QJsonObject{
            {QStringLiteral("role"), QStringLiteral("user")},
            {QStringLiteral("content"), content},
        }}},
    };
    return QJsonDocument(body).toJson(QJsonDocument::Compact);
}

QString extractErrorMessage(const QJsonObject &obj, const QString &rawText) {
    const QJsonValue errVal = obj.value(QStringLiteral("error"));
    if (errVal.isObject()) {
        const QString msg = errVal.toObject().value(QStringLiteral("message")).toString().trimmed();
        if (!msg.isEmpty()) return msg;
    } else if (errVal.isString() && !errVal.toString().trimmed().isEmpty()) {
        return errVal.toString().trimmed();
    }
    const QString top = obj.value(QStringLiteral("message")).toString().trimmed();
    if (!top.isEmpty()) return top;
    return rawText;
}

int extractRetrySeconds(const QString &header, const QJsonObject &obj) {
    bool isNumber = false;
    const auto seconds = header.trimmed().toLongLong(&isNumber);
    const auto until = QDateTime::fromString(header, Qt::RFC2822Date);
    const auto delay = isNumber ? seconds : until.isValid() ? QDateTime::currentDateTimeUtc().secsTo(until) : 0;
    if (delay > 0) return int(qMin(delay, qint64(std::numeric_limits<int>::max())));
    auto positiveInt = [](const QJsonValue &v) -> int {
        const double n = v.toDouble();
        return n > 0 ? qRound(qMin(n, double(std::numeric_limits<int>::max()))) : 0;
    };
    if (int n = positiveInt(obj.value(QStringLiteral("retry_after")))) return n;
    if (obj.value(QStringLiteral("error")).isObject()) {
        if (int n = positiveInt(obj.value(QStringLiteral("error")).toObject().value(QStringLiteral("retry_after")))) {
            return n;
        }
    }
    return 0;
}

/// 服务不认请求里的某一项：出错的话里提到了它
bool isRefused(const Web::Reply &reply, std::initializer_list<const char *> names) {
    if (reply.status != 400 && reply.status != 422) return false;
    const auto text = reply.body.toLower();
    return std::any_of(names.begin(), names.end(), [&](const char *name) { return text.contains(name); });
}

bool isRetryableNetworkError(const QString &err) {
    return !err.contains(QStringLiteral("证书"))
        && !err.contains(QStringLiteral("网址"))
        && !err.contains(QStringLiteral("地址"))
        && !err.contains(QStringLiteral("跳转"));
}

Ai::Answer parseReply(const Web::Reply &reply, const QString &url, const QString &key, bool isAnthropic) {
    Ai::Answer ans;
    if (reply.status == 0) {
        ans.error = redactKey(QStringLiteral("连不上 %1：%2").arg(hostOf(url), reply.error), key);
        ans.canRetry = isRetryableNetworkError(reply.error);
        ans.isService = true;
        return ans;
    }

    const QString rawText = QString::fromUtf8(reply.body);
    QJsonParseError jerr;
    const QJsonDocument doc = QJsonDocument::fromJson(reply.body, &jerr);
    const bool okJson = (jerr.error == QJsonParseError::NoError && doc.isObject());
    const QJsonObject obj = okJson ? doc.object() : QJsonObject{};

    if (reply.status >= 400) {
        ans.seconds = extractRetrySeconds(reply.retryAfter, obj);
        ans.isService = reply.status != 413 && reply.status != 415;
        const auto details = obj.value("error").toObject();
        const auto code = (details.value("code").toString() + ' ' + details.value("type").toString()).toLower();
        if (code.contains("insufficient_quota") || code.contains("insufficient_balance") || code.contains("billing")) {
            ans.error = QStringLiteral("账户余额或额度不足");
            ans.isService = true;
            return ans;
        }
        if (code.contains("context_length") || code.contains("invalid_image") || code.contains("image_too_large"))
            ans.isService = false;
        const QString msg = previewText(redactKey(extractErrorMessage(obj, rawText), key));
        switch (reply.status) {
        case 401:
            ans.error = QStringLiteral("密钥不对或已失效，请在“AI 服务”里检查");
            break;
        case 402:
            ans.error = QStringLiteral("账户余额不足");
            break;
        case 429:
            ans.error = QStringLiteral("请求太频繁或额度用完了，稍后再试");
            ans.canRetry = true;
            break;
        default:
            ans.error = QStringLiteral("AI 服务出错（%1）：%2").arg(reply.status).arg(msg);
            ans.canRetry = (reply.status >= 500);
            break;
        }
        return ans;
    }

    if (!okJson) {
        ans.error = QStringLiteral("AI 返回的内容看不懂：%1").arg(previewText(redactKey(rawText, key)));
        return ans;
    }

    if (isAnthropic) {
        const QJsonObject usage = obj.value(QStringLiteral("usage")).toObject();
        ans.input = usage.value(QStringLiteral("input_tokens")).toInteger();
        ans.output = usage.value(QStringLiteral("output_tokens")).toInteger();

        if (obj.value(QStringLiteral("stop_reason")).toString() == QStringLiteral("max_tokens")) {
            ans.error = QStringLiteral("AI 的回答被截断了（超出长度限制）");
            return ans;
        }
        const QJsonValue contentVal = obj.value(QStringLiteral("content"));
        if (!contentVal.isArray()) {
            ans.error = QStringLiteral("AI 返回的内容看不懂：%1").arg(previewText(redactKey(rawText, key)));
            return ans;
        }
        QString text;
        bool foundText = false;
        for (const QJsonValue &item : contentVal.toArray()) {
            const QJsonObject block = item.toObject();
            if (block.value(QStringLiteral("type")).toString() == QStringLiteral("text") && block.value(QStringLiteral("text")).isString()) {
                text += block.value(QStringLiteral("text")).toString();
                foundText = true;
            }
        }
        if (!foundText) {
            ans.error = QStringLiteral("AI 返回的内容看不懂：%1").arg(previewText(redactKey(rawText, key)));
            return ans;
        }
        ans.text = text;
        return ans;
    }

    // OpenAI 兼容格式
    const QJsonObject usage = obj.value(QStringLiteral("usage")).toObject();
    ans.input = usage.value(QStringLiteral("prompt_tokens")).toInteger();
    ans.output = usage.value(QStringLiteral("completion_tokens")).toInteger();

    const QJsonArray choices = obj.value(QStringLiteral("choices")).toArray();
    if (choices.isEmpty() || !choices.first().isObject()) {
        ans.error = QStringLiteral("AI 返回的内容看不懂：%1").arg(previewText(redactKey(rawText, key)));
        return ans;
    }
    const QJsonObject first = choices.first().toObject();
    if (first.value(QStringLiteral("finish_reason")).toString() == QStringLiteral("length")) {
        ans.error = QStringLiteral("AI 的回答被截断了（超出长度限制）");
        return ans;
    }
    const QJsonValue contentVal = first.value(QStringLiteral("message")).toObject().value(QStringLiteral("content"));
    if (!contentVal.isString()) {
        ans.error = QStringLiteral("AI 返回的内容看不懂：%1").arg(previewText(redactKey(rawText, key)));
        return ans;
    }
    ans.text = contentVal.toString();
    return ans;
}

struct AskState : std::enable_shared_from_this<AskState> {
    bool cancelled = false;
    bool isAnthropic = false;
    bool canDropJsonFormat = false;
    int idle = 300;
    QString url;
    QString key;
    Ai::Settings settings;
    QString prompt;
    QList<QByteArray> pngs;
    QList<QPair<QByteArray, QByteArray>> headers;
    QObject *owner = nullptr;
    QMetaObject::Connection destroyConn;
    std::function<void(const Ai::Answer &)> done;
    std::unique_ptr<Web::Request> inner;

    void cancel() {
        cancelled = true;
        if (destroyConn) {
            QObject::disconnect(destroyConn);
            destroyConn = {};
        }
        inner.reset();
        done = {};
    }

    void send(bool withJsonFormat) {
        if (cancelled || !owner) return;
        const QByteArray body = isAnthropic
            ? buildAnthropicBody(settings, prompt, pngs)
            : buildOpenAiBody(settings, prompt, pngs, withJsonFormat);
        std::weak_ptr<AskState> weak = shared_from_this();
        inner = Web::send(url, headers, body, idle, owner, [weak, withJsonFormat](const Web::Reply &reply) {
            auto self = weak.lock();
            if (!self || self->cancelled) return;

            // OpenAI 兼容服务报不支持 response_format 时去掉再发一次
            if (!self->isAnthropic && withJsonFormat && self->canDropJsonFormat && isRefused(reply, {"response_format", "json_object"})) {
                self->canDropJsonFormat = false;
                self->send(false);
                return;
            }
            // 各家认的思考档位不一样，不认的去掉，用它自己默认的
            if (!self->isAnthropic && !self->settings.effort.trimmed().isEmpty() && isRefused(reply, {"reasoning_effort", "reasoning effort"})) {
                self->settings.effort.clear();
                self->send(withJsonFormat);
                return;
            }

            Ai::Answer ans = parseReply(reply, self->url, self->key, self->isAnthropic);
            auto cb = std::move(self->done);
            if (self->destroyConn) {
                QObject::disconnect(self->destroyConn);
                self->destroyConn = {};
            }
            self->inner.reset();
            if (cb) cb(ans);
        });
    }
};

class AiRequest final : public Web::Request {
public:
    explicit AiRequest(std::shared_ptr<AskState> st) : st_(std::move(st)) {}
    ~AiRequest() override {
        if (st_) st_->cancel();
    }
private:
    std::shared_ptr<AskState> st_;
};

std::unique_ptr<Web::Request> failAsync(QObject *owner, std::function<void(const Ai::Answer &)> done, const QString &error) {
    auto st = std::make_shared<AskState>();
    if (!owner) {
        st->cancelled = true;
        return std::make_unique<AiRequest>(std::move(st));
    }
    st->owner = owner;
    st->done = std::move(done);
    std::weak_ptr<AskState> weak = st;
    st->destroyConn = QObject::connect(owner, &QObject::destroyed, [weak]() {
        if (auto s = weak.lock()) {
            s->owner = nullptr;
            s->cancel();
        }
    });
    QMetaObject::invokeMethod(owner, [weak, error]() {
        auto s = weak.lock();
        if (!s || s->cancelled) return;
        auto cb = std::move(s->done);
        if (s->destroyConn) {
            QObject::disconnect(s->destroyConn);
            s->destroyConn = {};
        }
        if (cb) {
            Ai::Answer ans;
            ans.error = error;
            ans.isService = true;
            cb(ans);
        }
    }, Qt::QueuedConnection);
    return std::make_unique<AiRequest>(std::move(st));
}

std::unique_ptr<Web::Request> askImpl(const Ai::Settings &settings,
                                      const QString &prompt,
                                      const QList<QImage> &pictures,
                                      bool isJson,
                                      int idleSec,
                                      QObject *owner,
                                      std::function<void(const Ai::Answer &)> done) {
    if (!owner) {
        auto st = std::make_shared<AskState>();
        st->cancelled = true;
        return std::make_unique<AiRequest>(std::move(st));
    }

    const QString key = settings.key.trimmed();
    if (key.isEmpty()) {
        return failAsync(owner, std::move(done), QStringLiteral("还没有设置 AI 服务的密钥：在“AI 服务”里填上，或者从 GeoSketch 导入"));
    }
    if (settings.url.trimmed().isEmpty()) {
        return failAsync(owner, std::move(done), QStringLiteral("还没有设置 AI 服务的地址"));
    }
    if (settings.model.trimmed().isEmpty()) {
        return failAsync(owner, std::move(done), QStringLiteral("还没有设置模型名称"));
    }

    QList<QByteArray> pngs;
    for (const QImage &img : pictures) {
        if (!img.isNull()) pngs.append(encodePng(img));
    }
    if (!pngs.isEmpty() && !Ai::supportsImages(settings)) {
        return failAsync(owner, std::move(done),
            redactKey(QStringLiteral("现在用的模型“%1”不能看图。识别截图要用能看图的模型（如 DeepSeek 的 deepseek-flash、通义千问的 qwen-vl-max），在“AI 服务”里换一个")
                .arg(settings.model.trimmed()), key));
    }

    auto st = std::make_shared<AskState>();
    st->isAnthropic = isAnthropicService(settings);
    st->canDropJsonFormat = isJson && !st->isAnthropic;
    st->idle = idleSec;
    st->url = buildEndpoint(settings.url, st->isAnthropic);
    st->key = key;
    st->settings = settings;
    st->prompt = prompt;
    st->pngs = std::move(pngs);
    st->owner = owner;
    st->done = std::move(done);

    st->headers.append({QByteArrayLiteral("Content-Type"), QByteArrayLiteral("application/json")});
    if (st->isAnthropic) {
        st->headers.append({QByteArrayLiteral("x-api-key"), key.toUtf8()});
        st->headers.append({QByteArrayLiteral("anthropic-version"), QByteArrayLiteral("2023-06-01")});
    } else {
        st->headers.append({QByteArrayLiteral("Authorization"), QByteArrayLiteral("Bearer ") + key.toUtf8()});
    }

    std::weak_ptr<AskState> weak = st;
    st->destroyConn = QObject::connect(owner, &QObject::destroyed, [weak]() {
        if (auto s = weak.lock()) {
            s->owner = nullptr;
            s->cancel();
        }
    });

    st->send(isJson && !st->isAnthropic);
    return std::make_unique<AiRequest>(std::move(st));
}

} // namespace

namespace Ai {
QString better(const QString &effort) { return effort == "low" || effort == "medium" ? "high" : effort == "high" ? "max" : effort; }

bool supportsImages(const Settings &settings) {
    const auto model = findModel(findService(settings.service.trimmed()), settings.model.trimmed());
    return !model || model->seesPictures;
}

const QList<Service> &services() {
    static const QList<Service> list = []() {
        initAiResources();
        QList<Service> out;
        QFile f(QStringLiteral(":/ai.json"));
        if (!f.open(QIODevice::ReadOnly)) return out;
        const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
        for (const QJsonValue &v : doc.object().value(QStringLiteral("services")).toArray()) {
            const QJsonObject o = v.toObject();
            Service s;
            s.id = o.value(QStringLiteral("id")).toString();
            s.name = o.value(QStringLiteral("name")).toString();
            s.url = o.value(QStringLiteral("url")).toString();
            s.help = o.value(QStringLiteral("help")).toString();
            s.isAnthropic = o.value(QStringLiteral("isAnthropic")).toBool(false);
            for (const QJsonValue &mv : o.value(QStringLiteral("models")).toArray()) {
                const QJsonObject mo = mv.toObject();
                Model m;
                m.id = mo.value(QStringLiteral("id")).toString();
                m.name = mo.value(QStringLiteral("name")).toString();
                m.seesPictures = mo.value(QStringLiteral("seesPictures")).toBool(false);
                s.models.append(m);
            }
            out.append(s);
        }
        return out;
    }();
    return list;
}

QString Settings::tail() const {
    const QString k = key.trimmed();
    return k.size() > 8 ? k.right(4) : QString();
}

Settings Settings::load(const QString &file) {
    return load(file, {});
}

Settings Settings::load(const QString &file, const QString &service) {
    const QString path = file.isEmpty() ? defaultSettingsPath() : file;
    QJsonObject root;
    readJsonObject(path, root);
    const QString provider = service.isEmpty() ? root.value(QStringLiteral("provider")).toString().trimmed() : service;
    const QString id = provider.isEmpty() ? QStringLiteral("deepseek") : provider;
    const QJsonObject entries = root.value(QStringLiteral("entries")).toObject();
    auto out = settingsFromEntry(id, entries.value(id).toObject());
    out.solves = root.value("solves").toBool();
    out.redraws = root.value("redraws").toBool();
    out.sorts = root.value("sorts").toString();
    return out;
}

bool Settings::save(const QString &file) const {
    const QString path = file.isEmpty() ? defaultSettingsPath() : file;
    QJsonObject root;
    // 保留旧文件里不认识的字段和其他服务商设置
    readJsonObject(path, root);

    const QString svcId = service.trimmed().isEmpty() ? QStringLiteral("deepseek") : service.trimmed();
    root.insert(QStringLiteral("provider"), svcId);
    root.insert("solves", solves);
    root.insert("redraws", redraws);
    root.insert("sorts", sorts);

    QJsonObject entries = root.value(QStringLiteral("entries")).toObject();
    QJsonObject entry = entries.value(svcId).toObject();
    entry.insert(QStringLiteral("key"), key.trimmed());
    entry.insert(QStringLiteral("model"), model.trimmed());
    entry.insert(QStringLiteral("baseURL"), url.trimmed());
    if (!effort.trimmed().isEmpty()) {
        entry.insert(QStringLiteral("effort"), effort.trimmed());
    } else {
        entry.remove(QStringLiteral("effort"));
    }
    if (const Service *svc = findService(svcId)) {
        if (const Model *mod = findModel(svc, model.trimmed())) {
            entry.insert(QStringLiteral("vision"), mod->seesPictures);
        }
    }
    entries.insert(svcId, entry);
    root.insert(QStringLiteral("entries"), entries);

    const QByteArray bytes = QJsonDocument(root).toJson(QJsonDocument::Indented);
    return writePrivateAtomic(path, bytes);
}

Settings Settings::fromGeoSketch(const QString &file) {
    const QString path = file.isEmpty() ? defaultGeoSketchPath() : file;
    QJsonObject root;
    if (!readJsonObject(path, root)) return {};

    const QJsonObject entries = root.value(QStringLiteral("entries")).toObject();
    auto usable = [&](const QString &id) -> Settings {
        if (!entries.contains(id)) return {};
        const QJsonObject e = entries.value(id).toObject();
        if (e.value(QStringLiteral("key")).toString().trimmed().isEmpty()) return {};
        return settingsFromEntry(id, e);
    };

    const QString current = root.value(QStringLiteral("provider")).toString().trimmed();
    if (!current.isEmpty()) {
        Settings s = usable(current);
        if (!s.key.isEmpty()) return s;
    }
    for (const auto &svc : services()) {
        Settings s = usable(svc.id);
        if (!s.key.isEmpty()) return s;
    }
    for (auto it = entries.constBegin(); it != entries.constEnd(); ++it) {
        Settings s = usable(it.key());
        if (!s.key.isEmpty()) return s;
    }
    return {};
}

std::unique_ptr<Web::Request> ask(const Settings &settings,
                                  const QString &prompt,
                                  const QList<QImage> &pictures,
                                  bool isJson,
                                  QObject *owner,
                                  std::function<void(const Answer &)> done) {
    return askImpl(settings, prompt, pictures, isJson, 300, owner, std::move(done));
}

std::unique_ptr<Web::Request> test(const Settings &settings,
                                   QObject *owner,
                                   std::function<void(const Answer &)> done) {
    return askImpl(settings, QStringLiteral("只回答两个字：可以"), {}, false, 60, owner,
        [done = std::move(done)](const Answer &ans) {
            if (!done) return;
            if (!ans.error.isEmpty()) {
                done(ans);
                return;
            }
            Answer trimmed = ans;
            trimmed.text = ans.text.trimmed().left(40);
            done(trimmed);
        });
}

} // namespace Ai
