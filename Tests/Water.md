# Testing Water on a Mac

Water uses the 2D solver in `WaterSimulationEngine.swift` and `Shaders.metal`. Fluid and Sand use a separate 3D solver. The Water scripts compile their own tools in a temporary directory with the selected Xcode toolchain. They leave the desktop clear.

## Mac controls

Drag on the water to use the selected tool. The inspector stays open while you work. Pinch or turn the mouse wheel to zoom around the pointer. Scroll on the trackpad or drag with the right mouse button to pan.

| Keys | Action |
|---|---|
| ⌘1, ⌘2, ⌘3, ⌘4 | Load Pool, Dam break, Splash or Random and fit the view |
| 1, 2, 3 | Apply Calm, Dynamic or Crystal to the current water |
| O, P, W, S, F, T | Select Obstacle, Push, Pour, Swirl, Freeze or Heat |
| [ and ] | Shrink or enlarge the brush. Pour has a fixed nozzle and adjustable speed. |
| Space, R | Pause or resume, restart the current scene |
| E | Reset and edit the starting area. Drag a corner to resize. Press Space to run or E to finish paused. |
| I, L, K | Toggle the inspector, open Display, open Solver |
| G, 0 | Toggle gravity, reset the camera |
| H or double-click | Hide or restore controls |

## Automated checks

Run the following commands from the project root.

```sh
MTL_DEBUG_LAYER=1 Tests/benchmark-water.sh smoke
MTL_DEBUG_LAYER=1 Tests/run-water-pressure.sh
MTL_DEBUG_LAYER=1 Tests/run-water-controls.sh
Tests/benchmark-water.sh 240 196608
Tests/benchmark-water.sh 240 1000000
WATER_SCENE=splash WATER_QUALITY=ultra Tests/benchmark-water.sh 240 196608 /tmp/water-frames
```

- The smoke test reads back the GPU particle buffer after tool interactions, buffer growth, pause and resume, resizing, freezing, evaporation, condensation, and scene restarts.
- The pressure test compares RMS velocity divergence before and after projection, checks wall and obstacle velocities, and runs repeated solves with the previous pressure as a starting point. It turns off density correction to give the solver a target divergence of zero.
- The controls test hosts the real SwiftUI view in a hidden AppKit window. It exercises scene changes, tool shortcuts, hover radius, inspector hit testing, cursor coordinates, zoom and pan. The display link is stopped during these checks.
- The benchmark accepts a frame count, a particle target, and an optional directory for full-size PNGs. Choose a scene with `WATER_SCENE=pool|dam|splash|random`, a display mode with `WATER_MODE=liquid|particles|pixels`, and solver quality with `WATER_QUALITY=auto|fast|balanced|ultra`. Counts round to the nearest 512, up to 1,000,000.

## Apple M3 results on December 18, 2026

These measurements used a 2048 × 1584 offscreen Liquid render target, Pool, Dynamic, 1× volume, and 240 simulated frames. Both versions used the same initial box and nominal particle spacing at each count. Timing excludes ten warmup frames, readbacks, and PNG encoding. Each frame includes simulation, rendering and a wait for the GPU. The app requests 60 displayed frames per second. The offscreen test does not measure presentation.

| Actual particles | Quality | Old → new physics grid | Old → new offscreen FPS | New GPU median / p95 | Old → new close pairs at frame 240 |
|---:|:---|:---|---:|---:|---:|
| 39,936 | Ultra | 374×289 → 173×134 | 175.68 → 452.94 | 1.66 / 2.80 ms | 142,026 → 0 |
| 200,192 | Balanced | 835×646 → 387×300 | 28.00 → 116.36 | 7.88 / 9.33 ms | 620,658 → 3 |
| 1,000,000 | Fast | 1865×1443 → 431×334 | 3.23 → 38.81 | 25.67 / 28.51 ms | ≥20,000,000 → 332 |

The new Mac default of 196,608 particles used Balanced and a 384×297 physics grid. It measured 117.19 offscreen FPS, with 7.87 ms median and 9.27 ms p95 GPU time. A separate check using the Release app’s compiled Metal library also passed. The smaller grid groups several particles per pressure cell. The surface is reconstructed directly from the particles and shaded at display resolution.

A close pair has a center distance below half the initial particle spacing. The counter stops after reaching 20 times the particle count. At one million particles, the new simulation recorded 259,875 close pairs during impact at frame 30 and 332 at frame 240. This measures clustering at a particular instant. Results vary with GPU scheduling and other workloads. The ice, vapor, and light scattering models are interactive approximations.
