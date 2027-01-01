#pragma once
#include "Bank.h"
#include <QObject>
#include <QHash>
#include <QSet>
#include <functional>

/// 资料：题库文件夹里的“资料/”，老师自己的学案、原卷、课件。
/// 以磁盘上的为准，在访达、资源管理器里怎么改都算数；数据库只记章节、标签、哪些题从里面来，以及用来搜的文字。
/// 路径一律相对“资料/”，用 / 分隔，空的是“资料/”本身。出错抛 BankError。
class Files {
public:
    using Ids = QList<qint64>;
    /// done(已完成, 总共) 返回 false 就停下
    using Progress = std::function<bool(qint64, qint64)>;
    explicit Files(Bank &bank);
    /// “资料/”在磁盘上的位置
    QString root() const;
    /// 某个文件的完整位置
    QString place(const QString &path) const;

    // ---- 和磁盘对一遍 ----

    /// 对一遍磁盘，数据库跟着变。大小和修改时间都没变的不再读内容。
    /// 返回 {added, removed, moved: [{id, from, to}], changed: [id], unsure: [{id, path, maybe: [path]}]}；isSame 表示什么都没变。
    /// busy 是正在写或者读不了的文件，这次先不管，过一会儿再对一遍
    QJsonObject scan(const Progress &progress = {});
    /// unsure 里的一条，老师认出是哪个文件；path 为空表示真的没有了
    void settle(qint64 id, const QString &path);

    // ---- 看 ----

    /// 全部文件夹，直接读磁盘，空的也有：[{path, name, depth, files, total}]，files 只算直接放着的，total 含下级。先上级后下级，同级按名字（数字按大小：2 在 10 前面）
    QJsonArray folders() const;
    /// 文件：[{id, path, name, folder, size, modified（毫秒）, kind, topics: [id], tags: [字], questions 收过几道题, hasText}]。
    /// filter：folder、deep（含下级，默认 true）、query（文件名和里面的文字）、topic（含下级章节）、tag、kind、unclassified、sort（name 默认、modified、size、kind）
    /// kind：lesson（.edudoc .wsd）、word（.docx .doc）、pdf、slides（.pptx .ppt）、sheet、picture、sketch（.geosketch）、media、text、other
    QJsonArray list(const QJsonObject &filter = {}) const;
    /// 单份资料也能读到不在磁盘上的记录，另有 isMissing。
    QJsonObject file(qint64 id) const;
    /// 点开一个章节时，这一节有几个文件，含下级：{章节编号: 个数}
    QJsonObject topicCounts() const;

    // ---- 放进来 ----

    /// 放进来之前先量一下：{files, bytes, free 磁盘还剩, same 内容已经有的个数, renamed 同名但内容不同的个数, skipped: [{path, why}]}
    QJsonObject measure(const QStringList &sources, const QString &folder) const;
    /// 复制文件和整个文件夹（保留里面的层次），原来的不动。目标位置已有同名同内容的跳过；同名不同内容的后来者叫“名字 (2).后缀”。
    /// 先写成临时文件，完整了再改名；中途停下已经放好的留着，不留半个文件。返回 {added: [id], skipped: [{path, why}], isStopped}
    QJsonObject copyIn(const QStringList &sources, const QString &folder, const Progress &progress = {});

    /// 放卷子时按内容复用已有资料。落盘前记下完整文件的位置和摘要，重新打开能接着收。
    qint64 copyForReading(const QString &source, const QString &target, qint64 item, QString prepared,
                          QByteArray hash, const std::function<void(const QString &, const QByteArray &)> &remember,
                          const Progress &progress = {});

    // ---- 整理 ----

    /// 返回新的路径
    QString makeFolder(const QString &parent, const QString &name);
    QString renameFolder(const QString &path, const QString &name);
    QString rename(qint64 id, const QString &name);
    /// 文件、文件夹挪到 folder 下面。章节和标签跟着走
    void move(const Ids &files, const QString &folder);
    QString moveFolder(const QString &path, const QString &folder);
    /// 移到系统废纸篓。收进题库的题还在。废纸篓不能用时不删，抛错
    void trash(const Ids &files);
    void trashFolder(const QString &path);
    /// 测试时换成别的做法，免得真的放进废纸篓
    static std::function<bool(const QString &)> toTrash;

    // ---- 记的东西 ----

    void setTopic(const Ids &files, qint64 topic, bool isOn);
    void setTag(const Ids &files, const QString &tag, bool isOn);
    /// 按文件名（和已经收进来的题）猜的章节，最像的在前，最多三个
    Ids guess(qint64 id) const;
    /// 搜索用的文字由界面给（Word、.wsd 由核心读，PDF 由系统读）。内容变了要重新给：needText 列出还没给过的
    void setText(qint64 id, const QString &text);
    Ids needText(int limit = 50) const;
    /// 这几道题是从这个文件收进来的
    void link(qint64 file, const Bank::Ids &questions);
    Bank::Ids questionsFrom(qint64 file) const;
    /// 题从哪些文件来：[{id, path, isMissing}]
    QJsonArray sourcesOf(qint64 question) const;

private:
    friend class Imports;
    void link(qint64 file, const Bank::Ids &questions, bool notify);
    Bank &bank;
    QString directory;
    QHash<QString, QSet<QString>> readingNames;
    void relocate(const QString &from, const QString &to, bool tree);
    qint64 record(const QString &path, qint64 size, qint64 modified, const QByteArray &hash);
};

/// 盯着“资料/”，外面改了什么就说一声。几下连着的改动合成一次
class FileWatch : public QObject {
    Q_OBJECT
public:
    explicit FileWatch(const QString &root, QObject *parent = nullptr);
signals:
    void changed();
};
