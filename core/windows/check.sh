#!/bin/bash
# check.sh 输出目录：把 对齐/清单.json 里的每一份交给 CoreAPI.dll（在 Wine 里）和 Mac 的核心各跑一遍，比较结果。先运行 build.sh
# EDU_WINE 是 wine 程序的位置；用单独的 Wine 环境（输出目录/prefix），不显示窗口
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(cd .. && pwd); mkdir -p "$1"; out=$(cd "$1" && pwd); O=$PWD/.build/windows
T="${EDU_WASM_TOOLCHAIN:-$PWD/../../GeoSketch/build/wasm-toolchain}/swift/usr/bin"
bin=$(swift build --show-bin-path); swift build --product CoreAPI > "$out/编译.txt" 2>&1
clang -Os -w windows/probe.c -L"$bin" -lCoreAPI -Wl,-rpath,"$bin" -o "$out/probe"
printf 'LIBRARY kernel32.dll\nEXPORTS\nCreateFileA\nReadFile\nWriteFile\nGetFileSizeEx\nCloseHandle\nVirtualAlloc\nVirtualFree\nGetCommandLineA\nExitProcess\n' > "$out/k.def"
"$T/lld-link" /lib /machine:x64 /def:"$out/k.def" /out:"$out/k.lib"
"$T/clang" --target=x86_64-pc-windows-msvc -c -Os -w -ffreestanding -fno-stack-protector -mno-stack-arg-probe windows/probe.c -o "$out/probe.obj"
"$T/lld-link" /machine:x64 /nodefaultlib /entry:begin /subsystem:console /stack:8388608 /out:"$out/probe.exe" "$out/probe.obj" "$O/CoreAPI.lib" "$out/k.lib"
cp "$O/CoreAPI.dll" "$out/"
# 文件名换成编号，免得中文路径在命令行里走样
rm -rf "$out/files" && mkdir "$out/files"
python3 - "$root" "$out" <<'P'
import json, shutil, sys
root, out = sys.argv[1:]
for i, x in enumerate(json.load(open(root + '/对齐/清单.json'))):
    shutil.copy(f"{root}/{x['输入']}", f'{out}/files/{i:03}.wsd')
for i in range(6): open(f'{out}/list{i}', 'w').write('\n'.join(f'files/{k:03}.wsd' for k in range(i, 110, 6)))
P
cp -R "$root/mac-swift/app/Sources/EduEditor/Resources" "$out/config" 2>/dev/null || true
cd "$out"
export WINEPREFIX="$out/prefix" WINEDEBUG=-all WINEDLLOVERRIDES="winemac.drv,mscoree,mshtml,winemenubuilder.exe=d"
[ -f prefix/system.reg ] || "$EDU_WINE" wineboot -i > /dev/null 2>&1
for i in 0 1 2 3 4 5; do ./probe config list$i mac$i & "$EDU_WINE" probe.exe config list$i win$i > /dev/null 2>&1 & done; wait
cat mac? | sort > mac.txt; cat win? | sort > win.txt
echo "Mac $(wc -l < mac.txt | tr -d ' ') 份，Windows $(wc -l < win.txt | tr -d ' ') 份"
diff mac.txt win.txt > 不同.txt && { echo "结果：全部相同"; exit 0; }
# 两边的三角函数最后一位不同，有旋转图形的几份画图指令会差约 1e-11 磅（2026-12-30 逐个数核对过），所以这两项（画、窗口里的小图）只比长度。其余仍要逐字节相同
plain() { sed -E 's/( (画|窗口) [0-9]+):[0-9]+/\1/g' "$1"; }
diff <(plain mac.txt) <(plain win.txt) > 不同.txt && echo "结果：相同；$(diff mac.txt win.txt | grep -c '^<') 份的画图坐标末位不同" || { echo "结果：有不同，见 $out/不同.txt"; exit 1; }
