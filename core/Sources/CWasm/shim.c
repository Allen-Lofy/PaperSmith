#include "cwasm.h"
#include "edu.h"
#include <stdlib.h>

void cwasm_link(void) {}

#ifdef __wasm__
/* 外面提供的函数。face、outline、convert、render、decode、combine 的结果先留在外面，返回字节数（没有结果是 -1），再用 take 搬进来 */
#define IN(n) __attribute__((import_module("edu"), import_name(#n))) extern
IN(face) int32_t in_face(const uint16_t *, int32_t, int32_t, int32_t, int32_t *);
IN(metrics) void in_metrics(const EduFont *, double *);
IN(width) double in_width(const EduFont *, const uint16_t *, int32_t);
IN(ink) void in_ink(const EduFont *, const uint16_t *, int32_t, EduRect *);
IN(caret) double in_caret(const EduFont *, const uint16_t *, int32_t, int32_t);
IN(outline) int32_t in_outline(const EduFont *, const uint16_t *, int32_t, const EduPoint *);
IN(pixels) int32_t in_pixels(const void *, int32_t, int32_t *);
IN(convert) int32_t in_convert(const void *, int32_t, const EduRect *);
IN(render) int32_t in_render(const EduDrawing *, int32_t, int32_t);
IN(decode) int32_t in_decode(const void *, int32_t, int32_t);
IN(combine) int32_t in_combine(const double *, int32_t, const double *, int32_t, int32_t);
IN(missing) int32_t in_missing(const EduFont *, const uint16_t *, int32_t);
IN(take) void in_take(void *);
/* 把结果交给外面，对应各函数的 give */
IN(give) void in_give(const void *, int32_t);

static void *taken(int32_t count) { void *p = malloc(count > 0 ? count : 1); in_take(p); return p; }
static void deliver(int32_t count, void *sink, EduGive give) {
    if (count < 0) return;
    void *p = taken(count);
    give(sink, p, count);
    free(p);
}
static void face(const uint16_t *name, int32_t count, int32_t bold, int32_t italic, int32_t traits[3], void *sink, EduGive give) { deliver(in_face(name, count, bold, italic, traits), sink, give); }
static void metrics(const EduFont *f, double out[4]) { in_metrics(f, out); }
static double width(const EduFont *f, const uint16_t *t, int32_t n) { return in_width(f, t, n); }
static EduRect ink(const EduFont *f, const uint16_t *t, int32_t n) { EduRect r; in_ink(f, t, n, &r); return r; }
static double caret(const EduFont *f, const uint16_t *t, int32_t n, int32_t i) { return in_caret(f, t, n, i); }
/* 轮廓一步是 56 个字节：种类占 8 个，后面三个点 */
typedef struct { int32_t kind, spare; EduPoint points[3]; } Step;
static void outline(const EduFont *f, const uint16_t *t, int32_t n, const EduPoint *positions, void *sink, EduStep step) {
    int32_t count = in_outline(f, t, n, positions);
    if (count <= 0) return;
    Step *s = taken(count);
    for (int32_t i = 0; i < count / (int32_t)sizeof(Step); ++i) step(sink, s[i].kind, s[i].points);
    free(s);
}
static int32_t pixels(const void *b, int64_t n, int32_t size[2]) { return in_pixels(b, (int32_t)n, size); }
static void convert(const void *b, int64_t n, const EduRect *crop, void *sink, EduGive give) { deliver(in_convert(b, (int32_t)n, crop), sink, give); }
static void render(const EduDrawing *d, int32_t w, int32_t h, void *sink, EduGive give) { deliver(in_render(d, w, h), sink, give); }
static void decode(const void *b, int64_t n, int32_t page, void *sink, EduGive give) { deliver(in_decode(b, (int32_t)n, page), sink, give); }

/* 给外面用的函数，名字和 edu.h 对应 */
#define OUT(n) __attribute__((export_name(#n)))
static void out(void *sink, const void *bytes, int64_t count) { (void)sink; in_give(bytes, (int32_t)count); }
OUT(w_alloc) void *w_alloc(int32_t n) { return malloc(n > 0 ? n : 1); }
OUT(w_free) void w_free(void *p) { free(p); }
static void combine(const double *a, int32_t n, const double *b, int32_t m, int32_t subtracts, void *sink, EduGive give) { deliver(in_combine(a, n, b, m, subtracts), sink, give); }
static void missing(const EduFont *f, const uint16_t *t, int32_t n, void *sink, EduGive give) { deliver(in_missing(f, t, n), sink, give); }
OUT(w_host) void w_host(void) { static const EduHost h = {face, metrics, width, ink, caret, outline, pixels, convert, render, decode, combine, missing}; edu_host(&h); }
OUT(w_config) int32_t w_config(const char *name, const void *json, int32_t n) { return edu_config(name, json, n); }
OUT(w_new) EduEditor *w_new(void) { return edu_new(); }
OUT(w_open) EduEditor *w_open(const void *b, int32_t n) { return edu_open(b, n, 0, out); }
OUT(w_close) void w_close(EduEditor *e) { edu_close(e); }
OUT(w_save) int32_t w_save(EduEditor *e, int32_t kind) { return edu_save(e, kind, 0, out); }
OUT(w_saved) void w_saved(EduEditor *e) { edu_saved(e); }
OUT(w_state) void w_state(EduEditor *e, EduState *s) { edu_state(e, s); }
OUT(w_output_pages) int32_t w_output_pages(EduEditor *e) { return edu_output_pages(e); }
OUT(w_page) EduDrawing *w_page(EduEditor *e, int32_t page, int32_t options) { return edu_page(e, page, options); }
OUT(w_rects) void w_rects(EduEditor *e, int32_t what, int32_t page) { edu_rects(e, what, page, 0, out); }
OUT(w_play_step) EduDrawing *w_play_step(EduEditor *e, int32_t page, int32_t step) { return edu_play_step(e, page, step); }
OUT(w_drawing_bytes) const void *w_drawing_bytes(const EduDrawing *d, int64_t *n) { return edu_drawing_bytes(d, n); }
OUT(w_drawing_picture) void w_drawing_picture(const EduDrawing *d, int64_t picture) { edu_drawing_picture(d, picture, 0, out); }
OUT(w_drawing_free) void w_drawing_free(EduDrawing *d) { edu_drawing_free(d); }
OUT(w_command) int32_t w_command(EduEditor *e, const char *name, int32_t extend) { return edu_command(e, name, extend); }
OUT(w_command_state) int32_t w_command_state(EduEditor *e, const char *name) { return edu_command_state(e, name); }
OUT(w_set) int32_t w_set(EduEditor *e, const char *name, const uint16_t *t, int32_t n) { return edu_set(e, name, t, n); }
OUT(w_query) void w_query(EduEditor *e, const char *name) { edu_query(e, name, 0, out); }
OUT(w_snippet) EduDrawing *w_snippet(const uint16_t *t, int32_t n, double size, const char *color, double *box) { return edu_snippet(t, n, size, color, box); }
OUT(w_paper) EduEditor *w_paper(const void *b, int32_t n) { return edu_paper(b, n, 0, out); }
OUT(w_question) EduDrawing *w_question(const void *b, int32_t n, double *box) { return edu_question(b, n, box); }
OUT(w_script) int32_t w_script(const void *b, int32_t n) { return edu_script(b, n, 0, out); }
OUT(w_script_guide) void w_script_guide(void) { edu_script_guide(0, out); }
OUT(w_picture) EduDrawing *w_picture(EduEditor *e, const char *form, int32_t index, double *box) { return edu_picture(e, form, index, box); }
OUT(w_type) void w_type(EduEditor *e, const uint16_t *t, int32_t n) { edu_type(e, t, n); }
OUT(w_insert) void w_insert(EduEditor *e, const uint16_t *t, int32_t n) { edu_insert(e, t, n); }
OUT(w_compose) void w_compose(EduEditor *e, const uint16_t *t, int32_t n, int32_t caret) { edu_compose(e, t, n, caret); }
OUT(w_click) void w_click(EduEditor *e, int32_t page, double x, double y, int32_t kind) { edu_click(e, page, x, y, kind); }
OUT(w_surrounding) void w_surrounding(EduEditor *e, int32_t *place) { edu_surrounding(e, place, 0, out); }
OUT(w_copy) void w_copy(EduEditor *e) { edu_copy(e, 0, out); }
#endif
