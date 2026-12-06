# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(make4k LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "make4k")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

# Face restoration helper (engine/faces/make4k_faces.exe). Added after
# CMAKE_INSTALL_PREFIX is set: earlier, a fresh configure would install it to
# the default prefix (Program Files) instead of next to the app.
add_subdirectory("faces")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# Bundle the Real-ESRGAN engine (exe, DLL and models) next to the app as engine/.
# It is not in git: run tools/fetch_engine.ps1 once to download it.
set(MAKE4K_ENGINE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../engine")
if(NOT EXISTS "${MAKE4K_ENGINE_DIR}/realesrgan-ncnn-vulkan.exe")
  message(FATAL_ERROR
    "Real-ESRGAN engine not found in ${MAKE4K_ENGINE_DIR}.\n"
    "Run: powershell -ExecutionPolicy Bypass -File tools/fetch_engine.ps1")
endif()
install(DIRECTORY "${MAKE4K_ENGINE_DIR}/"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/engine"
  COMPONENT Runtime)
# Microsoft Visual C++ runtime, deployed app-local (S4.1) so Make4K runs on a
# PC without the VC++ Redistributable installed. make4k.exe needs msvcp140,
# vcruntime140 and vcruntime140_1; make4k_faces.exe and onnxruntime.dll also
# need msvcp140_1. Windows looks for a process's DLLs next to its exe, so the
# face helper gets its own copies in engine/faces. (The Real-ESRGAN engine only
# needs vcomp140.dll, which tools/fetch_engine.ps1 already puts in engine/.)
# InstallRequiredSystemLibraries finds the DLLs in Visual Studio's redist folder.
set(CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS_SKIP TRUE)
include(InstallRequiredSystemLibraries)
set(MAKE4K_APP_CRT "")
set(MAKE4K_FACES_CRT "")
foreach(lib IN LISTS CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS)
  get_filename_component(lib_name "${lib}" NAME)
  string(TOLOWER "${lib_name}" lib_name)
  if(lib_name MATCHES "^(msvcp140|vcruntime140|vcruntime140_1)\\.dll$")
    list(APPEND MAKE4K_APP_CRT "${lib}")
  endif()
  if(lib_name MATCHES "^(msvcp140|msvcp140_1|vcruntime140|vcruntime140_1)\\.dll$")
    list(APPEND MAKE4K_FACES_CRT "${lib}")
  endif()
endforeach()
list(LENGTH MAKE4K_APP_CRT app_crt_count)
list(LENGTH MAKE4K_FACES_CRT faces_crt_count)
if(NOT app_crt_count EQUAL 3 OR NOT faces_crt_count EQUAL 4)
  message(FATAL_ERROR
    "Visual C++ runtime DLLs not found (got: ${CMAKE_INSTALL_SYSTEM_RUNTIME_LIBS}).\n"
    "Install the Visual Studio C++ workload, which includes the redistributable files.")
endif()
install(FILES ${MAKE4K_APP_CRT} DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)
install(FILES ${MAKE4K_FACES_CRT} DESTINATION "${CMAKE_INSTALL_PREFIX}/engine/faces"
  COMPONENT Runtime)

install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/../THIRD_PARTY_NOTICES.txt"
  DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)
