# make4k_faces.exe: face restoration helper (S2.7). Built against the ONNX
# Runtime headers and import library that tools/fetch_engine.ps1 puts in
# build_deps/onnxruntime; its DLLs and models live in engine/faces.
cmake_minimum_required(VERSION 3.14)

set(MAKE4K_ORT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../build_deps/onnxruntime")
if(NOT EXISTS "${MAKE4K_ORT_DIR}/include/onnxruntime_cxx_api.h")
  message(FATAL_ERROR
    "ONNX Runtime not found in ${MAKE4K_ORT_DIR}.\n"
    "Run: powershell -ExecutionPolicy Bypass -File tools/fetch_engine.ps1")
endif()

add_executable(make4k_faces make4k_faces.cpp)
target_compile_features(make4k_faces PRIVATE cxx_std_17)
target_compile_options(make4k_faces PRIVATE /W4 /WX /EHsc)
target_compile_definitions(make4k_faces PRIVATE UNICODE _UNICODE NOMINMAX)
target_include_directories(make4k_faces PRIVATE "${MAKE4K_ORT_DIR}/include")
target_link_libraries(make4k_faces PRIVATE "${MAKE4K_ORT_DIR}/lib/onnxruntime.lib" dxgi windowscodecs ole32)

install(TARGETS make4k_faces
  RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/engine/faces"
  COMPONENT Runtime)
