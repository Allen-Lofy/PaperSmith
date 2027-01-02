#pragma once
#include "Db.h"
#include <QElapsedTimer>
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QStringList>
#include <functional>
#include <memory>

class QLockFile;

/// 一个题库就是一个文件夹：library.sqlite 存题目、章节、试卷，assets/ 存配图，资料/ 是老师自己的文件。
/// 所有读写都从这里走。题目、试卷、题型都用 JSON 表示，字段名和旧 PaperSmith 一样。出错时抛 BankError。
class Bank {
public:
    using Ids = QList<qint64>;

    // ---- 打开 ----

    /// 没有就新建。旧版 PaperSmith 的题库打不开，也不会被改动
    explicit Bank(const QString &folder);
    ~Bank();
    /// 表结构是第几版；没有题库返回 0
    static int version(const QString &folder);
    const QString &folder() const { return root; }
    /// 每改一次加 1，界面拿它判断要不要重新读
    quint64 revision() const { return changes; }
    /// 备份数据库到 backups/，一天一份，留最近 10 份。返回文件名，今天已经有了就返回空
    QString backUp();

    // ---- 题目 ----

    /// 新建（没有 id）或修改，返回存好的题
    QJsonObject save(QJsonObject question);
    /// 一批一起存，要么全存下，要么一道不存。返回编号。导入用
    Ids saveAll(const QList<QJsonObject> &questions);
    QJsonObject question(qint64 id) const;
    /// 符合条件的题，按次序。filter 的写法：
    /// query 搜索词；subject、type_id、difficulty、grade、tag；knowledge_point 含下级；unclassified 没归类；
    /// ungraded 没填年级；paper 某份试卷里的，按卷面次序；deleted 回收站；since 这个时间以后入库的（同 created_at 的写法）；sort：updated（默认）、created、difficulty
    Ids list(const QJsonObject &filter = {}) const;
    /// 放进回收站、放回来。在试卷里的题也可以放进回收站，试卷里照样显示
    void remove(const Ids &ids);
    void restore(const Ids &ids);
    /// 彻底删掉。还在试卷里的不删，返回这些题
    Ids purge(const Ids &ids);
    /// 一批题改同样几项：subject、grade、difficulty、type_id 之外的都不接受
    void change(const Ids &ids, const QJsonObject &fields);
    void setTopic(const Ids &ids, qint64 topic, bool isOn);
    void setTag(const Ids &ids, const QString &tag, bool isOn);
    /// 另存为变式，记着原题。给了 paper 就把那份卷里的原题换成变式
    QJsonObject saveVariant(qint64 id, QJsonObject question, qint64 paper = 0);
    /// 同一家的变式：原题和它的各个变式，不含自己
    Ids variants(qint64 id) const;
    /// 带格式的正文，由核心给出和使用。改过题目以后作废，返回空
    QString rich(qint64 id) const;
    void setRich(qint64 id, const QString &rich);
    QStringList tags() const;
    QStringList subjects() const;
    /// [{grade, count}]，按学段排，没填的在最后
    QJsonArray grades(const QString &subject = {}) const;

    // ---- 查重 ----

    /// 和这道题一样或很像的：[{id, level}]。level：same 同一道题，numbers 只换了数字，maybe 可能是类题。
    /// 给的可以是还没存的题。maybe 只在出过的卷里找，靠章节和题型猜
    QJsonArray similar(const QJsonObject &question, int limit = 8) const;

    // ---- 教材章节（知识点） ----

    /// [{id, parent_id, subject, name, order, grade, count}]，count 只算直接挂着的
    QJsonArray topics(const QString &subject = {}) const;
    qint64 addTopic(const QString &subject, qint64 parent, const QString &name);
    void renameTopic(qint64 id, const QString &name);
    void setTopicGrade(qint64 id, const QString &grade);
    /// 移到 parent 下面第 index 个
    void moveTopic(qint64 id, qint64 parent, int index);
    /// 删掉它和下级会影响 {topics, questions}
    QJsonObject topicUsage(qint64 id) const;
    /// 题目不删，只是不再挂在上面
    void removeTopic(qint64 id);
    qint64 topicAt(const QString &subject, const QStringList &path);
    /// 照目录文件建章节，已有的同名章节沿用
    void addOutline(const QJsonObject &outline);

    // ---- 试卷 ----

    /// [{id, title, kind, grade, held_on, question_count, total_score, updated_at}]，最近改的在前
    QJsonArray papers() const;
    QJsonObject paper(qint64 id) const;
    /// 整份存。sections：[{title, note, items: [{question_id, score, figure_overrides}]}]
    QJsonObject savePaper(QJsonObject paper);
    void removePaper(qint64 id);
    /// 这道题在哪些试卷里：[{id, title, kind, number, held_on}]
    QJsonArray papersWith(qint64 question) const;
    static double total(const QJsonObject &score);
    /// 加进试卷，按题型归到大题里；已经在里面的跳过。返回存好的卷
    QJsonObject addToPaper(qint64 paper, const Ids &ids);
    /// 同样归好，只是不存；paper 可以是空的
    QJsonObject grouped(QJsonObject paper, const Ids &ids) const;
    /// 这道题能换成哪些：同章节、同题型，不在 except 里；没出过的在前，难度近的在前
    Ids substitutes(qint64 question, const Ids &except, int limit = 20) const;

    // ---- 题型 ----

    /// 内置的在前，自建的按名字排
    QJsonArray types() const;
    QJsonObject type(const QString &id) const;
    QJsonObject saveType(QJsonObject type);
    /// 自建的删掉（没有题在用时），内置的恢复原样
    void removeType(const QString &id);

    // ---- 配图 ----

    /// 存一张图，同样的只存一份。返回 {key, kind, display, width, height}
    QJsonObject addPicture(const QByteArray &bytes);
    QJsonObject picture(const QString &key) const;
    /// 显示用的文件在哪；没有返回空
    QString pictureFile(const QString &key) const;
    /// 没有题用到的图，放进 assets/不用的/，不直接删。返回几张
    int sweepPictures();

    // ---- 改题 ----

    /// 把编辑区里改过的写回题目内容。before、after 是核心在打开时、现在给出的各项（edu_query 的 question），只写有变化的
    /// 编辑器里标好的试题（核心的 questions 查询给的）变成题目：{number, section, score, type_id, body, concern, like 题库里已有的那道, level}。只存配图，题目还没存
    QJsonArray collected(const QJsonObject &harvest);
    QJsonObject edited(const QJsonObject &type, QJsonObject body, const QJsonObject &before, const QJsonObject &after);

    // ---- 交给核心排版 ----

    /// 放进文档的题记着它是哪一道、哪一版：“编号 内容的指纹”。只看内容，改章节、难度、标签不算改过
    static QString source(const QJsonObject &question);
    /// 文档里记的来源是现在题库里的哪一道，没有或在回收站里返回 0；isChanged 是放进文档以后内容改过没有
    qint64 find(const QString &source, bool *isChanged = nullptr) const;

    /// 一道题。how 里可以有 number（0 不编号）、width（毫米）、isEditing、answers {place, detail}
    QJsonObject sheet(const QJsonObject &question, const QJsonObject &how) const;
    /// 整份卷。output：place 答案放哪（none、hidden、each、section、end、only）、detail 多详细（answer、brief、full）、
    /// scores 写不写分值、room 学生卷里解答题要不要留空、subtitle 标题下面那行（不写就由核心写几题、多少分）
    QJsonObject sheet(const QJsonObject &paper, const QJsonObject &output, bool isForScreen) const;

private:
    friend class Files;
    friend class Imports;
    friend class Share;
    static QString checkedPictureKey(const QByteArray &bytes);
    static QJsonObject checkedType(QJsonObject type);
    void writeType(QJsonObject type);
    QJsonObject layout(const QJsonObject &question, int number) const;
    void addPictures(QJsonObject &sheet) const;
    void migrate();
    void fillUuids();
    void fillPrints();
    void index(qint64 id, const QJsonObject &body);
    QJsonObject normalized(QJsonObject question) const;
    void checkTopic(qint64 id) const;
    void fillFigures(QJsonObject &body) const;
    QString topicSubject(qint64 id) const;
    void touch() { ++changes; }
    /// 存一道，只给编号
    qint64 store(QJsonObject question, bool notify = true);
    struct SimilarIndex {
        struct Entry { qint64 id; QString exact, shape; QByteArray sketch; };
        QList<Entry> entries;
        QMultiHash<size_t, qsizetype> keys;
        QHash<QByteArray, std::pair<qint64, qint64>> sketchLeaders;
    };
    SimilarIndex similarIndex() const;
    QJsonArray similar(const QJsonObject &question, int limit, const SimilarIndex *index) const;
    /// 题型读一次记住，画每道题、存每道题都要用。自己改了就重读；别处改的文件最多过两秒认出来
    mutable QJsonArray kinds;
    mutable QElapsedTimer kindsRead;

    QString root;
    sqlite3 *db = nullptr;
    std::shared_ptr<QLockFile> lock;
    quint64 changes = 0;
};

/// 题目内容合不合题型的结构，不合就抛 BankError
void checkBody(const QJsonObject &type, const QJsonObject &body);
/// 这种题型的空题目；给了旧内容就把能用的留下，换题型用
QJsonObject bodyFor(const QJsonObject &type, const QJsonObject &old = {});
/// 编辑器里标好的一道试题（核心查询 questions 的一项）变成题目：{number, section, type_id, body, score, concern}
QJsonObject questionFrom(const QJsonObject &harvested, const std::function<QJsonObject(const QString &)> &typeOf);
/// 内置题型，不用打开题库
QJsonObject builtInType(const QString &id);
/// 某种样式的 n 个选项标签：upper、lower、circled、tiangan、custom
QStringList optionLabels(const QString &style, const QString &custom, int n);
/// 内容里用到的配图
QStringList pictureKeys(const QJsonValue &body);
QString newUuid();
