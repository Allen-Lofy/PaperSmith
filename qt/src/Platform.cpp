#include "Platform.h"
#include <QDir>
#include <QGuiApplication>
#include <QMimeData>
#include <QFileInfo>
#include <QProcess>
#include <QSettings>
#include <QWidget>
#ifdef Q_OS_WIN
#include <windows.h>
#include <shellapi.h>
#include <QWindowsMimeConverter>
#else
#include <QUtiMimeConverter>
#include <iconv.h>
#include <objc/message.h>
#endif

std::optional<QString> Platform::decode(const QByteArray &bytes, int codepage) {
#ifdef Q_OS_WIN
    const int n = MultiByteToWideChar(codepage, 0, bytes.constData(), int(bytes.size()), nullptr, 0);
    if (n <= 0 && !bytes.isEmpty()) return {};
    QString out(n, Qt::Uninitialized);
    MultiByteToWideChar(codepage, 0, bytes.constData(), int(bytes.size()), reinterpret_cast<wchar_t *>(out.data()), n);
    return out;
#else
    auto converter = iconv_open("UTF-16LE", ("CP" + QByteArray::number(codepage)).constData());
    if (converter == iconv_t(-1)) return {};
    QByteArray out(bytes.size() * 4 + 4, Qt::Uninitialized);
    auto from = const_cast<char *>(bytes.constData());
    auto to = out.data();
    size_t left = bytes.size(), room = out.size();
    const bool isDone = iconv(converter, &from, &left, &to, &room) != size_t(-1);
    iconv_close(converter);
    if (!isDone) return {};
    return QString(reinterpret_cast<const QChar *>(out.constData()), (out.size() - qsizetype(room)) / 2);
#endif
}

// ---- GeoSketch ----

#ifdef Q_OS_WIN
/// 登记过的剪贴板格式“GeoSketch Objects”，UTF-8，末尾一个 0
class SketchClipboard : public QWindowsMimeConverter {
    const UINT format = RegisterClipboardFormatW(L"GeoSketch Objects");
    bool canConvertFromMime(const FORMATETC &f, const QMimeData *data) const override { return f.cfFormat == format && data->hasFormat(Platform::sketchType); }
    bool convertFromMime(const FORMATETC &f, const QMimeData *data, STGMEDIUM *medium) const override {
        if (!canConvertFromMime(f, data)) return false;
        const auto bytes = data->data(Platform::sketchType);
        const auto room = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes.size() + 1);
        if (!room) return false;
        memcpy(GlobalLock(room), bytes.constData(), bytes.size());
        GlobalUnlock(room);
        medium->tymed = TYMED_HGLOBAL;
        medium->hGlobal = room;
        medium->pUnkForRelease = nullptr;
        return true;
    }
    QList<FORMATETC> formatsForMime(const QString &type, const QMimeData *data) const override {
        if (type != Platform::sketchType || !data->hasFormat(type)) return {};
        return {FORMATETC{CLIPFORMAT(format), nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL}};
    }
    bool canConvertToMime(const QString &type, IDataObject *data) const override { auto f = wanted(); return type == Platform::sketchType && data->QueryGetData(&f) == S_OK; }
    QVariant convertToMime(const QString &type, IDataObject *data, QMetaType) const override {
        auto f = wanted();
        STGMEDIUM medium;
        if (type != Platform::sketchType || data->GetData(&f, &medium) != S_OK) return {};
        QByteArray bytes(static_cast<const char *>(GlobalLock(medium.hGlobal)), qsizetype(GlobalSize(medium.hGlobal)));
        GlobalUnlock(medium.hGlobal);
        ReleaseStgMedium(&medium);
        if (const auto end = bytes.indexOf('\0'); end >= 0) bytes.truncate(end);
        return bytes;
    }
    QString mimeForFormat(const FORMATETC &f) const override { return f.cfFormat == format ? Platform::sketchType : QString(); }
    FORMATETC wanted() const { return {CLIPFORMAT(format), nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL}; }
};
#else
class SketchClipboard : public QUtiMimeConverter {
    const QString uti = "local.geosketch.objects";
    QString mimeForUti(const QString &type) const override { return type == uti ? Platform::sketchType : QString(); }
    QString utiForMime(const QString &type) const override { return type == Platform::sketchType ? uti : QString(); }
    QVariant convertToMime(const QString &, const QList<QByteArray> &data, const QString &) const override { return data.value(0); }
    QList<QByteArray> convertFromMime(const QString &, const QVariant &data, const QString &) const override { return {data.toByteArray()}; }
};
#endif
/// 一直留到程序结束，不销毁：它销毁时要找 Qt 的窗口系统，静态变量那时窗口系统已经没了，退出会崩
void Platform::shareSketches() {
    static const auto converter = new SketchClipboard;
    Q_UNUSED(converter)
}

bool Platform::openSketch(const QString &file) {
#ifdef Q_OS_WIN
    const auto path = QDir::toNativeSeparators(file);
    // 装的时候可以不勾文件关联，所以先从安装记录里找程序；解压直接用的，看关联指着哪个程序
    auto installed = QSettings("HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\GeoSketch", QSettings::NativeFormat).value("DisplayIcon").toString();
    if (!QFileInfo(installed).isFile()) {
        const auto command = QSettings("HKEY_CURRENT_USER\\Software\\Classes\\GeoSketch.Sketch\\shell\\open\\command", QSettings::NativeFormat).value(".").toString();
        installed = command.section('"', 1, 1);
    }
    if (QFileInfo(installed).isFile()) return QProcess::startDetached(installed, {path});
    return reinterpret_cast<INT_PTR>(ShellExecuteW(nullptr, L"open", path.toStdWString().c_str(), nullptr, nullptr, SW_SHOWNORMAL)) > 32;
#else
    return QProcess::execute("/usr/bin/open", {"-b", "local.geosketch", file}) == 0;
#endif
}

int Platform::joinTitleBar(QWidget *window) {
#ifdef Q_OS_MACOS
    window->setWindowFlags(window->windowFlags() | Qt::ExpandedClientAreaHint | Qt::NoTitleBarBackgroundHint);
    // 工具栏自己让开窗口按钮，不要整块往下挪
    window->setAttribute(Qt::WA_ContentsMarginsRespectsSafeArea, false);
    if (QGuiApplication::platformName() == "cocoa") {
        // 文档名在标签上，不再画一遍。Qt 没有这个开关，直接告诉系统
        const auto view = reinterpret_cast<id>(window->winId());
        const auto native = reinterpret_cast<id (*)(id, SEL)>(objc_msgSend)(view, sel_registerName("window"));
        reinterpret_cast<void (*)(id, SEL, long)>(objc_msgSend)(native, sel_registerName("setTitleVisibility:"), 1);
    }
    return 72;
#else
    Q_UNUSED(window)
    return 0;
#endif
}
