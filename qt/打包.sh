#!/bin/bash
# 打包.sh [mac|win]：编优化版并打包，默认 mac。用精简过的 Qt，没有就先运行 精简Qt.sh
# mac：dist/PaperSmith.app，签上本机临时签名。win：dist/win/，整个文件夹拷到 Windows 就能用，先要运行 core/windows/build.sh
set -euo pipefail
cd "$(dirname "$0")"
to="${1:-mac}"
Q="${EDU_QT:-$HOME/Library/Caches/papersmith-qt}/$to"
[ -d "$Q/lib/cmake/Qt6Svg" ] || { echo "还没有精简版 Qt，先运行：bash qt/精简Qt.sh $to"; exit 1; }
mkdir -p dist

if [ "$to" = win ]; then
    cmake -S . -B build-win -G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_TOOLCHAIN_FILE="$PWD/platform/windows.cmake" -DCMAKE_FIND_ROOT_PATH="$Q" -DCMAKE_PREFIX_PATH="$Q" -DQT_HOST_PATH="${Q%/win}/mac" > /dev/null
    cmake --build build-win
    app=dist/win
    rm -rf "$app" && mkdir -p $app/platforms $app/fonts
    cp build-win/PaperSmith.exe ../core/.build/windows/CoreAPI.dll "$Q"/bin/Qt6{Core,Gui,Widgets,Svg}.dll $app/
    cp "$Q/plugins/platforms/qwindows.dll" $app/platforms/
    for p in styles imageformats iconengines; do [ -d "$Q/plugins/$p" ] && mkdir -p $app/$p && cp "$Q/plugins/$p"/*.dll $app/$p/; done
    # 公式字体 STIX Two，开源许可（SIL OFL），Windows 没有自带
    cp resources/fonts/* $app/fonts/
    # 编译器的运行库，编的时候没能并进去的才要带
    gcc=$(dirname "$(x86_64-w64-mingw32-gcc -print-file-name=libstdc++-6.dll)")
    find $app -name '*.dll' -o -name '*.exe' | while read -r f; do x86_64-w64-mingw32-objdump -p "$f" | sed -n 's/.*DLL Name: //p'; done | sort -u > dist/用到的库.txt
    for d in libstdc++-6.dll libgcc_s_seh-1.dll libwinpthread-1.dll; do
        grep -qi "^$d" dist/用到的库.txt || continue
        found=$(find "$gcc" "$(brew --prefix mingw-w64)/toolchain-x86_64/" -name "$d" 2>/dev/null | head -1); cp "$found" $app/
    done
    find $app -name '*.dll' ! -name CoreAPI.dll -o -name '*.exe' | while read -r f; do x86_64-w64-mingw32-strip "$f"; done
    # 检查用的另放一份，不混进要给人的文件夹
    rm -rf dist/win-check && cp -R $app dist/win-check && cp build-win/{edu-check,input-tests}.exe "$Q/bin/Qt6Test.dll" dist/win-check/
    echo "$(du -sk $app | cut -f1) KB"
    exit 0
fi

cmake -S . -B build-release -DCMAKE_BUILD_TYPE=MinSizeRel -DCORE_DEBUG=OFF -DCMAKE_PREFIX_PATH="$Q" -DQt6_DIR="$Q/lib/cmake/Qt6" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 > /dev/null
cmake --build build-release -j8
app=dist/PaperSmith.app
rm -rf "$app" && cp -R build-release/PaperSmith.app dist/
main=$app/Contents/MacOS/PaperSmith
mkdir -p $app/Contents/Frameworks $app/Contents/Resources
cp build-release/core/release/libCoreAPI.dylib $app/Contents/Frameworks/
cp platform/AppIcon.icns $app/Contents/Resources/
chmod u+w $app/Contents/Info.plist
plutil -replace CFBundleIconFile -string AppIcon $app/Contents/Info.plist
# 只带用得上的插件：窗口系统、图片格式
"$Q/bin/macdeployqt" $app -no-strip > dist/打包日志.txt 2>&1 || { cat dist/打包日志.txt; exit 1; }
# 不留开发机上的库路径，免得换台机器才发现缺东西
otool -l $main | sed -n 's/^ *path \(.*\) (offset.*/\1/p' | { grep '^/' || true; } | while read -r r; do install_name_tool -delete_rpath "$r" $main 2>/dev/null || true; done
find $app/Contents -name '*.dylib' -o -path '*Versions/A/Qt*' -type f ! -path '*Resources*' | while read -r f; do strip -x "$f" 2>/dev/null || true; done
strip -x $main 2>/dev/null || true
codesign --force --deep --sign - $app 2>/dev/null
codesign --verify --deep $app
echo "$(du -sk $app | cut -f1) KB"
