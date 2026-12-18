#!/bin/bash
# Read back the Water solver's staggered velocity field without starting an app.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work"/{Pressure.swift,pressure,default.metallib,water.air}; rmdir "$work"' EXIT
xcrun -sdk macosx metal -c Elements/Shaders.metal -o "$work/water.air"
xcrun -sdk macosx metallib "$work/water.air" -o "$work/default.metallib"
cat Elements/WaterSimulationEngine.swift Tests/WaterPressure.swift > "$work/Pressure.swift"
swiftc -O -parse-as-library "$work/Pressure.swift" Elements/{MetalContext,ParticleLabArchitecture}.swift -o "$work/pressure"
NSUnbufferedIO=YES "$work/pressure"
