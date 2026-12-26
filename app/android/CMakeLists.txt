# Builds the Opus voice codec into the app.
cmake_minimum_required(VERSION 3.22)
project(hopcell_sound C)
include(FetchContent)
set(OPUS_BUILD_SHARED_LIBRARY ON CACHE BOOL "" FORCE)
set(OPUS_BUILD_PROGRAMS OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_TESTING OFF CACHE BOOL "" FORCE)
FetchContent_Declare(opus GIT_REPOSITORY https://github.com/xiph/opus.git GIT_TAG v1.5.2 GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(opus)
# Newer Android phones need 16 KB pages.
target_link_options(opus PRIVATE "-Wl,-z,max-page-size=16384")
