#!/bin/bash
# 精简Qt.sh mac|win：编一份只有我们用得上的 Qt，装到 ~/.papersmith-qt/{mac,win}（可用 EDU_QT 改位置）。不放在系统的缓存文件夹，那里会被清理软件清空
# 源码是 Qt 官网的 qtbase、qtsvg，没有就下载并核对校验值。需要 cmake、ninja；编 win 之前要先编好 mac（用它的工具），还需要 mingw-w64
# EDU_JOBS 是同时编几个文件，默认 10
# 编成动态库：LGPL 允许随程序分发，用户可以自己替换
set -euo pipefail
V=6.12.1; B="${EDU_QT:-$HOME/.papersmith-qt}"; to="$1"; here=$(cd "$(dirname "$0")" && pwd); mkdir -p "$B/src"; cd "$B"
fetch() {
    local f=$1-everywhere-src-$V.tar.xz
    [ -f "$f" ] || curl -fL -o "$f" "https://download.qt.io/archive/qt/${V%.*}/$V/submodules/$f"
    echo "$2  $f" | shasum -a 256 -c - > /dev/null
    [ -d "src/$1-everywhere-src-$V" ] || tar -xJf "$f" -C src
}
fetch qtbase cd837bb9fd631e20439a04eaa0c2f252f19ad92fdf5adf10229d0fbc2fab2d53
fetch qtsvg 6a7157a9a0556a129ae6582c7fbe57a0d6c0b83083cfcbd38d5d4a93b30c46e1
# 改动说明见补丁开头；打过的不再打
(cd "src/qtbase-everywhere-src-$V" && if ! patch -p1 -R -s -f --dry-run < "$here/platform/qt.patch" > /dev/null 2>&1; then patch -p1 -N < "$here/platform/qt.patch"; fi)

# 不要的：数据库、并发、XML、OpenGL、D-Bus、ICU、OpenSSL、glib、压缩库，和用不上的控件、文档格式、系统样式（界面用 Fusion；style-windows 是样式表要用的，不能关；calendarwidget、tableview 是系统打印对话框要用的，也不能关；treewidget 题库的目录在用）
off=(sql concurrent xml androiddeployqt zstd brotli system-proxies cups gssapi ssl topleveldomain
     textmarkdownreader textmarkdownwriter textodfwriter
     wizard mdiarea dial lcdnumber fontcombobox splashscreen undoview keysequenceedit errormessage tablewidget columnview
     style-mac style-windowsvista style-windows11
     sessionmanager vulkan freetype)
flags=(-release -shared -optimize-size -nomake tests -nomake examples -no-icu -no-glib -no-openssl -no-dbus -no-opengl -no-freetype -no-fontconfig
       -qt-pcre -qt-harfbuzz -qt-libpng -qt-libjpeg -qt-zlib -qt-doubleconversion -no-libmd4c)
# 程序里不留本机的路径
export CXXFLAGS="-ffile-prefix-map=$B=qt" CFLAGS="-ffile-prefix-map=$B=qt"
for x in "${off[@]}"; do flags+=(-no-feature-$x); done
# 只编译，不去机器上装的 Homebrew、conda 里找库，免得又带上一堆依赖
export PATH="$(dirname "$(command -v cmake)"):/usr/bin:/bin:/usr/sbin:/sbin"
cmake=(-G Ninja -Wno-dev "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local")
if [ "$to" = win ]; then
    cmake+=(-DCMAKE_TOOLCHAIN_FILE="$here/platform/windows.cmake" -DQT_HOST_PATH="$B/mac" -DQT_QMAKE_TARGET_MKSPEC=win32-g++ -DCMAKE_SHARED_LINKER_FLAGS="-static-libgcc -static-libstdc++ -Wl,--gc-sections" )
else
    cmake+=(-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0)
fi
mkdir -p "build-$to/qtbase" "build-$to/qtsvg"
(cd "build-$to/qtbase" && "$B/src/qtbase-everywhere-src-$V/configure" -prefix "$B/$to" "${flags[@]}" -- "${cmake[@]}" && cmake --build . --parallel ${EDU_JOBS:-10} && cmake --install .)
(cd "build-$to/qtsvg" && cmake "${cmake[@]}" -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_PREFIX_PATH="$B/$to" -DCMAKE_FIND_ROOT_PATH="$B/$to" -DCMAKE_INSTALL_PREFIX="$B/$to" "$B/src/qtsvg-everywhere-src-$V" && cmake --build . --parallel ${EDU_JOBS:-10} && cmake --install .)
# 中间文件有一两 GB，编好就不用了
rm -rf "$B/build-$to"
du -sh "$B/$to"
