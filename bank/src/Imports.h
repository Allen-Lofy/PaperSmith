#pragma once
#include "Bank.h"
#include "Files.h"
#include <QHash>

/// 入库：一份放在“资料/”里的卷子（扫描件、照片、PDF）一版一版识别成草稿，老师校对后才存成题目。
/// 进度都在数据库里，关掉程序、强行退出后接着来。识别本身（看图、联网）不在这里，这里只管记和存。出错抛 BankError
class Imports {
public:
    using Ids = QList<qint64>;
    Imports(Bank &bank, Files &files);

    // ---- 一份卷子 ----

    /// 开始一份，pages 是页数。同一个文件（按内容认）已经在识别的，返回原来那份
    qint64 start(qint64 file, int pages);
    /// 先排上队，页数等轮到它、打开了再补（opened）。已经有的返回原来那份，不改它的默认值
    qint64 startPending(qint64 file, const QJsonObject &defaults);
    void opened(qint64 job, int pages);
    /// 下一份要在本机读的文档 {id, path, needsOpen}，没有就是空的
    QJsonObject nextDocument() const;
    /// 还没打开数过页数的扫描件
    QList<qint64> needsOpening(int limit) const;

    // ---- 一批卷子 ----
    // 先把要复制的全记下来，再一份份复制、登记；中途退出，重新打开题库接着做

    /// items 是 [{sources: 原来的位置（几张照片合成一份时有几个）, target: 放到资料里的哪里}]，skipped 是 [{path, why}]
    qint64 startBatch(const QString &title, const QJsonObject &defaults, const QJsonArray &items, const QJsonArray &skipped);
    /// [{id, title, skipped}]，新的在前
    QJsonArray batches() const;
    /// [{id, name, job, error, pending}]
    QJsonArray batchItems(qint64 batch) const;
    QJsonObject nextCopy() const;
    /// 复制好了、还没改成正式名字时记一笔，断在这里也找得回来
    void preparedCopy(qint64 item, const QString &path, const QByteArray &hash);
    /// 同样几张照片以前合成过，就用那份；没有返回 0
    qint64 assembledPhotos(qint64 item, const QByteArray &photos);
    /// file 为 0 表示没成，error 是原因
    void finishCopy(qint64 item, qint64 file, const QJsonObject &defaults, const QString &error = {});
    void cancelCopies();
    void retryCopy(qint64 item);
    /// [{id, file, path, title, pages, waiting, done, empty, failed 各几页, drafts 待校对几道, saved, skipped, isPaused, isMissing 原文件找不到, needsOpen 还没打开过, batch 哪一批, concerns 有疑问几道}]。新的在前，同一批的照放进来的次序
    QJsonArray list() const;
    QJsonObject job(qint64 id) const;
    void setPaused(qint64 id, bool isOn);
    /// 存进题目时一起写上的：subject、grade、source_exam、source_year、source_region、topics [id]、tags。只改给出的几项
    /// 另有 reading：{isMarked, hidesName, isCareful, solves, redraws, sorts, masks: {"页码": [[左, 上, 右, 下]]}}，是怎么识别，不写进题目
    void setDefaults(qint64 id, const QJsonObject &fields);
    QJsonObject defaults(qint64 id) const;
    /// 从入库里拿掉：草稿删掉，已经存进题库的题和资料里的文件都不动
    void remove(qint64 id);

    // ---- 页 ----

    struct Page { qint64 job = 0; int page = 0; };
    /// 接下来要识别的几页：没暂停、文件还在的，先开始的那份先来，按页码。程序上次退出时正在识别的页算没识别过
    QList<Page> waiting(int limit, bool scansOnly = false) const;
    /// [{page, status: waiting | reading | done | empty | failed, error, drafts}]
    QJsonArray pages(qint64 id) const;
    void setReading(Page page);
    bool isReading(Page page) const;
    /// 放回正在识别的页，跳过、重认或拿掉的页不用动
    void release(Page page);
    /// 识别好了。drafts 是 [{question, layout}]，写法见 drafts()。layout.goesOn 为真表示接着前一页没写完的那道。
    /// 先后次序不定（几页同时识别）；这一页原来没校对的草稿换成新的，已经存进题库、跳过的留着。没有题的记成 empty
    void store(Page page, const QJsonArray &drafts);
    /// 整份文档一次存好，键是页码
    void storeDocument(qint64 job, const QMap<int, QJsonArray> &drafts);
    void fail(Page page, const QString &why);
    /// 再识别一遍
    void retry(Page page);
    /// 这一页没有题，不识别
    void skipPage(Page page);

    // ---- 草稿 ----

    /// 一份里的全部草稿，按页和次序：[{id, page, status: waiting | saved | skipped, question, layout, saved 存成了哪道题, like 题库里已有的那道, level}]。
    /// help 按 solve、redraw 给进度和出错原因，question 带已合入的结果。
    /// question 和 Bank::save 收的一样，没有 id。layout：{regions: [{page, rect}], figures: [{path, page, rect}], unsure, goesOn, section}，rect 是 [左, 上, 右, 下]，按页面宽高的比例
    /// help 里是 AI 帮着做的：solve、redraw、sort。question 里的 knowledge_points 可能夹着要新建的章节，写成从上到下的名字
    QJsonArray drafts(qint64 id) const;
    QJsonObject draft(qint64 id) const;
    /// 校对时改过的题目和题框，随改随存
    void change(qint64 draft, const QJsonObject &question, const QJsonObject &layout);
    /// 存成题目，返回编号。默认值（setDefaults）补进没填的项；origin 是 recognized；记下从哪个文件来（Files::link）。要么全存下，要么一道不存。
    /// asPaper 为真时顺便收成一份卷，和存题是同一步；只能是同一份卷子里的题
    Ids accept(const Ids &drafts, bool asPaper = false);
    /// 题库里已经有这一道：不再存第二份，草稿记成就是它
    void reuse(qint64 draft, qint64 question);
    /// 已经存进题库的这几道，按卷头上的名字收成一份份卷（没有就新建，有了就补进去）：大题照原卷分，题按题号排。返回卷的编号
    Ids gather(const Ids &drafts);
    void skip(const Ids &drafts);
    /// 跳过的、已经存了的放回来重新校对。存成的那道题不动
    void reopen(const Ids &drafts);
    /// 和前一道合成一道：前一道在前。题干、选项、小问、配图、题框都接上
    void joinPrevious(qint64 draft);
    /// 从第 part 个小问（0 起）或者题干的第 at 个字起拆成另一道，紧跟在后面；part 为 -1 时看 at。返回新的那道
    qint64 split(qint64 draft, int part, int at);

    struct Help { qint64 draft = 0; QString kind; qint64 job = 0, ticket = 0; };
    /// 模型不能看图时，可以只取不带图的待办。
    QList<Help> helps(int limit, bool withPictures = true) const;
    void want(const Ids &drafts, const QString &kind);
    /// 领到的票号只在这次工作有效。
    void setHelping(Help &help);
    bool isHelping(const Help &help) const;
    void releaseHelp(const Help &help);
    /// solve 收题库格式的答案、解析，differs 是几次算得不一样，note 是它自己说的疑问；redraw 收 figures，每项有 path、original、asset、aspect、note。
    void helped(const Help &help, const QJsonObject &result);
    void helpFailed(const Help &help, const QString &why);
    void undoHelp(qint64 draft, const QString &kind);
    /// 帮手用识别原稿和手改内容，始终从原图开始。
    QJsonObject helpDraft(const Help &help) const;

    // ---- 归章节 ----
    // reading.sorts：known 只归到已有的章节，new 没有合适的就新建，别的不归。结果先记在草稿上，入库时才新建章节

    /// 一批要归的题，同一份卷子的。adds 是可以新建
    struct Sorting { qint64 job = 0; QString subject; bool adds = false; Ids drafts; qint64 ticket = 0; };
    /// 领几批，每批最多 size 道；一份卷子同时只领一批。等校对的时候已经入库、还没有章节的也算
    QList<Sorting> takeSortings(int count, int size);
    bool isSorting(const Sorting &) const;
    /// 和 drafts 一一对应的题目
    QJsonArray sortingQuestions(const Sorting &) const;
    /// 这份卷子前面的题打算新建的章节
    QList<QStringList> plannedTopics(qint64 job) const;
    /// answers 和 drafts 一一对应，每项是章节编号，或者从上到下的名字。返回有没有改到已经入库的题
    bool sorted(const Sorting &, const QList<QJsonArray> &answers);
    void sortingFailed(const Sorting &, const QString &why);
    void releaseSorting(const Sorting &);
    void wantTopics(const Ids &drafts);
    void dropTopics(qint64 draft);
    /// 设成只归到已有的，可是这个学科一个章节也没有
    bool wantsTopics(qint64 job) const;

private:
    void rebuild(qint64 job);
    Ids gather(const Ids &drafts, qint64 wholeJob);
    void mark(const Ids &drafts, const QString &status);
    QJsonArray tidiedTopics(const QJsonArray &given, const QString &subject, bool adds, const QList<QStringList> &planned) const;
    Ids madeTopics(const QJsonArray &topics, const QString &subject);
    /// {status, error, topics}，没有这回事时是空的
    QJsonObject topicsOf(qint64 draft) const;
    mutable quint64 checkedRevision = 0;
    mutable qint64 checkedVersion = -1;
    mutable QHash<qint64, QJsonObject> matches;
    Bank &bank;
    Files &files;
};
