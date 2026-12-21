#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=14.0
export CLANG_MODULE_CACHE_PATH="$PWD/build/ModuleCache"
mkdir -p build
stage="$(mktemp -d "$PWD/build/pack.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Spatial.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp macos/Info.plist "$contents/"
python3 macos/bundle.py "$contents/Resources/Web"
if [[ ! -s build/Spatial.icns || macos/Icon.swift -nt build/Spatial.icns ]]; then
    swift macos/Icon.swift "$stage/Spatial.iconset"
    iconutil --convert icns --output build/Spatial.icns "$stage/Spatial.iconset"
fi
cp build/Spatial.icns "$contents/Resources/"
options=(-swift-version 5)
if [[ "${1:-}" == "--test" ]]; then
    options+=(-D SMOKE_TEST tests/Smoke.swift)
    cp tests/smoke.js "$contents/Resources/"
    for file in portrait.jpg sample.vrm; do
        if [[ -e "build/downloads/$file" ]]; then cp "build/downloads/$file" "$contents/Resources/Web/"; fi
    done
    sed -i '' -e '/^window.spatialModel = loadModel;/r tests/input.js' "$contents/Resources/Web/index.html"
fi
swiftc -O -module-name SpatialDesktop macos/main.swift macos/Statistics.swift "${options[@]}" -o "$contents/MacOS/Spatial"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ "${1:-}" == "--test" ]]; then
    "$contents/MacOS/Spatial"
else
    ditto "$app" build/Spatial.app
    codesign --verify --strict build/Spatial.app
    echo "완료  $PWD/build/Spatial.app"
fi
