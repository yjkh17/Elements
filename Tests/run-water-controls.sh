#!/bin/bash
# Mac only. Runs the native Water controls in an offscreen AppKit host.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/controls" "$work/default.metallib" "$work/water.air"; rmdir "$work"' EXIT
xcrun -sdk macosx metal -c Elements/Shaders.metal -o "$work/water.air"
xcrun -sdk macosx metallib "$work/water.air" -o "$work/default.metallib"
swiftc -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility \
    -target "$(uname -m)-apple-macosx26.2" \
    Elements/{WaterView,WaterControlsView,WaterMacControls,MetalView,WaterSimulationEngine,MetalContext,HUDComponents,ParticleLabArchitecture,SimulatorShortcuts}.swift \
    Tests/WaterControls.swift -o "$work/controls"
"$work/controls"
