#!/bin/bash
# Usage: Tests/benchmark-water.sh [frames=240] [target=40000] [PNG directory]
# Or Tests/benchmark-water.sh smoke for thermal, interaction and pause checks.
# Or Tests/benchmark-water.sh thermal [PNG directory] for heat transfer and ice fracture.
# Or Tests/benchmark-water.sh ice for resting, falling, weakening and floating ice.
# Or Tests/benchmark-water.sh sand for sediment and water coupling checks.
# Or Tests/benchmark-water.sh terrain [PNG directory] for River and the terrain brush.
# WATER_SCENE=pool|river|dam|splash|random, WATER_MODE=liquid|particles|pixels,
# WATER_QUALITY=auto|fast|balanced|ultra. No app, window or display link.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -f "$work/bench" "$work/default.metallib" "$work/water.air"; rmdir "$work"' EXIT
xcrun -sdk macosx metal -c "$root/Elements/Shaders.metal" -o "$work/water.air"
xcrun -sdk macosx metallib "$work/water.air" -o "$work/default.metallib"
swiftc -O "$root"/Elements/{MetalContext,ParticleLabArchitecture,WaterSimulationEngine}.swift \
    "$root/Tests/WaterBenchmark.swift" -o "$work/bench"
NSUnbufferedIO=YES "$work/bench" "$@"
