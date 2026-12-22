cmake_minimum_required(VERSION 3.16)
project(open_football_gdextension LANGUAGES CXX C)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Godot API version
set(GODOTCPP_API_VERSION "4.7")
set(GODOTCPP_TARGET "template_release" CACHE STRING "godot-cpp build target")
set(GPF_BUILD_HASH "gpf-core-v1" CACHE STRING "Protocol/core compatibility tag")

# Temporary vcpkg tree until Boost/SDL3/OpenAL/sqlite3 are removed in tickets 03-07.
set(GPF_VCPKG "C:/Users/Egor/Desktop/projects/GameplayFootball-of_port/build-x64/vcpkg_installed/x64-windows" CACHE PATH "vcpkg installed tree (temporary until ticket 07)")

if(NOT EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/godot-cpp/CMakeLists.txt")
    message(FATAL_ERROR "godot-cpp submodule not found. Run: git submodule update --init --recursive")
endif()

set(GPF_CORE_SRC "${CMAKE_CURRENT_SOURCE_DIR}/gpf_core/src")
if(NOT EXISTS "${GPF_CORE_SRC}/blunted.cpp")
    message(FATAL_ERROR "Vendored gpf_core sources not found in ${GPF_CORE_SRC}")
endif()

# Match dynamic MSVC runtime (/MD).
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
add_subdirectory(godot-cpp)

set(GPF_COMMON_INCLUDES
    ${GPF_CORE_SRC}
    ${GPF_VCPKG}/include
    ${GPF_VCPKG}/include/AL
)

set(GPF_COMMON_DEFS
    WIN32 _WINDOWS _MBCS NOMINMAX
    BOOST_FILESYSTEM_NO_LIB BOOST_FILESYSTEM_DYN_LINK=1
    BOOST_THREAD_NO_LIB BOOST_THREAD_DYN_LINK BOOST_THREAD_USE_DLL
    BOOST_ATOMIC_NO_LIB BOOST_ATOMIC_DYN_LINK
    BOOST_CHRONO_NO_LIB BOOST_CHRONO_DYN_LINK
    BOOST_CONTAINER_NO_LIB BOOST_CONTAINER_DYN_LINK
    BOOST_DATE_TIME_NO_LIB BOOST_DATE_TIME_DYN_LINK
)

function(gpf_configure_static target)
    target_include_directories(${target} PRIVATE ${GPF_COMMON_INCLUDES})
    target_compile_definitions(${target} PRIVATE ${GPF_COMMON_DEFS})
endfunction()

add_library(blunted2 STATIC
    ${GPF_CORE_SRC}/base/log.cpp
    ${GPF_CORE_SRC}/base/sdl_surface.cpp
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
    ${GPF_CORE_SRC}/systems/isystemtask.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_object.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_task.cpp
    ${GPF_CORE_SRC}/systems/graphics/objects/graphics_geometry.cpp
    ${GPF_CORE_SRC}/systems/graphics/objects/graphics_camera.cpp
    ${GPF_CORE_SRC}/systems/graphics/objects/graphics_light.cpp
    ${GPF_CORE_SRC}/systems/graphics/objects/graphics_overlay2d.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_scene.cpp
    ${GPF_CORE_SRC}/systems/graphics/resources/vertexbuffer.cpp
    ${GPF_CORE_SRC}/systems/graphics/resources/texture.cpp
    ${GPF_CORE_SRC}/systems/graphics/rendering/r3d_messages.cpp
    ${GPF_CORE_SRC}/systems/graphics/rendering/opengl_renderer3d.cpp
    ${GPF_CORE_SRC}/systems/graphics/graphics_system.cpp
    ${GPF_CORE_SRC}/systems/audio/audio_system.cpp
    ${GPF_CORE_SRC}/systems/audio/audio_scene.cpp
    ${GPF_CORE_SRC}/systems/audio/objects/audio_audioreceiver.cpp
    ${GPF_CORE_SRC}/systems/audio/objects/audio_sound.cpp
    ${GPF_CORE_SRC}/systems/audio/resources/audio_soundbuffer.cpp
    ${GPF_CORE_SRC}/systems/audio/rendering/openal_renderer.cpp
    ${GPF_CORE_SRC}/systems/audio/rendering/audio_messages.cpp
    ${GPF_CORE_SRC}/systems/audio/audio_object.cpp
    ${GPF_CORE_SRC}/loaders/imageloader.cpp
    ${GPF_CORE_SRC}/loaders/aseloader.cpp
    ${GPF_CORE_SRC}/loaders/wavloader.cpp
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
    ${GPF_CORE_SRC}/scene/objects/image2d.cpp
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
    ${GPF_CORE_SRC}/utils/database.cpp
    ${GPF_CORE_SRC}/utils/text2d.cpp
    ${GPF_CORE_SRC}/utils/orbitcamera.cpp
    ${GPF_CORE_SRC}/utils/animation.cpp
    ${GPF_CORE_SRC}/utils/splitgeometry.cpp
    ${GPF_CORE_SRC}/utils/objectloader.cpp
    ${GPF_CORE_SRC}/utils/directoryparser.cpp
    ${GPF_CORE_SRC}/utils/threadhud.cpp
    ${GPF_CORE_SRC}/utils/xmlloader.cpp
    ${GPF_CORE_SRC}/utils/animationextensions/footballanimationextension.cpp
    ${GPF_CORE_SRC}/utils/console.cpp
    ${GPF_CORE_SRC}/utils/capturestate.cpp
    ${GPF_CORE_SRC}/utils/envstate.cpp
    ${GPF_CORE_SRC}/utils/gui2/style.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/caption.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/menu.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/editline.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/button.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/image.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/grid.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/root.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/iconselector.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/frame.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/filebrowser.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/scrollbar.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/capturekey.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/text.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/slider.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/dialog.cpp
    ${GPF_CORE_SRC}/utils/gui2/widgets/pulldown.cpp
    ${GPF_CORE_SRC}/utils/gui2/events.cpp
    ${GPF_CORE_SRC}/utils/gui2/view.cpp
    ${GPF_CORE_SRC}/utils/gui2/windowmanager.cpp
    ${GPF_CORE_SRC}/utils/gui2/guitask.cpp
    ${GPF_CORE_SRC}/utils/gui2/page.cpp
    ${GPF_CORE_SRC}/blunted.cpp
)
gpf_configure_static(blunted2)

add_library(leaguelib STATIC ${GPF_CORE_SRC}/league/leaguecode.cpp)
gpf_configure_static(leaguelib)

add_library(gamelib STATIC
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
    ${GPF_CORE_SRC}/onthepitch/proceduralpitch.cpp
    ${GPF_CORE_SRC}/onthepitch/team.cpp
    ${GPF_CORE_SRC}/onthepitch/teamAIcontroller.cpp
    ${GPF_CORE_SRC}/net/matchsnapshot.cpp
    ${GPF_CORE_SRC}/net/netmatchsession.cpp
)
gpf_configure_static(gamelib)

add_library(hidlib STATIC
    ${GPF_CORE_SRC}/hid/gamepad.cpp
    ${GPF_CORE_SRC}/hid/keyboard.cpp
)
gpf_configure_static(hidlib)

add_library(menulib STATIC
    ${GPF_CORE_SRC}/menu/credits.cpp
    ${GPF_CORE_SRC}/menu/league/league_system.cpp
    ${GPF_CORE_SRC}/menu/league/league_team.cpp
    ${GPF_CORE_SRC}/menu/league/league_management.cpp
    ${GPF_CORE_SRC}/menu/league/league.cpp
    ${GPF_CORE_SRC}/menu/league/league_calendar.cpp
    ${GPF_CORE_SRC}/menu/league/league_inbox.cpp
    ${GPF_CORE_SRC}/menu/league/league_forward.cpp
    ${GPF_CORE_SRC}/menu/league/league_standings.cpp
    ${GPF_CORE_SRC}/menu/gameplan.cpp
    ${GPF_CORE_SRC}/menu/tacticschemes.cpp
    ${GPF_CORE_SRC}/menu/widgets/planmap.cpp
    ${GPF_CORE_SRC}/menu/widgets/gameplansubmenu.cpp
    ${GPF_CORE_SRC}/menu/startmatch/teamselect.cpp
    ${GPF_CORE_SRC}/menu/startmatch/loadingmatch.cpp
    ${GPF_CORE_SRC}/menu/startmatch/matchoptions.cpp
    ${GPF_CORE_SRC}/menu/startmatch/prematch.cpp
    ${GPF_CORE_SRC}/menu/startmatch/prematchcaptain.cpp
    ${GPF_CORE_SRC}/menu/visualoptions.cpp
    ${GPF_CORE_SRC}/menu/pagefactory.cpp
    ${GPF_CORE_SRC}/menu/menutask.cpp
    ${GPF_CORE_SRC}/menu/cameramenu.cpp
    ${GPF_CORE_SRC}/menu/menuscene.cpp
    ${GPF_CORE_SRC}/menu/sideselect.cpp
    ${GPF_CORE_SRC}/menu/mainmenu.cpp
    ${GPF_CORE_SRC}/menu/network/network.cpp
    ${GPF_CORE_SRC}/menu/network/networklobby.cpp
    ${GPF_CORE_SRC}/menu/network/networkmatchoptions.cpp
    ${GPF_CORE_SRC}/menu/ingame/radar.cpp
    ${GPF_CORE_SRC}/menu/ingame/tacticsdebug.cpp
    ${GPF_CORE_SRC}/menu/ingame/gamepage.cpp
    ${GPF_CORE_SRC}/menu/ingame/setpiecetaker.cpp
    ${GPF_CORE_SRC}/menu/ingame/replaymenu.cpp
    ${GPF_CORE_SRC}/menu/ingame/gameover.cpp
    ${GPF_CORE_SRC}/menu/ingame/phasemenu.cpp
    ${GPF_CORE_SRC}/menu/ingame/ingame.cpp
    ${GPF_CORE_SRC}/menu/ingame/scoreboard.cpp
    ${GPF_CORE_SRC}/menu/ingame/playerhud.cpp
    ${GPF_CORE_SRC}/menu/settings.cpp
)
gpf_configure_static(menulib)

add_library(datalib STATIC
    ${GPF_CORE_SRC}/data/matchdata.cpp
    ${GPF_CORE_SRC}/data/playerdata.cpp
    ${GPF_CORE_SRC}/data/teamdata.cpp
    ${GPF_CORE_SRC}/data/teamcatalog.cpp
)
gpf_configure_static(datalib)

add_library(netlib STATIC
    ${GPF_CORE_SRC}/net/netbuffer.cpp
    ${GPF_CORE_SRC}/net/netdata.cpp
    ${GPF_CORE_SRC}/net/netmessages.cpp
    ${GPF_CORE_SRC}/net/netassets.cpp
    ${GPF_CORE_SRC}/net/nethiddevice.cpp
    ${GPF_CORE_SRC}/net/delayedhiddevice.cpp
    ${GPF_CORE_SRC}/net/netserver.cpp
    ${GPF_CORE_SRC}/net/netclient.cpp
)
gpf_configure_static(netlib)
target_compile_definitions(netlib PRIVATE GAMEPLAYFOOTBALL_BUILD_HASH="${GPF_BUILD_HASH}")

add_library(gamecontextlib STATIC ${GPF_CORE_SRC}/gamecontext.cpp)
gpf_configure_static(gamecontextlib)

set(GPF_RUNTIME_SOURCES
    ${CMAKE_CURRENT_SOURCE_DIR}/src/register_types.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/match_node.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/gpf_runtime_node.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/godot_audio_renderer.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/procedural_pitch.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/sqlite_query.cpp
    # Vendored runtime TUs not inside the static libs above.
    ${GPF_CORE_SRC}/gametask.cpp
    ${GPF_CORE_SRC}/utils.cpp
    ${GPF_CORE_SRC}/dbquery.cpp
    ${GPF_CORE_SRC}/gamedefines.cpp
    ${GPF_CORE_SRC}/misc/perlin.cpp
    ${GPF_CORE_SRC}/misc/hungarian.c
)

add_library(open_football_gdext SHARED ${GPF_RUNTIME_SOURCES})

target_include_directories(open_football_gdext PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${GPF_COMMON_INCLUDES}
)

target_compile_definitions(open_football_gdext PRIVATE ${GPF_COMMON_DEFS})

target_link_libraries(open_football_gdext PRIVATE
    godot-cpp
    gamelib
    netlib
    hidlib
    menulib
    datalib
    leaguelib
    gamecontextlib
    blunted2
    ${GPF_VCPKG}/lib/boost_filesystem-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_thread-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_atomic-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_chrono-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_date_time-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/boost_container-vc143-mt-x64-1_92.lib
    ${GPF_VCPKG}/lib/sqlite3.lib
    ${GPF_VCPKG}/lib/SDL3_image.lib
    ${GPF_VCPKG}/lib/SDL3_ttf.lib
    ${GPF_VCPKG}/lib/SDL3.lib
    ${GPF_VCPKG}/lib/OpenAL32.lib
    opengl32.lib glu32.lib ws2_32.lib synchronization.lib dbghelp.lib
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
