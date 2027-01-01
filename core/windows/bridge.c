// CoreAPI.dll 对外的样子：和 edu.h 一模一样，里面转给翻成 C 的核心（core_ 开头的函数，参数放在数组里，返回 0 表示没出错）。
// 核心的内存从 coremem 开始，里面的位置是 32 位数，加上 coremem 就是真的指针；内存只增长，不搬家
#include "rt.h"
#include <stdint.h>
#include "../Sources/CEdu/include/edu.h"

#define API __declspec(dllexport)
#define K(ret, name, ...) __declspec(dllimport) ret name(__VA_ARGS__)
K(void *, GetProcessHeap, void); K(void *, HeapAlloc, void *, u32, u64); K(void *, HeapReAlloc, void *, u32, void *, u64); K(int, HeapFree, void *, u32, void *);
K(void, GetSystemTimeAsFileTime, u64 *); K(int, QueryPerformanceCounter, i64 *); K(int, QueryPerformanceFrequency, i64 *);
K(void, FatalAppExitW, u32, const uint16_t *); K(void, OutputDebugStringA, const char *);
K(u8, SystemFunction036, void *, u32);

extern u8 *coremem; extern const char *const corenames[];
u8 *core_reset(void);
int core_initialize(u64 *);
static EduHost native;

static u8 *at(u64 p) { return (u32)p ? coremem + (u32)p : 0; }
static int same(const char *a, const char *b) { while (*a && *a == *b) a++, b++; return *a == *b; }

/* ---- 核心出错 ---- */
static void die(void) { FatalAppExitW(0, L"核心出错，程序要退出。请把打开的文件和刚才的操作告诉开发者。"); }

/* ---- 界面交来的结果先留在这里，等核心来取 ---- */
static struct { u8 *bytes; u64 count, room; int isSet; } held;
static void hold(const void *bytes, u64 count) {
    if (held.count + count > held.room) {
        held.room = (held.count + count) * 2 + 1024;
        held.bytes = held.bytes ? HeapReAlloc(GetProcessHeap(), 0, held.bytes, held.room) : HeapAlloc(GetProcessHeap(), 0, held.room);
        if (!held.bytes) die();
    }
    memcpy(held.bytes + held.count, bytes, count);
    held.count += count;
}
static void holdNew(void) { held.count = 0; held.isSet = 0; }
static i32 heldCount(void) { return held.isSet ? (i32)held.count : -1; }
static void keep(void *sink, const void *bytes, int64_t count) { (void)sink; held.count = 0; held.isSet = 1; hold(bytes, count); }
static void keepStep(void *sink, int32_t kind, const EduPoint *p) {
    static const int points[] = {1, 1, 2, 3, 0};
    struct { int32_t kind, spare; EduPoint points[3]; } s = {kind, 0, {{0, 0}, {0, 0}, {0, 0}}};
    (void)sink;
    for (int i = 0; i < points[kind]; ++i) s.points[i] = p[i];
    held.isSet = 1;
    hold(&s, sizeof s);
}

/* ---- 核心向外要的 ---- */
/* 核心那边的 EduFont：指针只有 4 个字节 */
typedef struct { u32 name; int32_t nameCount, isBold, isItalic; double size, slant, squeeze, thickness; } Font32;
static EduFont font(u64 p) {
    const Font32 *f = (const Font32 *)at(p);
    EduFont out = {(const uint16_t *)at(f->name), f->nameCount, f->isBold, f->isItalic, f->size, f->slant, f->squeeze, f->thickness};
    return out;
}
/* 核心的 give 要交给谁。调用可以套着（画图时又取图片），所以每次先记下旧的 */
static struct { void *sink; EduGive give; } receiver;

#define TEXT (const uint16_t *)at(a[1]), (i32)a[2]
static u64 h_face(u64 *a) { holdNew(); native.face((const uint16_t *)at(a[0]), (i32)a[1], (i32)a[2], (i32)a[3], (int32_t *)at(a[4]), 0, keep); return (u32)heldCount(); }
static u64 h_metrics(u64 *a) { EduFont f = font(a[0]); native.metrics(&f, (double *)at(a[1])); return 0; }
static u64 h_width(u64 *a) { EduFont f = font(a[0]); return d2l(native.width(&f, TEXT)); }
static u64 h_ink(u64 *a) { EduFont f = font(a[0]); *(EduRect *)at(a[3]) = native.ink(&f, TEXT); return 0; }
static u64 h_caret(u64 *a) { EduFont f = font(a[0]); return d2l(native.caret(&f, TEXT, (i32)a[3])); }
static u64 h_outline(u64 *a) { EduFont f = font(a[0]); holdNew(); native.outline(&f, TEXT, (const EduPoint *)at(a[3]), 0, keepStep); return (u32)heldCount(); }
static u64 h_pixels(u64 *a) { return (u32)native.pixels(at(a[0]), (i32)a[1], (int32_t *)at(a[2])); }
static u64 h_convert(u64 *a) { holdNew(); native.convert(at(a[0]), (i32)a[1], (const EduRect *)at(a[2]), 0, keep); return (u32)heldCount(); }
static u64 h_render(u64 *a) { holdNew(); native.render((const EduDrawing *)(u64)(u32)a[0], (i32)a[1], (i32)a[2], 0, keep); return (u32)heldCount(); }
static u64 h_combine(u64 *a) { holdNew(); native.combine(at(a[0]), (i32)a[1], at(a[2]), (i32)a[3], (i32)a[4], 0, keep); return (u32)heldCount(); }
static u64 h_decode(u64 *a) { holdNew(); native.decode(at(a[0]), (i32)a[1], (i32)a[2], 0, keep); return (u32)heldCount(); }
static u64 h_missing(u64 *a) { holdNew(); if (native.missing) { EduFont f = font(a[0]); native.missing(&f, TEXT, 0, keep); } return (u32)heldCount(); }
static u64 h_take(u64 *a) { memcpy(at(a[0]), held.bytes, held.count); return 0; }
static u64 h_give(u64 *a) { if (receiver.give) receiver.give(receiver.sink, at(a[0]), (i32)a[1]); return 0; }

/* ---- 运行库要的几样：时间、随机数、报错文字 ---- */
static u64 w_time(u64 *a) {
    i64 t, f;
    if (a[0] == 0) { GetSystemTimeAsFileTime((u64 *)&t); t = (t - 116444736000000000ll) * 100; }
    else { QueryPerformanceCounter(&t); QueryPerformanceFrequency(&f); t = t / f * 1000000000ll + t % f * 1000000000ll / f; }
    *(i64 *)at(a[2]) = t;
    return 0;
}
static u64 w_random(u64 *a) { return SystemFunction036(at(a[0]), (u32)a[1]) ? 0 : 29; }
static u64 w_none(u64 *a) { *(u32 *)at(a[0]) = 0; *(u32 *)at(a[1]) = 0; return 0; }
static u64 w_zero(u64 *a) { (void)a; return 0; }
static u64 w_write(u64 *a) {
    const u32 *v = (const u32 *)at(a[1]);
    u32 all = 0;
    for (u32 i = 0; i < (u32)a[2]; ++i) {
        char line[257];
        u32 n = v[i * 2 + 1] < 256 ? v[i * 2 + 1] : 256;
        memcpy(line, at(v[i * 2]), n); line[n] = 0;
        OutputDebugStringA(line);
        all += v[i * 2 + 1];
    }
    *(u32 *)at(a[3]) = all;
    return 0;
}
static u64 w_exit(u64 *a) { (void)a; die(); return 0; }
static u64 w_badFile(u64 *a) { (void)a; return 8; }

static const struct { const char *name; u64 (*run)(u64 *); } known[] = {
    {"edu.face", h_face}, {"edu.metrics", h_metrics}, {"edu.width", h_width}, {"edu.ink", h_ink}, {"edu.caret", h_caret}, {"edu.outline", h_outline},
    {"edu.pixels", h_pixels}, {"edu.convert", h_convert}, {"edu.render", h_render}, {"edu.decode", h_decode}, {"edu.combine", h_combine}, {"edu.missing", h_missing}, {"edu.take", h_take}, {"edu.give", h_give},
#define W "wasi_snapshot_preview1."
    {W "clock_time_get", w_time}, {W "random_get", w_random}, {W "args_sizes_get", w_none}, {W "environ_sizes_get", w_none}, {W "args_get", w_zero}, {W "environ_get", w_zero},
    {W "sched_yield", w_zero}, {W "fd_write", w_write}, {W "proc_exit", w_exit},
};
/// 其余的都和文件有关，核心用不到，一律回答“没有这个文件”
static u64 (*handlers[256])(u64 *);
u64 host(int module, int import, u64 *args) { (void)module; return handlers[import](args); }

static void run(int (*f)(u64 *), u64 *a) {
    static int isReady;
    if (!isReady) {
        isReady = 1;
        for (int i = 0; corenames[i]; ++i) {
            handlers[i] = w_badFile;
            for (u64 k = 0; k < sizeof known / sizeof *known; ++k) if (same(corenames[i], known[k].name)) handlers[i] = known[k].run;
        }
        if (!start() || !core_reset() || core_initialize(a)) die();
    }
    if (f(a)) die();
}
#define FN(n) int core_##n(u64 *)
FN(w_alloc); FN(w_free); FN(w_host); FN(w_config); FN(w_new); FN(w_open); FN(w_close); FN(w_save); FN(w_saved); FN(w_state); FN(w_output_pages); FN(w_page); FN(w_rects);
FN(w_drawing_bytes); FN(w_drawing_picture); FN(w_drawing_free); FN(w_command); FN(w_type); FN(w_insert); FN(w_compose); FN(w_click); FN(w_surrounding); FN(w_copy); FN(w_command_state); FN(w_set); FN(w_query); FN(w_snippet); FN(w_picture); FN(w_play_step); FN(w_paper); FN(w_question); FN(w_script); FN(w_script_guide);
/* 参数最多 8 个，初始化时借用同一个数组，所以先初始化再填 */
#define CALL(n, ...) u64 a[8] = {0}; { run(core_ready, a); u64 given_[] = {__VA_ARGS__}; for (u64 i_ = 0; i_ < sizeof given_ / 8; ++i_) a[i_] = given_[i_]; run(core_##n, a); }
static int core_ready(u64 *a) { (void)a; return 0; }

static u32 copied(const void *bytes, u64 count) { CALL(w_alloc, count) memcpy(at(a[0]), bytes, count); return (u32)a[0]; }
static void done(u32 p) { CALL(w_free, p) }
static u32 word(const char *s) { u64 n = 0; while (s[n]) n++; return copied(s, n + 1); }
#define HANDLE(p) (u32)(u64)(p)
#define GIVING(sink_, give_) __typeof__(receiver) before = receiver; receiver.sink = sink_; receiver.give = give_
#define GIVEN receiver = before

API void edu_host(const EduHost *h) { native = *h; CALL(w_host, 0) }
API int32_t edu_config(const char *name, const void *json, int64_t n) { u32 s = word(name), j = copied(json, n); CALL(w_config, s, j, n) done(s); done(j); return (i32)a[0]; }
API EduEditor *edu_new(void) { CALL(w_new, 0) return (EduEditor *)(u64)(u32)a[0]; }
API EduEditor *edu_open(const void *bytes, int64_t n, void *sink, EduGive give) { u32 b = copied(bytes, n); GIVING(sink, give); CALL(w_open, b, n) GIVEN; done(b); return (EduEditor *)(u64)(u32)a[0]; }
API void edu_close(EduEditor *e) { CALL(w_close, HANDLE(e)) }
API int32_t edu_save(EduEditor *e, int32_t kind, void *sink, EduGive give) { GIVING(sink, give); CALL(w_save, HANDLE(e), (u32)kind) GIVEN; return (i32)a[0]; }
API void edu_saved(EduEditor *e) { CALL(w_saved, HANDLE(e)) }
API void edu_state(EduEditor *e, EduState *out) { u32 s = copied(out, sizeof *out); CALL(w_state, HANDLE(e), s) memcpy(out, at(s), sizeof *out); done(s); }
API int32_t edu_output_pages(EduEditor *e) { CALL(w_output_pages, HANDLE(e)) return (i32)a[0]; }
API EduDrawing *edu_page(EduEditor *e, int32_t page, int32_t options) { CALL(w_page, HANDLE(e), (u32)page, (u32)options) return (EduDrawing *)(u64)(u32)a[0]; }
API void edu_rects(EduEditor *e, int32_t what, int32_t page, void *sink, EduGive give) { GIVING(sink, give); CALL(w_rects, HANDLE(e), (u32)what, (u32)page) GIVEN; }
API EduDrawing *edu_play_step(EduEditor *e, int32_t page, int32_t step) { CALL(w_play_step, HANDLE(e), (u32)page, (u32)step) return (EduDrawing *)(u64)(u32)a[0]; }
API const void *edu_drawing_bytes(const EduDrawing *d, int64_t *n) { i64 zero = 0; u32 s = copied(&zero, 8); CALL(w_drawing_bytes, HANDLE(d), s) *n = *(i64 *)at(s); done(s); return at(a[0]); }
API void edu_drawing_picture(const EduDrawing *d, int64_t picture, void *sink, EduGive give) { GIVING(sink, give); CALL(w_drawing_picture, HANDLE(d), (u64)picture) GIVEN; }
API void edu_drawing_free(EduDrawing *d) { CALL(w_drawing_free, HANDLE(d)) }
API int32_t edu_command(EduEditor *e, const char *name, int32_t extend) { u32 s = word(name); CALL(w_command, HANDLE(e), s, (u32)extend) done(s); return (i32)a[0]; }
API int32_t edu_command_state(EduEditor *e, const char *name) { u32 s = word(name); CALL(w_command_state, HANDLE(e), s) done(s); return (i32)a[0]; }
API int32_t edu_set(EduEditor *e, const char *name, const uint16_t *t, int32_t n) { u32 s = word(name), v = copied(t, (u64)n * 2); CALL(w_set, HANDLE(e), s, v, (u32)n) done(s); done(v); return (i32)a[0]; }
API void edu_query(EduEditor *e, const char *name, void *sink, EduGive give) { u32 s = word(name); GIVING(sink, give); CALL(w_query, HANDLE(e), s) GIVEN; done(s); }
API EduDrawing *edu_snippet(const uint16_t *t, int32_t n, double size, const char *color, double box[2]) {
    u32 s = copied(t, (u64)n * 2), c = word(color), b = copied(box, 16);
    CALL(w_snippet, s, (u32)n, d2l(size), c, b)
    memcpy(box, at(b), 16); done(s); done(c); done(b);
    return (EduDrawing *)(u64)(u32)a[0];
}
API EduEditor *edu_paper(const void *json, int64_t n, void *sink, EduGive give) { u32 b = copied(json, n); GIVING(sink, give); CALL(w_paper, b, n) GIVEN; done(b); return (EduEditor *)(u64)(u32)a[0]; }
API EduDrawing *edu_question(const void *json, int64_t n, double box[2]) {
    u32 s = copied(json, n), b = copied(box, 16);
    CALL(w_question, s, n, b)
    memcpy(box, at(b), 16); done(s); done(b);
    return (EduDrawing *)(u64)(u32)a[0];
}
API int32_t edu_script(const void *json, int64_t n, void *sink, EduGive give) {
    u32 b = (json && n > 0) ? copied(json, n) : 0;
    GIVING(sink, give); CALL(w_script, b, n) GIVEN;
    if (b) done(b);
    return (i32)a[0];
}
API void edu_script_guide(void *sink, EduGive give) { GIVING(sink, give); CALL(w_script_guide, 0) GIVEN; }
API EduDrawing *edu_picture(EduEditor *e, const char *form, int32_t index, double box[2]) {
    u32 s = word(form), b = copied(box, 16);
    CALL(w_picture, HANDLE(e), s, (u32)index, b)
    memcpy(box, at(b), 16); done(s); done(b);
    return (EduDrawing *)(u64)(u32)a[0];
}
API void edu_type(EduEditor *e, const uint16_t *t, int32_t n) { u32 s = copied(t, (u64)n * 2); CALL(w_type, HANDLE(e), s, (u32)n) done(s); }
API void edu_insert(EduEditor *e, const uint16_t *t, int32_t n) { u32 s = copied(t, (u64)n * 2); CALL(w_insert, HANDLE(e), s, (u32)n) done(s); }
API void edu_compose(EduEditor *e, const uint16_t *t, int32_t n, int32_t caret) { u32 s = copied(t, (u64)n * 2); CALL(w_compose, HANDLE(e), s, (u32)n, (u32)caret) done(s); }
API void edu_click(EduEditor *e, int32_t page, double x, double y, int32_t kind) { CALL(w_click, HANDLE(e), (u32)page, d2l(x), d2l(y), (u32)kind) }
API void edu_surrounding(EduEditor *e, int32_t place[2], void *sink, EduGive give) { u32 s = copied(place, 8); GIVING(sink, give); CALL(w_surrounding, HANDLE(e), s) GIVEN; memcpy(place, at(s), 8); done(s); }
API void edu_copy(EduEditor *e, void *sink, EduGive give) { GIVING(sink, give); CALL(w_copy, HANDLE(e)) GIVEN; }
