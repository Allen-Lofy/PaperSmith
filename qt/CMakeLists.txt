cmake_minimum_required(VERSION 3.24)
project(PaperSmith LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
find_package(Qt6 6.8 REQUIRED COMPONENTS Widgets Svg Test)
qt_standard_project_setup()

# 核心：由 SwiftPM 编成动态库，每次编译时让它自己判断要不要重编
set(CORE ${CMAKE_SOURCE_DIR}/../core)
set(CORE_BUILD ${CMAKE_BINARY_DIR}/core)
# 优化编译要三四分钟；改核心时用 -DCORE_DEBUG=ON，几秒就好，但排版慢几倍
option(CORE_DEBUG "核心编成调试版" OFF)
if(CORE_DEBUG)
  set(CORE_CONFIG debug)
  set(CORE_FLAGS "")
else()
  set(CORE_CONFIG release)
  set(CORE_FLAGS -Xswiftc -Osize -Xlinker -dead_strip)
endif()
add_library(core SHARED IMPORTED)
if(WIN32)
  # Windows 版的核心在 Mac 上编，先运行 core/windows/build.sh
  set(CORE_LIB ${CORE}/.build/windows/CoreAPI.dll)
  set_target_properties(core PROPERTIES IMPORTED_IMPLIB ${CORE}/.build/windows/CoreAPI.lib)
else()
  set(CORE_LIB ${CORE_BUILD}/${CORE_CONFIG}/${CMAKE_SHARED_LIBRARY_PREFIX}CoreAPI${CMAKE_SHARED_LIBRARY_SUFFIX})
  add_custom_target(core_build BYPRODUCTS ${CORE_LIB} USES_TERMINAL
    COMMAND swift build -c ${CORE_CONFIG} --product CoreAPI --scratch-path ${CORE_BUILD} ${CORE_FLAGS}
    WORKING_DIRECTORY ${CORE})
  add_dependencies(core core_build)
endif()
set_target_properties(core PROPERTIES IMPORTED_LOCATION ${CORE_LIB} INTERFACE_INCLUDE_DIRECTORIES ${CORE}/Sources/CEdu/include)

# 除了 main 都放进静态库，程序和检查工具共用
qt_add_library(ui STATIC
  src/Core.cpp src/Core.h src/Fonts.cpp src/Fonts.h src/Drawing.cpp src/Drawing.h src/Pdf.cpp src/Pdf.h
  src/PageView.cpp src/PageView.h src/PageList.cpp src/PageList.h src/MainWindow.cpp src/MainWindow.h src/Theme.cpp src/Theme.h src/Platform.cpp src/Platform.h)
target_include_directories(ui PUBLIC src)
target_link_libraries(ui PUBLIC core Qt6::Widgets Qt6::Svg)
if(APPLE)
  target_link_libraries(ui PUBLIC iconv)
elseif(WIN32)
  # 排版递归较深，Windows 主线程默认的 1 MB 栈不够
  target_link_options(ui INTERFACE -Wl,--stack,8388608)
endif()

# 规则和默认值与旧版共用一份，到阶段 4 整体挪到 resources/
set(SHARED ${CMAKE_SOURCE_DIR}/../mac-swift/app/Sources/EduEditor/Resources)
set(CONFIG "")
foreach(name wsd symbols figures fonts page styles theme word input ribbon keymap)
  set_source_files_properties(${SHARED}/${name}.json PROPERTIES QT_RESOURCE_ALIAS config/${name}.json)
  list(APPEND CONFIG ${SHARED}/${name}.json)
endforeach()
file(GLOB ICONS RELATIVE ${CMAKE_SOURCE_DIR} CONFIGURE_DEPENDS resources/icons/*.svg)
foreach(icon ${ICONS})
  get_filename_component(file ${icon} NAME)
  set_source_files_properties(${icon} PROPERTIES QT_RESOURCE_ALIAS icons/${file})
endforeach()
set_source_files_properties(resources/commands.json PROPERTIES QT_RESOURCE_ALIAS commands.json)
set_source_files_properties(resources/faces.json PROPERTIES QT_RESOURCE_ALIAS faces.json)
qt_add_resources(ui data PREFIX / FILES ${CONFIG} ${ICONS} resources/commands.json resources/faces.json)

qt_add_executable(PaperSmith MACOSX_BUNDLE WIN32 src/main.cpp)
target_link_libraries(PaperSmith PRIVATE ui)
if(WIN32)
  enable_language(RC)
  target_sources(PaperSmith PRIVATE platform/windows.rc)
endif()
set_target_properties(PaperSmith PROPERTIES MACOSX_BUNDLE_GUI_IDENTIFIER app.papersmith.qt MACOSX_BUNDLE_BUNDLE_NAME PaperSmith
  MACOSX_BUNDLE_SHORT_VERSION_STRING 0.1 BUILD_RPATH "${CORE_BUILD}/${CORE_CONFIG}")

qt_add_executable(edu-check tools/check.cpp)
target_link_libraries(edu-check PRIVATE ui)
set_target_properties(edu-check PROPERTIES BUILD_RPATH "${CORE_BUILD}/${CORE_CONFIG}")

add_executable(input-tests tests/InputTests.cpp)
target_link_libraries(input-tests PRIVATE ui Qt6::Test)
set_target_properties(input-tests PROPERTIES BUILD_RPATH "${CORE_BUILD}/${CORE_CONFIG}")
