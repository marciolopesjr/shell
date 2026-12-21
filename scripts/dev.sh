#!/usr/bin/env bash
# Fast development loop for the shell.
#
# Run it from your normal shell — no flags, no dev shell to enter first:
#
#     scripts/dev.sh
#
# If qs is not available yet it re-execs itself inside the flake dev shell,
# which provides qs, clang, ccache and the Qt deps. It then builds the C++
# plugin incrementally into ./build (the first run is the slow one; later
# runs only rebuild what changed), stops the installed shell service and
# runs the shell straight from the working tree. The dev copy of shell.qml
# keeps settings.watchFiles enabled, so every QML save reloads the shell in
# about a second without compiling anything. The installed service is
# restored when this script exits, including when the terminal that runs it
# is closed.

set -euo pipefail

cd "$(dirname "$0")/.."

# Lets ccache cache compilations that use CMake's precompiled headers.
export CCACHE_SLOPPINESS="${CCACHE_SLOPPINESS:+$CCACHE_SLOPPINESS,}pch_defines,time_macros"

if ! command -v qs >/dev/null; then
    if [[ -n "${CAELESTIA_DEV_IN_SHELL:-}" ]]; then
        echo "error: qs not found inside the dev shell" >&2
        exit 1
    fi
    export CAELESTIA_DEV_IN_SHELL=1
    exec nix --extra-experimental-features "nix-command flakes" develop -c "$0"
fi

# Incremental build of the C++ plugin and compiled QML modules.
if ! cmake --build build --target help >/dev/null 2>&1; then
    args=(-DCMAKE_CXX_COMPILER=clang++)
    if command -v ccache >/dev/null; then
        args+=(-DCMAKE_CXX_COMPILER_LAUNCHER=ccache)
    fi
    args+=(
        -DCMAKE_BUILD_TYPE=RelWithDebInfo
        -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
        -DDISTRIBUTOR=dev
        -DCAELESTIA_TEST_TRS=ON
    )
    cmake -B build -G Ninja "${args[@]}"
fi
cmake --build build

export CAELESTIA_LIB_DIR="$PWD/build/lib"
export QML2_IMPORT_PATH="$PWD/build/qml${QML2_IMPORT_PATH:+:$QML2_IMPORT_PATH}"
export QS_ICON_THEME="${QS_ICON_THEME:-breeze-dark}"
export QT_IMAGEIO_MAXALLOC="${QT_IMAGEIO_MAXALLOC:-0}"

# Stop whichever installed shell service is running so the dev instance does
# not stack on top of it; the same unit is restarted on exit.
dev_unit=""
for unit in caelestia.service caelestia-shell.service; do
    if systemctl --user is-active --quiet "$unit"; then
        dev_unit="$unit"
        break
    fi
done
if [[ -n "$dev_unit" ]]; then
    systemctl --user stop "$dev_unit"
fi

# Closing the terminal sends SIGHUP, and bash does not run an EXIT trap for
# signals it does not catch, which used to leave the session with no shell at
# all. Catch the signals too so the installed service always comes back.
on_exit() {
    local status=$?
    trap - EXIT INT TERM HUP

    if [[ -n "$dev_unit" ]]; then
        systemctl --user start "$dev_unit" ||
            echo "warning: failed to restart $dev_unit" >&2
    fi
    exit "$status"
}

trap on_exit EXIT INT TERM HUP

# Non-NixOS hosts need the same nix GL wrapper the installed service uses.
gl_wrapper=""
for candidate in nixGLIntel nixGL; do
    if command -v "$candidate" >/dev/null; then
        gl_wrapper="$candidate"
        break
    fi
done
if [[ -z "$gl_wrapper" ]]; then
    gl_wrapper="$(ls -d /nix/store/*-nixGLIntel/bin/nixGLIntel 2>/dev/null | head -n1)"
fi

if [[ -n "$gl_wrapper" ]]; then
    "$gl_wrapper" qs -p "$PWD"
else
    qs -p "$PWD"
fi
