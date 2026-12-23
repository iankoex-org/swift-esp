# Shared ESP-IDF integration for SwiftPM apps built with a swift-esp SDK bundle.
#
# Usage, after idf_component_register():
#
#   include("${CMAKE_CURRENT_LIST_DIR}/../cmake/swift-esp.cmake")
#   swift_esp_configure(${COMPONENT_LIB} ARCHIVE App)
#
# Options:
#   ARCHIVE <name>       SwiftPM static library product/archive name (required)
#   SDK_ID <id>          Override the auto-discovered installed SDK id
#   PACKAGE_DIR <dir>    Directory holding Package.swift (default: COMPONENT_DIR)
#   BUILD_CONFIG_DIR <d> Directory holding sdkconfig.h (default: ${CMAKE_BINARY_DIR}/config)
#
# The SDK id is discovered from the installed bundles for the current Swift
# toolchain and IDF_TARGET. Only the latest Swift and ESP-IDF are supported.

function(swift_esp_configure target)
  cmake_parse_arguments(ARG "" "ARCHIVE;SDK_ID;PACKAGE_DIR;BUILD_CONFIG_DIR" "" ${ARGN})
  if(NOT ARG_ARCHIVE)
    message(FATAL_ERROR "swift_esp_configure: ARCHIVE is required")
  endif()

  set(package_dir "${ARG_PACKAGE_DIR}")
  if(NOT package_dir)
    set(package_dir "${COMPONENT_DIR}")
  endif()
  if(NOT EXISTS "${package_dir}/Package.swift")
    message(FATAL_ERROR "Package.swift not found in ${package_dir}")
  endif()

  set(config_dir "${ARG_BUILD_CONFIG_DIR}")
  if(NOT config_dir)
    set(config_dir "${CMAKE_BINARY_DIR}/config")
  endif()

  idf_build_get_property(arch IDF_TARGET_ARCH)
  if("${arch}" STREQUAL "xtensa")
    idf_build_get_property(target_name IDF_TARGET)
    message(FATAL_ERROR "Swift SDK bundles only support RISC-V targets; '${target_name}' is Xtensa")
  endif()

  # Locate a swift.org toolchain (Xcode's toolchain cannot target riscv32).
  # Prefer the toolchain selected by Swiftly (respects .swift-version).
  find_program(SWIFTLY_EXECUTABLE swiftly)
  if(SWIFTLY_EXECUTABLE)
    execute_process(
      COMMAND "${SWIFTLY_EXECUTABLE}" run which swift
      OUTPUT_VARIABLE SWIFT_EXECUTABLE
      OUTPUT_STRIP_TRAILING_WHITESPACE
      ERROR_QUIET)
  endif()
  if(NOT SWIFT_EXECUTABLE)
    find_program(SWIFT_EXECUTABLE swift)
  endif()
  if(NOT SWIFT_EXECUTABLE)
    find_program(SWIFT_EXECUTABLE swift
      PATHS
        ~/Library/Developer/toolchains/swift-latest.xctoolchain/usr/bin
        ~/Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin
        /Library/Developer/Toolchains/swift-latest.xctoolchain/usr/bin
        /opt/swift/bin
      NO_DEFAULT_PATH)
  endif()
  if(NOT SWIFT_EXECUTABLE)
    message(FATAL_ERROR "swift.org toolchain not found; install one or set it on PATH")
  endif()
  get_filename_component(SWIFT_BIN "${SWIFT_EXECUTABLE}" DIRECTORY)

  if(EXISTS "${SWIFT_BIN}/llvm-objcopy")
    set(SWIFT_OBJCOPY "${SWIFT_BIN}/llvm-objcopy")
  else()
    find_program(SWIFT_OBJCOPY llvm-objcopy)
  endif()
  if(NOT SWIFT_OBJCOPY)
    message(FATAL_ERROR "llvm-objcopy not found")
  endif()

  execute_process(
    COMMAND "${SWIFT_BIN}/swift" --version
    OUTPUT_VARIABLE _swift_version_output
    ERROR_QUIET)
  string(REGEX MATCH "Swift version ([0-9]+\\.[0-9]+(\\.[0-9]+)?)" _ "${_swift_version_output}")
  set(SWIFT_VERSION "${CMAKE_MATCH_1}")
  if(SWIFT_VERSION MATCHES "^[0-9]+\\.[0-9]+$")
    set(SWIFT_VERSION "${SWIFT_VERSION}.0")
  endif()
  if(NOT SWIFT_VERSION)
    message(FATAL_ERROR "could not determine Swift toolchain version from ${SWIFT_BIN}/swift")
  endif()

  # Discover the installed bundle for this Swift toolchain and IDF target.
  set(sdk_id "${ARG_SDK_ID}")
  if(NOT sdk_id AND DEFINED SWIFT_SDK_ID)
    set(sdk_id "${SWIFT_SDK_ID}")
  endif()
  if(NOT sdk_id AND DEFINED ENV{SWIFT_ESP_SDK_ID})
    set(sdk_id "$ENV{SWIFT_ESP_SDK_ID}")
  endif()

  # SwiftPM installs SDK bundles under $XDG_CONFIG_HOME/swiftpm/swift-sdks
  # when XDG_CONFIG_HOME is set, otherwise under ~/.swiftpm/swift-sdks (and
  # ~/Library/org.swift.swiftpm/swift-sdks on macOS).
  set(sdk_roots
    "$ENV{HOME}/Library/org.swift.swiftpm/swift-sdks"
    "$ENV{HOME}/.swiftpm/swift-sdks"
    "$ENV{HOME}/.config/swiftpm/swift-sdks")
  if(DEFINED ENV{XDG_CONFIG_HOME} AND NOT "$ENV{XDG_CONFIG_HOME}" STREQUAL "")
    list(APPEND sdk_roots "$ENV{XDG_CONFIG_HOME}/swiftpm/swift-sdks")
  endif()
  set(sdk_bundle_dir "")
  if(NOT sdk_id)
    set(_sdk_candidates "")
    foreach(_root IN LISTS sdk_roots)
      file(GLOB _found "${_root}/swift-${SWIFT_VERSION}_${IDF_TARGET}-idf*.artifactbundle")
      list(APPEND _sdk_candidates ${_found})
    endforeach()
    if(_sdk_candidates)
      list(SORT _sdk_candidates)
      list(GET _sdk_candidates -1 _bundle)
      get_filename_component(_bundle_name "${_bundle}" NAME)
      string(REGEX REPLACE "\\.artifactbundle$" "" sdk_id "${_bundle_name}")
      set(sdk_bundle_dir "${_bundle}")
    endif()
  else()
    foreach(_root IN LISTS sdk_roots)
      if(EXISTS "${_root}/${sdk_id}.artifactbundle")
        set(sdk_bundle_dir "${_root}/${sdk_id}.artifactbundle")
      endif()
    endforeach()
  endif()

  if(NOT sdk_id)
    message(FATAL_ERROR
      "no installed swift-esp SDK bundle for Swift ${SWIFT_VERSION} and target ${IDF_TARGET}.\n"
      "Build and install one:\n"
      "  sdk/swift-esp bundle --target ${IDF_TARGET}\n"
      "  swift sdk install sdk/build/swift-${SWIFT_VERSION}_${IDF_TARGET}-idf*.tar.gz")
  endif()

  message(STATUS "swift-esp: using SDK ${sdk_id}")

  set(swift_archive "${package_dir}/.build/riscv32-none-none-eabi/release/lib${ARG_ARCHIVE}.a")

  add_custom_target(swift-build
    COMMAND rm -f "${swift_archive}"
    COMMAND "${SWIFT_BIN}/swift" build
      --package-path "${package_dir}"
      --configuration release
      --swift-sdk "${sdk_id}"
      --build-system native
      -Xcc -I"${config_dir}"
      -Xcc -Wno-macro-redefined
    BYPRODUCTS "${swift_archive}"
  )

  add_custom_command(
    TARGET swift-build POST_BUILD
    COMMAND "${SWIFT_OBJCOPY}" --remove-section .swift_modhash "${swift_archive}"
  )

  add_dependencies(${target} swift-build)

  # ESP-IDF Build System v2 components link with the keyword signature of
  # target_link_libraries, while Build System v1 components use the plain
  # signature. Pick the matching form for the current build system.
  idf_build_get_property(_swift_build_v2 IDF_BUILD_V2)
  if(_swift_build_v2)
    get_target_property(_swift_target_type ${target} TYPE)
    if(_swift_target_type STREQUAL "INTERFACE_LIBRARY")
      set(_swift_link_scope INTERFACE)
    else()
      set(_swift_link_scope PRIVATE)
    endif()
    target_link_libraries(${target} ${_swift_link_scope} "${swift_archive}")
  else()
    target_link_libraries(${target} "${swift_archive}")
  endif()

  # Embedded Swift keeps Unicode property tables in an opt-in archive that the
  # Swift driver links automatically; ESP-IDF links libApp.a outside the driver.
  if(sdk_bundle_dir)
    file(GLOB SWIFT_UNICODE_DATA_TABLES
      "${sdk_bundle_dir}/*/swift-resources/embedded/*/libswiftUnicodeDataTables.a")
    if(SWIFT_UNICODE_DATA_TABLES)
      list(GET SWIFT_UNICODE_DATA_TABLES 0 SWIFT_UNICODE_DATA_TABLES)
      if(_swift_build_v2)
        target_link_libraries(${target} ${_swift_link_scope} "${SWIFT_UNICODE_DATA_TABLES}")
      else()
        target_link_libraries(${target} "${SWIFT_UNICODE_DATA_TABLES}")
      endif()
    endif()
  endif()
endfunction()
