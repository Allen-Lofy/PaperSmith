#!/bin/bash
# 打包.sh [mac|win]：编优化版并打包，默认 mac。用精简过的 Qt，没有就先运行 精简Qt.sh
# 两种都另外压成 dist/试用/EduPaper-版本-*.zip，带说明和组卷教程，直接发给别人
# mac：dist/EduPaper.app，签上本机临时签名。win：dist/win/，整个文件夹拷到 Windows 就能用，先要运行 core/windows/build.sh
set -euo pipefail
cd "$(dirname "$0")"
to="${1:-mac}"
Q="${EDU_QT:-$HOME/.papersmith-qt}/$to"
[ -d "$Q/lib/cmake/Qt6Svg" ] || { echo "还没有精简版 Qt，先运行：bash qt/精简Qt.sh $to"; exit 1; }
mkdir -p dist
version=$(sed -n 's/^project(EduPaper VERSION \([0-9.]*\).*/\1/p' CMakeLists.txt)
# 压缩包：$1 是 Mac 还是 Windows，$2 是要放进去的程序
pack() {
    local work out="$PWD/dist/试用/EduPaper-$version-$1.zip"
    work=$(mktemp -d)
    mkdir -p "$work/EduPaper" "$(dirname "$out")"
    if [ "$1" = Mac ]; then cp -R "$2" "$work/EduPaper/"; else cp -R "$2"/. "$work/EduPaper/"; fi
    sed "s/{版本}/$version/" platform/先看这里.txt > "$work/EduPaper/先看这里.txt"
    sed 's/^#* *//' ../docs/组卷教程.md > "$work/EduPaper/组卷教程.txt"
    mkdir "$work/EduPaper/许可证" && cp ../LICENSE ../LICENSE-ADDITIONAL.md ../THIRD-PARTY-NOTICES.md "$work/EduPaper/许可证/"
    # Windows 的记事本靠开头的标记认 UTF-8
    [ "$1" = Mac ] || for f in "$work"/EduPaper/*.txt; do { printf '\xef\xbb\xbf'; sed 's/$/\r/' "$f"; } > "$f.new" && mv "$f.new" "$f"; done
    rm -f "$out"
    (cd "$work" && if [ "$1" = Mac ]; then ditto -c -k --keepParent EduPaper "$out"; else python3 -c "import shutil,sys; shutil.make_archive(sys.argv[1][:-4],'zip','.','EduPaper')" "$out"; fi)
    rm -rf "$work"
    echo "$(du -k "$out" | cut -f1) KB　$(basename "$out")"
}

if [ "$to" = win ]; then
    sqlite=$(ls -d "${Q%/win}"/src/qtbase-*/src/3rdparty/sqlite 2>/dev/null | tail -1)
    [ -n "$sqlite" ] || { echo "找不到 SQLite 的源码，它在 Qt 源码里，重新运行：bash qt/精简Qt.sh win"; exit 1; }
    cmake -S . -B build-win -G Ninja -DBANK_SQLITE="$sqlite" -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_TOOLCHAIN_FILE="$PWD/platform/windows.cmake" -DCMAKE_FIND_ROOT_PATH="$Q" -DCMAKE_PREFIX_PATH="$Q" -DQT_HOST_PATH="${Q%/win}/mac" > /dev/null
    cmake --build build-win
    # 编译器把“不可能发生”的调用删掉时会留下一个指向空处的 call，一走到就崩（读 PDF 那里出过）
    if x86_64-w64-mingw32-objdump -d build-win/EduPaper.exe | grep -qE 'call +100000000 '; then echo "程序里有指向空处的调用，先查清楚再打包"; exit 1; fi
    app=dist/win
    rm -rf "$app" && mkdir -p $app/platforms $app/fonts
    cp build-win/EduPaper.exe ../core/.build/windows/CoreAPI.dll "$Q"/bin/Qt6{Core,Gui,Widgets,Svg,PrintSupport}.dll $app/
    cp "$Q/plugins/platforms/qwindows.dll" $app/platforms/
    for p in styles imageformats iconengines; do [ -d "$Q/plugins/$p" ] && mkdir -p $app/$p && cp "$Q/plugins/$p"/*.dll $app/$p/; done
    # 公式字体 STIX Two，开源许可（SIL OFL），Windows 没有自带
    cp resources/fonts/*.* $app/fonts/
    # LaTeX 公式字体编在程序里，只附许可
    cp resources/fonts/math/GUST-FONT-LICENSE.txt $app/fonts/
    # 编译器的运行库，编的时候没能并进去的才要带
    gcc=$(dirname "$(x86_64-w64-mingw32-gcc -print-file-name=libstdc++-6.dll)")
    find $app -name '*.dll' -o -name '*.exe' | while read -r f; do x86_64-w64-mingw32-objdump -p "$f" | sed -n 's/.*DLL Name: //p'; done | sort -u > dist/用到的库.txt
    for d in libstdc++-6.dll libgcc_s_seh-1.dll libwinpthread-1.dll; do
        grep -qi "^$d" dist/用到的库.txt || continue
        found=$(find "$gcc" "$(brew --prefix mingw-w64)/toolchain-x86_64/" -name "$d" 2>/dev/null | head -1); cp "$found" $app/
    done
    find $app -name '*.dll' ! -name CoreAPI.dll -o -name '*.exe' | while read -r f; do x86_64-w64-mingw32-strip "$f"; done
    # 检查用的另放一份，不混进要给人的文件夹
    rm -rf dist/win-check && cp -R $app dist/win-check && cp build-win/{edu-check,input-tests,window-tests,play-tests,media-tests,library-tests,bank-tests,files-tests,imports-tests,share-tests,systemfile-tests,layout-tests,web-tests,ai-tests,reader-tests,queue-tests,helper-tests,sorter-tests,update-tests}.exe "$Q/bin/Qt6Test.dll" dist/win-check/
    echo "$(du -sk $app | cut -f1) KB"
    pack Windows $app
    exit 0
fi

cmake -S . -B build-release -DCMAKE_BUILD_TYPE=MinSizeRel -DCORE_DEBUG=OFF -DCMAKE_PREFIX_PATH="$Q" -DQt6_DIR="$Q/lib/cmake/Qt6" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 > /dev/null
cmake --build build-release -j8
app=dist/EduPaper.app
rm -rf "$app" && cp -R build-release/EduPaper.app dist/
main=$app/Contents/MacOS/EduPaper
mkdir -p $app/Contents/Frameworks $app/Contents/Resources
cp build-release/core/release/libCoreAPI.dylib $app/Contents/Frameworks/
cp platform/AppIcon.icns resources/fonts/math/GUST-FONT-LICENSE.txt $app/Contents/Resources/
chmod u+w $app/Contents/Info.plist
plutil -replace CFBundleIconFile -string AppIcon $app/Contents/Info.plist
# 双击打开：.edudoc 归本软件，.wsd 只列为可以打开
plutil -replace UTExportedTypeDeclarations -json '[{"UTTypeIdentifier":"app.edupaper.document","UTTypeDescription":"EduPaper 文档","UTTypeConformsTo":["public.plain-text"],"UTTypeTagSpecification":{"public.filename-extension":["edudoc"]}}]' $app/Contents/Info.plist
plutil -replace CFBundleDocumentTypes -json '[{"CFBundleTypeName":"EduPaper 文档","CFBundleTypeRole":"Editor","LSHandlerRank":"Owner","LSItemContentTypes":["app.edupaper.document"]},{"CFBundleTypeName":"EE 文档","CFBundleTypeRole":"Editor","LSHandlerRank":"Alternate","CFBundleTypeExtensions":["wsd"]}]' $app/Contents/Info.plist
# 只带用得上的插件：窗口系统、图片格式
"$Q/bin/macdeployqt" $app -no-strip > dist/打包日志.txt 2>&1 || { cat dist/打包日志.txt; exit 1; }
# 不留开发机上的库路径，免得换台机器才发现缺东西
otool -l $main | sed -n 's/^ *path \(.*\) (offset.*/\1/p' | { grep '^/' || true; } | while read -r r; do install_name_tool -delete_rpath "$r" $main 2>/dev/null || true; done
find $app/Contents -name '*.dylib' -o -path '*Versions/A/Qt*' -type f ! -path '*Resources*' | while read -r f; do strip -x "$f" 2>/dev/null || true; done
strip -x $main 2>/dev/null || true
codesign --force --deep --sign - $app 2>/dev/null
codesign --verify --deep $app
echo "$(du -sk $app | cut -f1) KB"
pack Mac $app
