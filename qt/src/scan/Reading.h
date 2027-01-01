#pragma once
#include "Reader.h"
#include <QObject>

/// 认一页。先看整页，分出有几道题、各在第几行；再一道一张原图放大了认一遍，互相核对，不一样的题再认一次定夺。
/// 只认一遍时，十几页里总有几处抄错，模型还会顺手“改正”原题；每遍错的地方不一样，所以核对很管用
class Reading : public QObject {
public:
    struct Result {
        /// 出错时是给用户看的一句话
        QString error;
        bool canRetry = false;
        /// 答题纸、封面，没有题
        bool isEmpty = false;
        QString title;
        QJsonArray drafts;
        /// 服务按这个收钱
        qint64 input = 0, output = 0;
        bool isService = false;
        int seconds = 0;
    };
    using Done = std::function<void(const Result &)>;
    /// done 在界面线程里叫一次；这个对象先没了就不叫，正在发的也停下
    Reading(const Ai::Settings &settings, const QImage &page, const Reader::Options &options, bool isCareful, Reader::Keep keep, Done done, QObject *parent = nullptr);
    ~Reading();
    /// 检查工具用：每问一次告诉它发了什么图、回了什么
    static inline std::function<void(const QString &step, const QList<QImage> &, const QString &)> watch;

private:
    void ask(const QString &step, const QString &prompt, const QList<QImage> &images, std::function<void(const Ai::Answer &, const Reply::Sheet &)> then);
    void read();
    void check();
    void magnify();
    void finish(const QString &error = {}, bool canRetry = false);
    void finish(const Ai::Answer &answer);
    Ai::Settings settings;
    QImage page;
    Reader::Options options;
    bool isCareful;
    Reader::Keep keep;
    Done done;
    Reader::Prepared prepared;
    Reply::Sheet sheet;
    std::unique_ptr<Web::Request> request;
    Result result;
    std::shared_ptr<bool> alive = std::make_shared<bool>(true);
};
