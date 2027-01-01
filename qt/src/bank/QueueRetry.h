#pragma once
#include "Ai.h"
#include <QTimer>
#include <algorithm>
#include <array>
#include <limits>

namespace QueueRetry {
inline std::array<int, 3> delays{2000, 5000, 15000};

inline bool wait(QTimer &timer, int &attempts, bool canRetry, int seconds) {
    if (!canRetry || attempts >= int(delays.size())) return false;
    const auto fallback = delays[attempts++];
    const int ms = seconds > 0
        ? int(std::min(qint64(seconds) * 1000, qint64(std::numeric_limits<int>::max()))) : fallback;
    timer.start(std::max({1, ms, timer.remainingTime()}));
    return true;
}

inline QString settingsProblem(const Ai::Settings &settings, bool pictures) {
    if (settings.key.trimmed().isEmpty()) return "还没有设置 AI 服务的密钥";
    if (settings.url.trimmed().isEmpty()) return "还没有设置 AI 服务的地址";
    if (settings.model.trimmed().isEmpty()) return "还没有设置模型名称";
    if (pictures && !Ai::supportsImages(settings)) return "现在用的模型不能看图，请在“AI 服务”里换一个";
    return {};
}
}
