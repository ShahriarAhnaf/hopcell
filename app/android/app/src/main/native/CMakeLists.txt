# Builds the app's two C and C++ libraries: the Opus voice codec, and the radio's own program (core/), which a phone
# runs itself when it uses a home radio over WiFi (app/native/home.cpp).
cmake_minimum_required(VERSION 3.22)
project(hopcell_native C CXX)
include(FetchContent)
set(OPUS_BUILD_SHARED_LIBRARY ON CACHE BOOL "" FORCE)
set(OPUS_BUILD_PROGRAMS OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_TESTING OFF CACHE BOOL "" FORCE)
FetchContent_Declare(opus GIT_REPOSITORY https://github.com/xiph/opus.git GIT_TAG v1.5.2 GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(opus)
# Newer Android phones need 16 KB pages.
target_link_options(opus PRIVATE "-Wl,-z,max-page-size=16384")

# libsodium has no CMake file of its own. Without its parts for special processors it is a little slower, which nobody
# notices here, and these few settings are all it needs.
FetchContent_Declare(sodium
  URL https://github.com/jedisct1/libsodium/releases/download/1.0.20-RELEASE/libsodium-1.0.20.tar.gz
  URL_HASH SHA256=ebb65ef6ca439333c2bb41a0c1990587288da07f6c7fd07cb3a18cc18d30ce19)
FetchContent_MakeAvailable(sodium)
file(GLOB_RECURSE sodium_sources ${sodium_SOURCE_DIR}/src/libsodium/*.c)
add_library(sodium STATIC ${sodium_sources})
file(COPY ${sodium_SOURCE_DIR}/builds/msvc/version.h DESTINATION ${CMAKE_CURRENT_BINARY_DIR}/sodium_version/sodium)
target_include_directories(sodium PUBLIC ${sodium_SOURCE_DIR}/src/libsodium/include ${CMAKE_CURRENT_BINARY_DIR}/sodium_version
                                  PRIVATE ${sodium_SOURCE_DIR}/src/libsodium/include/sodium ${CMAKE_CURRENT_BINARY_DIR}/sodium_version/sodium)
target_compile_definitions(sodium PUBLIC SODIUM_STATIC PRIVATE CONFIGURED=1 NATIVE_LITTLE_ENDIAN=1 HAVE_PTHREAD=1 HAVE_WEAK_SYMBOLS=1)
target_compile_options(sodium PRIVATE -fvisibility=hidden -w)

set(repository ${CMAKE_CURRENT_LIST_DIR}/../../../../../..)
file(GLOB core_sources ${repository}/core/src/*.cpp)
add_library(hopcell SHARED ${core_sources} ${repository}/app/native/home.cpp)
set_target_properties(hopcell PROPERTIES CXX_STANDARD 17 CXX_STANDARD_REQUIRED ON CXX_VISIBILITY_PRESET hidden)
target_include_directories(hopcell PRIVATE ${repository}/core/include)
target_link_libraries(hopcell PRIVATE sodium)
target_link_options(hopcell PRIVATE "-Wl,-z,max-page-size=16384" "-Wl,--exclude-libs,ALL")
