cmake_minimum_required(VERSION 3.22.1)
project(nurai_llama LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(nurai_llama SHARED nurai_llama_jni.cpp)

if(DEFINED NURAI_LLAMA_CPP_DIR AND EXISTS "${NURAI_LLAMA_CPP_DIR}/CMakeLists.txt")
    set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
    set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
    add_subdirectory("${NURAI_LLAMA_CPP_DIR}" llama_build EXCLUDE_FROM_ALL)
    target_compile_definitions(nurai_llama PRIVATE NURAI_HAS_LLAMA_CPP=1)
    target_link_libraries(nurai_llama PRIVATE llama)
endif()

find_library(log-lib log)
if(log-lib)
    target_link_libraries(nurai_llama PRIVATE ${log-lib})
endif()
