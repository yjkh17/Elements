# Testing Water on Mac and iOS

Water uses the 2D solver in `WaterSimulationEngine.swift` and `Shaders.metal`, including the grains added with Water’s Sand tool. Fluid and the standalone Sand simulator use a separate 3D solver. The Water scripts compile their own tools in a temporary directory with the selected Xcode toolchain. They leave the desktop clear.

## iPhone controls

Open Water from the Elements home screen. The pool starts in Liquid mode. Choose one of the four illustrated scenes to restart with a new layout. Tap Edit to reposition and resize the starting water. Play starts it moving, while Done keeps it paused.

- Hold or drag with one finger to use the selected tool. A second finger stops drawing and starts camera control. Pinch to zoom and drag with two fingers to pan.
- Double-tap the canvas to hide or restore the controls. Use the zoom badge to fit the tank again.
- Tap the sliders icon for Water, Display and Solver. The uncovered water stays interactive. The Pour and Sand nozzles have fixed sizes. Pour adjusts water speed and Sand adjusts the grain rate. The Tilt to steer switch uses the accelerometer on a real device.
- The Solver particle slider stages a new starting count. Choose Restart to apply, or reload a scene.
- Choose Crystal or enable Hydrogen bonding in Water. Bond strength controls a short-range attraction between liquid particles. Local heating weakens it, and compressed pairs repel. This is a visual approximation of cohesion.

Run `Tests/run-water-touch.sh <simulator-UDID>` on a Mac with a booted iOS simulator. It runs without opening an app window. It supplies touch positions to the canvas input code, tests camera anchoring and cancellation, and checks the orientation transform with synthetic gravity vectors. It does not inject hardware touch events or sample real motion sensors.

### Sand in Water

1. Choose Sand beside Pour. Hold above the water for two seconds, then release. The grains sink, displace water and settle into a mound. The tool row moves up so the tank floor stays visible.
2. Drag Swirl or Push through the mound to lift grains into the current. Try rotating the phone while paused to check that the grains stay in the tank.
3. Tap the selected Sand tool again to adjust pour rate and friction. A lower friction setting lets grains slide farther. Clear sand removes just the grains. Restart and scene changes reset both populations.

Sand uses the starting water particle radius with ±8% variation. In Solver, increase Starting particles and choose Restart to apply for finer grains. With the same starting area, quadrupling the count approximately halves both diameters. Water expansion leaves solid grains unchanged.

The default rate is 600 grains per simulated second. Sand has its own budget of up to 8,192 grains. At low counts, the larger grains reduce the limit to leave room for water. The solver approximates submerged drag and buoyancy, transfers momentum to the water grid, and accounts for displaced volume during pressure projection. It uses disk contacts with friction to support the bed.

## Mac controls

Drag on the water to use the selected tool. The inspector stays open while you work. Pinch or turn the mouse wheel to zoom around the pointer. Scroll on the trackpad or drag with the right mouse button to pan.

| Keys | Action |
|---|---|
| ⌘1, ⌘2, ⌘3, ⌘4, ⌘5 | Load Pool, Dam break, Splash, Random or River and fit the view |
| 1, 2, 3 | Apply Calm, Dynamic or Crystal to the current water |
| O, P, W, A, S, F, T | Select Obstacle, Push, Pour, Sand, Swirl, Freeze or Heat |
| B, ⌥-drag | Select Terrain, temporarily reverse Raise and Carve |
| [ and ] | Shrink or enlarge the brush for tools with adjustable size |
| Space, R | Pause or resume, restart the current scene |
| E | Reset and edit the starting area. Drag a corner to resize. Press Space to run or E to finish paused. |
| I, L, K | Toggle the inspector, open Display, open Solver |
| M | Toggle the temperature map |
| G, 0 | Toggle gravity, reset the camera |
| H or double-click | Hide or restore controls |

### Heat transfer and ice fracture on Mac

Press M to show local temperatures. Open Display with L for the color scale. In a settled pool, press T and briefly heat the bottom. Heat spreads beyond the brush, even with gravity off. With gravity on, warm water rises before it boils. Keep heating to form bubbles that release steam at the surface. Set Temperature to 20 °C to watch the steam condense.

Press F and hold below the waterline to freeze a patch, or lower Temperature to watch freezing spread inward from exposed edges. Warm the bath to see the outer layer melt first. Cut through a sheet with Heat, hold Push (P) against it, or drop it from high in the tank. A melted gap separates the pieces. Sustained pressure and hard impacts can crack ice into independently moving shards.

For a slow thaw, load Pool, set Temperature to −30 °C and press R. After the block lands, raise Temperature to +1 °C without restarting. The edges should warm first. At 0 °C the ice absorbs more energy as it melts. Watch the cracks spread along weakened grain boundaries in Liquid view. Smaller pieces should break off, rotate and float. M toggles between Liquid shading and the temperature map.

The solver estimates the liquid surface beside each piece and applies buoyancy to the submerged part. The shape of that area determines the turning force. A 2D section of a floating sheet should settle roughly nine-tenths submerged. Splashing, uneven terrain and tightly packed fragments can affect the waterline estimate. Heat transfer and phase changes use accelerated rates and a fixed 100 °C boiling point. Grain boundaries, impacts and stress approximate fracture. Thermal and fracture calculations add GPU work until the scene resets.

### River and erosion on Mac

Press ⌘5 to release water from a high shelf. Watch the current cut into the banks and carry brown silt into the lower basin. Fresh deposits appear as lighter sand over darker rock. The tank is closed, so the initial surge gradually settles. Add water with W or stir it with S to keep the bed changing.

Select Terrain with B in any scene. Drag the surface to a desired height, or hold Option while dragging to carve a channel. Space pauses the flow while you sculpt. Press B again for brush size, Raise or Carve, erosion rate and Clear terrain. A rate of zero locks the bed. Clear terrain removes the ground and suspended soil while keeping water and individually poured grains. Restart restores the scene's original bed and discards brush edits.

The side view uses 512 columns, each with one surface height and a suspended sediment load. The solver measures flow just above the ground, transfers soil between adjacent columns, and lets steep wet banks slump. Overhangs and tunnels are outside this model.

## Automated checks

Run the following commands from the project root.

```sh
MTL_DEBUG_LAYER=1 Tests/benchmark-water.sh smoke
MTL_DEBUG_LAYER=1 Tests/benchmark-water.sh thermal /tmp/water-thermal
MTL_DEBUG_LAYER=1 Tests/benchmark-water.sh ice
Tests/run-water-thaw.sh 120 16384 196608 1000000
MTL_DEBUG_LAYER=1 Tests/benchmark-water.sh sand
MTL_DEBUG_LAYER=1 Tests/benchmark-water.sh terrain /tmp/river-frames
MTL_DEBUG_LAYER=1 Tests/run-water-pressure.sh
MTL_DEBUG_LAYER=1 Tests/run-water-controls.sh
Tests/benchmark-water.sh 240 196608
WATER_SCENE=river Tests/benchmark-water.sh 240 196608
Tests/benchmark-water.sh 240 1000000
WATER_SCENE=splash WATER_QUALITY=ultra Tests/benchmark-water.sh 240 196608 /tmp/water-frames
```

- The smoke test reads back the GPU particle buffer after tool interactions, buffer growth, pause and resume, resizing and scene restarts. It checks ice with gravity off, falling and impact, melting, the 100 °C plateau, bubbles under steam, eventual vaporization and condensation.
- The thermal test checks heat spread and balance, convection below boiling, freezing and melting fronts, separation after melting, pressure and impact fractures, independent shard motion, and the paused temperature map in all display modes. The PNG directory is optional.
- The ice test measures drift for ten seconds on a dry floor, checks a warm block in free fall and compares fracture times under the same Push load at −30 and −0.5 °C. It follows marked particles in an inclined ice patch as it rises, rotates and settles in water.
- The longer thaw comparison runs the same Pool scene at each requested count, with no rendering. It holds −30 °C for five seconds and then applies +1 °C for the requested number of simulated seconds. It reports the central displacement, first liquid sample, estimated half-melt time and number of pieces containing at least 0.1% of the original particles. With automatic quality and at least 16,384 particles, it checks for excessive drift and premature breakup. A run of 120 seconds or longer also checks fragmentation and complete melting. Half-melt times should agree within ten simulated seconds. Use the same speed and tank dimensions when comparing counts.
- The sand test compares the water level with a water-only run of the same duration. It checks grain emission, settling, mound shape, Push, all three display modes, pause, rotation, clearing, the full grain budget, and restart. It also compares GPU grain radii to water radii at five starting counts from 512 to 1,000,000.
- The terrain test checks erosion and downstream deposits, conservation of bed plus suspended soil, water and sand contact, zero erosion, paused strokes, restart, resize and clear. The PNG directory is optional.
- The pressure test compares RMS velocity divergence before and after projection, checks wall and obstacle velocities, and runs repeated solves with the previous pressure as a starting point. It turns off density correction to give the solver a target divergence of zero. It also compares the single-threadgroup solver with separate red and black passes on an odd-width grid at each quality level.
- The controls test hosts the real SwiftUI view in a hidden AppKit window. It exercises scene changes, tool shortcuts, hover radius, inspector hit testing, cursor coordinates, zoom and pan. The display link is stopped during these checks.
- The benchmark accepts a frame count, a particle target, and an optional directory for full-size PNGs. Choose a scene with `WATER_SCENE=pool|river|dam|splash|random`, a display mode with `WATER_MODE=liquid|particles|pixels`, and solver quality with `WATER_QUALITY=auto|fast|balanced|ultra`. Counts round to the nearest 512, up to 1,000,000.
- For performance comparisons use the same scene, frame count, particle count, display mode and quality. Check the physics grid and total timed substeps in the output. Water adds substeps during fast flow, so a short run through the initial impact can cost more per frame than a longer run.

## Mac Water performance on December 19, 2026

The comparison used the Apple M3, a 2048 × 1584 offscreen Liquid target, Dynamic water, and automatic solver quality. A temporary harness ran the pre-optimization and updated engines on the same device, alternating which version went first each frame. Both simulated all 240 frames. The comparison excludes the first ten frames and any frame where the two versions took different numbers of physics substeps. The two engines used the same pressure iterations, grids and particle counts.

| Scene | Particles | Quality | Physics grid | Matched frames | Substeps per version | Offscreen FPS before → after | GPU p95 before → after |
|---|---:|---|---:|---:|---:|---:|---:|
| River | 196,608 | Balanced | 566×437 | 226 | 824 | 48.45 → 52.53 | 24.45 → 22.31 ms |
| Pool | 196,608 | Balanced | 384×297 | 224 | 771 | 75.50 → 78.58 | 15.39 → 14.24 ms |
| Pool | 1,000,000 | Fast | 431×334 | 227 | 574 | 25.69 → 27.01 | 44.13 → 42.29 ms |

Another Elements instance was active during testing. Compare within each row, since other GPU work and clock speed affect absolute rates. Offscreen FPS includes encoding, simulation, rendering and waiting for the GPU. The test excludes display presentation.

## Apple M3 results on December 18, 2026

These measurements used a 2048 × 1584 offscreen Liquid render target, Pool, Dynamic, 1× volume, and 240 simulated frames. Both versions used the same initial box and nominal particle spacing at each count. Timing excludes ten warmup frames, readbacks, and PNG encoding. Each frame includes simulation, rendering and a wait for the GPU. The app requests 60 displayed frames per second. The offscreen test does not measure presentation.

| Actual particles | Quality | Old → new physics grid | Old → new offscreen FPS | New GPU median / p95 | Old → new close pairs at frame 240 |
|---:|:---|:---|---:|---:|---:|
| 39,936 | Ultra | 374×289 → 173×134 | 175.68 → 452.94 | 1.66 / 2.80 ms | 142,026 → 0 |
| 200,192 | Balanced | 835×646 → 387×300 | 28.00 → 116.36 | 7.88 / 9.33 ms | 620,658 → 3 |
| 1,000,000 | Fast | 1865×1443 → 431×334 | 3.23 → 38.81 | 25.67 / 28.51 ms | ≥20,000,000 → 332 |

The new Mac default of 196,608 particles used Balanced and a 384×297 physics grid. It measured 117.19 offscreen FPS, with 7.87 ms median and 9.27 ms p95 GPU time. A separate check using the Release app’s compiled Metal library also passed. The smaller grid groups several particles per pressure cell. The surface is reconstructed directly from the particles and shaded at display resolution.

A close pair has a center distance below half the initial particle spacing. The counter stops after reaching 20 times the particle count. At one million particles, the new simulation recorded 259,875 close pairs during impact at frame 30 and 332 at frame 240. This measures clustering at a particular instant. Results vary with GPU scheduling and other workloads. The ice, vapor, and light scattering models are interactive approximations.
