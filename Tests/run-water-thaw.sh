#!/bin/bash
# Usage: Tests/run-water-thaw.sh [simulated seconds=180] [particle counts...]
# Example: WATER_SPEED=2 Tests/run-water-thaw.sh 180 16384 196608 1000000
# WATER_SPEED=1|2, WATER_QUALITY=auto|fast|balanced|ultra. No visible app.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -f "$work/thaw" "$work/default.metallib" "$work/water.air"; rmdir "$work"' EXIT
xcrun -sdk macosx metal -c "$root/Elements/Shaders.metal" -o "$work/water.air"
xcrun -sdk macosx metallib "$work/water.air" -o "$work/default.metallib"
swiftc -O "$root"/Elements/{MetalContext,ParticleLabArchitecture,WaterSimulationEngine}.swift \
    "$root/Tests/WaterThaw.swift" -o "$work/thaw"
NSUnbufferedIO=YES "$work/thaw" "$@"
