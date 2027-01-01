#pragma once
#include "Ai.h"
#include <QDialog>
#include <QHash>
class QCheckBox;
class QComboBox;
class QFormLayout;
class QLabel;
class QLineEdit;
class QToolButton;

/// 识别用的 AI 服务：选哪家、填密钥、选模型、试一下通不通。密钥只存在本机，界面上只露末四位
class AiSheet : public QDialog {
    Q_OBJECT
public:
    /// file 是设置存哪儿，测试时给临时文件；为空是默认位置
    explicit AiSheet(QWidget *parent = nullptr, const QString &file = {});
    Ai::Settings chosen() const { return settings; }
private:
    Ai::Settings fields() const;
    void showService(const Ai::Settings &value);
    void updateFields();
    void tryService();
    void save();
    Ai::Settings settings;
    QString file;
    Ai::Settings editing, geoSketch;
    QHash<QString, Ai::Settings> drafts;
    QComboBox *service, *model, *effort, *sorts;
    QLineEdit *address, *key;
    QFormLayout *form;
    QLabel *message;
    QCheckBox *solves, *redraws;
    QToolButton *help, *fromGeoSketch, *tester, *saver;
    std::unique_ptr<Web::Request> request;
};
