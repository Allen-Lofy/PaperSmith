# 题库：题目、章节、试卷、配图、查重。只用 Qt Core 和 SQLite，不碰界面；由 qt/CMakeLists.txt 带进来
# SQLite：Mac 用系统自带的；Windows 上给出 BANK_SQLITE（放着 sqlite3.c 的文件夹，精简 Qt 的源码里就有），没给就找装好的
find_package(Qt6 REQUIRED COMPONENTS Core)
set(BANK_SQLITE "" CACHE PATH "放着 sqlite3.c、sqlite3.h 的文件夹")
if(BANK_SQLITE)
  enable_language(C)
  add_library(sqlite STATIC ${BANK_SQLITE}/sqlite3.c)
  target_include_directories(sqlite PUBLIC ${BANK_SQLITE})
  # 只开用得到的：全文搜索。其余关掉，省体积
  target_compile_definitions(sqlite PRIVATE SQLITE_ENABLE_FTS5 SQLITE_THREADSAFE=1 SQLITE_DQS=0 SQLITE_OMIT_DEPRECATED SQLITE_OMIT_LOAD_EXTENSION SQLITE_OMIT_SHARED_CACHE SQLITE_DEFAULT_MEMSTATUS=0)
  set(SQLITE sqlite)
else()
  find_package(SQLite3 REQUIRED)
  # 目标的名字在 CMake 4.3 换过
  set(SQLITE $<IF:$<TARGET_EXISTS:SQLite3::SQLite3>,SQLite3::SQLite3,SQLite::SQLite3>)
endif()

qt_add_library(bank STATIC src/Bank.cpp src/Bank.h src/Db.cpp src/Db.h src/Questions.cpp src/Topics.cpp src/Papers.cpp src/Pictures.cpp src/Layout.cpp src/Edit.cpp src/Types.cpp src/Text.cpp src/Text.h src/Schema.cpp src/Schema.h)
target_sources(bank PRIVATE src/Files.cpp src/Files.h src/FileDisk.cpp src/FileWatch.cpp)
target_sources(bank PRIVATE src/Imports.cpp src/Imports.h src/Sorting.cpp)
target_sources(bank PRIVATE src/Share.cpp src/Share.h)
target_include_directories(bank PUBLIC src)
target_link_libraries(bank PUBLIC Qt6::Core PRIVATE ${SQLITE})
file(GLOB OUTLINES RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} CONFIGURE_DEPENDS outlines/*.json)
qt_add_resources(bank bankdata PREFIX /bank FILES types.json ${OUTLINES})

add_executable(bank-tests tests/BankTests.cpp)
target_link_libraries(bank-tests PRIVATE bank ${SQLITE} Qt6::Test)

add_executable(files-tests tests/FilesTests.cpp)
target_link_libraries(files-tests PRIVATE bank ${SQLITE} Qt6::Test)

add_executable(imports-tests tests/ImportsTests.cpp)
target_link_libraries(imports-tests PRIVATE bank ${SQLITE} Qt6::Test)

add_executable(share-tests tests/ShareTests.cpp)
target_link_libraries(share-tests PRIVATE bank ${SQLITE} Qt6::Test)
