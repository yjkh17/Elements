#!/bin/bash
# Run in an already booted iOS Simulator. No app install or visible UI.
set -euo pipefail
device=${1:?Usage: Tests/run-water-touch.sh SIMULATOR_UDID}
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/touch" "$work/default.metallib" "$work/water.air"; rmdir "$work"' EXIT

xcrun -sdk iphonesimulator metal -target air64-apple-ios26.0-simulator -c Elements/Shaders.metal -o "$work/water.air"
xcrun -sdk iphonesimulator metallib "$work/water.air" -o "$work/default.metallib"
xcrun -sdk iphonesimulator swiftc -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-ios26.0-simulator" \
    Elements/{WaterView,WaterControlsView,WaterTouchControls,MetalView,WaterSimulationEngine,MetalContext,HUDComponents,ParticleLabArchitecture,SimulatorShortcuts}.swift \
    Tests/WaterTouchInput.swift -o "$work/touch"
xcrun simctl spawn "$device" "$work/touch"
