#!/bin/bash
# build.sh [输出目录]：核心 → wasm → C → CoreAPI.dll（Windows 64 位），在 Mac、Linux 上编。默认放 core/.build/windows
# 借用 GeoSketch 的 wasm 工具链（只读），别处用 EDU_WASM_TOOLCHAIN 指定
set -euo pipefail
cd "$(dirname "$0")/.."
# 接口有三处要一致：edu.h、CWasm/shim.c、windows/bridge.c。漏了的先报出来，免得编到最后才发现
for f in $(grep -oE '\bedu_[a-z_]+\(' Sources/CEdu/include/edu.h | tr -d '(' | sort -u); do
    for to in Sources/CWasm/shim.c windows/bridge.c; do grep -q "$f(" $to || { echo "$to 里没有 $f"; exit 1; }; done
done
T="${EDU_WASM_TOOLCHAIN:-$PWD/../../GeoSketch/build/wasm-toolchain}"; BIN="$T/swift/usr/bin"
O="${1:-$PWD/.build/windows}"; mkdir -p "$O/c"; O=$(cd "$O" && pwd)
EDU_WASM=1 PATH="$BIN:$PATH" swift build -c release --product CoreWasm --swift-sdk swift-6.4.3-RELEASE_wasm --swift-sdks-path "$T" --scratch-path .build/wasm -Xswiftc -Osize -Xswiftc -enforce-exclusivity=unchecked
"$BIN/llvm-objcopy" --strip-all "$(find .build/wasm/out .build/wasm/wasm32* -name CoreWasm.wasm 2>/dev/null | head -1)" "$O/core.wasm"
if [[ "$(cat "$O/core.wasm" windows/*.* | shasum)" == "$(cat "$O/stamp" 2>/dev/null)" && -f "$O/CoreAPI.dll" ]]; then echo "没有变，不用重编"; exit 0; fi
find "$O/c" -type f -delete
python3 windows/wasm2c.py "$O/core.wasm" core "$O/c" 48
cp windows/rt.h windows/rt.c windows/env.h "$O/c/"
INC=("$BIN/clang" --target=x86_64-pc-windows-msvc -c -Oz -msse4.2 -mpopcnt -ffreestanding -fwrapv -fno-strict-aliasing -fno-math-errno -ffp-contract=off -fno-stack-protector -w)
"${INC[@]}" -I"$O/c" windows/bridge.c -o "$O/c/bridge.obj"
cd "$O/c"
printf '%s\n' *.c | xargs -P "$(getconf _NPROCESSORS_ONLN)" -I{} "${INC[@]}" {} -o {}.obj
printf 'LIBRARY kernel32.dll\nEXPORTS\nVirtualAlloc\nVirtualFree\nAddVectoredExceptionHandler\nGetProcessHeap\nHeapAlloc\nHeapReAlloc\nHeapFree\nGetSystemTimeAsFileTime\nQueryPerformanceCounter\nQueryPerformanceFrequency\nFatalAppExitW\nOutputDebugStringA\n' > kernel32.def
printf 'LIBRARY advapi32.dll\nEXPORTS\nSystemFunction036\n' > advapi32.def
for l in kernel32 advapi32; do "$BIN/lld-link" /lib /machine:x64 /def:$l.def /out:$l.lib; done
"$BIN/lld-link" /dll /noentry /machine:x64 /nodefaultlib /opt:ref,icf /dynamicbase /highentropyva /nxcompat /out:"$O/CoreAPI.dll" /implib:"$O/CoreAPI.lib" *.obj kernel32.lib advapi32.lib
cd - >/dev/null
cat "$O/core.wasm" windows/*.* | shasum > "$O/stamp"
ls -l "$O/CoreAPI.dll" | awk '{print $5}'
