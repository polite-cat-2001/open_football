cmake_minimum_required(VERSION 3.16)
project(open_football_gdextension LANGUAGES CXX C)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Godot API version
set(GODOTCPP_API_VERSION "4.7")
set(GODOTCPP_TARGET "template_release" CACHE STRING "godot-cpp build target")
set(GPF_BUILD_HASH "gpf-core-v1" CACHE STRING "Protocol/core compatibility tag")

if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/godot-cpp/CMakeLists.txt")
    message(FATAL_ERROR "godot-cpp submodule not found. Run: git submodule update --init --recursive")
endif()

set(GPF_CORE_SRC "${CMAKE_CURRENT_SOURCE_DIR}/gpf_core/src")
if(NOT EXISTS "${GPF_CORE_SRC}/blunted.cpp")
    message(FATAL_ERROR "Vendored gpf_core sources not found in ${GPF_CORE_SRC}")
endif()

# Position-independent code for static libraries linked into shared extensions on Unix/Android.
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# Match dynamic MSVC runtime (/MD) and keep C++ exceptions enabled across
# godot-cpp, gpf_core, standalone Asio, and open_football_gdext (uniform ABI).
if(MSVC)
    set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
endif()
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
)

set(GPF_COMMON_DEFS
    ASIO_STANDALONE
)
if(WIN32)
    list(APPEND GPF_COMMON_DEFS NOMINMAX _WIN32_WINNT=0x0601)
endif()

# Unified static core library (blunted2 + onthepitch + net + hid + data + session + gamecontext + misc).
add_library(gpf_core STATIC
    # Base / math / geometry
    ${GPF_CORE_SRC}/base/log.cpp
    ${GPF_CORE_SRC}/base/sha1.cpp
    ${GPF_CORE_SRC}/base/utils.cpp
    ${GPF_CORE_SRC}/base/vfs.cpp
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
    ${GPF_CORE_SRC}/onthepitch/player/keeper_v2/keeper_v2_clips.cpp
    ${GPF_CORE_SRC}/onthepitch/player/keeper_v2/keeper_v2_brain.cpp
    ${GPF_CORE_SRC}/onthepitch/player/keeper_v2/keeper_v2_motor.cpp
    ${GPF_CORE_SRC}/onthepitch/player/keeper_v2/keeper_v2_ik.cpp
    ${GPF_CORE_SRC}/onthepitch/player/keeper_v2/keeper_v2_contact.cpp
    ${GPF_CORE_SRC}/onthepitch/player/keeper_v2/keeper_v2_controller.cpp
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
    ${GPF_CORE_SRC}/onthepitch/net/box_net_sim.cpp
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
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(gpf_core PRIVATE $<$<CONFIG:Release>:-O3> -fPIC)
endif()

set(GPF_RUNTIME_SOURCES
    ${CMAKE_CURRENT_SOURCE_DIR}/src/register_types.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/match_node.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/gpf_runtime_node.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/gpf_vfs_godot.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/godot_audio_renderer.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/procedural_pitch.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/sqlite_query.cpp
)

if(IOS)
    add_library(open_football_gdext STATIC ${GPF_RUNTIME_SOURCES})
else()
    add_library(open_football_gdext SHARED ${GPF_RUNTIME_SOURCES})
endif()

target_include_directories(open_football_gdext PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${CMAKE_CURRENT_SOURCE_DIR}/thirdparty/sqlite
    ${GPF_COMMON_INCLUDES}
)

target_compile_definitions(open_football_gdext PRIVATE ${GPF_COMMON_DEFS})
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(open_football_gdext PRIVATE $<$<CONFIG:Release>:-O3> -fPIC)
endif()

target_link_libraries(open_football_gdext PRIVATE
    godot-cpp
    gpf_core
    sqlite3_static
)
if(WIN32)
    target_link_libraries(open_football_gdext PRIVATE
        ws2_32
        mswsock
    )
elseif(ANDROID)
    target_link_libraries(open_football_gdext PRIVATE log)
elseif(UNIX AND NOT APPLE)
    target_link_libraries(open_football_gdext PRIVATE pthread dl)
endif()

if(IOS)
    add_custom_target(open_football_gdext_ios_merged ALL
        COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_BINARY_DIR}/merged"
        COMMAND libtool -static -o "${CMAKE_BINARY_DIR}/merged/libopen_football_gdext.a"
            $<TARGET_FILE:open_football_gdext>
            $<TARGET_FILE:gpf_core>
            $<TARGET_FILE:sqlite3_static>
            $<TARGET_FILE:godot-cpp>
        DEPENDS open_football_gdext gpf_core sqlite3_static godot-cpp
        COMMENT "Merging iOS static libraries into merged/libopen_football_gdext.a"
    )
else()
    if(WIN32)
        set(GDEXT_OUTPUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../bin/windows")
    elseif(ANDROID)
        set(GDEXT_OUTPUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../bin/android")
        set_target_properties(open_football_gdext PROPERTIES OUTPUT_NAME "open_football_gdext.arm64")
    elseif(APPLE)
        set(GDEXT_OUTPUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../bin/macos")
    else()
        set(GDEXT_OUTPUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../bin/linux")
    endif()

    set_target_properties(open_football_gdext PROPERTIES
        RUNTIME_OUTPUT_DIRECTORY "${GDEXT_OUTPUT_DIR}"
        LIBRARY_OUTPUT_DIRECTORY "${GDEXT_OUTPUT_DIR}"
        RUNTIME_OUTPUT_DIRECTORY_RELEASE "${GDEXT_OUTPUT_DIR}"
        LIBRARY_OUTPUT_DIRECTORY_RELEASE "${GDEXT_OUTPUT_DIR}"
        RUNTIME_OUTPUT_DIRECTORY_DEBUG "${GDEXT_OUTPUT_DIR}"
        LIBRARY_OUTPUT_DIRECTORY_DEBUG "${GDEXT_OUTPUT_DIR}"
    )
endif()
