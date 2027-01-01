// 检查 CoreAPI.dll：同一份代码在 Mac 上连 libCoreAPI.dylib，在 Windows（或 Wine）上连 CoreAPI.dll，输出应当逐字节相同。见 check.sh
// probe 配置目录 清单 输出文件   清单每行一个文件。每份打开、画每一页、写回两种格式、改几处再画，把结果的长度和校验值写进输出文件
// 量字和读图用固定的假数，专门查回调的每一种参数传得对不对
#include "../Sources/CEdu/include/edu.h"
#include <stdint.h>
#ifdef _WIN32
#define K(ret, name, ...) __declspec(dllimport) ret __stdcall name(__VA_ARGS__)
typedef void *HANDLE;
K(HANDLE, CreateFileA, const char *, uint32_t, uint32_t, void *, uint32_t, uint32_t, HANDLE); K(int, ReadFile, HANDLE, void *, uint32_t, uint32_t *, void *); K(int, WriteFile, HANDLE, const void *, uint32_t, uint32_t *, void *);
K(int, GetFileSizeEx, HANDLE, int64_t *); K(int, CloseHandle, HANDLE); K(void *, VirtualAlloc, void *, uint64_t, uint32_t, uint32_t); K(int, VirtualFree, void *, uint64_t, uint32_t);
K(const char *, GetCommandLineA, void); K(void, ExitProcess, uint32_t);
int _fltused = 1;
void *memcpy(void *d, const void *s, uint64_t n) { __asm__ volatile("rep movsb" : "+D"(d), "+S"(s), "+c"(n)::"memory"); return d; }
void *memset(void *d, int c, uint64_t n) { __asm__ volatile("rep stosb" : "+D"(d), "+c"(n) : "a"(c) : "memory"); return d; }
static char *load(const char *path, int64_t *n) {
    HANDLE f = CreateFileA(path, 0x80000000u, 1, 0, 3, 0, 0);
    uint32_t got = 0;
    if (f == (HANDLE)-1 || !GetFileSizeEx(f, n)) return 0;
    char *p = VirtualAlloc(0, *n + 1, 0x3000, 4);
    ReadFile(f, p, (uint32_t)*n, &got, 0); CloseHandle(f);
    return got == *n ? p : 0;
}
static void drop(char *p) { VirtualFree(p, 0, 0x8000); }
static HANDLE file;
static void openOut(const char *path) { file = CreateFileA(path, 0x40000000u, 0, 0, 2, 0, 0); }
static void put(const char *s) { uint32_t n = 0, w; while (s[n]) n++; WriteFile(file, s, n, &w, 0); }
#else
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static char *load(const char *path, int64_t *n) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    fseek(f, 0, SEEK_END); *n = ftell(f); rewind(f);
    char *p = calloc(1, *n + 1);
    fread(p, 1, *n, f); fclose(f);
    return p;
}
static void drop(char *p) { free(p); }
static FILE *file;
static void openOut(const char *path) { file = fopen(path, "wb"); }
static void put(const char *s) { fputs(s, file); fflush(file); }
#endif

typedef struct { int64_t count; uint64_t sum; } Sum;
static void add(void *sink, const void *bytes, int64_t n) {
    Sum *s = sink; const uint8_t *b = bytes;
    for (int64_t i = 0; i < n; ++i) s->sum = (s->sum ^ b[i]) * 1099511628211ull;
    s->count += n;
}
static void number(uint64_t v) { char b[24]; int i = 23; b[i] = 0; do { b[--i] = '0' + v % 10; v /= 10; } while (v); put(b + i); }
static void show(const char *what, Sum s) { put(what); number(s.count); put(":"); number(s.sum); }

/* ---- 假的量字和读图，每个参数都影响结果 ---- */
static double wide(const EduFont *f, const uint16_t *t, int32_t n) {
    double w = 0;
    for (int32_t i = 0; i < n; ++i) w += t[i] < 0x2000 ? 0.5 + (t[i] % 7) / 50.0 : 1;
    return w * f->size * f->squeeze * (f->isBold ? 1.05 : 1) * (1 + (f->nameCount ? f->name[0] % 5 : 0) / 100.0);
}
static void face(const uint16_t *name, int32_t count, int32_t bold, int32_t italic, int32_t traits[3], void *sink, EduGive give) { traits[0] = bold; traits[1] = italic && count % 2; traits[2] = count > 0; give(sink, name, count * 2); }
static void metrics(const EduFont *f, double out[4]) { out[0] = f->size * 0.85; out[1] = f->size * 0.2; out[2] = f->size * -0.1; out[3] = f->size * 0.05; }
static EduRect ink(const EduFont *f, const uint16_t *t, int32_t n) { EduRect r = {0.1, f->size * -0.7, wide(f, t, n), f->size * 0.75 + f->thickness}; return r; }
static double caret(const EduFont *f, const uint16_t *t, int32_t n, int32_t i) { return wide(f, t, i < n ? i : n); }
static void outline(const EduFont *f, const uint16_t *t, int32_t n, const EduPoint *p, void *sink, EduStep step) {
    EduPoint a[3] = {{p ? p[0].x : 0, p ? p[0].y : 0}, {wide(f, t, n), 1}, {f->slant, -3}};
    step(sink, 0, a); step(sink, 1, a + 1); step(sink, 2, a + 1); step(sink, 3, a); step(sink, 4, 0);
}
static int32_t pixels(const void *b, int64_t n, int32_t size[2]) { if (n < 8) return 0; size[0] = 40 + ((const uint8_t *)b)[7] % 90; size[1] = 60; return 1; }
static void convert(const void *b, int64_t n, const EduRect *crop, void *sink, EduGive give) { Sum s = {0, 5}; add(&s, b, n); if (crop) add(&s, crop, sizeof *crop); give(sink, &s, sizeof s); }
static void render(const EduDrawing *d, int32_t w, int32_t h, void *sink, EduGive give) {
    /* 正在画的时候再向核心要东西 */
    int64_t n; const void *b = edu_drawing_bytes(d, &n);
    Sum s = {w, h};
    add(&s, b, n); edu_drawing_picture(d, 1, &s, add);
    give(sink, &s, sizeof s);
}
/* 样本里没有要求交的图形，原样交回第一块 */
static void combine(const double *a, int32_t n, const double *b, int32_t m, int32_t subtracts, void *sink, EduGive give) { give(sink, a, (int64_t)n * 8); }
static void decode(const void *b, int64_t n, int32_t page, void *sink, EduGive give) {
    uint16_t out[256]; int k = 0;
    for (int64_t i = 0; i < n && k < 255; ++i) out[k++] = ((const uint8_t *)b)[i] + (page == 936 ? 0x4e00 : 0);
    give(sink, out, k * 2);
}

/* Word 里有随机编号，只比长度 */
static void check(EduEditor *e) {
    static const uint16_t word[] = {'x', '^', '2', 0x6587, '1'}, frac[] = {'$', '\\', 'f', 'r', 'a', 'c', '{', '\\', 's', 'l', 'o', 't', '}', '{', '2', '}', '$'};
    for (int round = 0; round < 2; ++round) {
        Sum all = {0, 1}, wsd = {0, 1}, docx = {0, 1}, rest = {0, 1};
        int32_t pages = edu_output_pages(e);
        for (int32_t i = 0; i < pages; ++i) for (int k = 0; k < 2; ++k) {
            EduDrawing *d = edu_page(e, i, k ? EDU_OUTPUT : 7);
            int64_t n; const void *b = edu_drawing_bytes(d, &n);
            add(&all, b, n);
            edu_drawing_free(d);
        }
        put(" 页 "); number(pages); show(" 画 ", all);
        int ok = edu_save(e, EDU_WSD, &wsd, add); show(ok ? " wsd " : " 不能写 ", wsd);
        ok = edu_save(e, EDU_WORD, &docx, add); put(ok ? " docx " : " 不能写 "); number(docx.count);
        if (round) break;
        edu_command(e, "move.down", 0); edu_type(e, word, 5); edu_command(e, "mode.math", 0); edu_insert(e, frac, 17); edu_type(e, word, 1);
        edu_compose(e, word + 3, 1, 1);
        edu_click(e, 0, 200, 300, EDU_PLACE); edu_click(e, 0, 260.5, 330.25, EDU_EXTEND);
        EduState s; memset(&s, 0, sizeof s); edu_state(e, &s); s.revision = 0;
        add(&rest, &s, sizeof s); edu_rects(e, EDU_SELECTION, 0, &rest, add); edu_copy(e, &rest, add);
        int32_t place[2] = {0, 0}; edu_surrounding(e, place, &rest, add); add(&rest, place, 8);
        edu_command(e, "edit.selectAll", 0); edu_command(e, "text.bold", 0);
        static const uint16_t size[] = {'1', '4'}, table[] = {'2', ' ', '3'}, math[] = {'$', 'x', '^', '2', '$'};
        edu_set(e, "text.size", size, 2); edu_query(e, "look", &rest, add);
        int32_t on = edu_command_state(e, "text.bold"); add(&rest, &on, 4);
        edu_command(e, "move.documentEnd", 0); edu_set(e, "table.insert", table, 3); edu_query(e, "look", &rest, add);
        double box[2] = {0, 0}; EduDrawing *d = edu_snippet(math, 5, 13, "#1A1A1A", box);
        int64_t n; const void *b = edu_drawing_bytes(d, &n); add(&rest, b, n); add(&rest, box, sizeof box); edu_drawing_free(d);
        show(" 编辑 ", rest);
        // 面板、窗口和里面的小图，查找，导航
        static const char *const forms[] = {"form.paragraph", "form.document", "form.template", "form.sheet", "search", "outline", "status", "ruler", "spot 0 200 300 3", "copy.fragment", "copy.latex"};
        static const char *const sheets[] = {"style.manager", "question.boxes", "insert.answers", "file.print", "layout.tabs", "question.batch"};
        static const uint16_t query[] = {'{', '"', 'p', 'a', 't', 't', 'e', 'r', 'n', '"', ':', '"', '1', '"', '}'};
        memset(&rest, 0, sizeof rest);
        edu_command(e, "edit.find", 0); edu_set(e, "search.query", query, 15); edu_rects(e, EDU_FOUND, 0, &rest, add);
        for (int i = 0; i < 6; ++i) {
            edu_command(e, sheets[i], 0);
            // 分开写，有不同时看得出是哪一样
            for (int k = i ? 3 : 0; k < (i ? 4 : 11); ++k) { Sum one = {0, 1}; edu_query(e, forms[k], &one, add); put(" "); show(i ? sheets[i] : forms[k], one); }
            for (int k = 0; k < 12; ++k) { d = edu_picture(e, "sheet", k, box); if (!d) break; b = edu_drawing_bytes(d, &n); add(&rest, b, n); edu_drawing_free(d); }
            d = edu_page(e, 0, EDU_SHEET); b = edu_drawing_bytes(d, &n); add(&rest, b, n); edu_drawing_free(d);
            edu_command(e, "sheet.close", 0);
        }
        show(" 窗口 ", rest);
        for (int i = 0; i < 3; ++i) edu_command(e, "edit.undo", 0);
        edu_command(e, "edit.undo", 0); edu_type(e, word + 3, 1);
    }
}

static int run(const char *config, const char *list, const char *out) {
    static const char *const names[] = {"wsd", "symbols", "figures", "fonts", "page", "styles", "theme", "word", "repair", "recognize", "calculate", "drawing", "input", "search", "ornaments"};
    static const EduHost host = {face, metrics, wide, ink, caret, outline, pixels, convert, render, decode, combine, 0};
    char path[2048]; int64_t n;
    openOut(out);
    edu_host(&host);
    for (int i = 0; i < (int)(sizeof names / sizeof *names); ++i) {
        int k = 0;
        for (const char *p = config; *p; ) path[k++] = *p++;
        path[k++] = '/';
        for (const char *p = names[i]; *p; ) path[k++] = *p++;
        memcpy(path + k, ".json", 6);
        char *json = load(path, &n);
        put(json && edu_config(names[i], json, n) ? "" : "规则读不懂\n");
        if (json) drop(json);
    }
    char *files = load(list, &n);
    if (!files) return 2;
    for (char *p = files; *p; ) {
        int k = 0;
        while (*p && *p != '\n' && *p != '\r') path[k++] = *p++;
        path[k] = 0;
        while (*p == '\n' || *p == '\r') p++;
        if (!k) continue;
        int64_t size; char *bytes = load(path, &size);
        int cut = k; while (cut && path[cut - 1] != '/') cut--;
        put(path + cut);
        if (!bytes) { put(" 读不到\n"); continue; }
        Sum why = {0, 1};
        EduEditor *e = edu_open(bytes, size, &why, add);
        drop(bytes);
        if (e) { check(e); edu_close(e); } else show(" 打不开 ", why);
        put("\n");
    }
    return 0;
}

#ifdef _WIN32
void begin(void) {
    static char line[4096]; const char *arg[4] = {"", "", "", ""}; int n = 0, on = 0, quoted = 0;
    const char *c = GetCommandLineA();
    for (int i = 0; c[i] && i < 4095; ++i) line[i] = c[i];
    for (char *p = line; *p; ++p) {
        if (*p == '"') { quoted = !quoted; *p = 0; if (quoted && n < 4) { arg[n++] = p + 1; on = 1; } continue; }
        if (*p == ' ' && !quoted) { *p = 0; on = 0; } else if (!on && n < 4) { arg[n++] = p; on = 1; }
    }
    ExitProcess(run(arg[1], arg[2], arg[3]));
}
#else
int main(int argc, char **argv) { return argc == 4 ? run(argv[1], argv[2], argv[3]) : 2; }
#endif
