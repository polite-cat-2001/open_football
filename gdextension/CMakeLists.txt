cmake_minimum_required(VERSION 3.16)
project(open_football_gdextension LANGUAGES CXX C)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Godot API version
set(GODOTCPP_API_VERSION "4.7")
set(GODOTCPP_TARGET "template_release" CACHE STRING "godot-cpp build target")
set(GPF_BUILD_HASH "gpf-core-v1" CACHE STRING "Protocol/core compatibility tag")

# Temporary vcpkg tree until Boost/SDL3/OpenAL/sqlite3 are removed in tickets 04-07.
set(GPF_VCPKG "C:/Users/Egor/Desktop/projects/GameplayFootball-of_port/build-x64/vcpkg_installed/x64-windows" CACHE PATH "vcpkg installed tree (temporary until ticket 07)")

if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/godot-cpp/CMakeLists.txt")
    message(FATAL_ERROR "godot-cpp submodule not found. Run: git submodule update --init --recursive")
endif()

set(GPF_CORE_SRC "${CMAKE_CURRENT_SOURCE_DIR}/gpf_core/src")
if(NOT EXISTS "${GPF_CORE_SRC}/blunted.cpp")
    message(FATAL_ERROR "Vendored gpf_core sources not found in ${GPF_CORE_SRC}")
endif()

# Match dynamic MSVC runtime (/MD) and keep C++ exceptions enabled across
# godot-cpp, gpf_core, standalone Asio, and open_football_gdext (uniform ABI).
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
set(GODOTCPP_DISABLE_EXCEPTIONS OFF CACHE BOOL "" FORCE)
add_subdirectory(godot-cpp)

# Vendored SQLite amalgamation (Public Domain, static library).
add_library(sqlite3_static STATIC
    ${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/sqlite/sqlite3.c
)
target_include_directories(sqlite3_static PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/sqlite
)
target_compile_definitions(sqlite3_static PRIVATE
    SQLITE_THREADSAFE=1
    SQLITE_OMIT_LOAD_EXTENSION
)

set(GPF_COMMON_INCLUDES
    ${GPF_CORE_SRC}
    ${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/asio/include
    ${GPF_VCPKG}/include
)

set(GPF_COMMON_DEFS
    WIN32 _WINDOWS _MBCS NOMINMAX
    ASIO_STANDALONE
    BOOST_FILESYSTEM_NO_LIB BOOST_FILESYSTEM_DYN_LINK=1
    BOOST_THREAD_NO_LIB BOOST_THREAD_DYN_LINK BOOST_THREAD_USE_DLL
    BOOST_ATOMIC_NO_LIB BOOST_ATOMIC_DYN_LINK
    BOOST_CHRONO_NO_LIB BOOST_CHRONO_DYN_LINK
    BOOST_CONTAINER_NO_LIB BOOST_CONTAINER_DYN_LINK
    BOOST_DATE_TIME_NO_LIB BOOST_DATE_TIME_DYN_LINK
)

# Unified static core library (blunted2 + onthepitch + net + hid + data + session + gamecontext + misc).
add_library(gpf_core STATIC
    # Base / math / geometry
    ${GPF_CORE_SRC}/base/log.cpp
    ${GPF_CORE_SRC}/base/utils.cpp
    ${GPF_CORE_SRC}/base/properties.cpp
    ${GPF_CORE_SRC}/base/exception.cpp
    ${GPF_CORE_SRC}/base/geometry/triangle.cpp
    ${GPF_CORE_SRC}/base/geometry/line.cpp
    ${GPF_CORE_SRC}/base/geometry/trianglemeshutils.cpp
    ${GPF_CORE_SRC}/base/geometry/aabb.cpp
    ${GPF_CORE_SRC}/base/geometry/plane.cpp
    ${GPF_CORE_SRC}/base/math/vector3.cpp
    ${GPF_CORE_SRC}/base/math/matrix3.cpp
    ${GPF_CORE_SRC}/base/math/bluntmath.cpp
    ${GPF_CORE_SRC}/base/math/quaternion.cpp
    ${GPF_CORE_SRC}/base/math/matrix4.cpp
    # Systems
    ${GPF_CORE_SRC}/systems/isystemtask.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_object.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_task.cpp
    ${GPF_CORE_SRC}/systems/graphics/objects/graphics_geometry.cpp
    ${GPF_CORE_SRC}/systems/graphics/objects/graphics_camera.cpp
    ${GPF_CORE_SRC}/systems/graphics/objects/graphics_light.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_scene.cpp
    ${GPF_CORE_SRC}/systems/graphics/resources/vertexbuffer.cpp
    ${GPF_CORE_SRC}/systems/graphics/resources/texture.cpp
    ${GPF_CORE_SRC}/systems/graphics/rendering/r3d_messages.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_system.cpp
    ${GPF_CORE_SRC}/systems/audio/audio_system.cpp
    ${GPF_CORE_SRC}/systems/audio/audio_scene.cpp
    ${GPF_CORE_SRC}/systems/audio/objects/audio_audioreceiver.cpp
    ${GPF_CORE_SRC}/systems/audio/objects/audio_sound.cpp
    ${GPF_CORE_SRC}/systems/audio/resources/audio_soundbuffer.cpp
    ${GPF_CORE_SRC}/systems/audio/rendering/audio_messages.cpp
    ${GPF_CORE_SRC}/systems/audio/audio_object.cpp
    # Loaders
    ${GPF_CORE_SRC}/loaders/imageloader.cpp
    ${GPF_CORE_SRC}/loaders/aseloader.cpp
    ${GPF_CORE_SRC}/loaders/wavloader.cpp
    # Types / framework / scene / managers / utils
    ${GPF_CORE_SRC}/types/iusertask.cpp
    ${GPF_CORE_SRC}/types/spatial.cpp
    ${GPF_CORE_SRC}/types/refcounted.cpp
    ${GPF_CORE_SRC}/types/trianglemesh.cpp
    ${GPF_CORE_SRC}/types/observer.cpp
    ${GPF_CORE_SRC}/types/command.cpp
    ${GPF_CORE_SRC}/framework/workerthread.cpp
    ${GPF_CORE_SRC}/framework/tasksequence.cpp
    ${GPF_CORE_SRC}/framework/scheduler.cpp
    ${GPF_CORE_SRC}/scene/objectfactory.cpp
    ${GPF_CORE_SRC}/scene/scene2d/scene2d.cpp
    ${GPF_CORE_SRC}/scene/scene.cpp
    ${GPF_CORE_SRC}/scene/objects/sound.cpp
    ${GPF_CORE_SRC}/scene/objects/light.cpp
    ${GPF_CORE_SRC}/scene/objects/audioreceiver.cpp
    ${GPF_CORE_SRC}/scene/objects/geometry.cpp
    ${GPF_CORE_SRC}/scene/objects/skybox.cpp
    ${GPF_CORE_SRC}/scene/objects/joint.cpp
    ${GPF_CORE_SRC}/scene/objects/camera.cpp
    ${GPF_CORE_SRC}/scene/scene3d/scene3d.cpp
    ${GPF_CORE_SRC}/scene/scene3d/node.cpp
    ${GPF_CORE_SRC}/scene/object.cpp
    ${GPF_CORE_SRC}/scene/resources/surface.cpp
    ${GPF_CORE_SRC}/scene/resources/soundbuffer.cpp
    ${GPF_CORE_SRC}/scene/resources/geometrydata.cpp
    ${GPF_CORE_SRC}/managers/taskmanager.cpp
    ${GPF_CORE_SRC}/managers/scenemanager.cpp
    ${GPF_CORE_SRC}/managers/resourcemanagerpool.cpp
    ${GPF_CORE_SRC}/managers/usereventmanager.cpp
    ${GPF_CORE_SRC}/managers/environmentmanager.cpp
    ${GPF_CORE_SRC}/managers/systemmanager.cpp
    ${GPF_CORE_SRC}/utils/orbitcamera.cpp
    ${GPF_CORE_SRC}/utils/animation.cpp
    ${GPF_CORE_SRC}/utils/splitgeometry.cpp
    ${GPF_CORE_SRC}/utils/objectloader.cpp
    ${GPF_CORE_SRC}/utils/directoryparser.cpp
    ${GPF_CORE_SRC}/utils/xmlloader.cpp
    ${GPF_CORE_SRC}/utils/animationextensions/footballanimationextension.cpp
    ${GPF_CORE_SRC}/utils/capturestate.cpp
    ${GPF_CORE_SRC}/utils/envstate.cpp
    ${GPF_CORE_SRC}/blunted.cpp
    # On-the-pitch simulation
    ${GPF_CORE_SRC}/onthepitch/officials.cpp
    ${GPF_CORE_SRC}/onthepitch/player/humanoid/humanoid_utils.cpp
    ${GPF_CORE_SRC}/onthepitch/player/humanoid/animcollection.cpp
    ${GPF_CORE_SRC}/onthepitch/player/humanoid/humanoidbase.cpp
    ${GPF_CORE_SRC}/onthepitch/player/humanoid/humanoid.cpp
    ${GPF_CORE_SRC}/onthepitch/player/playerofficial.cpp
    ${GPF_CORE_SRC}/onthepitch/player/player.cpp
    ${GPF_CORE_SRC}/onthepitch/player/playerbase.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/playercontroller.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/humancontroller.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/icontroller.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/refereecontroller.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/elizacontroller.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/strategies/special/celebration.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/strategies/strategy.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/strategies/offtheball/default_mid.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/strategies/offtheball/default_off.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/strategies/offtheball/default_def.cpp
    ${GPF_CORE_SRC}/onthepitch/player/controller/strategies/offtheball/goalie_default.cpp
    ${GPF_CORE_SRC}/onthepitch/humangamer.cpp
    ${GPF_CORE_SRC}/onthepitch/ball.cpp
    ${GPF_CORE_SRC}/onthepitch/match.cpp
    ${GPF_CORE_SRC}/onthepitch/referee.cpp
    ${GPF_CORE_SRC}/onthepitch/setpiece/setpiecelogic.cpp
    ${GPF_CORE_SRC}/onthepitch/setpiece/setpiecepresentation.cpp
    ${GPF_CORE_SRC}/onthepitch/keeper/keeperlogic.cpp
    ${GPF_CORE_SRC}/onthepitch/net/netsim.cpp
    ${GPF_CORE_SRC}/onthepitch/AIsupport/mentalimage.cpp
    ${GPF_CORE_SRC}/onthepitch/AIsupport/AIfunctions.cpp
    ${GPF_CORE_SRC}/onthepitch/team.cpp
    ${GPF_CORE_SRC}/onthepitch/teamAIcontroller.cpp
    # HID / Data / Session / Network / Context / Misc
    ${GPF_CORE_SRC}/hid/gamepad.cpp
    ${GPF_CORE_SRC}/hid/keyboard.cpp
    ${GPF_CORE_SRC}/data/matchdata.cpp
    ${GPF_CORE_SRC}/data/playerdata.cpp
    ${GPF_CORE_SRC}/data/teamdata.cpp
    ${GPF_CORE_SRC}/data/tacticschemes.cpp
    ${GPF_CORE_SRC}/session/gpf_session_state.cpp
    ${GPF_CORE_SRC}/net/matchsnapshot.cpp
    ${GPF_CORE_SRC}/net/netmatchsession.cpp
    ${GPF_CORE_SRC}/net/netbuffer.cpp
    ${GPF_CORE_SRC}/net/netdata.cpp
    ${GPF_CORE_SRC}/net/netmessages.cpp
    ${GPF_CORE_SRC}/net/netassets.cpp
    ${GPF_CORE_SRC}/net/nethiddevice.cpp
    ${GPF_CORE_SRC}/net/delayedhiddevice.cpp
    ${GPF_CORE_SRC}/net/netserver.cpp
    ${GPF_CORE_SRC}/net/netclient.cpp
    ${GPF_CORE_SRC}/gamecontext.cpp
    ${GPF_CORE_SRC}/gametask.cpp
    ${GPF_CORE_SRC}/utils.cpp
    ${GPF_CORE_SRC}/gamedefines.cpp
    ${GPF_CORE_SRC}/misc/perlin.cpp
    ${GPF_CORE_SRC}/misc/hungarian.c
)
target_include_directories(gpf_core PRIVATE ${GPF_COMMON_INCLUDES})
target_compile_definitions(gpf_core PRIVATE
    ${GPF_COMMON_DEFS}
    GAMEPLAYFOOTBALL_BUILD_HASH="${GPF_BUILD_HASH}"
)

set(GPF_RUNTIME_SOURCES
    ${CMAKE_CURRENT_SOURCE_DIR}/src/register_types.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/match_node.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/gpf_runtime_node.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/godot_audio_renderer.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/procedural_pitch.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/sqlite_query.cpp
)

add_library(open_football_gdext SHARED ${GPF_RUNTIME_SOURCES})

target_include_directories(open_football_gdext PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/sqlite
    ${GPF_COMMON_INCLUDES}
)

target_compile_definitions(open_football_gdext PRIVATE ${GPF_COMMON_DEFS})

target_link_libraries(open_football_gdext PRIVATE
    godot-cpp
    gpf_core
    sqlite3_static
    ${GPF_VCPKG}/lib/boost_filesystem-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_thread-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_atomic-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_chrono-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_date_time-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_container-vc143-mt-x64-1_92.lib
    ws2_32.lib synchronization.lib dbghelp.lib
    kernel32.lib user32.lib gdi32.lib winspool.lib shell32.lib ole32.lib oleaut32.lib
    uuid.lib comdlg32.lib advapi32.lib
)

set(GDEXT_OUTPUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../bin")
set_target_properties(open_football_gdext PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${GDEXT_OUTPUT_DIR}"
    LIBRARY_OUTPUT_DIRECTORY "${GDEXT_OUTPUT_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE "${GDEXT_OUTPUT_DIR}"
    LIBRARY_OUTPUT_DIRECTORY_RELEASE "${GDEXT_OUTPUT_DIR}"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG "${GDEXT_OUTPUT_DIR}"
    LIBRARY_OUTPUT_DIRECTORY_DEBUG "${GDEXT_OUTPUT_DIR}"
)

# Temporary runtime dependencies from vcpkg (removed in ticket 07).
file(GLOB GPF_RUNTIME_DLLS "${GPF_VCPKG}/bin/*.dll")
if(GPF_RUNTIME_DLLS)
    add_custom_command(TARGET open_football_gdext POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different ${GPF_RUNTIME_DLLS}
                "$<TARGET_FILE_DIR:open_football_gdext>"
        COMMENT "Copying temporary vcpkg runtime DLLs next to the GDExtension"
    )
endif()
