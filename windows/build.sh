#!/bin/bash
# Cross-compiles FlowSwitch.exe on macOS with mingw-w64 (brew install mingw-w64).
# Output: build/FlowSwitch.exe (x64; also runs on Windows on ARM via emulation).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build icons

# Icons (regenerated when the drawing code changes)
if [[ ! -f icons/app.ico || icons/make_ico.swift -nt icons/app.ico || ../mac/Sources/MenuIcon.swift -nt icons/app.ico \
      || ../mac/icon/make_icon.swift -nt icons/app.ico ]]; then
    TMP=$(mktemp -d)
    swiftc -O ../mac/icon/make_icon.swift -o "$TMP/make_icon"
    mkdir -p "$TMP/ico"
    cp icons/make_ico.swift "$TMP/ico/main.swift"
    swiftc -O -swift-version 5 "$TMP/ico/main.swift" ../mac/Sources/MenuIcon.swift -o "$TMP/make_ico"
    "$TMP/make_ico" "$(pwd)/icons" "$TMP/make_icon"
    rm -rf "$TMP"
fi

CC=x86_64-w64-mingw32-gcc
WINDRES=x86_64-w64-mingw32-windres

(cd src && $WINDRES flowswitch.rc -O coff -o ../build/flowswitch.res)
$CC -O2 -s -Wall -Wextra -Wno-missing-field-initializers -municode -mwindows -static \
    src/flowswitch.c src/update.c build/flowswitch.res \
    -lsetupapi -lhid -luser32 -lshell32 -ladvapi32 -lwinhttp -lbcrypt \
    -o build/FlowSwitch.exe

ls -la build/FlowSwitch.exe
shasum -a 256 build/FlowSwitch.exe
