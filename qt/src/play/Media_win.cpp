#include "Media.h"
#include <QDir>
#include <QFileInfo>
#include <QMetaObject>
#include <QPainter>
#include <QPointer>
#include <QTimer>
#include <QTransform>

#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmsystem.h>
#include <objbase.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;

/// 轻量 COM 智能指针，避免依赖 MSVC WRL
template <typename T>
class ComPtr {
public:
    ComPtr() = default;
    ~ComPtr() { reset(); }
    ComPtr(const ComPtr &) = delete;
    ComPtr &operator=(const ComPtr &) = delete;
    ComPtr(ComPtr &&other) noexcept : ptr(other.ptr) { other.ptr = nullptr; }
    ComPtr &operator=(ComPtr &&other) noexcept {
        if (this != &other) { reset(); ptr = other.ptr; other.ptr = nullptr; }
        return *this;
    }
    T *get() const { return ptr; }
    T *operator->() const { return ptr; }
    explicit operator bool() const { return ptr != nullptr; }
    T **put() { reset(); return &ptr; }
    void reset() { if (ptr) { ptr->Release(); ptr = nullptr; } }
private:
    T *ptr = nullptr;
};

/// Windows N 版没有媒体组件，用到时才加载；直接链接的话整个程序都打不开
struct MediaFoundation {
    decltype(&::MFStartup) startup = nullptr;
    decltype(&::MFShutdown) shutdown = nullptr;
    decltype(&::MFCreateAttributes) createAttributes = nullptr;
    decltype(&::MFCreateMediaType) createMediaType = nullptr;
    decltype(&::MFGetStrideForBitmapInfoHeader) stride = nullptr;
    decltype(&::MFCreateSourceReaderFromURL) openReader = nullptr;
    bool isReady() const { return startup && shutdown && createAttributes && createMediaType && openReader; }
    static const MediaFoundation &shared() {
        static const MediaFoundation all = [] {
            MediaFoundation f;
            const HMODULE plat = LoadLibraryW(L"mfplat.dll"), reader = LoadLibraryW(L"mfreadwrite.dll");
            auto find = [](HMODULE m, const char *name, auto &out) { if (m) out = reinterpret_cast<std::remove_reference_t<decltype(out)>>(reinterpret_cast<void *>(GetProcAddress(m, name))); };
            find(plat, "MFStartup", f.startup);
            find(plat, "MFShutdown", f.shutdown);
            find(plat, "MFCreateAttributes", f.createAttributes);
            find(plat, "MFCreateMediaType", f.createMediaType);
            find(plat, "MFGetStrideForBitmapInfoHeader", f.stride);
            find(reader, "MFCreateSourceReaderFromURL", f.openReader);
            return f;
        }();
        return all;
    }
};

/// COM 与 Media Foundation 成对启停
struct MfScope {
    bool comOk = false;
    bool mfOk = false;
    MfScope() {
        const HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        comOk = SUCCEEDED(hr);
        if (comOk || hr == RPC_E_CHANGED_MODE) {
            mfOk = MediaFoundation::shared().isReady() && SUCCEEDED(MediaFoundation::shared().startup(MF_VERSION, MFSTARTUP_NOSOCKET));
        }
    }
    ~MfScope() {
        if (mfOk) MediaFoundation::shared().shutdown();
        if (comOk) CoUninitialize();
    }
    MfScope(const MfScope &) = delete;
    MfScope &operator=(const MfScope &) = delete;
};

struct VideoFormat {
    UINT32 width = 0;
    UINT32 height = 0;
    LONG stride = 0;
    UINT32 rotation = 0;
    QRect crop;
};

QSize rotatedSize(const VideoFormat &fmt) {
    const int w = fmt.crop.isValid() ? fmt.crop.width() : int(fmt.width);
    const int h = fmt.crop.isValid() ? fmt.crop.height() : int(fmt.height);
    if (w <= 0 || h <= 0) return {};
    return (fmt.rotation == 90 || fmt.rotation == 270) ? QSize(h, w) : QSize(w, h);
}

QString hrMessage(HRESULT hr) {
    switch (hr) {
    case HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND):
    case HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND):
        return QStringLiteral("找不到媒体文件");
    case MF_E_UNSUPPORTED_BYTESTREAM_TYPE:
    case MF_E_INVALIDMEDIATYPE:
    case MF_E_TOPO_CODEC_NOT_FOUND:
        return QStringLiteral("不支持的媒体格式或缺少系统解码器");
    default:
        return QStringLiteral("无法打开媒体文件，格式不支持或文件已损坏");
    }
}

double readDuration(IMFSourceReader *reader) {
    PROPVARIANT var;
    PropVariantInit(&var);
    double sec = 0.0;
    if (SUCCEEDED(reader->GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE, MF_PD_DURATION, &var))) {
        if (var.vt == VT_UI8) sec = double(var.uhVal.QuadPart) / 1e7;
        else if (var.vt == VT_I8 && var.hVal.QuadPart > 0) sec = double(var.hVal.QuadPart) / 1e7;
    }
    PropVariantClear(&var);
    return sec;
}

bool readVideoFormat(IMFSourceReader *reader, VideoFormat &fmt, bool keepRotation) {
    ComPtr<IMFMediaType> type;
    if (FAILED(reader->GetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, type.put()))) return false;
    UINT32 w = 0, h = 0;
    if (FAILED(MFGetAttributeSize(type.get(), MF_MT_FRAME_SIZE, &w, &h)) || w == 0 || h == 0) return false;
    fmt.width = w;
    fmt.height = h;

    UINT32 strideU = 0;
    if (SUCCEEDED(type->GetUINT32(MF_MT_DEFAULT_STRIDE, &strideU))) {
        fmt.stride = static_cast<LONG>(static_cast<INT32>(strideU));
    } else if (!MediaFoundation::shared().stride || FAILED(MediaFoundation::shared().stride(BI_RGB, w, &fmt.stride))) {
        fmt.stride = LONG(w) * 4;
    }
    if (fmt.stride == 0) fmt.stride = LONG(w) * 4;

    if (!keepRotation) {
        UINT32 rot = 0;
        if (SUCCEEDED(type->GetUINT32(MF_MT_VIDEO_ROTATION, &rot))) fmt.rotation = rot % 360;
    }

    fmt.crop = {};
    MFVideoArea area{};
    UINT32 blobSize = 0;
    if (SUCCEEDED(type->GetBlob(MF_MT_MINIMUM_DISPLAY_APERTURE, reinterpret_cast<UINT8 *>(&area), sizeof(area), &blobSize)) &&
        blobSize == sizeof(area) && area.Area.cx > 0 && area.Area.cy > 0) {
        const QRect r(area.OffsetX.value, area.OffsetY.value, area.Area.cx, area.Area.cy);
        if (r.x() >= 0 && r.y() >= 0 && r.right() < int(w) && r.bottom() < int(h)) fmt.crop = r;
    }
    return true;
}

QImage sampleToImage(IMFSample *sample, const VideoFormat &fmt) {
    if (!sample || fmt.width == 0 || fmt.height == 0) return {};
    ComPtr<IMFMediaBuffer> buf;
    if (FAILED(sample->ConvertToContiguousBuffer(buf.put())) || !buf) return {};

    QImage img(int(fmt.width), int(fmt.height), QImage::Format_RGB32);
    const size_t rowBytes = size_t(fmt.width) * 4;

    ComPtr<IMF2DBuffer> buf2d;
    if (SUCCEEDED(buf->QueryInterface(IID_IMF2DBuffer, reinterpret_cast<void **>(buf2d.put()))) && buf2d) {
        BYTE *scan0 = nullptr;
        LONG pitch = 0;
        if (FAILED(buf2d->Lock2D(&scan0, &pitch))) return {};
        // Lock2D 返回的 scan0 已指向图像顶行，pitch 为负时向下逐行递减
        for (UINT32 y = 0; y < fmt.height; ++y) {
            std::memcpy(img.scanLine(int(y)), scan0 + std::ptrdiff_t(y) * pitch, rowBytes);
        }
        buf2d->Unlock2D();
    } else {
        BYTE *data = nullptr;
        DWORD curLen = 0;
        if (FAILED(buf->Lock(&data, nullptr, &curLen))) return {};
        // 有的解码器报的每行字节数不对，和数据长度对不上时按长度算
        LONG absStride = std::abs(fmt.stride);
        if (size_t(absStride) < rowBytes) absStride = LONG(curLen / fmt.height);
        const bool bottomUp = fmt.stride < 0;
        if (size_t(absStride) >= rowBytes && size_t(absStride) * fmt.height <= size_t(curLen)) {
            for (UINT32 y = 0; y < fmt.height; ++y) {
                const UINT32 srcRow = bottomUp ? (fmt.height - 1 - y) : y;
                std::memcpy(img.scanLine(int(y)), data + size_t(srcRow) * size_t(absStride), rowBytes);
            }
        } else {
            img = {};
        }
        buf->Unlock();
    }

    if (img.isNull()) return {};
    // 系统不填第四个字节，补成不透明
    for (int y = 0; y < img.height(); ++y) {
        auto *line = reinterpret_cast<QRgb *>(img.scanLine(y));
        for (int x = 0; x < img.width(); ++x) line[x] |= 0xff000000;
    }
    if (fmt.crop.isValid() && fmt.crop != img.rect()) img = img.copy(fmt.crop);
    if (fmt.rotation == 90 || fmt.rotation == 180 || fmt.rotation == 270) {
        img = img.transformed(QTransform().rotate(double(fmt.rotation)), Qt::FastTransformation);
    }
    return img;
}

HRESULT openSourceReader(const QString &file, ComPtr<IMFSourceReader> &outReader) {
    ComPtr<IMFAttributes> attrs;
    HRESULT hr = MediaFoundation::shared().createAttributes(attrs.put(), 1);
    if (FAILED(hr)) return hr;
    attrs->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE);
    const std::wstring wpath = QDir::toNativeSeparators(file).toStdWString();
    return MediaFoundation::shared().openReader(wpath.c_str(), attrs.get(), outReader.put());
}

bool configureVideo(IMFSourceReader *reader, VideoFormat &fmt) {
    ComPtr<IMFMediaType> nativeType;
    if (FAILED(reader->GetNativeMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, nativeType.put()))) return false;

    fmt = {};
    UINT32 rot = 0;
    if (SUCCEEDED(nativeType->GetUINT32(MF_MT_VIDEO_ROTATION, &rot))) fmt.rotation = rot % 360;

    ComPtr<IMFMediaType> outType;
    if (FAILED(MediaFoundation::shared().createMediaType(outType.put()))) return false;
    outType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    outType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
    if (FAILED(reader->SetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, nullptr, outType.get()))) return false;
    reader->SetStreamSelection(MF_SOURCE_READER_FIRST_VIDEO_STREAM, TRUE);
    return readVideoFormat(reader, fmt, fmt.rotation != 0);
}

bool configureAudio(IMFSourceReader *reader, WAVEFORMATEX &wfx) {
    ComPtr<IMFMediaType> nativeType;
    if (FAILED(reader->GetNativeMediaType(MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, nativeType.put()))) return false;

    ComPtr<IMFMediaType> outType;
    if (FAILED(MediaFoundation::shared().createMediaType(outType.put()))) return false;
    outType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
    outType->SetGUID(MF_MT_SUBTYPE, MFAudioFormat_PCM);
    outType->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
    UINT32 channels = 0;
    if (SUCCEEDED(nativeType->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &channels)) && channels > 2) {
        outType->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, 2);
    }
    if (FAILED(reader->SetCurrentMediaType(MF_SOURCE_READER_FIRST_AUDIO_STREAM, nullptr, outType.get()))) return false;
    reader->SetStreamSelection(MF_SOURCE_READER_FIRST_AUDIO_STREAM, TRUE);

    ComPtr<IMFMediaType> curType;
    if (FAILED(reader->GetCurrentMediaType(MF_SOURCE_READER_FIRST_AUDIO_STREAM, curType.put()))) return false;
    UINT32 ch = 0, rate = 0, bits = 0, align = 0, avg = 0;
    if (FAILED(curType->GetUINT32(MF_MT_AUDIO_NUM_CHANNELS, &ch)) ||
        FAILED(curType->GetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, &rate)) ||
        FAILED(curType->GetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, &bits)) ||
        ch == 0 || rate == 0 || bits == 0) {
        return false;
    }
    if (FAILED(curType->GetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT, &align)) || align == 0) align = ch * (bits / 8);
    if (FAILED(curType->GetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND, &avg)) || avg == 0) avg = rate * align;

    std::memset(&wfx, 0, sizeof(wfx));
    wfx.wFormatTag = WAVE_FORMAT_PCM;
    wfx.nChannels = WORD(ch);
    wfx.nSamplesPerSec = DWORD(rate);
    wfx.wBitsPerSample = WORD(bits);
    wfx.nBlockAlign = WORD(align);
    wfx.nAvgBytesPerSec = DWORD(avg);
    return true;
}

/// 封装 waveOut 缓冲队列，提供精确已播字节数作为音频时钟
class WaveAudio {
public:
    static constexpr int kSlots = 6;
    struct Slot {
        WAVEHDR hdr{};
        std::vector<uint8_t> data;
        bool inUse = false;
    };

    ~WaveAudio() { close(); }

    bool open(const WAVEFORMATEX &format) {
        close();
        wfx = format;
        event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!event) return false;
        const MMRESULT mr = waveOutOpen(&handle, WAVE_MAPPER, &wfx, reinterpret_cast<DWORD_PTR>(event), 0, CALLBACK_EVENT);
        if (mr != MMSYSERR_NOERROR) {
            CloseHandle(event);
            event = nullptr;
            handle = nullptr;
            return false;
        }
        return true;
    }

    void close() {
        if (handle) {
            waveOutReset(handle);
            reclaim(true);
            waveOutClose(handle);
            handle = nullptr;
        }
        if (event) {
            CloseHandle(event);
            event = nullptr;
        }
        paused = false;
    }

    bool isOpen() const { return handle != nullptr; }

    void reclaim(bool forceAll = false) {
        if (!handle) return;
        for (auto &s : buffers) {
            if (!s.inUse) continue;
            if (forceAll || (s.hdr.dwFlags & WHDR_DONE)) {
                waveOutUnprepareHeader(handle, &s.hdr, sizeof(WAVEHDR));
                s.inUse = false;
            }
        }
    }

    bool hasFreeSlot() const {
        for (const auto &s : buffers) if (!s.inUse) return true;
        return false;
    }

    bool hasPending() const {
        for (const auto &s : buffers) if (s.inUse) return true;
        return false;
    }

    bool submit(const uint8_t *pcm, size_t bytes, double volume) {
        if (!handle || bytes == 0) return false;
        reclaim();
        for (auto &s : buffers) {
            if (s.inUse) continue;
            s.data.resize(bytes);
            if (wfx.wBitsPerSample == 16 && volume < 0.999) {
                const auto *src = reinterpret_cast<const int16_t *>(pcm);
                auto *dst = reinterpret_cast<int16_t *>(s.data.data());
                const size_t count = bytes / 2;
                const double gain = std::clamp(volume, 0.0, 1.0);
                for (size_t i = 0; i < count; ++i) {
                    const double v = std::clamp(double(src[i]) * gain, -32768.0, 32767.0);
                    dst[i] = int16_t(std::lround(v));
                }
            } else {
                std::memcpy(s.data.data(), pcm, bytes);
            }
            std::memset(&s.hdr, 0, sizeof(WAVEHDR));
            s.hdr.lpData = reinterpret_cast<LPSTR>(s.data.data());
            s.hdr.dwBufferLength = DWORD(bytes);
            if (waveOutPrepareHeader(handle, &s.hdr, sizeof(WAVEHDR)) != MMSYSERR_NOERROR) return false;
            if (waveOutWrite(handle, &s.hdr, sizeof(WAVEHDR)) != MMSYSERR_NOERROR) {
                waveOutUnprepareHeader(handle, &s.hdr, sizeof(WAVEHDR));
                return false;
            }
            s.inUse = true;
            return true;
        }
        return false;
    }

    void pause() {
        if (handle && !paused) { waveOutPause(handle); paused = true; }
    }

    void resume() {
        if (handle && paused) { waveOutRestart(handle); paused = false; }
    }

    void reset() {
        if (!handle) return;
        waveOutReset(handle);
        reclaim(true);
        paused = false;
    }

    double playedSeconds() const {
        if (!handle || wfx.nAvgBytesPerSec == 0) return 0.0;
        MMTIME mt{};
        mt.wType = TIME_BYTES;
        if (waveOutGetPosition(handle, &mt, sizeof(mt)) != MMSYSERR_NOERROR) return 0.0;
        if (mt.wType == TIME_BYTES) return double(mt.u.cb) / double(wfx.nAvgBytesPerSec);
        if (mt.wType == TIME_SAMPLES && wfx.nSamplesPerSec > 0) return double(mt.u.sample) / double(wfx.nSamplesPerSec);
        return 0.0;
    }

private:
    HWAVEOUT handle = nullptr;
    HANDLE event = nullptr;
    WAVEFORMATEX wfx{};
    std::array<Slot, kSlots> buffers;
    bool paused = false;
};

} // namespace

struct MediaView::Native {
    MediaView *view = nullptr;
    QTimer tickTimer;

    // UI 线程读写的绘制帧（由 frameMu 保护）
    std::mutex frameMu;
    QImage uiFrame;

    // 共享状态（主线程与解码线程通信）
    std::mutex cmdMu;
    std::condition_variable cmdCv;
    std::thread worker;

    QString pendingOpenFile;
    bool hasOpenCmd = false;
    bool hasSeekCmd = false;
    double seekCmdTarget = 0.0;
    bool quit = false;
    bool wantPlay = false;

    std::atomic<bool> ready{false};
    std::atomic<bool> playing{false};
    std::atomic<bool> loops{false};
    std::atomic<bool> atEnd{false};
    std::atomic<double> volume{1.0};
    std::atomic<double> duration{0.0};
    std::atomic<double> position{0.0};
    std::atomic<int> videoW{0};
    std::atomic<int> videoH{0};
    std::atomic<uint64_t> generation{0};

    explicit Native(MediaView *v) : view(v) {
        tickTimer.setInterval(100);
        QObject::connect(&tickTimer, &QTimer::timeout, view, [this] {
            if (playing.load()) emit view->changed();
        });
        worker = std::thread([this] { workerLoop(); });
    }

    ~Native() {
        tickTimer.stop();
        {
            std::lock_guard lk(cmdMu);
            quit = true;
            wantPlay = false;
        }
        cmdCv.notify_all();
        if (worker.joinable()) worker.join();
    }

    void postFrame(QImage img, uint64_t gen) {
        {
            std::lock_guard lk(frameMu);
            // 已经换了文件，旧画面不要了
            if (generation.load() != gen) return;
            uiFrame = std::move(img);
        }
        QPointer<MediaView> guard(view);
        QMetaObject::invokeMethod(view, [guard, gen] {
            if (!guard || guard->native->generation.load() != gen) return;
            guard->update();
        }, Qt::QueuedConnection);
    }

    void postSignal(uint64_t gen, std::function<void(MediaView *)> fn) {
        QPointer<MediaView> guard(view);
        QMetaObject::invokeMethod(view, [guard, gen, fn = std::move(fn)] {
            if (!guard || guard->native->generation.load() != gen) return;
            fn(guard.data());
        }, Qt::QueuedConnection);
    }

    void workerLoop() {
        MfScope mf;

        ComPtr<IMFSourceReader> reader;
        VideoFormat vfmt{};
        WAVEFORMATEX wfx{};
        WaveAudio audio;

        bool hasVideo = false;
        bool hasAudio = false;
        bool videoEof = false;
        bool audioEof = false;
        bool isPlayingLocal = false;
        uint64_t activeGen = 0;

        QImage nextFrame;
        double nextFramePts = 0.0;
        bool hasNextFrame = false;

        bool audioClockReady = false;
        double audioBaseSec = 0.0;
        double wallBaseSec = 0.0;
        Clock::time_point wallStart = Clock::now();
        double lastPos = 0.0;

        auto closeMedia = [&] {
            audio.close();
            reader.reset();
            hasVideo = false;
            hasAudio = false;
            videoEof = false;
            audioEof = false;
            isPlayingLocal = false;
            hasNextFrame = false;
            nextFrame = {};
            audioClockReady = false;
            audioBaseSec = 0.0;
            wallBaseSec = 0.0;
            lastPos = 0.0;
            ready.store(false);
            playing.store(false);
            atEnd.store(false);
            duration.store(0.0);
            position.store(0.0);
            videoW.store(0);
            videoH.store(0);
        };

        auto readNextVideo = [&](QImage &outImg, double &outPts) -> bool {
            if (!reader || !hasVideo || videoEof) return false;
            while (true) {
                DWORD flags = 0;
                LONGLONG ts = 0;
                ComPtr<IMFSample> sample;
                const HRESULT hr = reader->ReadSample(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, nullptr, &flags, &ts, sample.put());
                if (FAILED(hr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM)) {
                    videoEof = true;
                    return false;
                }
                if (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) {
                    readVideoFormat(reader.get(), vfmt, vfmt.rotation != 0);
                    const QSize sz = rotatedSize(vfmt);
                    videoW.store(sz.width());
                    videoH.store(sz.height());
                }
                if (!sample) continue;
                QImage img = sampleToImage(sample.get(), vfmt);
                if (img.isNull()) continue;
                outImg = std::move(img);
                outPts = std::max(0.0, double(ts) / 1e7);
                return true;
            }
        };

        auto feedAudio = [&]() -> bool {
            if (!reader || !hasAudio || !audio.isOpen()) return false;
            // 读完以后也要回收，不然一直算没放完
            audio.reclaim();
            bool fed = false;
            while (audio.hasFreeSlot() && !audioEof) {
                DWORD flags = 0;
                LONGLONG ts = 0;
                ComPtr<IMFSample> sample;
                const HRESULT hr = reader->ReadSample(MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, nullptr, &flags, &ts, sample.put());
                if (FAILED(hr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM)) {
                    audioEof = true;
                    break;
                }
                if (!sample) continue;
                ComPtr<IMFMediaBuffer> buf;
                if (FAILED(sample->ConvertToContiguousBuffer(buf.put())) || !buf) continue;
                BYTE *data = nullptr;
                DWORD len = 0;
                if (SUCCEEDED(buf->Lock(&data, nullptr, &len))) {
                    if (len > 0) {
                        if (!audioClockReady) {
                            audioBaseSec = std::max(0.0, double(ts) / 1e7);
                            audioClockReady = true;
                        }
                        audio.submit(data, size_t(len), volume.load());
                        fed = true;
                    }
                    buf->Unlock();
                }
            }
            return fed;
        };

        auto currentClock = [&]() -> double {
            if (hasAudio && audio.isOpen() && audioClockReady) {
                return audioBaseSec + audio.playedSeconds();
            }
            if (isPlayingLocal) {
                return wallBaseSec + std::chrono::duration<double>(Clock::now() - wallStart).count();
            }
            return lastPos;
        };

        auto doSeek = [&](double sec, bool showFrame) {
            if (!reader) return;
            const double dur = duration.load();
            const double target = dur > 0.0 ? std::clamp(sec, 0.0, dur) : std::max(0.0, sec);
            audio.reset();
            hasNextFrame = false;
            nextFrame = {};
            videoEof = !hasVideo;
            audioEof = !hasAudio;
            audioClockReady = false;
            audioBaseSec = target;
            wallBaseSec = target;
            wallStart = Clock::now();
            lastPos = target;
            position.store(target);
            atEnd.store(false);

            PROPVARIANT posVar;
            PropVariantInit(&posVar);
            posVar.vt = VT_I8;
            posVar.hVal.QuadPart = LONGLONG(target * 1e7);
            reader->SetCurrentPosition(GUID_NULL, posVar);
            PropVariantClear(&posVar);

            if (hasVideo && showFrame) {
                QImage frame;
                double pts = 0.0;
                while (readNextVideo(frame, pts)) {
                    if (pts + 0.02 >= target) break;
                }
                if (!frame.isNull()) postFrame(std::move(frame), activeGen);
            }
            if (isPlayingLocal && hasAudio && audio.isOpen()) {
                feedAudio();
            }
            postSignal(activeGen, [](MediaView *v) { emit v->changed(); });
        };

        while (true) {
            QString openPath;
            bool runOpen = false;
            bool runSeek = false;
            double seekSec = 0.0;
            bool targetPlay = false;

            {
                std::unique_lock lk(cmdMu);
                if (!quit && !hasOpenCmd && !hasSeekCmd && !(ready.load() && wantPlay)) {
                    cmdCv.wait(lk, [&] { return quit || hasOpenCmd || hasSeekCmd || (ready.load() && wantPlay); });
                }
                if (quit) break;
                if (hasOpenCmd) {
                    runOpen = true;
                    hasOpenCmd = false;
                    openPath = pendingOpenFile;
                    activeGen = generation.load();
                } else if (hasSeekCmd) {
                    runSeek = true;
                    hasSeekCmd = false;
                    seekSec = seekCmdTarget;
                }
                targetPlay = wantPlay;
            }

            if (runOpen) {
                closeMedia();
                if (!QFileInfo::exists(openPath)) {
                    postSignal(activeGen, [](MediaView *v) { emit v->failed(QStringLiteral("找不到媒体文件")); });
                    continue;
                }
                if (!mf.mfOk) {
                    postSignal(activeGen, [](MediaView *v) { emit v->failed(QStringLiteral("系统没有媒体组件，不能播放。Windows N 版要先装“媒体功能包”")); });
                    continue;
                }
                const HRESULT hr = openSourceReader(openPath, reader);
                if (FAILED(hr) || !reader) {
                    postSignal(activeGen, [msg = hrMessage(hr)](MediaView *v) { emit v->failed(msg); });
                    continue;
                }
                reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, FALSE);
                hasVideo = configureVideo(reader.get(), vfmt);
                hasAudio = configureAudio(reader.get(), wfx);
                if (!hasVideo && !hasAudio) {
                    closeMedia();
                    postSignal(activeGen, [](MediaView *v) { emit v->failed(QStringLiteral("文件中没有可播放的音视频轨道")); });
                    continue;
                }
                if (hasAudio) audio.open(wfx);
                duration.store(readDuration(reader.get()));
                const QSize sz = hasVideo ? rotatedSize(vfmt) : QSize();
                videoW.store(sz.width());
                videoH.store(sz.height());
                videoEof = !hasVideo;
                audioEof = !hasAudio;

                if (hasVideo) {
                    QImage first;
                    double pts = 0.0;
                    if (readNextVideo(first, pts)) postFrame(std::move(first), activeGen);
                }

                ready.store(true);
                postSignal(activeGen, [](MediaView *v) {
                    emit v->opened();
                    emit v->changed();
                });
                continue;
            }

            if (!ready.load() || !reader) continue;

            if (!targetPlay && isPlayingLocal) {
                lastPos = currentClock();
                position.store(lastPos);
                isPlayingLocal = false;
                playing.store(false);
                if (hasAudio && audio.isOpen()) audio.pause();
                postSignal(activeGen, [](MediaView *v) {
                    v->native->tickTimer.stop();
                    emit v->changed();
                });
            }

            if (runSeek) {
                doSeek(seekSec, true);
                continue;
            }

            if (targetPlay && !isPlayingLocal) {
                if (atEnd.load()) doSeek(0.0, false);
                isPlayingLocal = true;
                playing.store(true);
                wallBaseSec = lastPos;
                wallStart = Clock::now();
                if (hasAudio && audio.isOpen()) {
                    audio.resume();
                    feedAudio();
                }
                postSignal(activeGen, [](MediaView *v) {
                    if (!v->native->tickTimer.isActive()) v->native->tickTimer.start();
                    emit v->changed();
                });
            }

            if (!isPlayingLocal) continue;

            if (hasAudio && audio.isOpen()) {
                feedAudio();
                // 音频已先放完时，切回系统时钟走完残余视频帧
                if (audioClockReady && audioEof && !audio.hasPending()) {
                    lastPos = audioBaseSec + audio.playedSeconds();
                    audioClockReady = false;
                    wallBaseSec = lastPos;
                    wallStart = Clock::now();
                }
            }
            if (hasVideo && !hasNextFrame && !videoEof) {
                hasNextFrame = readNextVideo(nextFrame, nextFramePts);
            }

            const double nowSec = currentClock();
            const double dur = duration.load();
            lastPos = dur > 0.0 ? std::min(nowSec, dur) : nowSec;
            position.store(lastPos);

            double sleepSec = 0.01;
            if (hasNextFrame) {
                const double diff = nextFramePts - nowSec;
                if (diff <= 0.005) {
                    // 落后过多时跳过旧帧以维持音画同步在 80ms 内
                    if (diff < -0.08 && !videoEof) {
                        hasNextFrame = false;
                        continue;
                    }
                    postFrame(std::move(nextFrame), activeGen);
                    hasNextFrame = false;
                    sleepSec = 0.001;
                } else {
                    sleepSec = std::min(diff, 0.01);
                }
            }

            const bool audioDone = !hasAudio || !audio.isOpen() || (audioEof && !audio.hasPending());
            const bool videoDone = !hasVideo || (videoEof && !hasNextFrame);
            if (audioDone && videoDone) {
                if (loops.load()) {
                    doSeek(0.0, true);
                    continue;
                }
                isPlayingLocal = false;
                playing.store(false);
                atEnd.store(true);
                if (dur > 0.0) {
                    lastPos = dur;
                    position.store(dur);
                }
                {
                    std::lock_guard lk(cmdMu);
                    wantPlay = false;
                }
                postSignal(activeGen, [](MediaView *v) {
                    v->native->tickTimer.stop();
                    emit v->changed();
                    emit v->finished();
                });
                continue;
            }

            std::unique_lock lk(cmdMu);
            cmdCv.wait_for(lk, std::chrono::milliseconds(std::max(1, int(sleepSec * 1000.0))), [&] {
                return quit || hasOpenCmd || hasSeekCmd || !wantPlay;
            });
        }

        closeMedia();
    }
};

MediaView::MediaView(QWidget *parent) : QWidget(parent), native(std::make_unique<Native>(this)) {
    setAttribute(Qt::WA_OpaquePaintEvent);
}

MediaView::~MediaView() = default;

void MediaView::open(const QString &file) {
    native->tickTimer.stop();
    {
        std::lock_guard lk(native->cmdMu);
        native->generation.fetch_add(1);
        native->pendingOpenFile = file;
        native->hasOpenCmd = true;
        native->hasSeekCmd = false;
        native->wantPlay = false;
    }
    {
        std::lock_guard lk(native->frameMu);
        native->uiFrame = {};
    }
    native->ready.store(false);
    native->playing.store(false);
    update();
    native->cmdCv.notify_all();
}

void MediaView::play() {
    {
        std::lock_guard lk(native->cmdMu);
        native->wantPlay = true;
    }
    if (native->ready.load()) {
        native->playing.store(true);
        if (!native->tickTimer.isActive()) native->tickTimer.start();
        emit changed();
    }
    native->cmdCv.notify_all();
}

void MediaView::pause() {
    {
        std::lock_guard lk(native->cmdMu);
        native->wantPlay = false;
    }
    native->tickTimer.stop();
    if (native->playing.exchange(false)) emit changed();
    native->cmdCv.notify_all();
}

void MediaView::stop() {
    {
        std::lock_guard lk(native->cmdMu);
        native->wantPlay = false;
        native->hasSeekCmd = true;
        native->seekCmdTarget = 0.0;
    }
    native->tickTimer.stop();
    native->playing.store(false);
    native->position.store(0.0);
    emit changed();
    native->cmdCv.notify_all();
}

void MediaView::seek(double seconds) {
    const double dur = native->duration.load();
    const double clamped = dur > 0.0 ? std::clamp(seconds, 0.0, dur) : std::max(0.0, seconds);
    {
        std::lock_guard lk(native->cmdMu);
        native->hasSeekCmd = true;
        native->seekCmdTarget = clamped;
    }
    if (native->ready.load()) {
        native->position.store(clamped);
        emit changed();
    }
    native->cmdCv.notify_all();
}

void MediaView::setVolume(double volume) {
    native->volume.store(std::clamp(volume, 0.0, 1.0));
}

void MediaView::setLoops(bool loops) {
    native->loops.store(loops);
}

bool MediaView::isPlaying() const {
    return native->playing.load();
}

double MediaView::position() const {
    return native->position.load();
}

double MediaView::duration() const {
    return native->duration.load();
}

QSize MediaView::videoSize() const {
    const int w = native->videoW.load();
    const int h = native->videoH.load();
    return (w > 0 && h > 0) ? QSize(w, h) : QSize();
}

MediaView::Info MediaView::inspect(const QString &file, double at) {
    Info info;
    if (!QFileInfo::exists(file)) {
        info.error = QStringLiteral("找不到媒体文件");
        return info;
    }

    MfScope mf;
    if (!mf.mfOk) {
        info.error = QStringLiteral("系统没有媒体组件，不能播放。Windows N 版要先装“媒体功能包”");
        return info;
    }

    ComPtr<IMFSourceReader> reader;
    const HRESULT hr = openSourceReader(file, reader);
    if (FAILED(hr) || !reader) {
        info.error = hrMessage(hr);
        return info;
    }

    reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, FALSE);
    VideoFormat vfmt{};
    WAVEFORMATEX wfx{};
    info.hasVideo = configureVideo(reader.get(), vfmt);
    info.hasAudio = configureAudio(reader.get(), wfx);
    if (!info.hasVideo && !info.hasAudio) {
        info.error = QStringLiteral("文件中没有音视频轨道");
        return info;
    }

    info.duration = readDuration(reader.get());
    if (!info.hasVideo) return info;

    // 封面抓取不需要音频流
    reader->SetStreamSelection(MF_SOURCE_READER_FIRST_AUDIO_STREAM, FALSE);
    info.size = rotatedSize(vfmt);

    const double target = info.duration > 0.02 ? std::clamp(at, 0.0, info.duration - 0.01) : std::max(0.0, at);
    if (target > 0.0) {
        PROPVARIANT posVar;
        PropVariantInit(&posVar);
        posVar.vt = VT_I8;
        posVar.hVal.QuadPart = LONGLONG(target * 1e7);
        reader->SetCurrentPosition(GUID_NULL, posVar);
        PropVariantClear(&posVar);
    }

    QImage lastImg;
    for (int i = 0; i < 120; ++i) {
        DWORD flags = 0;
        LONGLONG ts = 0;
        ComPtr<IMFSample> sample;
        const HRESULT rhr = reader->ReadSample(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, nullptr, &flags, &ts, sample.put());
        if (FAILED(rhr) || (flags & MF_SOURCE_READERF_ENDOFSTREAM)) break;
        if (flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) {
            readVideoFormat(reader.get(), vfmt, vfmt.rotation != 0);
            info.size = rotatedSize(vfmt);
        }
        if (!sample) continue;
        QImage img = sampleToImage(sample.get(), vfmt);
        if (img.isNull()) continue;
        lastImg = std::move(img);
        if (double(ts) / 1e7 + 0.02 >= target) break;
    }
    if (!lastImg.isNull()) {
        info.cover = std::move(lastImg);
        info.size = info.cover.size();
    }
    return info;
}

QStringList MediaView::videoTypes() {
    return {QStringLiteral("mp4"), QStringLiteral("m4v"), QStringLiteral("mov"), QStringLiteral("wmv"), QStringLiteral("avi")};
}

QStringList MediaView::audioTypes() {
    return {QStringLiteral("mp3"), QStringLiteral("m4a"), QStringLiteral("aac"), QStringLiteral("wav"), QStringLiteral("wma"), QStringLiteral("flac")};
}

void MediaView::resizeEvent(QResizeEvent *) {
    update();
}

void MediaView::paintEvent(QPaintEvent *) {
    QPainter p(this);
    p.fillRect(rect(), Qt::black);
    if (const auto problem = property("problem").toString(); !problem.isEmpty()) {
        p.setPen(QColor("#C8CCD4"));
        p.drawText(rect().adjusted(6, 4, -6, -4), Qt::AlignCenter | Qt::TextWordWrap, problem);
        return;
    }
    QImage frame;
    {
        std::lock_guard lk(native->frameMu);
        frame = native->uiFrame;
    }
    if (frame.isNull()) return;
    const QSize target = frame.size().scaled(size(), Qt::KeepAspectRatio);
    const QRect dest((width() - target.width()) / 2, (height() - target.height()) / 2, target.width(), target.height());
    p.setRenderHint(QPainter::SmoothPixmapTransform, true);
    p.drawImage(dest, frame);
}
