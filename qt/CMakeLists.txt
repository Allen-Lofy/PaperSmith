cmake_minimum_required(VERSION 3.24)
project(EduPaper VERSION 0.1.0 LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
find_package(Qt6 6.8 REQUIRED COMPONENTS Widgets Svg PrintSupport Test)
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

add_subdirectory(../bank bank)

# 智能入库：卷子的图里找行、找图，联网问模型。不碰题库和界面
qt_add_library(scan STATIC src/scan/Layout.cpp src/scan/Marks.cpp src/scan/Layout.h src/scan/Clean.cpp src/scan/Clean.h src/scan/Web.h src/scan/PdfPages.h
  src/scan/Ai.cpp src/scan/Ai.h src/scan/Reply.cpp src/scan/Reply.h src/scan/Reader.cpp src/scan/Reader.h src/scan/Reading.cpp src/scan/Reading.h)
set_source_files_properties(resources/ai.json PROPERTIES QT_RESOURCE_ALIAS ai.json)
set_source_files_properties(resources/judging.txt PROPERTIES QT_RESOURCE_ALIAS judging.txt)
set_source_files_properties(resources/closeup.txt PROPERTIES QT_RESOURCE_ALIAS closeup.txt)
set_source_files_properties(resources/small.txt PROPERTIES QT_RESOURCE_ALIAS small.txt)
set_source_files_properties(resources/reading.txt PROPERTIES QT_RESOURCE_ALIAS reading.txt)
foreach(name solving answering agreeing redrawing comparing sorting)
  set_source_files_properties(resources/${name}.txt PROPERTIES QT_RESOURCE_ALIAS ${name}.txt)
  list(APPEND HELPER_PROMPTS resources/${name}.txt)
endforeach()
qt_add_resources(scan aidata PREFIX / FILES resources/ai.json resources/reading.txt resources/judging.txt resources/closeup.txt resources/small.txt ${HELPER_PROMPTS})
target_include_directories(scan PUBLIC src/scan)
target_link_libraries(scan PUBLIC Qt6::Gui)
if(APPLE)
  enable_language(OBJCXX)
  target_sources(scan PRIVATE src/scan/Web_mac.mm src/scan/PdfPages_mac.mm)
  set_source_files_properties(src/scan/Web_mac.mm src/scan/PdfPages_mac.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
  target_link_libraries(scan PUBLIC "-framework Foundation" "-framework CoreGraphics")
elseif(WIN32)
  target_sources(scan PRIVATE src/scan/Web_win.cpp src/scan/PdfPages_win.cpp)
  target_link_libraries(scan PUBLIC winhttp ole32 runtimeobject shcore)
endif()

# 除了 main 都放进静态库，程序和检查工具共用
qt_add_library(ui STATIC
  src/Core.cpp src/Core.h src/Fonts.cpp src/Fonts.h src/Drawing.cpp src/Drawing.h src/Pdf.cpp src/Pdf.h
  src/PageView.cpp src/PageView.h src/WordList.cpp src/WordList.h src/PageList.cpp src/PageList.h src/MainWindow.cpp src/MainWindow.h src/Ribbon.cpp src/Ribbon.h src/FormView.cpp src/FormView.h src/SheetWindow.cpp src/SheetWindow.h src/ExportCheckDialog.cpp src/ExportCheckDialog.h src/Side.cpp src/Side.h
  src/SearchBar.cpp src/SearchBar.h src/Ruler.cpp src/Ruler.h src/Finder.cpp src/Finder.h src/StartPanel.cpp src/StartPanel.h src/MathGuide.cpp src/MathGuide.h src/Guides.cpp src/Guides.h src/Help.cpp src/Help.h src/Storage.cpp src/Storage.h src/Theme.cpp src/Theme.h src/Platform.cpp src/Platform.h src/Updater.cpp src/Updater.h src/UpdateSheet.cpp src/UpdateSheet.h
  src/bank/Parts.cpp src/bank/Parts.h src/bank/QuestionList.cpp src/bank/QuestionList.h src/bank/BankTree.cpp src/bank/BankTree.h src/bank/BankSide.cpp src/bank/BankSide.h
  src/bank/QuestionSheet.cpp src/bank/QuestionSheet.h 
  src/play/Stage.h src/play/Playing.cpp src/play/Playing.h src/play/Player.cpp src/play/Player.h src/play/Effects.cpp src/play/Effects.h src/play/Ink.cpp src/play/Ink.h src/play/Media.h src/play/MediaBar.cpp src/play/MediaBar.h
  src/bank/FilesPage.cpp src/bank/FilesPage.h src/bank/SystemFile.cpp src/bank/SystemFile.h src/bank/SystemFileParts.h
  src/bank/CollectSheet.cpp src/bank/CollectSheet.h src/bank/PaperPane.cpp src/bank/PaperPane.h src/bank/BankSettings.cpp src/bank/BankSettings.h src/bank/BankWindow.cpp src/bank/BankWindow.h src/bank/ShareSheet.cpp
  src/bank/ReadingQueue.cpp src/bank/ReadingQueue.h src/bank/DocIntake.cpp src/bank/DocIntake.h
  src/bank/DraftHelper.cpp src/bank/DraftHelper.h src/bank/TopicSorter.cpp src/bank/TopicSorter.h src/bank/DraftAnswers.cpp src/bank/DraftAnswers.h src/bank/Solving.cpp src/bank/Solving.h src/bank/QuestionSolver.cpp src/bank/QuestionSolver.h src/bank/QueueRetry.h src/bank/AiSheet.cpp src/bank/AiSheet.h src/bank/ReadingPage.cpp src/bank/ReadingPage.h src/bank/ReadingBatch.cpp src/bank/ScanView.cpp src/bank/ScanView.h)
target_include_directories(ui PUBLIC src src/bank src/play)
target_compile_definitions(ui PUBLIC EDUPAPER_VERSION="${PROJECT_VERSION}")
target_link_libraries(ui PUBLIC core bank scan Qt6::Widgets Qt6::Svg Qt6::PrintSupport)
if(APPLE)
  target_link_libraries(ui PUBLIC iconv "-framework PDFKit" "-framework QuickLookThumbnailing" "-framework AVFoundation" "-framework CoreMedia" "-framework CoreVideo" "-framework QuartzCore" "-framework AppKit")
  enable_language(OBJCXX)
  target_sources(ui PRIVATE src/play/Media_mac.mm src/bank/SystemFile_mac.mm)
  set_source_files_properties(src/play/Media_mac.mm src/bank/SystemFile_mac.mm PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
elseif(WIN32)
  target_sources(ui PRIVATE src/play/Media_win.cpp src/bank/SystemFile_win.cpp)
  target_link_libraries(ui PUBLIC mfuuid ole32 winmm oleaut32 shell32 shlwapi gdi32 uuid propsys)
  # 排版递归较深，Windows 主线程默认的 1 MB 栈不够
  target_link_options(ui INTERFACE -Wl,--stack,8388608)
endif()

# 规则和默认值与旧版共用一份，到阶段 4 整体挪到 resources/
set(SHARED ${CMAKE_SOURCE_DIR}/../mac-swift/app/Sources/EduEditor/Resources)
set(CONFIG "")
foreach(name wsd symbols figures fonts page styles theme word input ribbon keymap repair recognize calculate drawing search ornaments library words characters notes latex palettes chemistry picture parts)
  set_source_files_properties(${SHARED}/${name}.json PROPERTIES QT_RESOURCE_ALIAS config/${name}.json)
  list(APPEND CONFIG ${SHARED}/${name}.json)
endforeach()
file(GLOB_RECURSE ICONS RELATIVE ${CMAKE_SOURCE_DIR} CONFIGURE_DEPENDS resources/icons/*.svg)
foreach(icon ${ICONS})
  string(REPLACE resources/ "" file ${icon})
  set_source_files_properties(${icon} PROPERTIES QT_RESOURCE_ALIAS ${file})
endforeach()
foreach(name play mathlook hints questions lessons)
  set_source_files_properties(resources/${name}.json PROPERTIES QT_RESOURCE_ALIAS config/${name}.json)
  list(APPEND CONFIG resources/${name}.json)
endforeach()
foreach(style Regular Bold Italic BoldItalic)
  set(file resources/fonts/math/PaperSmithMath-${style}.otf)
  set_source_files_properties(${file} PROPERTIES QT_RESOURCE_ALIAS fonts/PaperSmithMath-${style}.otf)
  list(APPEND CONFIG ${file})
endforeach()
set_source_files_properties(resources/commands.json PROPERTIES QT_RESOURCE_ALIAS commands.json)
set_source_files_properties(resources/help.json PROPERTIES QT_RESOURCE_ALIAS help.json)
set_source_files_properties(resources/faces.json PROPERTIES QT_RESOURCE_ALIAS faces.json)
set_source_files_properties(resources/samples.json PROPERTIES QT_RESOURCE_ALIAS samples.json)
set_source_files_properties(resources/update.json PROPERTIES QT_RESOURCE_ALIAS update.json)
# 软件里能看的说明，和 docs 里的是同一份
foreach(name 组卷教程 从EE过来 AI密钥)
  set_source_files_properties(../docs/${name}.md PROPERTIES QT_RESOURCE_ALIAS guides/${name}.md)
  list(APPEND GUIDES ../docs/${name}.md)
endforeach()
qt_add_resources(ui data PREFIX / FILES ${CONFIG} ${ICONS} resources/commands.json resources/help.json resources/faces.json resources/samples.json resources/update.json ${GUIDES})

qt_add_executable(EduPaper MACOSX_BUNDLE WIN32 src/main.cpp)
target_link_libraries(EduPaper PRIVATE ui)
if(WIN32)
  enable_language(RC)
  configure_file(platform/windows.rc ${CMAKE_CURRENT_BINARY_DIR}/windows.rc @ONLY)
  target_sources(EduPaper PRIVATE ${CMAKE_CURRENT_BINARY_DIR}/windows.rc)
  target_include_directories(EduPaper PRIVATE platform)
endif()
set_target_properties(EduPaper PROPERTIES MACOSX_BUNDLE_GUI_IDENTIFIER app.edupaper MACOSX_BUNDLE_BUNDLE_NAME EduPaper
  MACOSX_BUNDLE_SHORT_VERSION_STRING ${PROJECT_VERSION} MACOSX_BUNDLE_BUNDLE_VERSION ${PROJECT_VERSION} BUILD_RPATH "${CORE_BUILD}/${CORE_CONFIG}")

qt_add_executable(edu-check tools/check.cpp)
target_link_libraries(edu-check PRIVATE ui)
# 示例题库在 bank/tests
target_include_directories(edu-check PRIVATE ../bank/tests)
target_compile_definitions(edu-check PRIVATE BANK_TESTS="${CMAKE_SOURCE_DIR}/../bank/tests")
set_target_properties(edu-check PROPERTIES BUILD_RPATH "${CORE_BUILD}/${CORE_CONFIG}")

# input-tests 是按键、输入法、鼠标，window-tests 是面板、窗口和几份文档，library-tests 是题库的窗口
# layout-tests 是在卷子的图里分行、找图，web-tests 是联网和 PDF 转图片，都只用 scan
# play-tests 是播放的步骤和效果，media-tests 是音视频，systemfile-tests 是靠系统看资料的样子和文字
foreach(test Input Window Library Play Media SystemFile Layout Web Ai Reader Queue Helper Sorter Update)
  string(TOLOWER ${test}-tests name)
  add_executable(${name} tests/${test}Tests.cpp)
  target_link_libraries(${name} PRIVATE ui Qt6::Test)
  target_include_directories(${name} PRIVATE ../bank/tests)
  target_compile_definitions(${name} PRIVATE BANK_TESTS="${CMAKE_SOURCE_DIR}/../bank/tests")
  set_target_properties(${name} PROPERTIES BUILD_RPATH "${CORE_BUILD}/${CORE_CONFIG}")
endforeach()
# 测试里直接改题目的入库时间
if(TARGET sqlite)
  target_link_libraries(library-tests PRIVATE sqlite)
endif()
if(APPLE)
  target_link_libraries(systemfile-tests PRIVATE z) # 测试里用它造压缩包，和自己写的解压对照
elseif(WIN32)
  target_link_libraries(ai-tests PRIVATE ws2_32) # 测试里在本机开的假服务
  target_link_libraries(reader-tests PRIVATE ws2_32)
  target_link_libraries(web-tests PRIVATE ws2_32)
  target_link_libraries(update-tests PRIVATE ws2_32)
  target_compile_options(web-tests PRIVATE -O2) # 按最小体积编时，编译器会漏掉 std::string 的一个函数，链接不过
endif()
