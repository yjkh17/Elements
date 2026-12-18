#!/bin/bash
# Headless full-resolution Fluid benchmark. Arguments: duration in seconds, particle target.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/FluidRenderer.swift" "$work/bench" "$work/default.metallib" "$work/fluid.air"; rmdir "$work"' EXIT
xcrun -sdk macosx metal -c Elements/FluidShaders.metal -o "$work/fluid.air"
xcrun -sdk macosx metallib "$work/fluid.air" -o "$work/default.metallib"
cat Elements/FluidRenderer.swift Tests/SurfaceGap.swift > "$work/FluidRenderer.swift"
swiftc -O "$work/FluidRenderer.swift" Elements/{BoxEditor,MetalContext,MetalFluidSimulation,ParticleLabArchitecture}.swift \
    Tests/FluidBenchmark.swift -o "$work/bench"
NSUnbufferedIO=YES "$work/bench" "$@"
