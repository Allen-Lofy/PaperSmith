#pragma once
#include "Bank.h"
#include <QMap>

class Share {
public:
    struct ExportOptions { bool answers = true, sources = true; };
    struct ImportOptions { bool chapters = true, skipSame = true; QString tag; };
    struct Preview {
        qsizetype count = 0, same = 0;
        qint64 bytes = 0;
        QMap<QString, qsizetype> chapters, types;
        QStringList newChapters;
    };
    struct Result { Bank::Ids added; qsizetype skipped = 0; };
    using Progress = std::function<void(qsizetype done, qsizetype total)>;

    static qint64 estimate(const Bank &bank, const Bank::Ids &ids, ExportOptions options);
    static void write(const Bank &bank, const Bank::Ids &ids, const QString &path, ExportOptions options);
    static Preview look(const QString &path, const Bank *bank = nullptr);
    static Result read(Bank &bank, const QString &path, const ImportOptions &options, const Progress &progress = {});

private:
    friend class Bank;
    static void recoverFiles(Bank &bank);
    static qint64 output(const Bank &, const Bank::Ids &, const QString &, ExportOptions);
    static QJsonObject packageType(QJsonObject type);
    static QByteArray checkedPicture(const QString &key, QByteArray bytes);
};
