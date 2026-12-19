# Reuse the controller layer without linking the HTTP server or web assets.
target_compile_definitions(qbt_app PRIVATE QBT_SWIFTUI)
set_property(SOURCE "${CMAKE_CURRENT_SOURCE_DIR}/../base/bittorrent/sessionimpl.cpp"
    TARGET_DIRECTORY qbt_base APPEND PROPERTY COMPILE_DEFINITIONS QBT_SWIFTUI)
target_sources(qbt_app PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/enginebridge.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/apicontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/apierror.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/appcontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/logcontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/rsscontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/synccontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/torrentcreatorcontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/torrentscontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/transfercontroller.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/../webui/api/serialize/serialize_torrent.cpp
)

# Keep local checkout and dependency paths out of diagnostics embedded by Boost.Asio.
target_compile_options(qbt_common_cfg INTERFACE "-ffile-prefix-map=${qBittorrent_SOURCE_DIR}=.")
get_target_property(boost_includes Boost::headers INTERFACE_INCLUDE_DIRECTORIES)
foreach(directory IN LISTS boost_includes)
    if (IS_ABSOLUTE "${directory}")
        target_compile_options(qbt_common_cfg INTERFACE "-ffile-prefix-map=${directory}=include")
    endif()
endforeach()
