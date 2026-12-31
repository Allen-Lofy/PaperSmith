#include "Platform.h"
#ifdef Q_OS_WIN
#include <windows.h>
#else
#include <iconv.h>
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
