/* 核心和界面之间的全部接口。Qt 直接包含这个文件，Swift 一边在 Sources/CoreAPI 里实现。
 *
 * - 长度单位是磅，原点在左上角，y 向下。文字一律是 UTF-16，个数按 UTF-16 算。
 * - 变长的结果通过 EduGive 交出来，只在回调期间有效，要留就复制。
 * - 所有函数都在同一个线程里调用。
 */
#ifndef EDU_H
#define EDU_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct EduEditor EduEditor;
typedef struct EduDrawing EduDrawing;

typedef struct { double x, y; } EduPoint;
typedef struct { double x, y, width, height; } EduRect;

/* 接收一段数据。bytes 按各函数的说明解释，count 是字节数 */
typedef void (*EduGive)(void *sink, const void *bytes, int64_t count);

/* 路径的一步：0 起点，1 直线，2 二次曲线（控制点、终点），3 三次曲线（两个控制点、终点），4 闭合 */
typedef void (*EduStep)(void *sink, int32_t kind, const EduPoint *points);

/* 字体。name 是要的字体；没有粗体时描粗 thickness（字号的几分之几），没有斜体时往右推斜 slant，横向压到 squeeze */
typedef struct {
    const uint16_t *name;
    int32_t nameCount, isBold, isItalic;
    double size, slant, squeeze, thickness;
} EduFont;

/* ---- 核心向界面要的：量字和图片 ---- */

typedef struct {
    /* traits 依次写入：真有粗体、真有斜体、要的就是这种字体。字体族名（UTF-16）从 give 交出 */
    void (*face)(const uint16_t *name, int32_t count, int32_t isBold, int32_t isItalic, int32_t traits[3], void *sink, EduGive give);
    /* 上高、下深、下划线位置（向上为正）、下划线粗细 */
    void (*metrics)(const EduFont *font, double out[4]);
    double (*width)(const EduFont *font, const uint16_t *text, int32_t count);
    /* 笔画实际占的范围，原点在基线左端 */
    EduRect (*ink)(const EduFont *font, const uint16_t *text, int32_t count);
    /* 第 index 个字符前面的横向位置 */
    double (*caret)(const EduFont *font, const uint16_t *text, int32_t count, int32_t index);
    /* positions 是每个字符从哪里画起，可以为空 */
    void (*outline)(const EduFont *font, const uint16_t *text, int32_t count, const EduPoint *positions, void *sink, EduStep step);

    /* 图片的像素大小，读不出时返回 0 */
    int32_t (*pixels)(const void *bytes, int64_t count, int32_t size[2]);
    /* 换成 PNG。crop 是只留下的一块，单位像素，可以为空 */
    void (*convert)(const void *bytes, int64_t count, const EduRect *crop, void *sink, EduGive give);
    /* 把绘图指令画成 PNG，1 个单位是 1 个像素，底是透明的 */
    void (*render)(const EduDrawing *drawing, int32_t width, int32_t height, void *sink, EduGive give);
    /* 按 Windows 代码页解码，结果是 UTF-16。认不出就不调用 give */
    void (*decode)(const void *bytes, int64_t count, int32_t codepage, void *sink, EduGive give);
    /* 两块图形相交，subtracts 为真时是从第一块里去掉第二块。都是折线：每个点三个数，起点（1）还是接着（0）、x、y，
     * count 是数的个数；结果从 give 交出，写法一样 */
    void (*combine)(const double *a, int32_t aCount, const double *b, int32_t bCount, int32_t subtracts, void *sink, EduGive give);
    /* 经字体后备链后仍找不到字形的字符（UTF-16），从 give 交出；可为空 */
    void (*missing)(const EduFont *font, const uint16_t *text, int32_t count, void *sink, EduGive give);
} EduHost;

/* 程序启动时设一次，在打开文档之前 */
void edu_host(const EduHost *host);
/* 规则和默认值，name 是界面资源里 JSON 的名字，内容就是那个 JSON。不认识或读不懂时返回 0。
 * 用户自己存的模板、收藏等也从这里交进来，name 写成“user/文件夹/名字”；改动从 edu_query 的 writes 取 */
int32_t edu_config(const char *name, const void *json, int64_t count);

/* ---- 文档 ---- */

/* 空白文档 */
EduEditor *edu_new(void);
/* 打开 .wsd、.docx 或本软件的格式，按内容认。打不开时返回空，原因（UTF-16）从 give 交出 */
EduEditor *edu_open(const void *bytes, int64_t count, void *sink, EduGive give);
void edu_close(EduEditor *editor);

enum { EDU_WSD = 0, EDU_WORD = 1, EDU_NATIVE = 2 };
/* 存成 kind 的格式。成功返回 1，give 交出文件内容；失败返回 0，give 交出原因（UTF-16） */
int32_t edu_save(EduEditor *editor, int32_t kind, void *sink, EduGive give);
/* 文件已经写好，从现在起算没有改动 */
void edu_saved(EduEditor *editor);

/* ---- 显示 ---- */

typedef struct {
    /* 排版每变一次加一。变了才需要重新取各页 */
    int64_t revision;
    int32_t pages, caretPage;
    double pageWidth, pageHeight;
    /* 光标，宽度没有意义 */
    EduRect caret;
    int32_t isMath, hasSelection, isComposing, canUndo, canRedo, isModified;
} EduState;
void edu_state(EduEditor *editor, EduState *out);

/* 编辑提示：公式底色、段落标记、试题范围线。打印和导出用 EDU_OUTPUT，按文档的版本排，不带任何提示 */
enum { EDU_AID = 1, EDU_MARKS = 2, EDU_GUIDES = 4, EDU_OUTPUT = 8,
       /* 打开着的窗口里要预览、打印的一面，例如拼版 */ EDU_SHEET = 16,
       /* 单独取画布的栅格、画布的边框和选中的点。盖在页面上，栅格用相乘的方式 */ EDU_GRID = 32, EDU_BOARD = 64 };
/* 输出时有几页 */
int32_t edu_output_pages(EduEditor *editor);
EduDrawing *edu_page(EduEditor *editor, int32_t page, int32_t options);
/* 播放：一页里的第几步，-1 是一开始就看得到的。有哪些步、怎么出现，用 edu_query 的 "play 页码" 取 */
EduDrawing *edu_play_step(EduEditor *editor, int32_t page, int32_t step);

enum { EDU_SELECTION = 0, EDU_COMPOSITION = 1, EDU_FOUND = 2 };
/* 选区、正在组的字、查找到的各处在这一页上占的几块，give 交出一串 EduRect */
void edu_rects(EduEditor *editor, int32_t what, int32_t page, void *sink, EduGive give);

/* 绘图指令：一串字节，本机字节序，各项紧挨着，不对齐。i32、f64 是整数和小数。
 *   颜色 = 四个 f64，红绿蓝和不透明度，0 到 1
 *   变换 = 六个 f64，x' = a·x + c·y + tx，y' = b·x + d·y + ty
 *   路径 = i32 步数，每步是 i32 种类（同 EduStep）和它的点
 *   字符串 = i32 个数和 UTF-16
 * 每条以 i32 开头：
 *   1 裁剪    路径，i32 奇偶规则（1 是，0 按绕向）
 *   2 去掉最近一层裁剪
 *   3 填充    路径，颜色，i32 奇偶规则
 *   4 描线    路径，颜色，f64 线宽，i32 线头（平、圆、方），i32 转角（尖、圆、平），f64 尖角上限，i32 虚线项数，各段长度，变换
 *   5 文字    字符串，字体（字符串名字，i32 粗，i32 斜，f64 字号、推斜、压窄、描粗），i32 有没有位置，每个字符的位置，颜色，变换
 *   6 图片    i64 编号，四个 f64 的范围，变换，i32 放大时要平滑，f64 不透明度
 *   7 渐变    i32 色标数，每个是 f64 位置和颜色，起点，终点。铺满当前裁剪范围
 */
const void *edu_drawing_bytes(const EduDrawing *drawing, int64_t *count);
/* 把一段标记单独排出来，画在公式按钮上。size 是字号，color 写成 #RRGGBB，box 得到宽和高，图从左上角画起 */
EduDrawing *edu_snippet(const uint16_t *markup, int32_t count, double size, const char *color, double box[2]);
/* 指令里的图片，原样的文件内容。编号不会重复使用，可以按编号缓存解码结果 */
void edu_drawing_picture(const EduDrawing *drawing, int64_t picture, void *sink, EduGive give);
void edu_drawing_free(EduDrawing *drawing);
/* 题库的试卷排成文档，json 见 bank/README.md 的“交给核心的试卷”。读不懂时返回空，原因从 give 交出。
 * isEditing 为 true 时是在改一道题，各项现在的内容从 edu_query 的 question 取 */
EduEditor *edu_paper(const void *json, int64_t count, void *sink, EduGive give);
/* 只画不改：写法同上，要有 width（毫米）。裁到内容的高度，box 得到宽和高 */
EduDrawing *edu_question(const void *json, int64_t count, double box[2]);
/* 把 GeoSketch 的构造脚本画成题库里能接着改的图形。json 是 UTF-8 的 {"script": "…", "width": 毫米（可省）}。
 * 成功返回 1，give 交出 UTF-8 的 {"figure": Packed, "skipped": […], "width": 毫米, "height": 毫米}；
 * 写 {"scripts": ["…", …]} 时是一组要并排看的图，坐标轴、比例、画框一样大，交出 {"figures": [每张同上]}；
 * 脚本有错时返回 0，give 交出 {"errors": ["第 3 行：…"]} */
int32_t edu_script(const void *json, int64_t count, void *sink, EduGive give);
/* GeoSketch 构造脚本的常用写法、例子和照图重画的规矩（UTF-8），给 AI 当说明书 */
void edu_script_guide(void *sink, EduGive give);
/* 表单里的小图。form 是哪一页，index 是图的编号，box 得到宽和高。没有时返回空 */
EduDrawing *edu_picture(EduEditor *editor, const char *form, int32_t index, double box[2]);

/* ---- 编辑 ---- */

/* 执行一条命令，名字见 CoreAPI/Commands.swift。extend 为 1 时移动光标会扩大选区。不能执行时返回 0 */
int32_t edu_command(EduEditor *editor, const char *name, int32_t extend);
/* 命令现在的样子，画按钮用。没有这个命令时是 0 */
enum { EDU_KNOWN = 1, EDU_ENABLED = 2, EDU_ON = 4 };
int32_t edu_command_state(EduEditor *editor, const char *name);
/* 带值的设置，做不了时返回 0：
 *   text.font 字体名　text.size 磅　text.color #RRGGBB
 *   table.insert “行 列”，后面加 small 是各列用默认宽度，否则占满整行　table.fill #RRGGBB，空的是去掉底色
 *   table.line “#RRGGBB 毫米”，接下来画的表格线，空的是默认的线
 *   form.页.行 值　改表单里的一行，页见 edu_query 的 form
 *   search.query JSON（各项同 search 里的 query）　search.show 第几处　search.scope 限定或放开范围　search.keep 收藏现在的写法
 *   paste.fragment、paste.original 粘贴 copy.fragment 给出的内容，后一个保留原来的样式　paste.rtf、paste.rtf.original 粘贴 RTF（原文或 base64: 加编码后的字节），前一个只有文字、没有公式图表时返回 0，由界面当文字粘贴　paste.marked 转换粘贴，连 Markdown 的标题、列表、表格也转　paste.text 粘贴文字，认得 LaTeX　paste.tables 文字里有 Markdown 表格时同 paste.marked，没有就返回 0　paste.html 把有表格的 HTML 片段转换成可编辑的内容，没有表格或光标在公式、表格、画布里时返回 0　paste.wsd、paste.wsd.original 粘贴 EduEditer 的剪贴板内容（base64）
 *   insert.picture “每英寸点数 base64”　export pdf 或 docx，先打开选版本的窗口
 *   answer “页 x y 第几项”，点答题括号后选的　column.move “页 x y 容差 移动多少”，拖表格竖线
 *   insert.sketch GeoSketch 的画板或剪贴板内容　paste.shapes 粘贴 copy.shapes 给出的图形
 *   brush.color #RRGGBB　brush.width 毫米　brush.dash、brush.arrows 第几种　brush.fill “#RRGGBB hatch”，图案可以不写，空的是不填。选中了图形就改图形，没有选就管接下来画的
 *   draw.press、draw.drag、draw.hover、draw.release、draw.menu “页 x y 页间距 键 次数”，画布上的鼠标，键 1 是 Shift、2 是 Ctrl（Mac 是 ⌘）；
 *     press 返回 0 表示点的不是画布，照正文处理；menu 是右击，返回 1 表示用来结束画图了，不出菜单
 *   draw.key 画布打开时的键：escape return delete space left right up down，挪得细一些写 alt-left；text-字 是打的字。返回 0 表示没用上
 *   draw.field 图里输入框写好的字　draw.cancel 不写了　draw.zoom 屏幕上 1 磅占几个点　draw.canvas “页 x y 宽 高”，拖出来的浮动画布
 *   questions.insert 题库的几道题放在光标所在那道题后面，JSON，写法同 edu_paper　questions.move “第几道 放到第几道前面”，从 0 数　questions.remove 第几道
 *   question.fill 题的编号（查询 question.asked 给的）、换行、写好答案和解析的题（写法同上），已经写了的不动
 *   questions.replace 第几道、换行、换上去的题（写法同上）　questions.score “几分 第几道 第几道…”，0 分是不写
 *   questions.settle 第几道、换行、题库来源：内容不动，只把来源记成题库里现在这一版
 *   draw.sketch JSON，同查询的 sent，GeoSketch 那边存过新的内容。返回 0 表示那张图已经没有了
 *   ruler.kind 第几种　ruler.add 位置　ruler.move “第几个 位置”　ruler.remove 第几个　outline.go 第几段　outline.toggle 第几类试题
 *   words 助记符候选：up、down、space、return、close，或者第几个 */
int32_t edu_set(EduEditor *editor, const char *name, const uint16_t *value, int32_t count);
/* 查一样东西，结果是 UTF-8，没有时不调用 give：
 *   look 选中文字的样子，JSON，各项见 CoreAPI/Actions.swift 的 Look　message 上一条命令要告诉用户的话，取走就没有了
 *   form.页 一页表单，JSON，各项见 CoreAPI/Forms/Form.swift。页有 paragraph、document、template（右侧栏）和 sheet（打开着的窗口，没有时不调用 give）
 *   search 查找面板　status 状态栏　outline 导航　paper 同 outline，几类试题都列，带 score　bookmarks PDF 书签　words 有没有助记符候选，内容在 form.words　ruler 标尺　spot 页 x y 容差　鼠标下面是什么，JSON
 *   copy.fragment 选中的内容，粘贴时原样交回　copy.questions 题库的选中试题　copy.rtf 选中内容的 RTF 字节　copy.latex 选中内容的 LaTeX
 *   copy.shapes 画布里选中的图形　copy.sketch 同样的内容，GeoSketch 认得的写法
 *   drawing 画布的状态，JSON，见 CoreAPI/Drawing/DrawCommands.swift　cursor 页 x y 页间距 键 次数　鼠标该是什么样子
 *   field 图里正在改的字，JSON：text、page、x、y（中间）、size　sent 执行 draw.geosketch 以后要交给 GeoSketch 的，JSON：figure、group、sketch
 *   question 正在改的题各项现在的内容，JSON：changes 是 path 和 text 或 options，figures 是还留着的配图，pictures 是新插入的图
 *   question.asked 要写答案、解析的题：{ids, harvest}，harvest 写法同 questions；后面可以跟空格和编号，只要那一道　busy 正在画图或组字时是“1”　blank 还是一张白纸时是“1”　tip 光标在什么地方、接着按什么，JSON，见 Guide.swift
 *   questions 文档里标好的试题，选着几道时只要这几道：{title, questions: [{number, category, section, stem, options, answer, solution, isChoice}], pictures: {名字: base64}}
 *   places 输出的各页上每道题占哪一块，JSON 数组：number 第几道（从 0 起）、page、top、bottom
 *   exportCheck 导出前检查结果，JSON 数组：kind、severity、message、paragraph、question
 *   exported 要存成文件的内容　writes 用户存的东西有改动，要写回磁盘，JSON：path 是“文件夹/名字”，没有 text 是删除 */
void edu_query(EduEditor *editor, const char *name, void *sink, EduGive give);
void edu_type(EduEditor *editor, const uint16_t *text, int32_t count);
/* 插入一段标记，如 $\frac{\slot}{\slot}$，写法见 EduCore/Markup.swift。选中的内容放进第一个空位 */
void edu_insert(EduEditor *editor, const uint16_t *markup, int32_t count);
/* 输入法正在组的字，caret 是组字里光标的位置。count 为 0 表示取消 */
void edu_compose(EduEditor *editor, const uint16_t *text, int32_t count, int32_t caret);
enum { EDU_PLACE = 0, EDU_EXTEND = 1, EDU_WORD_AT = 2, EDU_PARAGRAPH_AT = 3,
       /* 左侧空白处：选一行、选整题，接着拖按行扩大 */ EDU_LINE_AT = 4, EDU_QUESTION_AT = 5, EDU_LINES = 6,
       /* 按住 Ctrl（Mac 上是 ⌘）点：目录里的一条跳到标题，注释编号和注文互相跳 */ EDU_FOLLOW = 7 };
/* 在页面上点了一下，或拖到这里 */
void edu_click(EduEditor *editor, int32_t page, double x, double y, int32_t kind);
/* 输入法要看的上下文：光标所在那一层的文字，以及光标、选区另一端的位置 */
void edu_surrounding(EduEditor *editor, int32_t place[2], void *sink, EduGive give);
/* 选中内容的纯文字 */
void edu_copy(EduEditor *editor, void *sink, EduGive give);

#ifdef __cplusplus
}
#endif
#endif
