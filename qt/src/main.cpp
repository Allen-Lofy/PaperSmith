#include "MainWindow.h"
#include <QApplication>
#include <QFileOpenEvent>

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
    App app(argc, argv);
    app.setApplicationName("PaperSmithQt");
    app.setApplicationDisplayName("PaperSmith");
    app.setStyle("Fusion");
    Core::start();
    MainWindow window;
    app.window = &window;
    const auto args = app.arguments();
    if (args.size() > 1) window.open(args[1]); else if (!app.waiting.isEmpty()) window.open(app.waiting);
    window.show();
    return app.exec();
}
