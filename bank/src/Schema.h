#pragma once
#include <vector>

/// 各版的建表语句，见 Schema.cpp
const std::vector<const char *> &migrations();
