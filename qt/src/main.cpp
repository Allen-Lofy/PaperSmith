#include "MainWindow.h"
#include "Platform.h"
#include "Storage.h"
#include "Updater.h"
#include <QApplication>
#include <QCoreApplication>
#include <QFileInfo>
#include <QFileOpenEvent>
#include <QStandardPaths>
#include <cstring>

/// 在访达里双击文件时，系统发来的是事件而不是参数
class App : public QApplication {
public:
    using QApplication::QApplication;
    MainWindow *window = nullptr;
    QString waiting;
protected:
    bool event(QEvent *e) override {
        if (e->type() == QEvent::FileOpen) {
            const auto file = static_cast<QFileOpenEvent *>(e)->file();
            window ? void(window->open(file)) : void(waiting = file);
            return true;
        }
        return QApplication::event(e);
    }
};

int main(int argc, char **argv) {
    // 解压出的新程序收尾替换旧版，不开主窗口
    if (argc >= 2 && std::strcmp(argv[1], "--finish-update") == 0) {
        QCoreApplication app(argc, argv);
        app.setApplicationName("EduPaper");
        const auto support = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        Storage::use(Platform::keepOld(support, QFileInfo(support).path() + "/PaperSmithQt"));
        return Updater::runFinishUpdate(app.arguments());
    }
    App app(argc, argv);
    app.setApplicationName("EduPaper");
    app.setApplicationDisplayName("EduPaper");
    app.setStyle("Fusion");
    Core::start();
    Platform::shareClipboardFormats();
    const auto support = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    Storage::use(Platform::keepOld(support, QFileInfo(support).path() + "/PaperSmithQt"));
    Storage::load();
    MainWindow window;
    app.window = &window;
    window.recover();
    const auto args = app.arguments();
    if (args.size() > 1) window.open(args[1]); else if (!app.waiting.isEmpty()) window.open(app.waiting);
    window.show();
    window.startUpdateCheck();
    return app.exec();
}
