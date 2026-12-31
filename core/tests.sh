#!/bin/bash
# tests.sh：几组测试同时跑，十秒左右跑完。先运行 swift build --build-tests
# 直接启动测试程序：几个 swift test 一起跑会互相等，还是一组接一组
# 一组超过 180 秒（EDU_LIMIT 可改）算卡住：打印它停在哪，结束它，不一直等下去
set -uo pipefail
cd "$(dirname "$0")"
O=$(mktemp -d); trap 'rm -rf "$O"' EXIT
swift test list --skip-build 2>/dev/null > "$O/list" || { echo "先运行 swift build --build-tests"; exit 1; }
bundle=$(ls -d "$(swift build --show-bin-path)"/*.xctest)
one() {
    local log="$O/$1.txt" end=$((SECONDS + ${EDU_LIMIT:-180})) pid code
    NSUnbufferedIO=YES xcrun xctest -XCTest "$(grep "^$1\." "$O/list" | paste -sd, -)" "$bundle" > "$log" 2>&1 &
    pid=$!
    while kill -0 $pid 2>/dev/null; do
        if [ $SECONDS -ge $end ]; then
            sample $pid 2 -file "$O/$1.sample" > /dev/null 2>&1
            kill -9 $pid; wait $pid 2>/dev/null
            echo "$1 卡住了，最后几行："; tail -3 "$log"; sed -n '/Call graph/,/Total number/p' "$O/$1.sample" | grep -vE 'XCTestCore|in xctest|in dyld' | sed 's/^[ +!:|]*//' | cut -c1-180 | head -45
            return 1
        fi
        sleep 0.5
    done
    wait $pid; code=$?
    grep -E 'error:|skipped - ' "$log"
    [ $code = 0 ] || tail -5 "$log"
    echo "$1：$(grep Executed "$log" | tail -1 | sed 's/^[[:space:]]*//')"
    return $code
}
bad=0; jobs=()
for m in $(cut -d. -f1 "$O/list" | sort -u); do one "$m" & jobs+=($!); done
for j in "${jobs[@]}"; do wait "$j" || bad=1; done
exit $bad
