#include "Ai.h"
#include "Platform.h"
#include "FakeServer.h"
#include "Reply.h"

#include <QBuffer>
#include <QEventLoop>
#include <QFile>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTemporaryDir>
#include <QTest>
#include <QTimer>

#ifndef _WIN32
#include <sys/stat.h>
#endif

namespace {

Ai::Answer waitAsk(const Ai::Settings &s, const QString &prompt, const QList<QImage> &pics, bool isJson, int timeoutMs = 5000) {
    QObject owner;
    QEventLoop loop;
    Ai::Answer result;
    bool got = false;
    auto req = Ai::ask(s, prompt, pics, isJson, &owner, [&](const Ai::Answer &ans) {
        result = ans;
        got = true;
        loop.quit();
    });
    QTimer::singleShot(timeoutMs, &loop, &QEventLoop::quit);
    if (!got) loop.exec();
    return result;
}

} // namespace

class AiTests : public QObject {
    Q_OBJECT

private slots:
    void testServicesList();
    void testSettingsPrivateAndCompat();
    void testAskOpenAiRequestShape();
    void testAskAnthropicProtocol();
    void testUnsupportedResponseFormatRetry();
    void testUnsupportedEffortRetry();
    void testErrorsTruncationAndNoKeyLeak();
    void testCancelAndOwnerDestroyed();
    void testFixEscapesAndOldAiTests();
    void testFixMathRules();
    void testReplyStemNumberOptionsAndParts();
    void testReplyKeepsEverything();
    void testReplyFillBlanks();
    void testReplyAllTypesAndFigures();
    void testReplyErrors();
};

void AiTests::testServicesList() {
        const auto &svcs = Ai::services();
        QVERIFY(svcs.size() >= 11);
        // DeepSeek 排第一，含 deepseek-flash（能看图）与 deepseek-v4-pro（不能看图）
        QCOMPARE(svcs.first().id, QStringLiteral("deepseek"));
        QCOMPARE(svcs.first().name, QStringLiteral("DeepSeek"));
        QCOMPARE(svcs.first().url, QStringLiteral("https://api.deepseek.com"));
        QVERIFY(!svcs.first().help.isEmpty());
        QVERIFY(!svcs.first().isAnthropic);
        QCOMPARE(svcs.first().models.size(), 2);
        QCOMPARE(svcs.first().models[0].id, QStringLiteral("deepseek-flash"));
        QVERIFY(svcs.first().models[0].seesPictures);
        QCOMPARE(svcs.first().models[1].id, QStringLiteral("deepseek-v4-pro"));
        QVERIFY(!svcs.first().models[1].seesPictures);

        // Claude 标记 isAnthropic
        bool sawAnthropic = false;
        for (const auto &s : svcs) {
            if (s.id == QStringLiteral("anthropic")) {
                sawAnthropic = true;
                QVERIFY(s.isAnthropic);
            }
        }
        QVERIFY(sawAnthropic);

        // 最后一个是自定义
        QCOMPARE(svcs.last().id, QStringLiteral("custom"));
        QCOMPARE(svcs.last().name, QStringLiteral("自定义"));
        QVERIFY(svcs.last().url.isEmpty());
    }

void AiTests::testSettingsPrivateAndCompat() {
        QTemporaryDir dir;
        QVERIFY(dir.isValid());
        const QString cfgPath = dir.filePath(QStringLiteral("sub/AI.json"));

        // 写入旧版格式（带未知顶层字段、其他服务商、未知条目字段）
        QDir().mkpath(dir.filePath(QStringLiteral("sub")));
        {
            QFile f(cfgPath);
            QVERIFY(f.open(QIODevice::WriteOnly));
            f.write(R"({
                "provider": "deepseek",
                "confirms": true,
                "extraTop": "keep-me",
                "entries": {
                    "deepseek": {
                        "key": "sk-1234567890abcd",
                        "model": "m",
                        "baseURL": "",
                        "vision": true,
                        "effort": "low",
                        "extraEntry": 99
                    },
                    "qwen": {
                        "key": "sk-qwen-keep",
                        "model": "qwen-vl-max",
                        "baseURL": ""
                    }
                }
            })");
        }

        // 旧版能读，空 baseURL 补默认地址
        const Ai::Settings loaded = Ai::Settings::load(cfgPath);
        QCOMPARE(loaded.service, QStringLiteral("deepseek"));
        QCOMPARE(loaded.model, QStringLiteral("m"));
        QCOMPARE(loaded.url, QStringLiteral("https://api.deepseek.com"));
        QCOMPARE(loaded.effort, QStringLiteral("low"));
        QCOMPARE(loaded.key, QStringLiteral("sk-1234567890abcd"));
        QCOMPARE(loaded.tail(), QStringLiteral("abcd"));
        QVERIFY(loaded.isReady());

        // 短密钥 tail 为空
        Ai::Settings shortKey = loaded;
        shortKey.key = QStringLiteral("sk-12345");
        QVERIFY(shortKey.tail().isEmpty());

        // 保存修改后：权限 0600，不认识的字段和其他服务商原样留着
        Ai::Settings updated = loaded;
        updated.model = QStringLiteral("deepseek-flash");
        updated.effort = QStringLiteral("high");
        QVERIFY(updated.save(cfgPath));

#ifndef Q_OS_WIN
        struct stat st{};
        QCOMPARE(::stat(QFile::encodeName(cfgPath).constData(), &st), 0);
        QCOMPARE(st.st_mode & 0777, mode_t(0600));
#endif

        QFile f(cfgPath);
        QVERIFY(f.open(QIODevice::ReadOnly));
        const QJsonObject raw = QJsonDocument::fromJson(f.readAll()).object();
        QCOMPARE(raw.value(QStringLiteral("confirms")).toBool(), true);
        QCOMPARE(raw.value(QStringLiteral("extraTop")).toString(), QStringLiteral("keep-me"));
        const QJsonObject entries = raw.value(QStringLiteral("entries")).toObject();
        QCOMPARE(entries.value(QStringLiteral("qwen")).toObject().value(QStringLiteral("key")).toString(),
                 QStringLiteral("sk-qwen-keep"));
        QCOMPARE(entries.value(QStringLiteral("deepseek")).toObject().value(QStringLiteral("extraEntry")).toInt(), 99);
        QCOMPARE(entries.value(QStringLiteral("deepseek")).toObject().value(QStringLiteral("effort")).toString(),
                 QStringLiteral("high"));

        // GeoSketch 导入（使用临时目录）
        const QString gsPath = dir.filePath(QStringLiteral("GeoSketch/AI.json"));
        QDir().mkpath(dir.filePath(QStringLiteral("GeoSketch")));
        {
            QFile gf(gsPath);
            QVERIFY(gf.open(QIODevice::WriteOnly));
            gf.write(R"({"provider":"deepseek","confirms":true,"entries":{"deepseek":{"key":"sk-gs-987654321","model":"","baseURL":"","effort":"medium"}}})");
        }
        const Ai::Settings gs = Ai::Settings::fromGeoSketch(gsPath);
        QCOMPARE(gs.service, QStringLiteral("deepseek"));
        QCOMPARE(gs.key, QStringLiteral("sk-gs-987654321"));
        QCOMPARE(gs.model, QStringLiteral("deepseek-flash"));
        QCOMPARE(gs.url, QStringLiteral("https://api.deepseek.com"));
        QCOMPARE(gs.effort, QStringLiteral("medium"));

        // 软件改名：新位置没有、旧的有就接着用旧的，不搬动；新的有了就用新的
        const auto now = dir.filePath("EduPaper/AI.json"), old = dir.filePath("PaperSmith/AI.json");
        QCOMPARE(Platform::keepOld(now, old), now);
        QVERIFY(gs.save(old));
        QCOMPARE(Platform::keepOld(now, old), old);
        QVERIFY(gs.save(now));
        QCOMPARE(Platform::keepOld(now, old), now);
        QVERIFY(QFile::exists(old));
        // 不存在或无密钥时 fromGeoSketch 返回空的
        QVERIFY(Ai::Settings::fromGeoSketch(dir.filePath(QStringLiteral("missing.json"))).key.isEmpty());
    }

void AiTests::testAskOpenAiRequestShape() {
        LocalServer srv([](const CapturedRequest &, int) {
            return FakeResponse{200, "application/json",
                R"({"choices":[{"finish_reason":"stop","message":{"content":"{\"ok\":true}"}}],"usage":{"prompt_tokens":120,"completion_tokens":34}})", 0};
        });

        // 一张灰度图（放成 RGB32 但全灰，验证转灰度 PNG）和一张彩色图（保持彩色 PNG）
        QImage gray(16, 16, QImage::Format_RGB32);
        gray.fill(qRgb(128, 128, 128));
        QImage color(16, 16, QImage::Format_RGB32);
        color.fill(qRgb(200, 30, 40));

        Ai::Settings s;
        s.service = QStringLiteral("deepseek");
        s.url = srv.baseUrl();
        s.model = QStringLiteral("deepseek-flash");
        s.effort = QStringLiteral("medium");
        s.key = QStringLiteral("sk-test-openai-key");

        const Ai::Answer ans = waitAsk(s, QStringLiteral("请识别"), {gray, color}, true);
        QVERIFY2(ans.error.isEmpty(), qPrintable(ans.error));
        QCOMPARE(ans.text, QStringLiteral("{\"ok\":true}"));
        QCOMPARE(ans.input, 120);
        QCOMPARE(ans.output, 34);

        const auto reqs = srv.requests();
        QCOMPARE(reqs.size(), 1);
        QCOMPARE(reqs[0].path, QByteArray("/chat/completions"));
        QCOMPARE(reqs[0].headers.value("authorization"), QByteArray("Bearer sk-test-openai-key"));

        const QJsonObject body = QJsonDocument::fromJson(reqs[0].body).object();
        QCOMPARE(body.value(QStringLiteral("model")).toString(), QStringLiteral("deepseek-flash"));
        QCOMPARE(body.value(QStringLiteral("temperature")).toDouble(), 0.0);
        QCOMPARE(body.value(QStringLiteral("reasoning_effort")).toString(), QStringLiteral("medium"));
        QCOMPARE(body.value(QStringLiteral("response_format")).toObject().value(QStringLiteral("type")).toString(),
                 QStringLiteral("json_object"));

        const QJsonArray content = body.value(QStringLiteral("messages")).toArray()[0].toObject()
            .value(QStringLiteral("content")).toArray();
        QCOMPARE(content.size(), 3);
        const QString url0 = content[0].toObject().value(QStringLiteral("image_url")).toObject().value(QStringLiteral("url")).toString();
        const QString url1 = content[1].toObject().value(QStringLiteral("image_url")).toObject().value(QStringLiteral("url")).toString();
        QVERIFY(url0.startsWith(QStringLiteral("data:image/png;base64,")));
        QVERIFY(url1.startsWith(QStringLiteral("data:image/png;base64,")));

        QImage dec0, dec1;
        QVERIFY(dec0.loadFromData(QByteArray::fromBase64(url0.mid(22).toLatin1()), "PNG"));
        QVERIFY(dec1.loadFromData(QByteArray::fromBase64(url1.mid(22).toLatin1()), "PNG"));
        QVERIFY(dec0.isGrayscale());
        QVERIFY(!dec1.isGrayscale());
        QCOMPARE(content[2].toObject().value(QStringLiteral("text")).toString(), QStringLiteral("请识别"));
    }

void AiTests::testAskAnthropicProtocol() {
        LocalServer srv([](const CapturedRequest &, int idx) {
            if (idx == 0) {
                return FakeResponse{200, "application/json",
                    R"({"content":[{"type":"text","text":"你好"}],"stop_reason":"end_turn","usage":{"input_tokens":50,"output_tokens":10}})", 0};
            }
            return FakeResponse{200, "application/json",
                R"({"content":[{"type":"text","text":"截断一半"}],"stop_reason":"max_tokens","usage":{"input_tokens":50,"output_tokens":8192}})", 0};
        });

        QImage img(8, 8, QImage::Format_Grayscale8);
        img.fill(200);

        Ai::Settings s;
        s.service = QStringLiteral("anthropic");
        s.url = srv.baseUrl() + QStringLiteral("/v1");
        s.model = QStringLiteral("claude-sonnet-4-5");
        s.key = QStringLiteral("sk-ant-secret-key");

        const Ai::Answer ok = waitAsk(s, QStringLiteral("看图"), {img}, true);
        QVERIFY2(ok.error.isEmpty(), qPrintable(ok.error));
        QCOMPARE(ok.text, QStringLiteral("你好"));
        QCOMPARE(ok.input, 50);
        QCOMPARE(ok.output, 10);

        const auto reqs = srv.requests();
        QCOMPARE(reqs.size(), 1);
        QCOMPARE(reqs[0].path, QByteArray("/v1/messages"));
        QCOMPARE(reqs[0].headers.value("x-api-key"), QByteArray("sk-ant-secret-key"));
        QVERIFY(!reqs[0].headers.value("anthropic-version").isEmpty());
        QVERIFY(!reqs[0].headers.contains("authorization"));

        const QJsonObject body = QJsonDocument::fromJson(reqs[0].body).object();
        QVERIFY(!body.contains(QStringLiteral("response_format")));
        QCOMPARE(body.value(QStringLiteral("temperature")).toDouble(), 0.0);
        const QJsonArray content = body.value(QStringLiteral("messages")).toArray()[0].toObject()
            .value(QStringLiteral("content")).toArray();
        QCOMPARE(content[0].toObject().value(QStringLiteral("type")).toString(), QStringLiteral("image"));
        QCOMPARE(content[0].toObject().value(QStringLiteral("source")).toObject().value(QStringLiteral("media_type")).toString(),
                 QStringLiteral("image/png"));

        // Anthropic max_tokens 截断报错
        const Ai::Answer trunc = waitAsk(s, QStringLiteral("长回答"), {}, false);
        QVERIFY(trunc.error.contains(QStringLiteral("截断")));
        QVERIFY(trunc.text.isEmpty());
    }

void AiTests::testUnsupportedResponseFormatRetry() {
        LocalServer srv([](const CapturedRequest &, int idx) {
            if (idx == 0) {
                return FakeResponse{400, "application/json",
                    R"({"error":{"message":"Invalid parameter: response_format json_object is not supported by this model"}})", 0};
            }
            return FakeResponse{200, "application/json",
                R"({"choices":[{"finish_reason":"stop","message":{"content":"{\"retried\":true}"}}]})", 0};
        });

        Ai::Settings s;
        s.service = QStringLiteral("custom");
        s.url = srv.baseUrl();
        s.model = QStringLiteral("local-model");
        s.key = QStringLiteral("sk-local-123456789");

        const Ai::Answer ans = waitAsk(s, QStringLiteral("回 JSON"), {}, true);
        QVERIFY2(ans.error.isEmpty(), qPrintable(ans.error));
        QCOMPARE(ans.text, QStringLiteral("{\"retried\":true}"));

        const auto reqs = srv.requests();
        QCOMPARE(reqs.size(), 2);
        const QJsonObject first = QJsonDocument::fromJson(reqs[0].body).object();
        const QJsonObject second = QJsonDocument::fromJson(reqs[1].body).object();
        QVERIFY(first.contains(QStringLiteral("response_format")));
        QVERIFY(!second.contains(QStringLiteral("response_format")));
    }

/// 不认思考档位的服务：去掉这一项再发，别的照旧
void AiTests::testUnsupportedEffortRetry() {
        LocalServer srv([](const CapturedRequest &, int idx) {
            if (idx == 0) {
                return FakeResponse{400, "application/json",
                    R"({"error":{"message":"Invalid value: 'max'. Supported values are: 'low', 'high'.","param":"reasoning_effort"}})", 0};
            }
            return FakeResponse{200, "application/json",
                R"({"choices":[{"finish_reason":"stop","message":{"content":"{}"}}]})", 0};
        });

        Ai::Settings s;
        s.service = QStringLiteral("custom");
        s.url = srv.baseUrl();
        s.model = QStringLiteral("local-model");
        s.effort = QStringLiteral("max");
        s.key = QStringLiteral("sk-local-123456789");
        const Ai::Answer ans = waitAsk(s, QStringLiteral("回 JSON"), {}, true);
        QVERIFY2(ans.error.isEmpty(), qPrintable(ans.error));

        const auto reqs = srv.requests();
        QCOMPARE(reqs.size(), 2);
        QCOMPARE(QJsonDocument::fromJson(reqs[0].body).object()[QStringLiteral("reasoning_effort")].toString(), QStringLiteral("max"));
        const QJsonObject second = QJsonDocument::fromJson(reqs[1].body).object();
        QVERIFY(!second.contains(QStringLiteral("reasoning_effort")));
        QVERIFY(second.contains(QStringLiteral("response_format")));
        QCOMPARE(Ai::better(QStringLiteral("medium")), QStringLiteral("high"));
    }

void AiTests::testErrorsTruncationAndNoKeyLeak() {
        const QString secret = QStringLiteral("sk-super-secret-leak-check-9999");

        // 1. 401 密钥不对
        {
            LocalServer srv([&](const CapturedRequest &, int) {
                return FakeResponse{401, "application/json",
                    QStringLiteral(R"({"error":{"message":"Invalid API key %1"}})").arg(secret).toUtf8(), 0};
            });
            Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, false);
            QVERIFY(ans.error.contains(QStringLiteral("密钥")));
            QVERIFY(ans.isService);
            QVERIFY(!ans.canRetry);
            QVERIFY(!ans.error.contains(secret));
            QVERIFY(!ans.error.contains(QStringLiteral("Bearer")));
        }

        // 2. 402 余额不足
        {
            LocalServer srv([](const CapturedRequest &, int) {
                return FakeResponse{402, "application/json", R"({"error":{"message":"insufficient balance"}})", 0};
            });
            Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, false);
            QVERIFY(ans.error.contains(QStringLiteral("余额")));
            QVERIFY(ans.isService);
            QVERIFY(!ans.canRetry);
        }

        // 3. 429 频率限制（可重试 + seconds）
        {
            LocalServer srv([](const CapturedRequest &, int) {
                return FakeResponse{429, "application/json", R"({"error":{"message":"rate limit","retry_after":12}})", 0};
            });
            Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, false);
            QVERIFY(ans.error.contains(QStringLiteral("频繁")));
            QVERIFY(ans.isService);
            QVERIFY(ans.canRetry);
            QCOMPARE(ans.seconds, 12);
        }

        // 4. 500 服务端错误回显密钥 -> 必须抹掉密钥且可重试
        {
            LocalServer srv([&](const CapturedRequest &, int) {
                return FakeResponse{500, "application/json",
                    QStringLiteral(R"({"error":{"message":"backend failed for key %1"}})").arg(secret).toUtf8(),
                    0, "Retry-After: 7\r\n"};
            });
            Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, false);
            QVERIFY(ans.error.contains(QStringLiteral("500")));
            QVERIFY(ans.isService);
            QCOMPARE(ans.seconds, 7);
            QVERIFY(ans.canRetry);
            QVERIFY(!ans.error.contains(secret));
            QVERIFY(ans.error.contains(QStringLiteral("***")));
            QVERIFY(!ans.error.contains(QStringLiteral("Authorization")));
        }

        // 5. OpenAI finish_reason == length 截断报错
        {
            LocalServer srv([](const CapturedRequest &, int) {
                return FakeResponse{200, "application/json",
                    R"({"choices":[{"finish_reason":"length","message":{"content":"{\"questions\":["}}]})", 0};
            });
            Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, true);
            QVERIFY(ans.error.contains(QStringLiteral("截断")));
            QVERIFY(ans.text.isEmpty());
        }

        // 6. 非看图模型（deepseek-v4-pro）带图发直接报错，不连网
        {
            QImage img(8, 8, QImage::Format_Grayscale8);
            img.fill(255);
            Ai::Settings s{QStringLiteral("deepseek"), QStringLiteral("http://127.0.0.1:1"), QStringLiteral("deepseek-v4-pro"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("看图"), {img}, false);
            QVERIFY(ans.error.contains(QStringLiteral("不能看图")));
            QVERIFY(!ans.canRetry);
        }

        // 7. 未设密钥直接报错
        {
            Ai::Settings s{QStringLiteral("deepseek"), QStringLiteral("http://127.0.0.1:1"), QStringLiteral("deepseek-flash"), {}, {}};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, false);
            QVERIFY(ans.error.contains(QStringLiteral("密钥")));
        }

        // 200 返回非 JSON 且含密钥 -> 报看不懂且不泄漏密钥
        {
            LocalServer srv([&](const CapturedRequest &, int) {
                return FakeResponse{200, "text/plain",
                    QStringLiteral("not-json-body-%1").arg(secret).toUtf8(), 0};
            });
            Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, false);
            QVERIFY(ans.error.contains(QStringLiteral("看不懂")));
            QVERIFY(!ans.error.contains(secret));
        }

        // 400 与 response_format 无关时不重发
        {
            LocalServer srv([](const CapturedRequest &, int) {
                return FakeResponse{400, "application/json",
                    R"({"error":{"message":"model does not exist"}})", 0};
            });
            Ai::Settings s{QStringLiteral("custom"), srv.baseUrl(), QStringLiteral("bad-model"), {}, secret};
            const Ai::Answer ans = waitAsk(s, QStringLiteral("hi"), {}, true);
            QVERIFY(ans.error.contains(QStringLiteral("400")));
            QCOMPARE(srv.requests().size(), 1);
        }

        // 8. Ai::test 连通性测试
        {
            LocalServer srv([](const CapturedRequest &, int) {
                return FakeResponse{200, "application/json",
                    R"({"choices":[{"finish_reason":"stop","message":{"content":"  可以  "}}]})", 0};
            });
            Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, secret};
            QObject owner;
            QEventLoop loop;
            Ai::Answer ans;
            auto req = Ai::test(s, &owner, [&](const Ai::Answer &a) {
                ans = a;
                loop.quit();
            });
            QTimer::singleShot(3000, &loop, &QEventLoop::quit);
            loop.exec();
            QVERIFY2(ans.error.isEmpty(), qPrintable(ans.error));
            QCOMPARE(ans.text, QStringLiteral("可以"));
        }
    }

void AiTests::testCancelAndOwnerDestroyed() {
        LocalServer srv([](const CapturedRequest &, int) {
            return FakeResponse{200, "application/json",
                R"({"choices":[{"finish_reason":"stop","message":{"content":"迟到的回复"}}]})", 600};
        });
        Ai::Settings s{QStringLiteral("deepseek"), srv.baseUrl(), QStringLiteral("deepseek-flash"), {}, QStringLiteral("sk-cancel-test-key")};

        // 放手（析构）取消，不再回调
        {
            QObject owner;
            bool called = false;
            {
                auto req = Ai::ask(s, QStringLiteral("hi"), {}, false, &owner, [&](const Ai::Answer &) {
                    called = true;
                });
                QTest::qWait(50);
            }
            QTest::qWait(300);
            QVERIFY(!called);
        }

        // owner 销毁也不再回调
        {
            bool called = false;
            auto owner = std::make_unique<QObject>();
            auto req = Ai::ask(s, QStringLiteral("hi"), {}, false, owner.get(), [&](const Ai::Answer &) {
                called = true;
            });
            QTest::qWait(50);
            owner.reset();
            QTest::qWait(300);
            QVERIFY(!called);
        }
    }

void AiTests::testFixEscapesAndOldAiTests() {
        // 搬运 old/ai.rs extracts_json_from_replies
        {
            const QString raw = QStringLiteral(R"({"s": "图像 \(v-t\) 和 \frac{1}{2}，\neq，\times，\rightarrow，\bar{x}，第一段\n\n第二段"})");
            const QString fixed = Reply::fixEscapes(raw);
            QJsonParseError err;
            const QJsonDocument doc = QJsonDocument::fromJson(fixed.toUtf8(), &err);
            QCOMPARE(err.error, QJsonParseError::NoError);
            const QString s = doc.object().value(QStringLiteral("s")).toString();
            QCOMPARE(s, QStringLiteral("图像 \\(v-t\\) 和 \\frac{1}{2}，\\neq，\\times，\\rightarrow，\\bar{x}，第一段\n\n第二段"));
            QCOMPARE(Reply::fixMath(s),
                     QStringLiteral("图像 $v-t$ 和 \\frac{1}{2}，\\neq，\\times，\\rightarrow，\\bar{x}，第一段\n\n第二段"));
        }

        // 原本写对的双反斜杠和 \u4e00 不动
        {
            const QString raw = QStringLiteral(R"({"s": "$\\frac{1}{2}$ \u4e00"})");
            const QJsonDocument doc = QJsonDocument::fromJson(Reply::fixEscapes(raw).toUtf8());
            QCOMPARE(doc.object().value(QStringLiteral("s")).toString(), QStringLiteral("$\\frac{1}{2}$ 一"));
        }

        // 真正的换行（后跟英文字母或选项字母）必须留着，不被当成 LaTeX 命令
        {
            const QString raw = QStringLiteral(R"({"s": "line1\nhello\nA. item\r\nend"})");
            const QJsonDocument doc = QJsonDocument::fromJson(Reply::fixEscapes(raw).toUtf8());
            QCOMPARE(doc.object().value(QStringLiteral("s")).toString(),
                     QStringLiteral("line1\nhello\nA. item\r\nend"));
        }

        // markdown 围栏和前后文字都能提取
        {
            const Reply::Sheet sh1 = Reply::read(QStringLiteral("```json\n{\"kind\":\"other\"}\n```"));
            QVERIFY2(sh1.error.isEmpty(), qPrintable(sh1.error));
            QCOMPARE(sh1.kind, QStringLiteral("other"));

            const Reply::Sheet sh2 = Reply::read(QStringLiteral("好的，结果如下：{\"kind\":\"sheet\"} 以上"));
            QVERIFY2(sh2.error.isEmpty(), qPrintable(sh2.error));
            QCOMPARE(sh2.kind, QStringLiteral("sheet"));
        }
    }

void AiTests::testFixMathRules() {
        // \( \) \[ \] 和 $$...$$
        QCOMPARE(Reply::fixMath(QStringLiteral(R"(图像 \(v-t\) 和 \[x+1\])")),
                 QStringLiteral("图像 $v-t$ 和 $$x+1$$"));

        // 公式里的中文标点转英文，\text{} 内部中文保留
        QCOMPARE(Reply::fixMath(QStringLiteral(R"($f（x）=a，b；\text{当，且}$)")),
                 QStringLiteral(R"($f(x)=a,b;\text{当，且}$)"));

        // \dfrac \tfrac -> \frac
        QCOMPARE(Reply::fixMath(QStringLiteral(R"($\dfrac{1}{2}+\tfrac{3}{4}$)")),
                 QStringLiteral(R"($\frac{1}{2}+\frac{3}{4}$)"));

        // \left \right：简单括号去掉，含 \frac 的保留
        QCOMPARE(Reply::fixMath(QStringLiteral(R"($\left( x + 1 \right)$)")),
                 QStringLiteral("$(x + 1)$"));
        QCOMPARE(Reply::fixMath(QStringLiteral(R"($\left(\frac{1}{2}\right)$)")),
                 QStringLiteral(R"($\left(\frac{1}{2}\right)$)"));

        // \mathbf{R} 保持不变，Unicode ℝ 转为 \mathbf{R}
        QCOMPARE(Reply::fixMath(QStringLiteral(R"($x \in \mathbf{R}$)")),
                 QStringLiteral(R"($x \in \mathbf{R}$)"));
        QCOMPARE(Reply::fixMath(QStringLiteral("已知 $x \\in ℝ$")),
                 QStringLiteral(R"(已知 $x \in \mathbf{R}$)"));

        // 公式外 Unicode 数学符号转 LaTeX，连续符号合并为同一公式（不拼出 $$）
        QCOMPARE(Reply::fixMath(QStringLiteral("在 △ABC 中，∠A=30°，a≤b，且 x²=2，α≤β")),
                 QStringLiteral(R"(在 $\triangle ABC$ 中，$\angle A$=$30^\circ$，a$\le$b，且 $x^2$=2，$\alpha \le \beta$)"));

        // $ 不成对时不把整段弄坏
        const QString unpaired = QStringLiteral("价格 $50，第二段\n\n已知 $x>0$");
        QCOMPARE(Reply::fixMath(unpaired), QStringLiteral("价格 $50，第二段\n\n已知 $x>0$"));

        // $...$ 前后不多留空格
        QCOMPARE(Reply::fixMath(QStringLiteral("已知   $ x + 1 $  ，求值")),
                 QStringLiteral("已知 $x + 1$，求值"));
        QCOMPARE(Reply::fixMath(QStringLiteral("则 $f(x)$ 是（　　）")),
                 QStringLiteral("则 $f(x)$ 是（　　）"));
    }

void AiTests::testReplyStemNumberOptionsAndParts() {
        // 搬运 old/mod.rs cleans_stems & strips_part_labels + 题号规则 + 选项规则 + 选择题末尾括号
        const QString json = QStringLiteral(R"JSON({
            "kind": "paper",
            "questions": [
                {
                    "number": "3",
                    "kind": "choice",
                    "stem": "3. （12 分）下列正确的是（\n）",
                    "options": [
                        {"label": "A", "text": "A. 选项一"},
                        {"label": "B", "text": "（B）选项二"},
                        {"label": "", "text": "(C) A、B 两点"},
                        {"label": "D.", "text": "D、 选项四"}
                    ],
                    "answer": "B"
                },
                {
                    "number": "4",
                    "kind": "choice",
                    "stem": "（4）正确的是( A )",
                    "options": [
                        {"label": "A", "text": "$1$"},
                        {"label": "B", "text": "$2$"}
                    ],
                    "answer": "A"
                },
                {
                    "number": "2",
                    "kind": "solution",
                    "stem": "2.5 倍的体积是多少？",
                    "parts": [
                        "(1) 证明",
                        {"stem": "（2）求", "parts": ["② 说明", "(x+1) 的值"]}
                    ]
                },
                {
                    "number": "3",
                    "kind": "solution",
                    "stem": "3 个小球放入盒子"
                },
                {
                    "number": "3",
                    "kind": "solution",
                    "stem": "1. 若 $x>0$，求 $x$"
                },
                {
                    "number": "",
                    "kind": "solution",
                    "stem": "(5分) （1）求"
                }
            ]
        })JSON");

        const Reply::Sheet sh = Reply::read(json);
        QVERIFY2(sh.error.isEmpty(), qPrintable(sh.error));
        QCOMPARE(sh.questions.size(), 6);

        // 第 1 题：去题号“3.”、去分值“（12 分）”、合并拆行括号、去选项前缀、防误伤“A、B 两点”
        const auto &q0 = sh.questions[0];
        QCOMPARE(q0.type, QStringLiteral("single_choice"));
        QCOMPARE(q0.body.value(QStringLiteral("stem")).toString(), QStringLiteral("下列正确的是（　　）"));
        const QJsonArray opts = q0.body.value(QStringLiteral("options")).toArray();
        QCOMPARE(opts[0].toObject().value(QStringLiteral("text")).toString(), QStringLiteral("选项一"));
        QCOMPARE(opts[1].toObject().value(QStringLiteral("text")).toString(), QStringLiteral("选项二"));
        QCOMPARE(opts[2].toObject().value(QStringLiteral("label")).toString(), QStringLiteral("C"));
        QCOMPARE(opts[2].toObject().value(QStringLiteral("text")).toString(), QStringLiteral("A、B 两点"));
        QCOMPARE(opts[3].toObject().value(QStringLiteral("label")).toString(), QStringLiteral("D"));
        QCOMPARE(opts[3].toObject().value(QStringLiteral("text")).toString(), QStringLiteral("选项四"));

        // 第 2 题：去“（4）”，末尾手写 “( A )” 变成 “（　　）”
        QCOMPARE(sh.questions[1].body.value(QStringLiteral("stem")).toString(), QStringLiteral("正确的是（　　）"));

        // 第 3 题：“2.5 倍”不被当成题号 2；小问标签规则照旧版
        QCOMPARE(sh.questions[2].body.value(QStringLiteral("stem")).toString(), QStringLiteral("2.5 倍的体积是多少？"));
        const QJsonArray parts = sh.questions[2].body.value(QStringLiteral("parts")).toArray();
        QCOMPARE(parts[0].toObject().value(QStringLiteral("stem")).toString(), QStringLiteral("证明"));
        QCOMPARE(parts[1].toObject().value(QStringLiteral("stem")).toString(), QStringLiteral("求"));
        const QJsonArray subParts = parts[1].toObject().value(QStringLiteral("parts")).toArray();
        QCOMPARE(subParts[0].toObject().value(QStringLiteral("stem")).toString(), QStringLiteral("说明"));
        QCOMPARE(subParts[1].toObject().value(QStringLiteral("stem")).toString(), QStringLiteral("(x+1) 的值"));

        // 第 4/5 题：不误伤 “3 个” 和 “1. 若…”
        QCOMPARE(sh.questions[3].body.value(QStringLiteral("stem")).toString(), QStringLiteral("3 个小球放入盒子"));
        QCOMPARE(sh.questions[4].body.value(QStringLiteral("stem")).toString(), QStringLiteral("1. 若 $x>0$，求 $x$"));

        // 第 6 题：去“(5分)”，保留“（1）求”（小问编号不是分值）
        QCOMPARE(sh.questions[5].body.value(QStringLiteral("stem")).toString(), QStringLiteral("（1）求"));
    }

void AiTests::testReplyKeepsEverything() {
        // 填空题带着选项、小问，选择题带着小问：都留在题干里，图也跟着
        const auto sheet = Reply::read(QString::fromUtf8(R"J({"kind":"paper","questions":[
            {"number":"1","kind":"fill","stem":"能推出的序号是____","figures":[{"mark":"F1"}],"options":[{"label":"(1)","text":"有实根"},{"label":"（2）","text":"无实根","figure":"F2"}]},
            {"number":"2","kind":"fill","stem":"计算","parts":[{"stem":"$1+1=$____"},{"stem":"$2+2=$____"}]},
            {"number":"3","kind":"choice","stem":"选（　　）","options":[{"label":"A","text":"1"},{"label":"B","text":"2"}],"parts":[{"stem":"小问"}]}
        ]})J"));
        QCOMPARE(sheet.questions.size(), 3);
        const auto one = sheet.questions[0].body[QStringLiteral("stem")].toString();
        QVERIFY2(one.contains(QStringLiteral("（1）有实根")) && one.contains(QStringLiteral("（2）无实根")), qPrintable(one));
        QCOMPARE(sheet.questions[0].figures.size(), 2);
        QCOMPARE(sheet.questions[0].figures[1].path, (QJsonArray{QStringLiteral("figures"), 1}));
        const auto two = sheet.questions[1].body;
        QVERIFY2(two[QStringLiteral("stem")].toString().contains(QStringLiteral("（2）$2+2=$")), qPrintable(two[QStringLiteral("stem")].toString()));
        QCOMPARE(two[QStringLiteral("blanks")].toArray().size(), 2);
        QVERIFY(sheet.questions[2].body[QStringLiteral("stem")].toString().contains(QStringLiteral("（1）小问")));
}

void AiTests::testReplyFillBlanks() {
        const QString json = QStringLiteral(R"({
            "kind": "paper",
            "questions": [
                {
                    "number": "1",
                    "kind": "fill",
                    "stem": "已有 {{blank:5}} 和 {{blank:9}}",
                    "blank_answers": ["a", "b"]
                },
                {
                    "number": "2",
                    "kind": "fill",
                    "stem": "定义域是____，值域是______。",
                    "blank_answers": ["$x>0$", "$y>0$"]
                },
                {
                    "number": "3",
                    "kind": "fill",
                    "stem": "一空 $\\underline{\\quad}$，二空 \\_\\_\\_，三空（　　）。",
                    "blank_answers": ["1", "2", "3"]
                },
                {
                    "number": "4",
                    "kind": "fill",
                    "stem": "没有空位的题干"
                },
                {
                    "number": "5",
                    "kind": "solution",
                    "stem": "解答题里的（　　）和____不动"
                }
            ]
        })");

        const Reply::Sheet sh = Reply::read(json);
        QVERIFY2(sh.error.isEmpty(), qPrintable(sh.error));
        QCOMPARE(sh.questions.size(), 5);

        // 重新从 1 连着编号
        QCOMPARE(sh.questions[0].type, QStringLiteral("fill"));
        QCOMPARE(sh.questions[0].body.value(QStringLiteral("stem")).toString(),
                 QStringLiteral("已有 {{blank:1}} 和 {{blank:2}}"));

        // 旧版 fixes_underscore_blanks
        QCOMPARE(sh.questions[1].body.value(QStringLiteral("stem")).toString(),
                 QStringLiteral("定义域是{{blank:1}}，值域是{{blank:2}}。"));
        QCOMPARE(sh.questions[1].body.value(QStringLiteral("blanks")).toArray().size(), 2);

        // \underline{\quad}、\_\_\_、（　　）都换成空
        QCOMPARE(sh.questions[2].body.value(QStringLiteral("stem")).toString(),
                 QStringLiteral("一空 {{blank:1}}，二空 {{blank:2}}，三空{{blank:3}}。"));
        QCOMPARE(sh.questions[2].body.value(QStringLiteral("blanks")).toArray().size(), 3);

        // 无空位降级为解答题并给提示
        QCOMPARE(sh.questions[3].type, QStringLiteral("solution"));
        QVERIFY(!sh.questions[3].notes.isEmpty());
        QVERIFY(sh.questions[3].notes.first().contains(QStringLiteral("没认出空")));

        // 非 fill 不换空
        QCOMPARE(sh.questions[4].type, QStringLiteral("solution"));
        QCOMPARE(sh.questions[4].body.value(QStringLiteral("stem")).toString(),
                 QStringLiteral("解答题里的（　　）和____不动"));
    }

void AiTests::testReplyAllTypesAndFigures() {
        // 搬运并扩展 old/mod.rs builds_drafts_from_a_reply
        const QString json = QStringLiteral(R"({
            "kind": "paper",
            "questions": [
                {
                    "number": "1",
                    "section": "选择题",
                    "lines": [2, 6],
                    "goes_on": false,
                    "kind": "choice",
                    "stem": "如图，正确的是（　　）",
                    "options": [
                        {"label": "A", "text": "$1$", "figure": [10, 20, 50, 60]},
                        {"label": "B", "text": "$2$"}
                    ],
                    "answer": "B",
                    "figures": [{"bbox": [260, 10, 370, 120], "caption": "图 1", "position": "right"}],
                    "unsure": "手写字迹较淡"
                },
                {
                    "number": "2",
                    "kind": "choice",
                    "stem": "组合选（　　）",
                    "statements": ["① $a>0$", "② $b<0$"],
                    "options": [{"label": "A", "text": "①"}, {"label": "B", "text": "②"}],
                    "answer": "A"
                },
                {
                    "number": "3",
                    "kind": "choice",
                    "stem": "多选（　　）",
                    "multiple": true,
                    "options": [{"label": "A", "text": "1"}, {"label": "B", "text": "2"}, {"label": "C", "text": "3"}],
                    "answer": "AC"
                },
                {
                    "number": "4",
                    "kind": "judge",
                    "stem": "任意偶数都能被 2 整除",
                    "answer": "√"
                },
                {
                    "number": "5",
                    "kind": "solution",
                    "goes_on": true,
                    "lines": [15],
                    "stem": "（12 分）已知 $x>0$。",
                    "parts": [
                        "求 $x$；",
                        {"stem": "如下图，证明", "parts": [], "figures": [{"bbox": [250, 40, 380, 200], "caption": "图 2"}]}
                    ]
                }
            ]
        })");

        const Reply::Sheet sh = Reply::read(json);
        QVERIFY2(sh.error.isEmpty(), qPrintable(sh.error));
        QCOMPARE(sh.kind, QStringLiteral("paper"));
        QCOMPARE(sh.questions.size(), 5);

        // 单选 + 题干图 + 选项图（body 中不带 figures/figure）
        const auto &q0 = sh.questions[0];
        QCOMPARE(q0.type, QStringLiteral("single_choice"));
        QCOMPARE(q0.section, QStringLiteral("选择题"));
        QCOMPARE(q0.first, 2);
        QCOMPARE(q0.last, 6);
        QCOMPARE(q0.unsure, QStringLiteral("手写字迹较淡"));
        QCOMPARE(q0.body.value(QStringLiteral("answer")).toArray(), QJsonArray{QStringLiteral("B")});
        QVERIFY(!q0.body.contains(QStringLiteral("figures")));
        QVERIFY(!q0.body.value(QStringLiteral("options")).toArray()[0].toObject().contains(QStringLiteral("figure")));
        QCOMPARE(q0.figures.size(), 2);
        QCOMPARE(q0.figures[0].path, QJsonArray({QStringLiteral("figures"), 0}));
        QCOMPARE(q0.figures[0].box, QRectF(260, 10, 110, 110));
        QCOMPARE(q0.figures[0].caption, QStringLiteral("图 1"));
        QCOMPARE(q0.figures[0].side, QStringLiteral("right"));
        QCOMPARE(q0.figures[1].path, QJsonArray({QStringLiteral("options"), 0, QStringLiteral("figure")}));
        QCOMPARE(q0.figures[1].box, QRectF(10, 20, 40, 40));

        // 组合选、多选、判断
        QCOMPARE(sh.questions[1].type, QStringLiteral("combo_choice"));
        QCOMPARE(sh.questions[1].body.value(QStringLiteral("statements")).toArray().size(), 2);
        QCOMPARE(sh.questions[2].type, QStringLiteral("multi_choice"));
        QCOMPARE(sh.questions[2].body.value(QStringLiteral("answer")).toArray(),
                 QJsonArray({QStringLiteral("A"), QStringLiteral("C")}));
        QCOMPARE(sh.questions[3].type, QStringLiteral("judge"));
        QCOMPARE(sh.questions[3].body.value(QStringLiteral("answer")).toBool(), true);

        // 解答题 + 小问配图（body 里不带 figures）
        const auto &q4 = sh.questions[4];
        QCOMPARE(q4.type, QStringLiteral("solution"));
        QVERIFY(q4.goesOn);
        QCOMPARE(q4.first, 15);
        QCOMPARE(q4.last, 15);
        QCOMPARE(q4.body.value(QStringLiteral("stem")).toString(), QStringLiteral("已知 $x>0$。"));
        QVERIFY(!q4.body.value(QStringLiteral("parts")).toArray()[1].toObject().contains(QStringLiteral("figures")));
        QCOMPARE(q4.figures.size(), 1);
        QCOMPARE(q4.figures[0].path, QJsonArray({QStringLiteral("parts"), 1, QStringLiteral("figures"), 0}));
        QCOMPARE(q4.figures[0].caption, QStringLiteral("图 2"));
    }

void AiTests::testReplyErrors() {
        // 空内容
        QVERIFY(!Reply::read(QStringLiteral("")).error.isEmpty());
        QVERIFY(!Reply::read(QStringLiteral("   \n\t  ")).error.isEmpty());
        // 没有 JSON
        QVERIFY(!Reply::read(QStringLiteral("没有 JSON")).error.isEmpty());
        // 被截断的 JSON
        const Reply::Sheet trunc = Reply::read(QStringLiteral("{\"kind\":\"paper\",\"questions\":[{\"number\":\"1\",\"stem\":\"未完"));
        QVERIFY(trunc.error.contains(QStringLiteral("截断")));
        // 语法错误 JSON
        const Reply::Sheet bad = Reply::read(QStringLiteral(R"({"kind": "paper", "questions": [})"));
        QVERIFY(!bad.error.isEmpty());
        // 缺少题目
        QVERIFY(!Reply::read(QStringLiteral("{}")).error.isEmpty());
        QVERIFY(!Reply::read(QStringLiteral(R"({"kind":"paper","questions":[]})")).error.isEmpty());
    }

QTEST_MAIN(AiTests)
#include "AiTests.moc"
