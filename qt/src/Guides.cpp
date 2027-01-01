#include "Guides.h"
#include "Platform.h"
#include "Theme.h"
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QRegularExpression>
#include <QTextBrowser>
#include <QVBoxLayout>

QString Guides::text(const QString &name) {
    QFile f(":/guides/" + name + ".md");
    if (!f.open(QFile::ReadOnly)) return {};
    auto out = QString::fromUtf8(f.readAll());
    // 换算的说明给看文件的人用，这里直接换好
    out.remove(QRegularExpression("^下面的 ⌘ 在 Windows[^\n]*\n\n?", QRegularExpression::MultilineOption));
    if (Platform::name == "mac") return out;
    // 后面还跟着别的键时写加号
    static const QList<std::pair<QString, QString>> keys{{"⌘", "Ctrl"}, {"⇧", "Shift"}, {"⌥", "Alt"}};
    for (const auto &[sign, word] : keys) out.replace(QRegularExpression(sign + "(?=[^\\s　。，、）])"), word + "+").replace(sign, word);
    return out;
}

QString Guides::html(const QString &markdown) {
    auto inner = [](QString t) {
        t = t.trimmed().toHtmlEscaped();
        t.replace(QRegularExpression("\\*\\*(.+?)\\*\\*"), "<b>\\1</b>").replace(QRegularExpression("`(.+?)`"), "<b>\\1</b>");
        return t;
    };
    QString out, open;
    auto turn = [&](const QString &tag) {
        if (open == tag) return;
        if (!open.isEmpty()) out += "</" + open + ">";
        open = tag;
        if (!tag.isEmpty()) out += tag == "table" ? QString("<table border=\"1\" cellspacing=\"0\" cellpadding=\"5\" style=\"border-collapse:collapse;border-color:%1\">").arg(Theme::color("line").name()) : "<" + tag + ">";
    };
    static const QRegularExpression number("^\\d+\\. "), rule("^\\|[\\s:|-]+\\|$");
    bool isHead = false;
    for (const auto &line : markdown.split('\n')) {
        if (line.startsWith('|')) {
            if (rule.match(line).hasMatch()) continue;
            isHead = open != "table";
            turn("table");
            out += "<tr>";
            for (const auto &cell : line.mid(1, line.size() - 2).split('|')) out += (isHead ? "<th align=\"left\">" : "<td>") + inner(cell) + (isHead ? "</th>" : "</td>");
            out += "</tr>";
        } else if (line.startsWith("- ")) { turn("ul"); out += "<li>" + inner(line.mid(2)) + "</li>"; }
        else if (const auto m = number.match(line); m.hasMatch()) { turn("ol"); out += "<li>" + inner(line.mid(m.capturedLength())) + "</li>"; }
        else if (line.startsWith('#')) { turn({}); const auto level = line.indexOf(' '); out += QString("<h%1>").arg(level) + inner(line.mid(level)) + QString("</h%1>").arg(level); }
        else if (line.trimmed().isEmpty()) turn({});
        else { turn({}); out += "<p>" + inner(line) + "</p>"; }
    }
    turn({});
    return out;
}

void Guides::show(QWidget *parent, const QString &name) {
    auto window = parent->findChild<QDialog *>("guides", Qt::FindDirectChildrenOnly);
    if (!window) {
        window = new QDialog(parent);
        window->setObjectName("guides");
        window->setAttribute(Qt::WA_DeleteOnClose);
        window->resize(560, 640);
        auto page = new QTextBrowser;
        page->setObjectName("guidePage");
        page->setOpenLinks(false);
        auto column = new QVBoxLayout(window);
        column->setContentsMargins(0, 0, 0, 0);
        column->addWidget(page);
    }
    auto page = window->findChild<QTextBrowser *>();
    window->setStyleSheet(QString("QDialog, QTextBrowser { background: %1; color: %2; border: none; font-size: 13px; } QTextBrowser { padding: 8px 18px; }").arg(Theme::color("surface").name(), Theme::color("ink").name()));
    page->document()->setDefaultStyleSheet("h1 { font-size: 18px; } h2 { font-size: 14px; margin-top: 16px; } li { line-height: 150%; margin-bottom: 3px; } p { line-height: 125%; margin-top: 4px; margin-bottom: 6px; }");
    const auto words = text(name);
    window->setWindowTitle(words.section('\n', 0, 0).remove(QRegularExpression("^#+ ")));
    page->setHtml(html(words));
    window->show();
    window->raise();
}

QJsonObject Samples::all() {
    QFile f(":/samples.json");
    return f.open(QFile::ReadOnly) ? QJsonDocument::fromJson(f.readAll()).object() : QJsonObject();
}
QJsonObject Samples::sheet() {
    const auto from = all();
    QJsonArray sections;
    int number = 0;
    for (const QJsonValue s : from["sections"].toArray()) {
        QJsonArray questions;
        for (const QJsonValue q : s["questions"].toArray()) questions << QJsonObject{{"body", q["body"]}, {"number", ++number}, {"score", s["points"]}};
        sections << QJsonObject{{"title", s["title"]}, {"questions", questions}};
    }
    return {{"title", from["title"]}, {"sections", sections}, {"answers", QJsonObject{{"place", "each"}, {"detail", "full"}}}};
}
QList<QJsonObject> Samples::questions(const QString &subject) {
    const auto from = all();
    QList<QJsonObject> out;
    for (const QJsonValue s : from["sections"].toArray())
        for (const QJsonValue q : s["questions"].toArray())
            out << QJsonObject{{"subject", subject}, {"grade", from["grade"]}, {"type_id", q["type"]}, {"difficulty", q["difficulty"]}, {"tags", QJsonArray{from["tag"]}}, {"body", q["body"]}};
    return out;
}
