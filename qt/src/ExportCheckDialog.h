#pragma once
#include <QDialog>
#include <QJsonArray>
#include <functional>

/// 导出、打印前查出的问题。有严重的先问一声，只有提醒的从状态栏点开看。查什么见 core/Sources/EduLayout/ExportCheck.swift
class ExportCheckDialog : public QDialog {
public:
    /// go 跳到第几段，proceed 照样导出（没有就只有“关闭”），dismiss 是没选就关了
    ExportCheckDialog(QWidget *parent, const QString &titleText, const QString &noteText, const QJsonArray &issues,
                      const QString &proceedText, std::function<void(int)> go, std::function<void()> proceed, std::function<void()> dismiss);
protected:
    void reject() override;
private:
    std::function<void()> onDismiss;
    bool settled = false;
};
