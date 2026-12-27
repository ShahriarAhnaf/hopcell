cmake_minimum_required(VERSION 3.16)
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
# A whole number. Updates only spread to devices with a lower one.
file(STRINGS version.txt HOPCELL_VERSION LIMIT_COUNT 1)
set(PROJECT_VER ${HOPCELL_VERSION})
idf_build_set_property(COMPILE_OPTIONS "-DHOPCELL_VERSION=${HOPCELL_VERSION}" APPEND)
file(STRINGS ../lora/version.txt HOPCELL_LORA_VERSION LIMIT_COUNT 1)
idf_build_set_property(COMPILE_OPTIONS "-DHOPCELL_LORA_VERSION=${HOPCELL_LORA_VERSION}" APPEND)
project(hopcell_halow)
