#include "PdfPages.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <objbase.h>
#include <objidlbase.h>
#include <roapi.h>
#include <shcore.h>
#include <winstring.h>
#include <asyncinfo.h>

#include <QDir>
#include <QFileInfo>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <queue>
#include <thread>

// 不能放进匿名命名空间：那样编译器会断定这些接口没有人实现，把调用当成不可能发生的删掉，运行时一调就崩
namespace PdfSystem {

// mingw-w64 14.0 的 windows.foundation.h 在 C++ 模式下存在 IReference<BYTE>/IReference<boolean> 重复定义缺陷，
// 故以下基础 WinRT 结构体与接口也在此按 mingw 头文件原文内联声明，避免引入受损头文件。

// 依据：mingw-w64 windows.foundation.h（Size / Rect）与 windows.ui.h（Color）原文
struct Size { FLOAT Width; FLOAT Height; };
struct Rect { FLOAT X; FLOAT Y; FLOAT Width; FLOAT Height; };
struct Color { BYTE A; BYTE R; BYTE G; BYTE B; };

// 依据：mingw-w64 windows.storage.h：FileAccessMode::Read = 0
constexpr DWORD FileAccessMode_Read = 0;

// 依据：mingw-w64 windows.foundation.h：IClosable（30D5A829-7FA4-4026-83BB-D75BAE4EA99E）
constexpr GUID kIID_IClosable = {
    0x30d5a829, 0x7fa4, 0x4026, {0x83, 0xbb, 0xd7, 0x5b, 0xae, 0x4e, 0xa9, 0x9e}
};
struct IClosable : public IInspectable {
    virtual HRESULT STDMETHODCALLTYPE Close() = 0;
};

// 依据：mingw-w64 windows.storage.streams.h：IRandomAccessStream（905A0FE1-BC53-11DF-8C49-001E4FC686DA）
// 本文件仅传递该接口指针给 WinRT API 与 QueryInterface(IClosable)，不直接调用其自身槽位
constexpr GUID kIID_IRandomAccessStream = {
    0x905a0fe1, 0xbc53, 0x11df, {0x8c, 0x49, 0x00, 0x1e, 0x4f, 0xc6, 0x86, 0xda}
};
struct IRandomAccessStream : public IInspectable {};

struct IAsyncAction;

// 依据：mingw-w64 windows.foundation.h：IAsyncActionCompletedHandler（A4ED5C81-76C9-40BD-8BE6-B1D90FB20AE7）
// 继承 IUnknown，虚表仅 Invoke
constexpr GUID kIID_IAsyncActionCompletedHandler = {
    0xa4ed5c81, 0x76c9, 0x40bd, {0x8b, 0xe6, 0xb1, 0xd9, 0x0f, 0xb2, 0x0a, 0xe7}
};
struct IAsyncActionCompletedHandler : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE Invoke(IAsyncAction *action, AsyncStatus status) = 0;
};

// 依据：mingw-w64 windows.foundation.h：IAsyncAction（5A648006-843A-4DA9-865B-9D26E5DFAD7B）
// 继承 IInspectable，虚表次序：put_Completed -> get_Completed -> GetResults
constexpr GUID kIID_IAsyncAction = {
    0x5a648006, 0x843a, 0x4da9, {0x86, 0x5b, 0x9d, 0x26, 0xe5, 0xdf, 0xad, 0x7b}
};
struct IAsyncAction : public IInspectable {
    virtual HRESULT STDMETHODCALLTYPE put_Completed(IAsyncActionCompletedHandler *handler) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_Completed(IAsyncActionCompletedHandler **handler) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetResults() = 0;
};

struct IStorageFile;

// --- 以下 Windows.Data.Pdf ABI 声明因 mingw-w64 缺失 windows.data.pdf.h 而手工补全 ---

struct IPdfDocument;
struct IPdfPage;
struct IPdfPageDimensions;
struct IPdfPageRenderOptions;
struct IAsyncOperation_PdfDocument;
struct IAsyncOperationCompletedHandler_PdfDocument;

// 依据：Windows SDK windows.data.pdf.idl 中 PdfPageRotation 枚举顺序（Normal=0, Rotate90=1, Rotate180=2, Rotate270=3）
enum PdfPageRotation : INT32 {
    PdfPageRotation_Normal = 0,
    PdfPageRotation_Rotate90 = 1,
    PdfPageRotation_Rotate180 = 2,
    PdfPageRotation_Rotate270 = 3
};

// 依据：Windows SDK windows.data.pdf.h 中 IPdfDocumentStatics（433A0B5F-C007-4788-90F2-08143D922599）
// 虚表次序（继承 IInspectable 后）：LoadFromFileAsync -> LoadFromFileWithPasswordAsync -> LoadFromStreamAsync -> LoadFromStreamWithPasswordAsync
constexpr GUID kIID_IPdfDocumentStatics = {
    0x433a0b5f, 0xc007, 0x4788, {0x90, 0xf2, 0x08, 0x14, 0x3d, 0x92, 0x25, 0x99}
};
struct IPdfDocumentStatics : public IInspectable {
    virtual HRESULT STDMETHODCALLTYPE LoadFromFileAsync(
        IStorageFile *file,
        IAsyncOperation_PdfDocument **asyncInfo) = 0;
    virtual HRESULT STDMETHODCALLTYPE LoadFromFileWithPasswordAsync(
        IStorageFile *file,
        HSTRING password,
        IAsyncOperation_PdfDocument **asyncInfo) = 0;
    virtual HRESULT STDMETHODCALLTYPE LoadFromStreamAsync(
        IRandomAccessStream *inputStream,
        IAsyncOperation_PdfDocument **asyncInfo) = 0;
    virtual HRESULT STDMETHODCALLTYPE LoadFromStreamWithPasswordAsync(
        IRandomAccessStream *inputStream,
        HSTRING password,
        IAsyncOperation_PdfDocument **asyncInfo) = 0;
};

// 依据：Windows SDK windows.data.pdf.h 中 IPdfDocument（AC7EBEDD-80FA-4089-846E-81B77FF5A86C）
// 虚表次序（继承 IInspectable 后）：GetPage -> get_PageCount -> get_IsPasswordProtected
constexpr GUID kIID_IPdfDocument = {
    0xac7ebedd, 0x80fa, 0x4089, {0x84, 0x6e, 0x81, 0xb7, 0x7f, 0xf5, 0xa8, 0x6c}
};
struct IPdfDocument : public IInspectable {
    virtual HRESULT STDMETHODCALLTYPE GetPage(UINT32 pageIndex, IPdfPage **pdfPage) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_PageCount(UINT32 *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_IsPasswordProtected(boolean *value) = 0;
};

// 依据：Windows SDK windows.data.pdf.h 中 IPdfPage（9DB4B0C8-5320-4CFC-AD76-493FDAD0E594）
// 虚表次序（继承 IInspectable 后）：RenderToStreamAsync -> RenderWithOptionsToStreamAsync -> PreparePageAsync ->
// get_Index -> get_Size -> get_Dimensions -> get_Rotation -> get_PreferredZoom
constexpr GUID kIID_IPdfPage = {
    0x9db4b0c8, 0x5320, 0x4cfc, {0xad, 0x76, 0x49, 0x3f, 0xda, 0xd0, 0xe5, 0x94}
};
struct IPdfPage : public IInspectable {
    virtual HRESULT STDMETHODCALLTYPE RenderToStreamAsync(
        IRandomAccessStream *outputStream,
        IAsyncAction **asyncInfo) = 0;
    virtual HRESULT STDMETHODCALLTYPE RenderWithOptionsToStreamAsync(
        IRandomAccessStream *outputStream,
        IPdfPageRenderOptions *options,
        IAsyncAction **asyncInfo) = 0;
    virtual HRESULT STDMETHODCALLTYPE PreparePageAsync(IAsyncAction **asyncInfo) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_Index(UINT32 *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_Size(Size *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_Dimensions(IPdfPageDimensions **value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_Rotation(PdfPageRotation *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_PreferredZoom(FLOAT *value) = 0;
};

// 依据：Windows SDK windows.data.pdf.h 中 IPdfPageRenderOptions（3C98056F-B7CF-4C29-9A04-52D90267F425）
// 虚表次序（继承 IInspectable 后）：SourceRect -> DestinationWidth -> DestinationHeight ->
// BackgroundColor -> IsIgnoringHighContrast -> BitmapEncoderId（各属性均 get 在前、put 在后）
constexpr GUID kIID_IPdfPageRenderOptions = {
    0x3c98056f, 0xb7cf, 0x4c29, {0x9a, 0x04, 0x52, 0xd9, 0x02, 0x67, 0xf4, 0x25}
};
struct IPdfPageRenderOptions : public IInspectable {
    virtual HRESULT STDMETHODCALLTYPE get_SourceRect(Rect *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_SourceRect(Rect value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_DestinationWidth(UINT32 *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_DestinationWidth(UINT32 value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_DestinationHeight(UINT32 *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_DestinationHeight(UINT32 value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_BackgroundColor(Color *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_BackgroundColor(Color value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_IsIgnoringHighContrast(boolean *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_IsIgnoringHighContrast(boolean value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_BitmapEncoderId(GUID *value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_BitmapEncoderId(GUID value) = 0;
};

// 依据：WinRT PIID UUIDv5 规范（命名空间 11f47ad5-7b73-42c0-abae-878b1e16adee），由
// pinterface({9fc2b0bb-e446-44e2-aa61-9cab8f636af2};rc(Windows.Data.Pdf.PdfDocument;{ac7ebedd-80fa-4089-846e-81b77ff5a86c}))
// 计算得到；虚表次序与 mingw windows.foundation.collections.h 中 IAsyncOperation_impl 一致：put_Completed -> get_Completed -> GetResults
constexpr GUID kIID_IAsyncOperation_PdfDocument = {
    0xd6b166ec, 0x099a, 0x5ee2, {0xad, 0x2e, 0xf4, 0xc8, 0x86, 0x14, 0xaa, 0xbb}
};
struct IAsyncOperation_PdfDocument : public IInspectable {
    virtual HRESULT STDMETHODCALLTYPE put_Completed(IAsyncOperationCompletedHandler_PdfDocument *handler) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_Completed(IAsyncOperationCompletedHandler_PdfDocument **handler) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetResults(IPdfDocument **results) = 0;
};

// 依据：WinRT PIID UUIDv5 规范，由
// pinterface({fcdcf02c-e5d8-4478-915a-4d90b74b83a5};rc(Windows.Data.Pdf.PdfDocument;{ac7ebedd-80fa-4089-846e-81b77ff5a86c}))
// 计算得到；委托直接继承 IUnknown（非 IInspectable），虚表仅 Invoke，与 mingw windows.foundation.collections.h 一致
constexpr GUID kIID_IAsyncOperationCompletedHandler_PdfDocument = {
    0x8d4950b3, 0x629d, 0x5d7d, {0x84, 0xcc, 0x04, 0xc0, 0xdc, 0xf7, 0x94, 0x2b}
};
struct IAsyncOperationCompletedHandler_PdfDocument : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE Invoke(
        IAsyncOperation_PdfDocument *asyncInfo,
        AsyncStatus status) = 0;
};

// 通用完成回调：同时响应 IAgileObject，避免跨套间封送
template <typename HandlerIface, typename AsyncIface>
class CompletedHandler final : public HandlerIface {
public:
    CompletedHandler(const GUID &handlerIid, HANDLE ev)
        : iid_(handlerIid), event_(ev) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (!ppv) return E_POINTER;
        if (IsEqualIID(riid, IID_IUnknown) ||
            IsEqualIID(riid, IID_IAgileObject) ||
            IsEqualIID(riid, iid_)) {
            *ppv = static_cast<HandlerIface *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }

    ULONG STDMETHODCALLTYPE AddRef() override {
        return ++ref_;
    }

    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = --ref_;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE Invoke(AsyncIface * /*asyncInfo*/, AsyncStatus status) override {
        status_.store(status, std::memory_order_release);
        SetEvent(event_);
        return S_OK;
    }

    AsyncStatus status() const {
        return status_.load(std::memory_order_acquire);
    }

private:
    GUID iid_;
    HANDLE event_;
    std::atomic<ULONG> ref_{1};
    std::atomic<AsyncStatus> status_{AsyncStatus::Started};
};

// 依据：mingw-w64 asyncinfo.h:73：IAsyncInfo（00000036-0000-0000-C000-000000000046）
constexpr GUID kIID_IAsyncInfo = {
    0x00000036, 0x0000, 0x0000, {0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}
};

// 取 WinRT 异步对象的底层失败 HRESULT
HRESULT queryAsyncError(IInspectable *asyncObj) {
    IAsyncInfo *info = nullptr;
    if (SUCCEEDED(asyncObj->QueryInterface(kIID_IAsyncInfo, reinterpret_cast<void **>(&info))) && info) {
        HRESULT code = E_FAIL;
        info->get_ErrorCode(&code);
        info->Release();
        return FAILED(code) ? code : E_FAIL;
    }
    return E_FAIL;
}

HRESULT waitLoadPdf(IAsyncOperation_PdfDocument *op, IPdfDocument **outDoc) {
    *outDoc = nullptr;
    HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ev) return HRESULT_FROM_WIN32(GetLastError());

    auto *handler = new CompletedHandler<IAsyncOperationCompletedHandler_PdfDocument, IAsyncOperation_PdfDocument>(
        kIID_IAsyncOperationCompletedHandler_PdfDocument, ev);
    HRESULT hr = op->put_Completed(handler);
    if (SUCCEEDED(hr)) {
        WaitForSingleObject(ev, INFINITE);
        AsyncStatus st = handler->status();
        if (st == AsyncStatus::Completed) {
            hr = op->GetResults(outDoc);
        } else if (st == AsyncStatus::Canceled) {
            hr = E_ABORT;
        } else {
            hr = queryAsyncError(op);
        }
    }
    handler->Release();
    CloseHandle(ev);
    return hr;
}

HRESULT waitAsyncAction(IAsyncAction *action) {
    HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ev) return HRESULT_FROM_WIN32(GetLastError());

    auto *handler = new CompletedHandler<IAsyncActionCompletedHandler, IAsyncAction>(
        kIID_IAsyncActionCompletedHandler, ev);
    HRESULT hr = action->put_Completed(handler);
    if (SUCCEEDED(hr)) {
        WaitForSingleObject(ev, INFINITE);
        AsyncStatus st = handler->status();
        if (st == AsyncStatus::Completed) {
            hr = action->GetResults();
        } else if (st == AsyncStatus::Canceled) {
            hr = E_ABORT;
        } else {
            hr = queryAsyncError(action);
        }
    }
    handler->Release();
    CloseHandle(ev);
    return hr;
}

struct ScopedHString {
    HSTRING value = nullptr;
    explicit ScopedHString(const wchar_t *str) {
        WindowsCreateString(str, static_cast<UINT32>(wcslen(str)), &value);
    }
    ~ScopedHString() {
        if (value) WindowsDeleteString(value);
    }
};

} // namespace PdfSystem
using namespace PdfSystem;

// 独立 MTA 线程：所有 WinRT 调用与异步等待都在 MTA 中执行，避免 STA 线程死锁且支持任意后台线程调用
struct PdfPages::Own {
    std::mutex mu;
    std::condition_variable cv;
    std::queue<std::function<void()>> tasks;
    bool stop = false;
    std::thread worker;

    IRandomAccessStream *fileStream = nullptr;
    IPdfDocument *doc = nullptr;
    int pageCount = 0;
    QString err;

    Own() {
        worker = std::thread([this]() { runLoop(); });
    }

    ~Own() {
        if (worker.joinable()) {
            runOnMta([this]() {
                if (doc) {
                    doc->Release();
                    doc = nullptr;
                }
                if (fileStream) {
                    IClosable *closable = nullptr;
                    if (SUCCEEDED(fileStream->QueryInterface(
                            kIID_IClosable,
                            reinterpret_cast<void **>(&closable))) && closable) {
                        closable->Close();
                        closable->Release();
                    }
                    fileStream->Release();
                    fileStream = nullptr;
                }
            });
            {
                std::lock_guard lk(mu);
                stop = true;
            }
            cv.notify_one();
            worker.join();
        }
    }

    void runOnMta(std::function<void()> fn) {
        std::mutex doneMu;
        std::condition_variable doneCv;
        bool done = false;
        {
            std::lock_guard lk(mu);
            tasks.push([&]() {
                fn();
                // 放开锁以后那边就可能已经返回，这两个变量跟着没了，所以在锁里通知
                std::lock_guard dlk(doneMu);
                done = true;
                doneCv.notify_one();
            });
        }
        cv.notify_one();
        std::unique_lock dlk(doneMu);
        doneCv.wait(dlk, [&]() { return done; });
    }

    void runLoop() {
        HRESULT initHr = RoInitialize(RO_INIT_MULTITHREADED);
        bool inited = SUCCEEDED(initHr);
        for (;;) {
            std::function<void()> task;
            {
                std::unique_lock lk(mu);
                cv.wait(lk, [this]() { return stop || !tasks.empty(); });
                if (stop && tasks.empty()) break;
                task = std::move(tasks.front());
                tasks.pop();
            }
            task();
        }
        if (inited) RoUninitialize();
    }

    void openOnMta(const QString &file) {
        if (!QFileInfo::exists(file)) {
            err = QStringLiteral("文件不存在");
            return;
        }
        std::wstring nativePath = QDir::toNativeSeparators(QFileInfo(file).absoluteFilePath()).toStdWString();
        IRandomAccessStream *stream = nullptr;
        HRESULT hr = CreateRandomAccessStreamOnFile(
            nativePath.c_str(),
            FileAccessMode_Read,
            kIID_IRandomAccessStream,
            reinterpret_cast<void **>(&stream));
        if (FAILED(hr) || !stream) {
            if (hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ||
                hr == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND)) {
                err = QStringLiteral("文件不存在");
            } else {
                err = QStringLiteral("PDF 文件无法打开");
            }
            return;
        }

        ScopedHString clsName(L"Windows.Data.Pdf.PdfDocument");
        IPdfDocumentStatics *statics = nullptr;
        hr = RoGetActivationFactory(clsName.value, kIID_IPdfDocumentStatics, reinterpret_cast<void **>(&statics));
        if (FAILED(hr) || !statics) {
            stream->Release();
            err = QStringLiteral("系统 PDF 组件不可用");
            return;
        }

        IAsyncOperation_PdfDocument *op = nullptr;
        hr = statics->LoadFromStreamAsync(stream, &op);
        statics->Release();
        if (FAILED(hr) || !op) {
            stream->Release();
            err = QStringLiteral("PDF 文件已损坏或无法打开");
            return;
        }

        IPdfDocument *loaded = nullptr;
        hr = waitLoadPdf(op, &loaded);
        op->Release();
        if (FAILED(hr) || !loaded) {
            stream->Release();
            if (hr == HRESULT_FROM_WIN32(ERROR_WRONG_PASSWORD) ||
                hr == HRESULT_FROM_WIN32(ERROR_INVALID_PASSWORD) ||
                hr == E_ACCESSDENIED) {
                err = QStringLiteral("PDF 文件已加密，需要密码");
            } else {
                err = QStringLiteral("PDF 文件已损坏或无法打开");
            }
            return;
        }

        UINT32 pages = 0;
        hr = loaded->get_PageCount(&pages);
        if (FAILED(hr) || pages == 0) {
            loaded->Release();
            stream->Release();
            err = QStringLiteral("PDF 文件没有页面或已损坏");
            return;
        }

        fileStream = stream;
        doc = loaded;
        pageCount = static_cast<int>(pages);
    }

    QImage renderOnMta(int index, int longest) {
        if (!doc || index < 0 || index >= pageCount || longest <= 0) return {};

        IPdfPage *pg = nullptr;
        if (FAILED(doc->GetPage(static_cast<UINT32>(index), &pg)) || !pg) return {};

        auto closeAndReleasePage = [&]() {
            IClosable *closable = nullptr;
            if (SUCCEEDED(pg->QueryInterface(
                    kIID_IClosable,
                    reinterpret_cast<void **>(&closable))) && closable) {
                closable->Close();
                closable->Release();
            }
            pg->Release();
        };

        // IPdfPage::get_Size 已计入页面自身旋转与裁剪框
        Size sz{};
        if (FAILED(pg->get_Size(&sz)) || sz.Width <= 0.0f || sz.Height <= 0.0f) {
            closeAndReleasePage();
            return {};
        }

        UINT32 dstW = 0;
        UINT32 dstH = 0;
        if (sz.Width >= sz.Height) {
            dstW = static_cast<UINT32>(longest);
            dstH = static_cast<UINT32>(std::max(1L, std::lround(longest * (double(sz.Height) / double(sz.Width)))));
        } else {
            dstH = static_cast<UINT32>(longest);
            dstW = static_cast<UINT32>(std::max(1L, std::lround(longest * (double(sz.Width) / double(sz.Height)))));
        }

        ScopedHString optCls(L"Windows.Data.Pdf.PdfPageRenderOptions");
        IInspectable *optInsp = nullptr;
        IPdfPageRenderOptions *opts = nullptr;
        if (FAILED(RoActivateInstance(optCls.value, &optInsp)) || !optInsp) {
            closeAndReleasePage();
            return {};
        }
        HRESULT hr = optInsp->QueryInterface(kIID_IPdfPageRenderOptions, reinterpret_cast<void **>(&opts));
        optInsp->Release();
        if (FAILED(hr) || !opts) {
            closeAndReleasePage();
            return {};
        }

        opts->put_DestinationWidth(dstW);
        opts->put_DestinationHeight(dstH);
        opts->put_BackgroundColor(Color{255, 255, 255, 255});
        opts->put_IsIgnoringHighContrast(TRUE);

        IStream *memStream = nullptr;
        if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &memStream)) || !memStream) {
            opts->Release();
            closeAndReleasePage();
            return {};
        }

        IRandomAccessStream *outRas = nullptr;
        hr = CreateRandomAccessStreamOverStream(
            memStream, BSOS_DEFAULT, kIID_IRandomAccessStream, reinterpret_cast<void **>(&outRas));
        if (FAILED(hr) || !outRas) {
            memStream->Release();
            opts->Release();
            closeAndReleasePage();
            return {};
        }

        IAsyncAction *action = nullptr;
        hr = pg->RenderWithOptionsToStreamAsync(outRas, opts, &action);
        if (SUCCEEDED(hr) && action) {
            hr = waitAsyncAction(action);
            action->Release();
        }
        outRas->Release();
        opts->Release();
        closeAndReleasePage();

        QImage result;
        if (SUCCEEDED(hr)) {
            STATSTG st{};
            if (SUCCEEDED(memStream->Stat(&st, STATFLAG_NONAME)) && st.cbSize.QuadPart > 0) {
                const ULONG total = static_cast<ULONG>(st.cbSize.QuadPart);
                QByteArray bytes(static_cast<qsizetype>(total), Qt::Uninitialized);
                LARGE_INTEGER zero{};
                if (SUCCEEDED(memStream->Seek(zero, STREAM_SEEK_SET, nullptr))) {
                    ULONG readTotal = 0;
                    while (readTotal < total) {
                        ULONG chunk = 0;
                        if (FAILED(memStream->Read(bytes.data() + readTotal, total - readTotal, &chunk)) || chunk == 0) {
                            break;
                        }
                        readTotal += chunk;
                    }
                    if (readTotal > 0) {
                        bytes.truncate(static_cast<qsizetype>(readTotal));
                        result = QImage::fromData(bytes);
                    }
                }
            }
        }
        memStream->Release();
        return result;
    }
};

PdfPages::PdfPages(const QString &file) : own(new Own) {
    own->runOnMta([this, &file]() { own->openOnMta(file); });
}

PdfPages::~PdfPages() {
    delete own;
}

int PdfPages::count() const {
    return own->pageCount;
}

QString PdfPages::error() const {
    return own->err;
}

QImage PdfPages::page(int index, int longest) const {
    if (!own->doc || index < 0 || index >= own->pageCount || longest <= 0) return {};
    QImage img;
    own->runOnMta([&]() { img = own->renderOnMta(index, longest); });
    return img;
}
