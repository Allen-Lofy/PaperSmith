#pragma once
#include "Core.h"
#include "Stage.h"

/// 把打开着的文档交给播放窗口。放的时候文档不会改
class DocumentSource : public PlaySource {
public:
    /// folder 是文档所在的文件夹，记下的位置找不到影音文件时到这里找同名的
    DocumentSource(std::shared_ptr<Core> core, const QString &folder) : core(std::move(core)), folder(folder) {}
    int pages() const override { return core->outputPages(); }
    PlayPage page(int index) const override;
    QImage render(int page, int cue, double scale) const override;
private:
    std::shared_ptr<Core> core;
    QString folder;
};

/// 一段影音的控件：画面和叠在下面的控制条
QWidget *mediaWidget(const PlayMedia &media, QWidget *parent);
/// 选好的影音文件，写成核心 "insert.media" 要的样子。读不了时返回空，error 是原因
QString mediaValue(const QString &file, bool isVideo, QString *error);
