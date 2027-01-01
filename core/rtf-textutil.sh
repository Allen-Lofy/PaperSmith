#!/bin/bash
# 只用系统的文本转换器检查生成文件里的文字。
set -euo pipefail
folder=${1:-"$(dirname "$0")/../核对"}
check() {
    local file=$1 plain expected
    shift
    plain=$(textutil -convert txt -stdout "$folder/$file.rtf")
    for expected in "$@"; do
        if [[ $plain != *"$expected"* ]]; then
            echo "${file}：缺少“$expected”"
            exit 1
        fi
    done
    echo "${file}：核对 $# 处文字通过"
}
check "公式与中英文" "中文 English 𠮷 🙂" "分数" "根式" "上下标" "求和" "矩阵" "分段" "向量" "区间" "函数" "化学式"
check "合并表格与配图" "合并表格与配图" "纵向合并" "横向合并" "左" "右" "图后文字"
check "三类题目与答案" "请选择" "填写" "选择题解析" "填空题解析" "解答题解析"
