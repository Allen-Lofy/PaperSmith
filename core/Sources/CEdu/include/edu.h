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
} EduHost;

/* 程序启动时设一次，在打开文档之前 */
void edu_host(const EduHost *host);
/* 规则和默认值，name 是 wsd、symbols、figures、fonts、page、styles、theme、word，内容是同名 JSON。不认识或读不懂时返回 0 */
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
enum { EDU_AID = 1, EDU_MARKS = 2, EDU_GUIDES = 4, EDU_OUTPUT = 8 };
/* 输出时有几页 */
int32_t edu_output_pages(EduEditor *editor);
EduDrawing *edu_page(EduEditor *editor, int32_t page, int32_t options);

enum { EDU_SELECTION = 0, EDU_COMPOSITION = 1 };
/* 选区或正在组的字在这一页上占的几块，give 交出一串 EduRect */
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
/* 指令里的图片，原样的文件内容。编号不会重复使用，可以按编号缓存解码结果 */
void edu_drawing_picture(const EduDrawing *drawing, int64_t picture, void *sink, EduGive give);
void edu_drawing_free(EduDrawing *drawing);

/* ---- 编辑 ---- */

/* 执行一条命令，名字见 CoreAPI/Commands.swift。extend 为 1 时移动光标会扩大选区。不能执行时返回 0 */
int32_t edu_command(EduEditor *editor, const char *name, int32_t extend);
void edu_type(EduEditor *editor, const uint16_t *text, int32_t count);
/* 插入一段标记，如 $\frac{\slot}{\slot}$，写法见 EduCore/Markup.swift。选中的内容放进第一个空位 */
void edu_insert(EduEditor *editor, const uint16_t *markup, int32_t count);
/* 输入法正在组的字，caret 是组字里光标的位置。count 为 0 表示取消 */
void edu_compose(EduEditor *editor, const uint16_t *text, int32_t count, int32_t caret);
enum { EDU_PLACE = 0, EDU_EXTEND = 1, EDU_WORD_AT = 2, EDU_PARAGRAPH_AT = 3 };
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
