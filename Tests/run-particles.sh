#!/bin/bash
# Pass the path to a freshly built macOS Elements.app.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/particles"; rmdir "$work"' EXIT
swiftc -O Elements/{BoxEditor,FluidRenderer,MetalContext,MetalFluidSimulation,ParticleLabArchitecture}.swift \
    Tests/ParticleSmoke.swift -o "$work/particles"
MTL_DEBUG_LAYER=1 "$work/particles" "${1:?Supply an absolute path to Elements.app}/Contents/Resources/default.metallib"
