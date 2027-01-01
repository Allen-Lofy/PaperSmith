#include "SystemFileParts.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif

#include <windows.h>
#include <filter.h>
#include <filterr.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>

#include <QByteArray>
#include <QDir>
#include <QFileInfo>
#include <QMetaObject>

#include <algorithm>
#include <chrono>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

namespace SystemFile {
namespace {

constexpr int kMaxConcurrentThumbs = 4;
constexpr auto kIFilterTimeout = std::chrono::seconds(10);

struct ComScope {
    HRESULT hr = E_FAIL;
    explicit ComScope(DWORD flags) : hr(CoInitializeEx(nullptr, flags)) {}
    ~ComScope() {
        if (SUCCEEDED(hr)) CoUninitialize();
    }
    ComScope(const ComScope &) = delete;
    ComScope &operator=(const ComScope &) = delete;
};

std::wstring toNativeWinPath(const QString &file, bool forceLongPrefix = false) {
    if (file.isEmpty()) return {};
    QString abs = QDir::toNativeSeparators(QDir::cleanPath(QFileInfo(file).absoluteFilePath()));
    if (abs.isEmpty()) return {};
    const bool hasPrefix = abs.startsWith(QLatin1String("\\\\?\\"));
    if (!hasPrefix && (forceLongPrefix || abs.size() >= MAX_PATH)) {
        if (abs.startsWith(QLatin1String("\\\\"))) {
            abs = QLatin1String("\\\\?\\UNC\\") + abs.mid(2);
        } else {
            abs = QLatin1String("\\\\?\\") + abs;
        }
    }
    return abs.toStdWString();
}

std::wstring stripLongPrefix(const std::wstring &wpath) {
    if (wpath.rfind(L"\\\\?\\UNC\\", 0) == 0) {
        return L"\\\\" + wpath.substr(8);
    }
    if (wpath.rfind(L"\\\\?\\", 0) == 0) {
        return wpath.substr(4);
    }
    return wpath;
}

bool winPathExists(const QString &file, bool requireRegularFile) {
    const std::wstring wpath = toNativeWinPath(file, true);
    if (wpath.empty()) return false;
    const DWORD attrs = GetFileAttributesW(wpath.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES) return false;
    if (requireRegularFile && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) return false;
    return true;
}

QImage hbitmapToQImage(HBITMAP hbm) {
    if (!hbm) return {};
    BITMAP bm{};
    if (GetObjectW(hbm, sizeof(bm), &bm) == 0 || bm.bmWidth <= 0 || bm.bmHeight == 0) return {};

    const int w = bm.bmWidth;
    const int h = bm.bmHeight > 0 ? bm.bmHeight : -bm.bmHeight;

    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    // 负高度请求自顶向下 DIB，与 QImage 行序一致
    bmi.bmiHeader.biHeight = -h;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    QImage img(w, h, QImage::Format_ARGB32_Premultiplied);
    if (img.isNull()) return {};

    HDC hdc = CreateCompatibleDC(nullptr);
    if (!hdc) return {};
    const int lines = GetDIBits(hdc, hbm, 0, static_cast<UINT>(h), img.bits(), &bmi, DIB_RGB_COLORS);
    DeleteDC(hdc);
    if (lines == 0) return {};

    // 缩略图 alpha 全为 0 时视为不透明
    bool anyAlpha = false;
    for (int y = 0; y < h && !anyAlpha; ++y) {
        const auto *row = reinterpret_cast<const QRgb *>(img.constScanLine(y));
        for (int x = 0; x < w; ++x) {
            if (qAlpha(row[x]) != 0) {
                anyAlpha = true;
                break;
            }
        }
    }
    if (!anyAlpha) {
        for (int y = 0; y < h; ++y) {
            auto *row = reinterpret_cast<QRgb *>(img.scanLine(y));
            for (int x = 0; x < w; ++x) {
                row[x] |= 0xFF000000u;
            }
        }
    }
    return img;
}

QImage loadThumbnailOnComThread(const QString &file, int pixels) {
    if (pixels <= 0 || !winPathExists(file, true)) return {};
    if (const auto own = picture(file, pixels); !own.isNull()) return own;

    const std::wstring wpath = toNativeWinPath(file);
    IShellItemImageFactory *factory = nullptr;
    HRESULT hr = SHCreateItemFromParsingName(wpath.c_str(), nullptr, IID_IShellItemImageFactory,
                                             reinterpret_cast<void **>(&factory));
    if (FAILED(hr) && wpath.rfind(L"\\\\?\\", 0) == 0) {
        const std::wstring plain = stripLongPrefix(wpath);
        hr = SHCreateItemFromParsingName(plain.c_str(), nullptr, IID_IShellItemImageFactory,
                                         reinterpret_cast<void **>(&factory));
    }
    if (FAILED(hr) || !factory) return {};

    SIZE sz{pixels, pixels};
    HBITMAP hbm = nullptr;
    hr = factory->GetImage(sz, SIIGBF_THUMBNAILONLY, &hbm);
    factory->Release();
    if (FAILED(hr) || !hbm) return {};

    QImage img = hbitmapToQImage(hbm);
    DeleteObject(hbm);

    if (!img.isNull() && (img.width() > pixels || img.height() > pixels)) {
        img = img.scaled(pixels, pixels, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    }
    return img;
}

struct ThumbTask : std::enable_shared_from_this<ThumbTask> {
    QString file;
    int pixels = 0;
    std::function<void(const QImage &)> done;

    std::mutex mu;
    QObject *owner = nullptr;
    bool canceled = false;
    QMetaObject::Connection destroyConn;

    bool isCanceled() {
        std::lock_guard<std::mutex> lock(mu);
        return canceled || !owner;
    }

    void cancel() {
        std::lock_guard<std::mutex> lock(mu);
        canceled = true;
        owner = nullptr;
    }

    void deliver(QImage img) {
        std::lock_guard<std::mutex> lock(mu);
        if (canceled || !owner) return;
        auto self = shared_from_this();
        QMetaObject::invokeMethod(
            owner,
            [self = std::move(self), img = std::move(img)]() mutable {
                std::function<void(const QImage &)> callback;
                QMetaObject::Connection conn;
                bool active = false;
                {
                    std::lock_guard<std::mutex> innerLock(self->mu);
                    if (!self->canceled && self->owner) {
                        active = true;
                        callback = std::move(self->done);
                        conn = self->destroyConn;
                        self->destroyConn = {};
                        self->owner = nullptr;
                    }
                }
                if (conn) QObject::disconnect(conn);
                if (active && callback) callback(img);
            },
            Qt::QueuedConnection);
    }
};

class ThumbPool {
public:
    static ThumbPool &instance() {
        static auto *pool = new ThumbPool();
        return *pool;
    }

    void enqueue(std::shared_ptr<ThumbTask> task) {
        bool spawnWorker = false;
        {
            std::lock_guard<std::mutex> lock(mu_);
            pending_.push_back(std::move(task));
            if (activeWorkers_ < kMaxConcurrentThumbs) {
                ++activeWorkers_;
                spawnWorker = true;
            }
        }
        if (spawnWorker) {
            std::thread([this]() { workerLoop(); }).detach();
        }
    }

private:
    void workerLoop() {
        ComScope com(COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
        for (;;) {
            std::shared_ptr<ThumbTask> task;
            {
                std::lock_guard<std::mutex> lock(mu_);
                while (!pending_.empty()) {
                    auto candidate = std::move(pending_.front());
                    pending_.pop_front();
                    if (!candidate->isCanceled()) {
                        task = std::move(candidate);
                        break;
                    }
                }
                if (!task) {
                    --activeWorkers_;
                    return;
                }
            }

            QImage img;
            if (!task->isCanceled() && SUCCEEDED(com.hr)) {
                img = loadThumbnailOnComThread(task->file, task->pixels);
            }
            task->deliver(std::move(img));
        }
    }

    std::mutex mu_;
    std::deque<std::shared_ptr<ThumbTask>> pending_;
    int activeWorkers_ = 0;
};

using LoadIFilterFn = HRESULT(WINAPI *)(PCWSTR pwcsPath, IUnknown *pUnkOuter, void **ppIUnk);

LoadIFilterFn resolveLoadIFilter() {
    static LoadIFilterFn fn = []() -> LoadIFilterFn {
        HMODULE mod = LoadLibraryW(L"query.dll");
        if (!mod) return nullptr;
        void *sym = reinterpret_cast<void *>(GetProcAddress(mod, "LoadIFilter"));
        return reinterpret_cast<LoadIFilterFn>(sym);
    }();
    return fn;
}

QString readWithIFilter(const QString &filePath, qsizetype limit) {
    LoadIFilterFn loadIFilter = resolveLoadIFilter();
    if (!loadIFilter) return {};

    ComScope com(COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    // 已按其他套间初始化过（RPC_E_CHANGED_MODE）时仍可继续调用 IFilter
    if (FAILED(com.hr) && com.hr != RPC_E_CHANGED_MODE) return {};

    const std::wstring wpath = toNativeWinPath(filePath);
    IFilter *filter = nullptr;
    HRESULT hr = loadIFilter(wpath.c_str(), nullptr, reinterpret_cast<void **>(&filter));
    if (FAILED(hr) && wpath.rfind(L"\\\\?\\", 0) == 0) {
        const std::wstring plain = stripLongPrefix(wpath);
        hr = loadIFilter(plain.c_str(), nullptr, reinterpret_cast<void **>(&filter));
    }
    if (FAILED(hr) || !filter) return {};

    struct FilterGuard {
        IFilter *ptr;
        ~FilterGuard() {
            if (ptr) ptr->Release();
        }
    } guard{filter};

    ULONG flags = 0;
    hr = filter->Init(IFILTER_INIT_CANON_PARAGRAPHS | IFILTER_INIT_CANON_HYPHENS |
                          IFILTER_INIT_CANON_SPACES | IFILTER_INIT_APPLY_INDEX_ATTRIBUTES |
                          IFILTER_INIT_INDEXING_ONLY,
                      0, nullptr, &flags);
    if (FAILED(hr)) return {};

    const auto deadline = std::chrono::steady_clock::now() + kIFilterTimeout;
    QString out;
    wchar_t buf[4096];

    while (out.size() < limit && std::chrono::steady_clock::now() < deadline) {
        STAT_CHUNK chunk{};
        hr = filter->GetChunk(&chunk);
        if (hr == FILTER_E_END_OF_CHUNKS) break;
        if (hr == FILTER_E_EMBEDDING_UNAVAILABLE || hr == FILTER_E_LINK_UNAVAILABLE) continue;
        if (FAILED(hr)) break;

        if ((chunk.flags & CHUNK_TEXT) == 0) continue;

        if (!out.isEmpty()) {
            if (chunk.breakType == CHUNK_EOP || chunk.breakType == CHUNK_EOC) {
                if (!out.endsWith(u'\n')) out.append(u'\n');
            } else if (chunk.breakType == CHUNK_EOS || chunk.breakType == CHUNK_EOW) {
                if (!out.back().isSpace()) out.append(u' ');
            }
        }

        while (out.size() < limit && std::chrono::steady_clock::now() < deadline) {
            ULONG cch = static_cast<ULONG>(std::size(buf));
            const HRESULT thr = filter->GetText(&cch, buf);
            if (thr == FILTER_E_NO_MORE_TEXT || thr == FILTER_E_NO_TEXT || FAILED(thr)) break;
            if (cch > 0) {
                const qsizetype take = std::min<qsizetype>(static_cast<qsizetype>(cch), limit - out.size());
                out.append(QString::fromWCharArray(buf, take));
            }
            if (thr == FILTER_S_LAST_TEXT || cch == 0) break;
        }
    }

    truncateToLimit(out, limit);
    return out;
}

} // namespace

QString decodeChinese(const char *data, size_t len) {
    // 936 认不出 GB 18030 的四字节字，但每台机器都有；54936 有时没装
    for (const UINT page : {UINT(54936), UINT(936)}) {
        const int n = MultiByteToWideChar(page, MB_ERR_INVALID_CHARS, data, int(len), nullptr, 0);
        if (n <= 0) continue;
        std::wstring wide(size_t(n), L'\0');
        MultiByteToWideChar(page, MB_ERR_INVALID_CHARS, data, int(len), wide.data(), n);
        return QString::fromStdWString(wide);
    }
    return {};
}

void thumbnail(const QString &file, int pixels, QObject *owner, std::function<void(const QImage &)> done) {
    if (!owner || !done) return;

    auto task = std::make_shared<ThumbTask>();
    task->file = file;
    task->pixels = pixels;
    task->done = std::move(done);
    task->owner = owner;
    task->destroyConn = QObject::connect(
        owner, &QObject::destroyed, owner, [task]() { task->cancel(); }, Qt::DirectConnection);

    ThumbPool::instance().enqueue(std::move(task));
}

QString text(const QString &file, qsizetype limit) {
    if (limit <= 0 || file.isEmpty() || !winPathExists(file, true)) return {};

    const QString ext = QFileInfo(file).suffix().toLower();
    if (ext == u"txt" || ext == u"md") {
        return readPlainText(file, limit);
    }
    if (ext == u"pptx") return readPptxText(file, limit);
    return readWithIFilter(file, limit);
}

bool open(const QString &file) {
    if (file.isEmpty() || !winPathExists(file, false)) return false;
    const std::wstring wpath = toNativeWinPath(file);
    const HINSTANCE res = ShellExecuteW(nullptr, L"open", wpath.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    return reinterpret_cast<INT_PTR>(res) > 32;
}

bool reveal(const QString &file) {
    if (file.isEmpty() || !winPathExists(file, false)) return false;

    ComScope com(COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (FAILED(com.hr) && com.hr != RPC_E_CHANGED_MODE) return false;

    const std::wstring wpath = toNativeWinPath(file);
    PIDLIST_ABSOLUTE pidl = nullptr;
    HRESULT hr = SHParseDisplayName(wpath.c_str(), nullptr, &pidl, 0, nullptr);
    if (FAILED(hr) && wpath.rfind(L"\\\\?\\", 0) == 0) {
        const std::wstring plain = stripLongPrefix(wpath);
        hr = SHParseDisplayName(plain.c_str(), nullptr, &pidl, 0, nullptr);
    }
    if (FAILED(hr) || !pidl) return false;

    const HRESULT selHr = SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    CoTaskMemFree(pidl);
    return SUCCEEDED(selHr);
}

} // namespace SystemFile
