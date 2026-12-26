set(core ${CMAKE_CURRENT_LIST_DIR}/../../../../core)
file(GLOB sources ${core}/src/*.cpp)
idf_component_register(SRCS ${sources} INCLUDE_DIRS ${core}/include)
