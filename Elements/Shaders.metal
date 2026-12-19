#include <metal_stdlib>
using namespace metal;

// MARK: - Water. Keep these layouts in sync with WaterSimulationEngine.
struct Particle {
    float2 position, velocity;
    float heat, foam, phase, seed;
};

struct Uniforms {
    float2 domainSize, viewportSize, gravity, obstaclePos, obstacleVel, zoomOffset;
    uint2 gridRes;
    uint numParticles, binMask;
    float dt, time, spacing, particleRestDensity;
    float visualParticleRadius, particleRadius, obstacleRadius, interactionStrength;
    float temperature, surfaceTension, hydrogenStrength, flipRatio;
    float zoomLevel, refractStrength, sssIntensity, pixelSize;
    int interactionMode, renderMode, showGrid, compensateDrift;
    int separateParticles, useHydrogenMod;
    float warmStart, surfaceScale;
    uint sampleSpeed;
    uint sandCount, sandBinSide;
    float sandFriction;
    uint terrainCount;
    float erosionRate;
    int terrainCarve;
    int showTemperature;
    uint2 heatGrid;
    uint tracksIce;
};

struct EmitUniforms {
    float2 position;
    uint startIndex, count;
};

static uint hash32(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    return x ^ (x >> 16);
}

static float noise01(uint x) { return float(hash32(x) >> 8) * (1.0f / 16777216.0f); }

static float2 limitLength(float2 v, float maximum) {
    return v * min(1.0f, maximum * rsqrt(max(dot(v, v), 1e-16f)));
}

kernel void emitParticles(device Particle *p [[buffer(0)]], constant EmitUniforms &e [[buffer(1)]],
                          constant Uniforms &u [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= e.count) return;
    uint i = e.startIndex + id;
    float seed = noise01(i);
    float2 d = float2((float(id % 16) + seed * 0.4f - 7.7f), (float(id / 16) + noise01(i + 52u) * 0.4f - 1.5f));
    float2 pos = e.position + d * max(0.004f, 2.1f * u.particleRadius);
    float2 vel = float2(0.45f * (seed - 0.5f), -2.2f - noise01(i + 43u)) * u.interactionStrength;
    p[i] = { clamp(pos, float2(u.particleRadius), u.domainSize - u.particleRadius), vel,
             u.temperature, 0.25f, 0, seed };
}

kernel void shakeParticles(device Particle *p [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                           uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    float2 q = p[id].position;
    float2 gust = float2(sin(q.y * 9 + u.time) + 0.4f * cos(q.x * 11), cos(q.x * 7 + u.time) + 0.6f);
    p[id].velocity = limitLength(p[id].velocity + gust * 2.8f, 8.0f);
}

kernel void waterResize(device Particle *p [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                        constant float2 &scale [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    p[id].position = clamp(p[id].position * scale, float2(u.particleRadius), u.domainSize - u.particleRadius);
    p[id].velocity *= scale;
}

// MARK: - Staggered MAC grid. Each array has a one-cell solid halo.
// Each cell owns its left and lower face. A face stores (u, v, oldU, oldV).
constant uint air = 0, water = 1, wall = 2, body = 4, soil = 8, frozenCell = 16;
struct Accum {
    atomic_int vx, vy;
    atomic_uint wx, wy, density, kind;
};
struct Cell {
    int vx, vy;
    uint wx, wy, density, kind;
};
struct SandDeposit { int x, y; uint volume; };
struct SandAccum { atomic_int x, y; atomic_uint volume; };

static uint indexOf(uint2 c, uint width) { return c.x + 1 + (c.y + 1) * (width + 2); }
static uint2 coords(uint id, uint width) { return uint2(id % width, id / width); }

// The collision surface and the visible profile share the same interpolation.
// Components are bed height, suspended sediment, wetness and transport speed.
static float4 terrainAt(const device float4 *bed, float x, constant Uniforms &u) {
    float q = clamp(x * float(u.terrainCount) / u.domainSize.x - 0.5f, 0.0f, float(u.terrainCount - 1));
    uint i = min(uint(q), u.terrainCount - 2);
    return mix(bed[i], bed[i+1], q - float(i));
}

kernel void waterClear(constant Uniforms &u [[buffer(0)]], device Cell *grid [[buffer(1)]],
                       device int4 *heads [[buffer(2)]], const device float4 *bed [[buffer(3)]],
                       uint id [[thread_position_in_grid]]) {
    if (id < (u.binMask + 1) / 4) heads[id] = -1;
    uint2 size = u.gridRes + 2;
    if (id >= size.x * size.y) return;
    uint2 c = coords(id, size.x);
    uint kind = any(c == 0) || any(c == size - 1) ? wall : air;
    if (u.terrainCount && kind == air) {
        float2 center = (float2(c) - 0.5f) * (u.domainSize / float2(u.gridRes));
        if (center.y < terrainAt(bed, center.x, u).x) kind = soil;
    }
    if (kind == air && u.interactionMode == 0) {
        float2 d = (float2(c) - 0.5f) * (u.domainSize / float2(u.gridRes)) - u.obstaclePos;
        if (dot(d, d) < u.obstacleRadius * u.obstacleRadius) kind = body;
    }
    grid[id] = {0, 0, 0, 0, 0, kind};
}

// A snapshot of the previous substep keeps heat exchange independent of
// particle order. Vapor has little conducting contact with the surrounding
// fluid. Use the same weight for deposition and redistribution.
struct HeatAccum { atomic_float sum, weight; atomic_uint ice; };
struct HeatCell { float sum, weight; uint ice; };

constant float fusion = 8;
static float contactWeight(float phase) {
    return phase == 3 ? 0.002f : (phase == 2 ? 0.008f : 1.0f);
}

struct IceMotion {
    atomic_float x, y, vx, vy, inertia, spin, count;
    atomic_uint left, right, bottom, top;
};
struct IceState {
    atomic_uint parent, impact;
    uint crack;
    half seam, span;
    half2 impulse;
    IceMotion motion;
};

static uint heatCell(float2 p, constant Uniforms &u) {
    uint2 c = min(uint2(p / u.domainSize * float2(u.heatGrid)), u.heatGrid - 1);
    return indexOf(c, u.heatGrid.x);
}

kernel void waterHeatClear(constant Uniforms &u [[buffer(0)]], device HeatCell *cells [[buffer(1)]],
                           uint id [[thread_position_in_grid]]) {
    if (id < (u.heatGrid.x + 2) * (u.heatGrid.y + 2)) cells[id] = {};
}

kernel void waterHeatDeposit(constant Uniforms &u [[buffer(0)]], const device Particle *particles [[buffer(1)]],
                             device HeatAccum *cells [[buffer(2)]], device IceState *ice [[buffer(3)]],
                             uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    if (u.tracksIce) {
        atomic_store_explicit(&ice[id].parent, id, memory_order_relaxed);
        atomic_store_explicit(&ice[id].impact, 0u, memory_order_relaxed);
    }
    Particle p = particles[id];
    device HeatAccum &cell = cells[heatCell(p.position, u)];
    float weight = contactWeight(p.phase);
    atomic_fetch_add_explicit(&cell.sum, p.heat * weight, memory_order_relaxed);
    atomic_fetch_add_explicit(&cell.weight, weight, memory_order_relaxed);
    if (p.phase == 1) atomic_fetch_add_explicit(&cell.ice, 1u, memory_order_relaxed);
}

// Each side of a shared edge exchanges the same energy with opposite sign.
// The four face weights plus local mixing are bounded by one per substep.
kernel void waterHeatExchange(constant Uniforms &u [[buffer(0)]], const device HeatCell *cells [[buffer(1)]],
                              device float4 *flux [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    uint stride = u.heatGrid.x + 2;
    if (id >= stride * (u.heatGrid.y + 2)) return;
    HeatCell c = cells[id];
    if (c.weight == 0) { flux[id] = 0; return; }
    float mean = c.sum / c.weight;
    float change = 0, exposure = 0, surrounding = 0, samples = 0;
    uint4 adjacent(id - 1, id + 1, id - stride, id + stride);
    int2 xy = int2(coords(id, stride));
    for (uint k = 0; k < 4; ++k) {
        HeatCell n = cells[adjacent[k]];
        if (n.weight > 0) {
            float t = n.sum / n.weight;
            change += (t - mean) * min(c.weight, n.weight) / c.weight;
        }
        // A cold bath removes heat fastest at an exposed water surface
        // or next to existing crystals. A warm bath attacks the ice skin.
        float solid = n.weight > 0 ? float(n.ice) / n.weight : 0;
        exposure += n.weight == 0 ? 1 : (u.temperature <= 0 ? solid : 1 - solid);
        // Compare with a wider neighborhood for buoyancy. Uniform heating
        // should not accelerate the whole body of water.
        int2 dir = k < 2 ? int2(k == 1 ? 1 : -1, 0) : int2(0, k == 3 ? 1 : -1);
        int2 q = xy + 9 * dir;
        if (all(q > 0) && all(q <= int2(u.heatGrid))) {
            HeatCell far = cells[q.x + q.y * stride];
            if (far.weight > 0.5f) {
                surrounding += far.sum / far.weight;
                samples++;
            }
        }
    }
    float diffusion = min(0.155f, u.dt * 9.5f);
    float solid = float(c.ice) / c.weight;
    float surface = saturate(exposure * 0.55f + (u.temperature <= 0 ? solid : 1 - solid));
    flux[id] = float4(mean, change * diffusion, surface, samples > 0 ? surrounding / samples : mean);
}

// Measure the free surface separately from projection. Projecting frozen
// particles displaces water, but their own pressure against a dry wall is
// not the weight of displaced liquid. Work in axes tied to gravity.
struct IceLevel { float open, covered, waterline, slope; };
static float2 iceUp(constant Uniforms &u) {
    float g = length(u.gravity);
    return g > 1e-5f ? -u.gravity / g : float2(0,1);
}
static float icePitch(constant Uniforms &u) {
    return max(u.domainSize.x / u.heatGrid.x, u.domainSize.y / u.heatGrid.y);
}
static float iceColumn(float2 p, float2 side, constant Uniforms &u) {
    return dot(p - 0.5f * u.domainSize, side) / icePitch(u) + 0.5f * float(u.heatGrid.x + u.heatGrid.y + 1);
}

kernel void waterIceLevels(constant Uniforms &u [[buffer(0)]], const device HeatCell *cells [[buffer(1)]],
                           device IceLevel *levels [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.heatGrid.x + u.heatGrid.y + 2) return;
    float2 up = iceUp(u), side = float2(up.y, -up.x);
    float pitch = icePitch(u);
    float2 middle = 0.5f * u.domainSize;
    float2 base = middle + side * ((float(id) - iceColumn(middle, side, u)) * pitch);
    float depth = dot(abs(up), u.domainSize);
    float nominal = u.particleRestDensity * pitch * pitch / (u.spacing * u.spacing);
    float exposed = -1, covered = -1, run = 0, surface = -1;
    bool roof = false, capped = false;
    for (float z = depth - 0.5f * pitch; z > 0; z -= pitch) {
        float2 p = base + (z - 0.5f * depth) * up;
        if (any(p < 0) || any(p >= u.domainSize)) continue;
        HeatCell cell = cells[heatCell(p,u)];
        float water = (cell.weight - float(cell.ice)) / nominal;
        roof = roof || float(cell.ice) > 0.2f * nominal;
        if (water > 0.27f) {
            if (run == 0) {
                surface = z + pitch * (saturate(water) - 0.5f);
                capped = roof;
            }
            // Reject isolated spray. Water hidden beneath a floe gives a
            // lower bound. Its open surface lies beside the floe.
            run += saturate(water);
            if (run >= 1.35f) {
                if (!capped) exposed = max(exposed, surface);
                else covered = max(covered, surface);
            }
        } else {
            run = 0;
        }
    }
    levels[id] = {roof ? -1 : exposed, covered, -1, 0};
}

kernel void waterIceSpan(constant Uniforms &u [[buffer(0)]], device IceLevel *levels [[buffer(1)]],
                         uint id [[thread_position_in_grid]]) {
    int n = int(u.heatGrid.x + u.heatGrid.y + 2);
    if (int(id) >= n) return;
    int a = int(id) - 1, b = int(id) + 1;
    while (a >= 0 && levels[a].open < 0) --a;
    while (b < n && levels[b].open < 0) ++b;
    // Average the nearby free surface on both sides. Using a single
    // meniscus as the level of a wide sheet feeds its waves back into it.
    float2 sums = 0, counts = 0;
    for (int offset = 0; offset < 18; ++offset) {
        if (a - offset >= 0 && levels[a-offset].open >= 0) { sums.x += levels[a-offset].open; counts.x++; }
        if (b + offset < n && levels[b+offset].open >= 0) { sums.y += levels[b+offset].open; counts.y++; }
    }
    float2 edges = sums / max(1.0f, counts);
    float h = levels[id].open, slope = 0;
    if (a >= 0 && b < n) {
        h = mix(edges.x, edges.y, (float(id) - a) / float(b - a));
        slope = clamp((edges.y - edges.x) / (icePitch(u) * (b - a)), -0.35f, 0.35f);
    } else if (a >= 0 || b < n) {
        h = a >= 0 ? edges.x : edges.y;
    }
    levels[id].waterline = max(h, levels[id].covered);
    levels[id].slope = slope;
}

// Enthalpy relative to liquid at 0 C. During melting and freezing the
// temperature stays at zero and the energy in state.z changes instead.
// The simulation uses accelerated heat transfer and phase-change rates.
static void thermalStep(thread Particle &p, device float4 &state, float4 cell, constant Uniforms &u) {
    float2 d = p.position - u.obstaclePos;
    float brush = saturate(1 - dot(d, d) / (u.obstacleRadius * u.obstacleRadius));
    float source = (u.interactionMode == 4 ? -620.0f : (u.interactionMode == 5 ? 740.0f : 0.0f))
                   * brush * u.interactionStrength;
    float local = (cell.x - p.heat) * min(0.36f, 24 * u.dt);
    float exchange = (cell.y + local) * contactWeight(p.phase);
    float bath = u.temperature;
    if (p.phase >= 2) {
        float cooling = p.phase == 3 ? 0.12f : 0.34f;
        p.heat = clamp(p.heat + exchange + u.dt * ((bath - p.heat) * cooling + source), -38.0f, 112.0f);
        if (p.phase == 2 && p.position.y > u.domainSize.y - u.particleRadius * 2.1f && bath < 100)
            p.heat = min(p.heat, 78.0f);
        if (p.heat > 87) return;
        p.phase = 0;
        p.foam = 0;
        state = 0;
        return;
    }

    bool frozen = p.phase == 1;
    float transfer = bath <= 0 || bath >= 100 ? 2.1f : 0.40f;
    // Surface ice warms first. At high bath temperatures the surrounding
    // heat source can still thaw the core of a completely solid tank.
    if (frozen && bath > 0) {
        // Limit background heat through the interior. At large temperature
        // differences most of the incoming energy enters through the skin.
        float interior = 0.085f / (1.0f + 0.085f * bath);
        transfer = bath >= 100 ? mix(1.36f, 2.1f, cell.z) : mix(interior, 1.45f, cell.z);
    }
    if (!frozen && bath <= 0) transfer *= mix(0.12f, 1.35f, cell.z);
    float flux = (bath - p.heat) * transfer + source;
    if (bath >= 100) flux += 8;
    if (bath <= 0 && p.heat >= 0) flux -= 1 + 5 * cell.z;
    float latent = state.z;
    if (p.heat < 0) latent = -fusion;
    float energy = p.heat + latent + exchange + u.dt * flux;
    if (energy >= 100) {
        float stored = min(energy - 100, max(latent, 0.0f) + u.dt * 118);
        p.heat = 100;
        p.phase = 0;
        if (stored >= 12 + 344 * p.seed) {
            p.phase = 3;
            p.foam = 0;
            stored = 0;
        }
        state.z = stored;
    } else if (energy <= -fusion || (frozen && energy < 0)) {
        if (!frozen) {
            state.xy = p.position / u.domainSize;
            state.w = 0;
            p.foam = 0; // Newly frozen material can bond to touching pieces.
        }
        p.phase = 1;
        p.heat = max(-38.0f, min(0.0f, energy + fusion));
        state.z = max(-fusion, energy);
    } else {
        if (frozen) p.foam = 0;
        p.phase = 0;
        p.heat = max(0.0f, energy);
        state.z = min(energy, 0.0f);
    }
    if (p.phase == 0) {
        // Hot water rises relative to its surroundings. Deposit the impulse
        // before projection so the returning flow displaces nearby liquid.
        float anomaly = clamp(p.heat - cell.w, -60.0f, 60.0f);
        p.velocity -= u.gravity * (0.006f * anomaly * u.dt);
    }
}

constant float transferScale = 16384.0f;
kernel void waterScatter(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                         device Accum *grid [[buffer(2)]], device float4 *thermal [[buffer(3)]],
                         const device float4 *flux [[buffer(4)]],
                         uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    Particle p = particles[id];
    if (u.heatGrid.x) {
        thermalStep(p, thermal[id], flux[heatCell(p.position, u)], u);
        particles[id] = p;
    }
    if (p.phase == 2) return;

    float2 q = clamp(p.position / u.domainSize * float2(u.gridRes), float2(0), float2(u.gridRes) - 0.0001f);
    uint width = u.gridRes.x;
    uint cell = indexOf(min(uint2(q), u.gridRes - 1), width);
    // Moving ice displaces water and takes part in the pressure solve. A
    // bubble transfers a small drag impulse without filling an empty cell.
    if (p.phase != 3)
        atomic_fetch_or_explicit(&grid[cell].kind, p.phase == 1 ? water | frozenCell : water, memory_order_relaxed);
    float momentumScale = p.phase == 3 ? transferScale * 0.09f * p.foam : transferScale;

    // Four bilinear deposits per component. Fixed-point sums are independent of
    // thread scheduling and avoid floating-point compare/exchange loops.
    float2 f = fract(q), h = fract(q - 0.5f);
    uint xBase = cell - (f.y < 0.5f ? width + 2 : 0);
    uint yBase = cell - (f.x < 0.5f ? 1 : 0);
    uint dBase = xBase + yBase - cell;
    for (uint y = 0; y <= 1; y++) {
        for (uint x = 0; x <= 1; x++) {
            uint k = x + y * (width + 2);
            float2 face = float2(x ? f.x : 1 - f.x, y ? f.y : 1 - f.y);
            float2 center = float2(x ? h.x : 1 - h.x, y ? h.y : 1 - h.y);
            float wx = face.x * center.y, wy = center.x * face.y, wd = center.x * center.y;
            atomic_fetch_add_explicit(&grid[xBase+k].vx, int(round(p.velocity.x * wx * momentumScale)), memory_order_relaxed);
            atomic_fetch_add_explicit(&grid[yBase+k].vy, int(round(p.velocity.y * wy * momentumScale)), memory_order_relaxed);
            atomic_fetch_add_explicit(&grid[xBase+k].wx, uint(round(wx * momentumScale)), memory_order_relaxed);
            atomic_fetch_add_explicit(&grid[yBase+k].wy, uint(round(wy * momentumScale)), memory_order_relaxed);
            if (p.phase != 3) atomic_fetch_add_explicit(&grid[dBase+k].density, uint(round(wd * transferScale)), memory_order_relaxed);
        }
    }
}

static float2 wallVelocity(uint2 mask, constant Uniforms &u) {
    return select(float2(0), u.obstacleVel, (mask & body) != 0 && (mask & (wall | soil)) == 0);
}

kernel void waterForces(constant Uniforms &u [[buffer(0)]], const device Cell *grid [[buffer(1)]],
                        device float4 *faces [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    uint2 size = u.gridRes + 2;
    if (id >= size.x * size.y) return;
    uint2 c = coords(id, size.x);
    Cell g = grid[id];
    uint2 masks = uint2(grid[id - uint(c.x > 0)].kind, grid[id - uint(c.y > 0) * size.x].kind) | g.kind;
    float2 original = float2(g.vx, g.vy) / max(float2(g.wx, g.wy), 1.0f);
    float2 v = original + u.gravity * u.dt;
    if (u.interactionMode == 1 || u.interactionMode == 2) {
        float2 d = (float2(c) - 0.75f) * (u.domainSize / float2(u.gridRes)) - u.obstaclePos;
        float r = length(d);
        float2 n = d / max(r, 1e-5f);
        float f = saturate(1 - r / (u.obstacleRadius * 2.8f));
        float2 force = u.interactionMode == 1 ? float2(-n.y, n.x) * 43 : n * 78 + u.obstacleVel * 6;
        v += force * (f * f * u.dt * u.interactionStrength);
    }
    v = select(v, wallVelocity(masks, u), (masks & (wall | body | soil)) != 0);
    faces[id] = float4(v, original);
}

// MARK: - Pressure projection
// Store coefficients once per step. An open face to air anchors pressure to zero.
// A solid face has prescribed velocity, so it contributes no pressure coefficient.
struct Equation {
    half4 links; // left, right, bottom, top
    float rhs;
    half freeSurface, diagonal;
};

static Equation equation(float4 w, float a, float rhs) {
    float diagonal = dot(w, float4(1)) + a;
    return { half4(w), rhs, half(a), half(diagonal) };
}

kernel void waterDivergence(constant Uniforms &u [[buffer(0)]], const device Cell *grid [[buffer(1)]],
                            const device float4 *faces [[buffer(2)]], device Equation *eq [[buffer(3)]],
                            device float *pressure [[buffer(4)]], const device SandDeposit *sand [[buffer(5)]],
                            uint id [[thread_position_in_grid]]) {
    uint stride = u.gridRes.x + 2;
    if (id >= stride * (u.gridRes.y + 2)) return;
    if ((grid[id].kind & ~frozenCell) != water) {
        pressure[id] = 0;
        eq[id] = {};
        return;
    }
    uint4 neighbors(grid[id-1].kind, grid[id+1].kind, grid[id-stride].kind, grid[id+stride].kind);
    neighbors &= ~frozenCell;
    float2 scale = float2(u.gridRes) * u.spacing / u.domainSize;
    float4 metric = scale.xxyy * scale.xxyy;
    float4 links = select(float4(0), metric, neighbors == water);
    float a = dot(select(float4(0), metric, neighbors == air), float4(1));
    float div = dot(float2(faces[id+1].x, faces[id+stride].y) - faces[id].xy, scale);
    float density = float(grid[id].density) / (transferScale * u.particleRestDensity);
    // Grains take up space but don't count as water in the surface/foam pass.
    // Keep a little pore space even when packed below the grid resolution.
    float volume = u.sandCount ? min(0.78f, float(sand[id].volume) / transferScale) : 0;
    float excess = max(0.0f, density + volume - 1.035f);
    float drift = min(3.5f, (u.compensateDrift ? excess : min(excess, volume)) * 12.0f) * u.spacing;
    eq[id] = equation(links, a, drift - div);
    pressure[id] = u.warmStart > 0 ? pressure[id] * u.warmStart : 0;
}

// Difference form preserves a constant pressure exactly, even when diagonal
// and link coefficients are rounded independently to half precision.
template <typename PressurePointer>
static float residual(PressurePointer p, Equation e, uint i, uint w) {
    float4 neighborDelta = float4(p[i-1], p[i+1], p[i-w], p[i+w]) - p[i];
    return e.rhs + dot(float4(e.links), neighborDelta) - float(e.freeSurface) * p[i];
}

// Red / black Gauss-Seidel. Every dispatch writes only one parity and only
// reads neighbors of the other parity. A serial Metal encoder orders the colors.
kernel void waterRelax(constant uint2 &size [[buffer(0)]], const device Equation *eq [[buffer(1)]],
                       device float *pressure [[buffer(2)]], constant uint &parity [[buffer(3)]],
                       uint2 c [[thread_position_in_grid]]) {
    c.x = c.x * 2 + ((c.y + parity) & 1);
    if (any(c >= size)) return;
    uint i = indexOf(c, size.x);
    Equation e = eq[i];
    if (e.diagonal == 0) return;
    pressure[i] += 1.2f * residual(pressure, e, i, size.x + 2) / float(e.diagonal);
}

// A complete small grid fits in one threadgroup. Each lane owns a pair
// of opposite colors. For odd widths the last pair includes a halo cell
// whose diagonal is zero. All lanes must reach both barriers each sweep.
kernel void waterRelaxLocal(constant uint2 &size [[buffer(0)]], const device Equation *eq [[buffer(1)]],
                            device float *pressure [[buffer(2)]], constant uint &sweeps [[buffer(3)]],
                            threadgroup float *p [[threadgroup(0)]],
                            uint id [[thread_index_in_threadgroup]], uint lanes [[threads_per_threadgroup]]) {
    uint w = size.x + 2;
    for (uint k = id; k < w * (size.y + 2); k += lanes) p[k] = pressure[k];
    uint2 c = coords(id, (size.x + 1) / 2);
    uint first = indexOf(uint2(2 * c.x, c.y), size.x);
    uint red = first + (c.y & 1), black = first + 1 - (c.y & 1);
    Equation a = eq[red], b = eq[black];
    for (uint i = 0; i < sweeps; ++i) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (a.diagonal != 0) p[red] += 1.2f * residual(p, a, red, w) / float(a.diagonal);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (b.diagonal != 0) p[black] += 1.2f * residual(p, b, black, w) / float(b.diagonal);
    }
    if (a.diagonal != 0) pressure[red] = p[red];
    if (b.diagonal != 0) pressure[black] = p[black];
}

// Restrict the residual over a 2x2 block. Coarse edges only connect wet
// children that actually share an open face. This preserves solid barriers.
kernel void waterRestrict(constant uint2 &fine [[buffer(0)]], const device Equation *eq [[buffer(1)]],
                          const device float *pressure [[buffer(2)]], device Equation *coarseEq [[buffer(3)]],
                          device float *correction [[buffer(4)]], uint2 c [[thread_position_in_grid]]) {
    uint2 size = (fine + 1) / 2;
    uint id = c.x + c.y * (size.x + 2);
    correction[id] = 0;
    if (any(c == 0) || any(c == size + 1)) {
        coarseEq[id] = {};
        return;
    }
    uint w = fine.x + 2;
    uint base = indexOf((c - 1) * 2, fine.x);
    float4 links = 0;
    float rhs = 0, a = 0;
    for (uint y = 0; y < 2; ++y) {
        for (uint x = 0; x < 2; ++x) {
            uint i = base + x + y * w;
            Equation e = eq[i];
            if (e.diagonal == 0) continue;
            float4 l = float4(e.links);
            links[x] += l[x];
            links[2+y] += l[2+y];
            a += float(e.freeSurface);
            rhs += residual(pressure, e, i, w);
        }
    }
    // Double the distance between coarse pressure samples, but retain
    // the original air boundary distance to keep the surface anchored.
    coarseEq[id] = equation(links * 0.5f, a, rhs);
}

kernel void waterProlong(constant uint2 &fine [[buffer(0)]], const device Equation *eq [[buffer(1)]],
                         device float *pressure [[buffer(2)]], const device float *correction [[buffer(3)]],
                         const device Equation *coarseEq [[buffer(4)]], uint2 c [[thread_position_in_grid]]) {
    uint i = indexOf(c, fine.x);
    if (eq[i].diagonal == 0) return;
    int width = (fine.x + 1) / 2;
    int j = int(indexOf(c / 2, width));
    int dx = (c.x & 1) ? 1 : -1;
    int dy = (c.y & 1) ? width + 2 : -(width + 2);
    float center = correction[j];
    half4 links = coarseEq[j].links;
    bool xOpen = links[c.x & 1] > 0;
    bool yOpen = links[2 + (c.y & 1)] > 0;
    float x = xOpen ? correction[j+dx] : center;
    float y = yOpen ? correction[j+dy] : center;
    float xy = xOpen && yOpen && coarseEq[j+dx+dy].diagonal > 0 ? correction[j+dx+dy] : center;
    pressure[i] += 0.90f * (9 * center + 3 * (x+y) + xy) / 16.0f;
}

kernel void waterProject(constant Uniforms &u [[buffer(0)]], const device Cell *grid [[buffer(1)]],
                         device float4 *faces [[buffer(2)]], const device float *p [[buffer(3)]],
                         uint id [[thread_position_in_grid]]) {
    uint2 size = u.gridRes + 2;
    if (id >= size.x * size.y) return;
    uint2 c = coords(id, size.x);
    if (any(c == 0)) return;
    uint2 masks = uint2(grid[id-1].kind, grid[id-size.x].kind) | grid[id].kind;
    float2 grad = (p[id] - float2(p[id-1], p[id-size.x])) * (float2(u.gridRes) * u.spacing / u.domainSize);
    float4 f = faces[id];
    float2 projected = select(f.xy - grad, f.xy, (masks & (wall | body | soil)) != 0);
    faces[id] = float4(projected, projected - f.zw);
}

// MARK: - Grid transfer, advection and contact constraints
static float2 sampleComponent(const device float4 *faces, float2 q, bool y, uint2 gridRes) {
    float2 extent = float2(gridRes) - (y ? float2(1, 0) : float2(0, 1));
    q = clamp(q - (y ? float2(0.5f, 0) : float2(0, 0.5f)), float2(0), extent);
    uint2 c = min(uint2(q), uint2(extent) - 1);
    float2 f = q - float2(c);
    uint i = indexOf(c, gridRes.x);
    uint w = gridRes.x + 2;
    float4 value = mix(mix(faces[i], faces[i+1], f.x), mix(faces[i+w], faces[i+w+1], f.x), f.y);
    return y ? value.yw : value.xz;
}

static float4 sampleMAC(const device float4 *faces, float2 q, uint2 gridRes) {
    float2 x = sampleComponent(faces, q, false, gridRes);
    float2 y = sampleComponent(faces, q, true, gridRes);
    return float4(x.x, y.x, x.y, y.y);
}

static void confine(thread Particle &p, constant Uniforms &u) {
    float pad = u.particleRadius;
    if (u.interactionMode == 0) {
        float2 delta = p.position - u.obstaclePos;
        float r = u.obstacleRadius + pad;
        if (dot(delta, delta) < r * r) {
            float2 n = length(delta) > 1e-7f ? normalize(delta) : float2(0, 1);
            p.position = u.obstaclePos + r * n;
            p.velocity -= min(0.0f, dot(p.velocity - u.obstacleVel, n)) * n;
        }
    }
    p.velocity = select(p.velocity, max(p.velocity, 0.0f), p.position <= pad);
    p.velocity = select(p.velocity, min(p.velocity, 0.0f), p.position >= u.domainSize - pad);
    p.position = clamp(p.position, float2(pad), u.domainSize - pad);
}

// A fixed-size spatial hash bounds memory even when the spawn region is tiny.
// Links are immutable throughout relaxation. Hash collisions are rejected by
// the exact distance test.
// Two half-precision components keep the 16-byte layout. Ice has a zero
// axis, vapor never enters the hash, and liquid always has a nonzero axis.
struct Neighbor { float2 position; int next; half2 bondAxis; };
static half2 waterBondAxis(Particle p, constant Uniforms &u) {
    if (p.phase == 1) return half2(0);
    if (!u.useHydrogenMod) return half2(1, 0);
    // Store twice the orientation angle once per particle. Slowly rotating
    // local axes allow bonds to rearrange without a preferred screen axis.
    float angle = p.seed * (2 * M_PI_F) + u.time * (0.8f + 1.4f * p.seed);
    // Alignment squares the axis length once for each partner.
    float affinity = sqrt(1 - 0.65f * smoothstep(5.0f, 98.0f, p.heat));
    return half2(float2(cos(angle), sin(angle)) * affinity);
}

static float bondAlignment(float2 axis, float2 direction) {
    float projection = dot(axis, direction);
    return 0.65f * dot(axis, axis) + 0.7f * projection * projection;
}
static uint bucket(int2 c, constant Uniforms &u) {
    // Keep adjacent bins contiguous for coherent SIMD gathers. Restrict the
    // pitch to avoid repeating a bucket inside a single 3x3 search.
    uint pitch = min(uint(ceil(u.domainSize.x / (u.particleRadius * 3.4f))) + 1, u.binMask / 3);
    return (uint(c.x) + uint(c.y) * pitch) & u.binMask;
}

static bool needsNeighbors(constant Uniforms &u) {
    return u.separateParticles || u.surfaceTension > 0 || u.useHydrogenMod;
}

// Reduce linear and angular momentum for each connected piece.
static float cross2(float2 a, float2 b) { return a.x * b.y - a.y * b.x; }

static void gatherIce(device IceState *ice, uint group, float2 p, float2 v, float2 origin, constant Uniforms &u) {
    float2 r = p - origin;
    float2 moments = float2(dot(r,r), cross2(r,v));
    float4 extent = float4(u.domainSize - p, p);
    float count = 1;
    // Aggregate coherent lanes before contending for the same accumulator.
    if (simd_all(group == simd_broadcast_first(group))) {
        r = simd_sum(r);
        v = simd_sum(v);
        moments = simd_sum(moments);
        extent = simd_max(extent);
        count = simd_sum(count);
        if (!simd_is_first()) return;
    }
    device IceMotion &m = ice[group].motion;
    atomic_fetch_add_explicit(&m.x, r.x, memory_order_relaxed);
    atomic_fetch_add_explicit(&m.y, r.y, memory_order_relaxed);
    atomic_fetch_add_explicit(&m.vx, v.x, memory_order_relaxed);
    atomic_fetch_add_explicit(&m.vy, v.y, memory_order_relaxed);
    atomic_fetch_add_explicit(&m.inertia, moments.x, memory_order_relaxed);
    atomic_fetch_add_explicit(&m.spin, moments.y, memory_order_relaxed);
    atomic_fetch_add_explicit(&m.count, count, memory_order_relaxed);
    // Positive floats sort as unsigned integers. A wall limits travel for
    // the whole piece, including particles above the floor.
    atomic_fetch_max_explicit(&m.left, as_type<uint>(extent.x), memory_order_relaxed);
    atomic_fetch_max_explicit(&m.right, as_type<uint>(extent.z), memory_order_relaxed);
    atomic_fetch_max_explicit(&m.bottom, as_type<uint>(extent.y), memory_order_relaxed);
    atomic_fetch_max_explicit(&m.top, as_type<uint>(extent.w), memory_order_relaxed);
}

static void moveIce(thread Particle &p, const device IceMotion &m, float2 origin, constant Uniforms &u) {
    float inv = 1.0f / max(1.0f, atomic_load_explicit(&m.count, memory_order_relaxed));
    float2 center = float2(atomic_load_explicit(&m.x, memory_order_relaxed),
                           atomic_load_explicit(&m.y, memory_order_relaxed)) * inv;
    float2 v = float2(atomic_load_explicit(&m.vx, memory_order_relaxed),
                      atomic_load_explicit(&m.vy, memory_order_relaxed)) * inv;
    float inertia = atomic_load_explicit(&m.inertia, memory_order_relaxed) * inv - dot(center,center);
    float spin = atomic_load_explicit(&m.spin, memory_order_relaxed) * inv - cross2(center,v);
    float omega = clamp(spin / max(1e-5f, inertia), -6.0f, 6.0f);
    float2 lo = as_type<float2>(uint2(atomic_load_explicit(&m.left, memory_order_relaxed),
                                      atomic_load_explicit(&m.bottom, memory_order_relaxed)));
    float2 hi = as_type<float2>(uint2(atomic_load_explicit(&m.right, memory_order_relaxed),
                                      atomic_load_explicit(&m.top, memory_order_relaxed)));
    float2 room = u.domainSize - u.particleRadius;
    // Resolve the wall impulse on the whole body. Coulomb friction consumes
    // only momentum supported by the contact. A floating piece stays free.
    float2 lower = min(float2(0), (lo - room) / u.dt);
    float2 upper = max(float2(0), (room - hi) / u.dt);
    float2 bounded = clamp(v, lower, upper);
    float2 contact = abs(bounded - v);
    v = sign(bounded) * max(float2(0), abs(bounded) - 0.16f * contact.yx);
    if (contact.x + contact.y > 0) {
        float radius = sqrt(max(inertia, 1e-5f));
        omega = sign(omega) * max(0.0f, abs(omega) - 0.6f * length(contact) / radius);
    }
    if (inv >= 1) omega = 0;
    float2 r = p.position - origin - center;
    float angle = omega * u.dt;
    float2 rotated = cos(angle) * r + sin(angle) * float2(-r.y,r.x);
    p.velocity = limitLength(v + omega * float2(-rotated.y, rotated.x), 12);
    p.position += v * u.dt + (rotated - r);
}

// Impact is shared by the *previous* component so that a single contact
// can break a sheet across its width. Index and severity fit in one atomic
// maximum at the one-million-particle cap.
static uint impactKey(Particle p, uint id, float2 pressureKick, float flowSpeed, device float4 &state,
                      const device float4 *bed, constant Uniforms &u) {
    float radius = u.particleRadius;
    float2 reach = abs(p.velocity) * u.dt + radius + 0.6f * u.spacing;
    float2 incoming = max(select(float2(0), -p.velocity, p.position < reach),
                          select(float2(0), p.velocity, u.domainSize - p.position < reach));
    float impact = max(incoming.x, incoming.y);
    if (u.terrainCount && p.position.y < terrainAt(bed, p.position.x, u).x + reach.y)
        impact = max(impact, -p.velocity.y);
    if (u.interactionMode == 0) {
        float2 delta = p.position - u.obstaclePos;
        float distance = length(delta);
        if (distance < u.obstacleRadius + radius + u.spacing)
            impact = max(impact, dot(u.obstacleVel - p.velocity, delta / max(1e-5f, distance)));
    }
    // Ignore hydrostatic support. Large, sudden changes in projected speed
    // are impulses from a jet, collision or a wave hitting the ice.
    impact = max(impact, min(length(pressureKick) * 0.64f, length(p.velocity) + 0.55f));
    // Once the ice reaches zero its temperature is constant. Use the
    // fraction of latent heat absorbed to continue lowering its strength.
    float thaw = saturate(1 + state.z / fusion);
    float strength = mix(3.8f, 2.3f, smoothstep(-25.0f, 0.0f, p.heat)) * (1 - 0.58f * thaw);
    // Repeated pressure impulses can break ice even if the whole sheet
    // barely moves. Let weaker stresses relax when the load is removed.
    // A confined pocket of meltwater can have large pressure gradients
    // in a single grid cell with almost no relative motion. Only sustained
    // moving water or a direct tool load can split the entire parent body.
    float load = smoothstep(65.0f, 180.0f, length(pressureKick) / u.dt)
               * smoothstep(0.8f, 2.8f, flowSpeed);
    if (u.interactionMode == 2) {
        float jet = saturate(1 - distance(p.position, u.obstaclePos) / (1.5f * u.obstacleRadius));
        load += jet * jet * u.interactionStrength;
    }
    state.w = max(0.0f, state.w + u.dt * (8.0f * load - 1.2f));
    if (state.w >= strength) impact = max(impact, max(1.85f, strength) + 0.5f);
    // The wet surface can shed grains long before the colder interior
    // fails. Reserve the sheet-wide impulse for a substantial collision.
    if (impact <= max(1.85f, strength)) return 0;
    return (uint(min(4095.0f, impact * 128)) << 20) | id;
}

// Voronoi grains in either a material frame (thaw) or an impact frame.
static uint grainAt(float2 q, uint salt) {
    float closest = 10;
    uint grain = 0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int2 tile = int2(floor(q)) + int2(x,y);
            uint seed = hash32(uint(tile.x) * 747796405u ^ uint(tile.y) * 2891336453u ^ salt);
            float2 center = float2(tile) + 0.14f + 0.72f * float2(noise01(seed), noise01(seed + 1));
            float d = distance_squared(q, center);
            if (d < closest) { closest = d; grain = seed; }
        }
    }
    return grain;
}

static uint fractureRegion(float2 position, uint hit, const device Neighbor *nodes, constant Uniforms &u) {
    if (!hit) return 0;
    float2 origin = nodes[hit & 0xfffffu].position;
    float size = max(10 * u.particleRadius, u.domainSize.y * clamp(0.68f / float(hit >> 20) * 128, 0.066f, 0.19f));
    return grainAt((position - origin) / size, hit);
}

// Material coordinates travel with the solid. Thin ligaments absorb heat
// from several sides, so a fracture can travel in from an exposed edge
// while colder bonds deeper inside continue to carry the load. The high
// bit flags a grain boundary that has exhausted its local strength.
static uint thawCrack(float4 state, float wet, constant Uniforms &u) {
    float melt = saturate(1 + state.z / fusion);
    if (melt < 0.06f) return 0;
    float2 material = state.xy * u.domainSize / (u.domainSize.y * 0.13f);
    uint grain = grainAt(material, 0x6c5917u) | 1u;
    float toughness = 0.34f + 0.46f * noise01(grain);
    float strain = min(0.23f, 0.10f * state.w + 0.08f * wet);
    return (grain & 0x7fffffffu) | (melt + strain > toughness ? 0x80000000u : 0u);
}

static bool openCrack(uint a, uint b) {
    return a && b && ((a | b) >> 31) && ((a ^ b) & 0x7fffffffu);
}

// Union by decreasing particle id. Path splitting only moves toward smaller
// ancestors, even if another lane links the same pair in this dispatch.
static uint iceRoot(device IceState *ice, uint i) {
    while (true) {
        uint parent = atomic_load_explicit(&ice[i].parent, memory_order_relaxed);
        if (i == parent) return i;
        uint next = atomic_load_explicit(&ice[parent].parent, memory_order_relaxed);
        if (next == parent) return parent;
        atomic_fetch_min_explicit(&ice[i].parent, next, memory_order_relaxed);
        i = next;
    }
}

static void joinIce(device IceState *ice, uint a, uint b) {
    while (true) {
        a = iceRoot(ice, a);
        b = iceRoot(ice, b);
        if (a == b) return;
        uint high = max(a,b), low = min(a,b);
        uint expected = high;
        if (atomic_compare_exchange_weak_explicit(&ice[high].parent, &expected, low,
                                                  memory_order_relaxed, memory_order_relaxed)) return;
    }
}

static uint iceImpact(Particle p, device IceState *ice) {
    return p.foam > 0 ? atomic_load_explicit(&ice[uint(p.foam) - 1].impact, memory_order_relaxed) : 0;
}

kernel void waterIceConnect(constant Uniforms &u [[buffer(0)]], const device Particle *particles [[buffer(1)]],
                            const device int *heads [[buffer(2)]], const device Neighbor *nodes [[buffer(3)]],
                            device IceState *ice [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles || particles[id].phase != 1) return;
    device IceMotion &m = ice[id].motion;
    atomic_store_explicit(&m.x, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&m.y, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&m.vx, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&m.vy, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&m.inertia, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&m.spin, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&m.count, 0.0f, memory_order_relaxed);
    atomic_store_explicit(&m.left, 0u, memory_order_relaxed);
    atomic_store_explicit(&m.right, 0u, memory_order_relaxed);
    atomic_store_explicit(&m.bottom, 0u, memory_order_relaxed);
    atomic_store_explicit(&m.top, 0u, memory_order_relaxed);

    Particle p = particles[id];
    uint hit = iceImpact(p, ice);
    uint grain = fractureRegion(p.position, hit, nodes, u);
    float seam = 0;
    float2 impulse = 0;
    int2 bin = int2(p.position / (3.4f * u.particleRadius));
    float link = 3.22f * u.particleRadius;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int j = heads[bucket(bin + int2(x,y), u)];
            for (uint visit = 0; j >= 0 && visit < 32; visit++) {
                Neighbor n = nodes[j];
                float2 d = p.position - n.position;
                float r2 = dot(d,d);
                if (uint(j) != id && all(n.bondAxis == half2(0)) && r2 < link * link) {
                    float other = particles[j].foam;
                    if (p.foam != other && p.foam > 0 && other > 0) {
                        // Equal and opposite normal impulses on already
                        // detached pieces. A contact spans a line of particles
                        // while mass scales with area. Scale by the smaller
                        // body's width in particle units before gathering.
                        float r = sqrt(r2);
                        float2 normal = d / max(r, 1e-7f);
                        float penetration = saturate(2.95f - r / u.particleRadius);
                        float relative = dot(p.velocity - particles[j].velocity, normal);
                        float span = float(min(ice[id].span, ice[j].span));
                        float bias = penetration * (0.21f + 0.14f * u.particleRadius / u.dt);
                        float response = max(0.0f, bias - relative) * saturate(3 * penetration);
                        impulse += normal * (0.18f * span * response);
                        if (uint(j) < id) seam = 1;
                    } else if (uint(j) < id) {
                        bool split = openCrack(ice[id].crack, ice[j].crack) ||
                                     (hit && fractureRegion(n.position, hit, nodes, u) != grain);
                        if (p.foam == other && !split)
                            joinIce(ice, id, uint(j));
                        else if ((other == 0 || p.foam == 0) && !hit && !iceImpact(particles[j], ice))
                            joinIce(ice, id, uint(j));
                        else
                            seam = 1;
                    }
                }
                j = n.next;
            }
        }
    }
    // Mark only the higher-index side of a broken bond. This keeps
    // the fissure fine even when two newly separated edges still touch.
    ice[id].seam = half(seam);
    ice[id].impulse = half2(impulse);
}

kernel void waterIceGather(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                           const device Neighbor *nodes [[buffer(2)]], device IceState *ice [[buffer(3)]],
                           device float4 *thermal [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles || particles[id].phase != 1) return;
    Particle p = particles[id];
    uint root = iceRoot(ice, id);
    uint hit = iceImpact(p, ice);
    if (hit) {
        float2 d = p.position - nodes[hit & 0xfffffu].position;
        float speed = min(1.2f, float(hit >> 20) * (0.14f / 128));
        p.velocity += d * (speed / max(0.10f, length(d)));
    }
    gatherIce(ice, root, p.position, p.velocity + float2(ice[id].impulse), nodes[root].position, u);
    particles[id].foam = float(root + 1);
    if (hit) thermal[id].w = 0;
    atomic_store_explicit(&ice[id].parent, root, memory_order_relaxed);
}

kernel void waterAdvect(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                        const device float4 *faces [[buffer(2)]], const device Cell *grid [[buffer(3)]],
                        device atomic_int *heads [[buffer(4)]], device Neighbor *nodes [[buffer(5)]],
                        device atomic_uint *energy [[buffer(6)]],
                        const device SandDeposit *sand [[buffer(7)]], device IceState *ice [[buffer(8)]],
                        const device float4 *bed [[buffer(9)]], device float4 *thermal [[buffer(10)]],
                        const device IceLevel *levels [[buffer(11)]],
                        uint id [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]]) {
    if (id >= u.numParticles) return;
    Particle p = particles[id];
    float2 scale = float2(u.gridRes) / u.domainSize;
    if (p.phase == 3) {
        // A growing vapor pocket follows the current and slips upward through
        // the liquid. Only release it into the plume at a free surface.
        float2 q = p.position * scale;
        float g = length(u.gravity);
        float2 up = g > 0.01f ? -u.gravity / g : float2(0, 1);
        float2 side = float2(up.y, -up.x);
        p.foam = saturate(p.foam + u.dt * (3.4f + p.seed * 1.5f));
        float2 flow = sampleMAC(faces, q, u.gridRes).xy;
        float wobble = sin(17 * u.time + p.seed * 243) * 0.19f;
        float lift = (0.55f + p.foam * 1.25f) * sqrt(g / 9.8f);
        float2 target = 0.65f * flow + up * lift + side * wobble;
        p.velocity = mix(p.velocity, target, min(1.0f, 14 * u.dt));
        p.position += p.velocity * u.dt;
        confine(p, u);
        float2 ahead = (p.position + up * (1.15f * u.spacing)) * scale;
        uint2 c = uint2(clamp(ahead, float2(0), float2(u.gridRes - 1)));
        bool open = grid[indexOf(c, u.gridRes.x)].kind == air;
        if (p.foam > 0.24f && (open || any(ahead < 0) || any(ahead >= float2(u.gridRes)))) {
            p.phase = 2;
            p.foam = 0;
            p.velocity = limitLength(p.velocity, 2.8f);
        }
    } else if (p.phase == 2) {
        // Buoyancy lifts the plume. A return flow under the lid spreads
        // vapor across the headspace instead of pinning it to the top row.
        float2 uv = p.position / u.domainSize;
        float eddy = sin(uv.x * 16 + u.time * 1.3f + p.seed * 2);
        float drift = sin(p.seed * 63 + u.time * 2.5f + uv.y * 12);
        float lift = 1.65f * (1 - smoothstep(0.35f, 0.92f, uv.y));
        float ceiling = smoothstep(0.68f, 1.0f, uv.y);
        float2 flow = float2(drift * 0.85f + eddy * 0.48f, lift + eddy * 0.57f - ceiling * 0.85f);
        flow.x += 1.15f * (1 - smoothstep(0.0f, 0.12f, uv.x) - smoothstep(0.88f, 1.0f, uv.x));
        p.velocity += (flow - p.velocity) * (2.6f * u.dt);
        p.position += p.velocity * u.dt;
        if (p.position.y > u.domainSize.y - u.particleRadius && p.velocity.y > 0)
            p.velocity.y *= -0.65f;
        confine(p, u);
    } else if (p.phase == 1) {
        float2 up = iceUp(u), side = float2(up.y, -up.x);
        float pitch = icePitch(u);
        float x = clamp(iceColumn(p.position, side, u), 0.0f, float(u.heatGrid.x + u.heatGrid.y));
        IceLevel l = levels[uint(x)], r = levels[uint(x) + 1];
        float height = dot(p.position - 0.5f * u.domainSize, up) + 0.5f * dot(u.domainSize, abs(up));
        float depth = mix(l.waterline, r.waterline, fract(x)) - height;
        float wet = smoothstep(-pitch, pitch, depth);
        float slope = mix(l.slope, r.slope, fract(x));
        // Integrate buoyancy over the submerged area. Summing each impulse
        // at its own lever arm in gatherIce also gives the righting moment.
        constexpr float densityRatio = 0.917f;
        float2 v = p.velocity + u.gravity * ((1 - wet / densityRatio) * u.dt);
        float4 field = sampleMAC(faces, p.position * scale, u.gridRes);
        float2 kick = field.zw - u.gravity * u.dt;
        if (wet > 0) {
            float2 current = field.xy - field.zw;
            float2 drag = 3.0f * (current - p.velocity) - up * dot(p.velocity, up) * 1.8f;
            drag -= side * (slope * length(u.gravity) * 0.45f);
            v += limitLength(drag, 6) * (wet * u.dt);
        }
        // The dry body bypasses grid pressure. Apply tool forces directly
        // so a push, a swirl or a moving obstacle can still set it spinning.
        if (u.interactionMode <= 2) {
            float2 d = p.position - u.obstaclePos;
            float distance = length(d);
            float2 normal = d / max(distance, 1e-6f);
            if (u.interactionMode == 0 && distance < u.obstacleRadius + u.particleRadius + u.spacing) {
                v += normal * max(0.0f, dot(u.obstacleVel - v, normal));
            } else if (u.interactionMode != 0) {
                float f = saturate(1 - distance / (2.8f * u.obstacleRadius));
                float2 force = u.interactionMode == 1 ? float2(-normal.y, normal.x) * 43 : normal * 78 + u.obstacleVel * 6;
                v += force * (f * f * u.dt * u.interactionStrength);
            }
        }
        if (p.foam > 0) {
            float flowSpeed = wet * length(field.xy - field.zw - p.velocity);
            uint hit = impactKey(p, id, wet * kick, flowSpeed, thermal[id], bed, u);
            if (hit) atomic_fetch_max_explicit(&ice[uint(p.foam) - 1].impact, hit, memory_order_relaxed);
        }
        // Read the previous body size before the connection pass resets it.
        float count = p.foam > 0 ? atomic_load_explicit(&ice[uint(p.foam)-1].motion.count, memory_order_relaxed) : 1;
        ice[id].span = half(sqrt(clamp(count, 1.0f, 40000.0f)));
        ice[id].crack = thawCrack(thermal[id], wet, u);
        p.velocity = limitLength(v, 12) * (1 - mix(0.05f, 0.45f, wet) * u.dt);
    } else {
        float2 q = p.position * scale;
        float4 field = sampleMAC(faces, q, u.gridRes);
        float2 pic = field.xy;
        float2 flip = p.velocity + field.zw;
        float2 v = mix(pic, flip, u.flipRatio);
        // Limit the RK2 probe at spray tips so it cannot cross into empty,
        // zero-velocity grid cells ahead of a fast-moving particle.
        float2 probe = q + limitLength(pic * scale * (0.5f * u.dt), 0.72f);
        float2 mid = sampleMAC(faces, probe, u.gridRes).xy;
        uint i = indexOf(min(uint2(q), u.gridRes - 1), u.gridRes.x);
        float density = float(grid[i].density) / (transferScale * u.particleRestDensity);
        float surface = 1 - smoothstep(0.38f, 0.98f, density);
        float shear = length(flip - pic) + length(field.zw - u.gravity * u.dt);
        // Water displaced by a submerged grain is not an air interface.
        float aeration = u.sandCount ? 1 - smoothstep(0.01f, 0.4f, float(sand[i].volume) / transferScale) : 1;
        float breaking = surface * aeration * smoothstep(0.09f, 0.85f, shear + 0.08f * length(pic));
        p.foam = saturate(p.foam * (1 - 1.55f * u.dt) + breaking * u.dt * (6 + p.seed * 9));
        float2 transport = mix(mid, pic, surface);
        // Repulsion is a local impulse. Applying it after projection keeps
        // a radial brush effective even in a completely submerged region.
        if (u.interactionMode == 2) {
            float2 d = p.position - u.obstaclePos;
            float f = saturate(1 - length(d) / (u.obstacleRadius * 1.5f));
            float2 kick = d * rsqrt(max(dot(d,d), 1e-9f)) * (f * f * u.interactionStrength * 55 * u.dt);
            v += kick;
            transport += kick;
        }
        // Weak drag represents losses at the front and back of the tank.
        // Express it per second so subdivision does not change the damping.
        p.velocity = limitLength(v, 12) * (1 - 0.105f * u.dt);
        p.position += limitLength(transport, 12) * u.dt;
        confine(p, u);
    }
    if (u.sampleSpeed != 0) {
        // One atomic per SIMD group. Even at the 12 unit/s velocity cap,
        // a million particles fit into a 32-bit sum with four fraction bits.
        float v2 = simd_sum(min(dot(p.velocity, p.velocity), 144.0f));
        if (lane == 0) atomic_fetch_add_explicit(energy, uint(round(16 * v2)), memory_order_relaxed);
    }
    particles[id] = p;
    if (p.phase == 1 || (p.phase == 0 && needsNeighbors(u))) {
        int2 bin = int2(p.position / (u.particleRadius * 3.4f));
        int next = atomic_exchange_explicit(&heads[bucket(bin, u)], int(id), memory_order_relaxed);
        nodes[id] = {p.position, next, waterBondAxis(p, u)};
    }
}

static void terrainContact(thread float2 &p, thread float2 &v, float radius, bool grain,
                           const device float4 *bed, const device float4 *before, constant Uniforms &u) {
    float h = terrainAt(bed, p.x, u).x;
    if (u.dt == 0) {
        float old = terrainAt(before, p.x, u).x;
        // Compress the occupied column proportionally rather than snapping
        // every submerged particle onto a single line under a new ridge.
        float headroom = u.domainSize.y - radius - p.y;
        p.y += max(0.0f, h - old) * saturate(headroom / max(0.001f, u.domainSize.y - 2*radius - old));
    }
    if (p.y > h + radius || h <= 0) return;
    float dx = max(radius, u.domainSize.x / float(u.terrainCount));
    float slope = (terrainAt(bed, p.x+dx, u).x - terrainAt(bed, p.x-dx, u).x) / (2*dx);
    float2 n = normalize(float2(-slope,1));
    p.y = h + radius;
    float inward = min(0.0f, dot(v,n));
    v -= inward * n;
    if (grain) v *= max(0.0f, 1 + inward * u.sandFriction / max(length(v), 1e-5f));
}

template <bool bonded>
static void separateWater(thread Particle &p, uint id, const device int *heads,
                          const device Neighbor *nodes, constant Uniforms &u) {
    float reach = 3.4f * u.particleRadius;
    int2 bin = int2(p.position / reach);
    float2 delta = 0, cohesion = 0;
    float diameter = 2 * u.particleRadius;
    float2 axis = bonded ? float2(nodes[id].bondAxis) : float2(0);
    float contacts = 0;
    // Walk the three buckets of each row in parallel. Each list still has
    // its own 32-visit limit. Use our own valid node for exhausted lists
    // and skip it before accumulating forces.
    for (int y = -1; y <= 1; ++y) {
        uint center = bucket(bin + int2(0, y), u);
        int3 list = int3(heads[(center - 1) & u.binMask], heads[center], heads[(center + 1) & u.binMask]);
        for (uint visit = 0; any(list >= 0) && visit < 32; ++visit) {
            int3 index = select(list, int3(id), list < 0);
            Neighbor row[3] = { nodes[index.x], nodes[index.y], nodes[index.z] };
            #pragma unroll
            for (uint x = 0; x < 3; ++x) {
                int j = list[x];
                if (j < 0) continue;
                Neighbor b = row[x];
                float2 d = p.position - b.position;
                float r2 = dot(d, d);
                if (j != int(id) && r2 < reach * reach) {
                    float r = sqrt(r2);
                    float2 n = d * rsqrt(max(r2, 1e-16f));
                    if (r < 1e-8f) {
                        float angle = noise01(id ^ uint(j)) * 6.2831853f;
                        n = float2(cos(angle), sin(angle)) * (id < uint(j) ? 1.0f : -1.0f);
                    }
                    bool frozen = all(b.bondAxis == half2(0));
                    float overlap = max(0.0f, diameter - r);
                    float weight = frozen ? 0.95f : (u.separateParticles ? 0.46f : 0.0f);
                    delta += n * (overlap * weight);
                    contacts += float(overlap > 0 && weight > 0);
                    float f = saturate((r - diameter) / (reach - diameter));
                    cohesion -= n * (4 * f * (1 - f) * u.surfaceTension);
                    if (bonded && !frozen) {
                        // Four lobes per partner. Reversing the pair leaves
                        // the alignment unchanged and reverses only the force.
                        float2 dir = float2(n.x*n.x - n.y*n.y, 2*n.x*n.y);
                        float pair = bondAlignment(axis, dir) * bondAlignment(float2(b.bondAxis), dir);
                        // Resist compression, attract across a small gap, then
                        // release smoothly as the pair leaves the search radius.
                        float gap = r / diameter - 1.04f;
                        float pull = smoothstep(0.0f, 0.12f, gap) * (1 - smoothstep(0.12f, 0.66f, gap));
                        float push = 1 - smoothstep(-0.12f, 0.0f, gap);
                        cohesion += n * (u.hydrogenStrength * (push - 1.25f * pair * pull));
                    }
                }
                list[x] = b.next;
            }
        }
    }
    p.position += limitLength(delta / max(1.0f, contacts * 0.45f), u.particleRadius);
    p.velocity += limitLength(cohesion, 4.0f) * (u.dt * 0.73f);
    confine(p, u);
}

// Match the local shape recorded at freezing. Distances are independent
// of orientation, so pieces can turn and make new contacts. Only
// read the immutable post-advection snapshot when measuring strain.
static float2 iceCorrection(Particle p, uint id, const device int *heads,
                            const device Neighbor *nodes, const device float4 *rest,
                            const device IceState *ice, constant Uniforms &u) {
    float reach = 3.4f * u.particleRadius;
    int2 bin = int2(p.position / reach);
    float2 reference = rest[id].xy;
    float2 correction = 0;
    float count = 0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int j = heads[bucket(bin + int2(x,y), u)];
            for (uint visit = 0; j >= 0 && visit < 32; visit++) {
                Neighbor n = nodes[j];
                float2 d = p.position - n.position;
                float r2 = dot(d, d);
                if (j != int(id) && r2 < reach * reach && all(n.bondAxis == half2(0))) {
                    float r = sqrt(r2);
                    float initial = length((reference - rest[j].xy) * u.domainSize);
                    float gap = 2 * u.particleRadius;
                    // Unrelated pieces repel on contact without gluing together.
                    uint other = atomic_load_explicit(&ice[j].parent, memory_order_relaxed);
                    bool linked = uint(p.foam) - 1 == other && initial < reach;
                    float target = linked ? max(initial, gap) : 1.13f * gap;
                    if (linked || r < target) {
                        correction += d * ((target - r) / max(r, 1e-7f));
                        count++;
                    }
                }
                j = n.next;
            }
        }
    }
    return limitLength(correction / max(2.0f, count), 0.55f * u.particleRadius);
}

template <bool bonded>
kernel void waterSeparate(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                          const device int *heads [[buffer(2)]], const device Neighbor *nodes [[buffer(3)]],
                          const device float4 *bed [[buffer(4)]], const device float4 *thermal [[buffer(5)]],
                          const device IceState *ice [[buffer(6)]],
                          uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    Particle p = particles[id];
    if (p.phase == 0 && needsNeighbors(u)) separateWater<bonded>(p, id, heads, nodes, u);
    if (p.phase == 1) {
        float2 correction = iceCorrection(p, id, heads, nodes, thermal, ice, u);
        uint root = uint(p.foam) - 1;
        moveIce(p, ice[root].motion, nodes[root].position, u);
        p.position += correction;
        confine(p, u);
    }
    if (u.terrainCount)
        terrainContact(p.position, p.velocity, u.particleRadius, false, bed, bed, u);
    particles[id].position = p.position;
    particles[id].velocity = p.velocity;
}

// Compile both variants so the common path needs no bond calculations or
// storage for their intermediate values in the inner loop.
template [[host_name("waterSeparate")]]
kernel void waterSeparate<false>(constant Uniforms &, device Particle *, const device int *,
                                  const device Neighbor *, const device float4 *, const device float4 *, const device IceState *, uint);
template [[host_name("waterSeparateBonded")]]
kernel void waterSeparate<true>(constant Uniforms &, device Particle *, const device int *,
                                 const device Neighbor *, const device float4 *, const device float4 *, const device IceState *, uint);

// MARK: - Surface reconstruction and lighting
static float2 waterClip(float2 world, constant Uniforms &u) {
    return ((world - u.zoomOffset) * 2 / u.domainSize - 1) * u.zoomLevel;
}
static float worldToPixels(constant Uniforms &u) {
    return u.viewportSize.y * u.zoomLevel / u.domainSize.y;
}
static float particlePixels(float radius, constant Uniforms &u) {
    return max(1.5f, 2 * radius * worldToPixels(u));
}

// Match the inspector's Celsius stops in the BGRA8Unorm presentation target.
static float3 temperatureColor(float t) {
    float3 c = mix(float3(117,154,255), float3(72,230,255), saturate((t + 30) / 30));
    c = mix(c, float3(22,149,189), saturate(t / 20));
    c = mix(c, float3(255,211,110), saturate((t - 20) / 45));
    c = mix(c, float3(255,86,58), saturate((t - 65) / 35));
    return c / 255;
}

struct Splat {
    float4 position [[position]];
    float size [[point_size]];
    half4 field;
};

vertex Splat waterSplatVertex(const device Particle *particles [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                              const device IceState *ice [[buffer(2)]],
                              uint id [[vertex_id]]) {
    Particle p = particles[id];
    float2 clip = waterClip(p.position, u);
    float radius = u.particleRadius * worldToPixels(u) * u.surfaceScale;
    float support = max(2.0f, 3.8f * radius);
    // Normalize a compact cubic kernel to unit density at hexagonal packing.
    float weight = 5.21f * radius * radius / (support * support);
    // Steam and submerged gas are drawn separately. Bubble growth shares
    // the foam channel and must not whiten the reconstructed surface.
    if (p.phase >= 2) clip = -100;
    // Wet sand contributes to density (R). In map mode use G as the water
    // and ice weight so it alone normalizes the signed heat sum in alpha.
    float foam = u.showTemperature ? 1.0f : (p.phase == 1 ? 0 : p.foam);
    float heat = u.showTemperature ? p.heat : saturate((p.heat - 45) / 65);
    // In the normal view only hot liquid needs the positive alpha range.
    if (!u.showTemperature && p.phase == 1) heat = -float(ice[id].seam);
    return { float4(clip, 0, 1), 2 * support,
             half4(float4(1, foam, p.phase == 1 ? 1 : 0, heat) * weight) };
}

fragment half4 waterSplatFragment(Splat in [[stage_in]], float2 coord [[point_coord]]) {
    half2 q = half2(coord * 2 - 1);
    half w = saturate(1.0h - dot(q,q));
    return in.field * (w * w * w);
}

vertex float4 waterScreenVertex(uint id [[vertex_id]]) {
    return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1);
}

static float waterHash(float2 p) {
    float3 a = fract(p.xyx * float3(0.1031f, 0.1030f, 0.0973f));
    a += dot(a, a.yzx + 33.33f);
    return fract((a.x + a.y) * a.z);
}

static float waterNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f*f*(3-2*f);
    return mix(mix(waterHash(i), waterHash(i+float2(1,0)), f.x),
               mix(waterHash(i+float2(0,1)), waterHash(i+1), f.x), f.y);
}

static float3 environment(float2 uv) {
    float2 d = uv - float2(0.42f, -0.36f);
    float light = saturate(1 - 0.66f * dot(d, d));
    return float3(0.017f, 0.034f, 0.061f) + float3(0.033f, 0.062f, 0.09f) * light * light;
}

static float gridLines(float2 q, float2 pixel) {
    float2 edge = abs(fract(q + 0.5f) - 0.5f) / pixel;
    return (1 - smoothstep(0.18f, 0.92f, min(edge.x, edge.y))) * (1 - smoothstep(0.32f, 0.7f, max(pixel.x, pixel.y)));
}

constexpr sampler linearField(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
static float fieldAt(texture2d<half> field, float2 uv, float lod) {
    return float(field.sample(linearField, uv, level(lod)).r);
}

static float2 densitySlope(texture2d<half> field, float2 uv, float2 dx, float lod) {
    return float2(fieldAt(field, uv - float2(dx.x, 0), lod) - fieldAt(field, uv + float2(dx.x, 0), lod),
                  fieldAt(field, uv - float2(0, dx.y), lod) - fieldAt(field, uv + float2(0, dx.y), lod));
}

// A cutaway through weathered sandstone. Bedding stays anchored in world
// space while the loose top layer and damp edge follow the changing surface.
static float3 riverbedColor(float2 p, float4 column, float original, float slope, float pixel) {
    float depth = column.x - p.y;
    float ripple = waterNoise(p * float2(2.6f, 4.1f));
    float seam = p.y + 0.07f*ripple + 0.013f*waterNoise(p*16) + 0.04f*sin(p.x*3);
    float layers = waterNoise(float2(p.x * 0.6f, seam * 24));
    float fine = waterNoise(float2(p.x * 3, seam * 112));
    float dust = waterHash(floor(p * 265));
    float grit = waterNoise(p*89);
    float3 rock = mix(float3(0.18,0.108,0.099), float3(0.60,0.335,0.19),
                      saturate(0.78f*layers + 0.3f*fine + 0.23f*(ripple-0.5f)));
    rock *= 0.83f + 0.22f*grit + 0.12f*dust;
    rock *= 1 - 0.26f*smoothstep(0.72f,0.9f,fine);
    float crust = depth - 0.012f*grit - 0.018f*ripple;
    float3 top = mix(float3(0.49,0.29,0.16), float3(1.0,0.805,0.50), 0.45f*grit + 0.55f*dust);
    float change = column.x - original;
    float stripped = smoothstep(0.0f,0.065f,-change);
    float3 color = mix(top, rock, smoothstep(0.018f,0.058f,crust + 0.048f*stripped));
    float deposit = smoothstep(-0.005f,0.012f, p.y - original + 0.007f*(grit-0.5f));
    float3 silt = mix(float3(0.54,0.325,0.16), float3(0.97,0.74,0.41), dust*0.34f+grit*0.38f+fine*0.28f);
    color = mix(color, silt, deposit*smoothstep(0.002f,0.019f,change));
    color *= 0.72f + 0.28f*exp(-depth*3.6f);
    color *= 1 - float3(0.36,0.28,0.10)*column.z*exp(-depth*8);
    float sun = saturate(dot(normalize(float2(-slope,1)), float2(-0.62f,0.78f)));
    color += float3(0.33,0.27,0.17) * sun * (1-smoothstep(0.0f, max(2*pixel,0.007f), depth));
    return color;
}

static float3 suspendedSilt(float3 color, float2 world, float4 column, const device float4 *bed, constant Uniforms &u) {
    float d = max(0.0f, world.y - column.x);
    if (d > 0.95f) return color;
    float2 q = world * float2(10,18) + float2(0, -u.time*0.85f);
    float curl = waterNoise(q * 0.38f);
    float x = world.x + (curl - 0.5f) * min(0.42f, d);
    float spread = 0.008f + min(0.055f, 0.18f*d);
    float4 cloud = 0.5f * terrainAt(bed, x, u)
                 + 0.25f * (terrainAt(bed, x-spread, u) + terrainAt(bed, x+spread, u));
    float amount = smoothstep(0.0f,0.09f,cloud.y);
    float billow = waterNoise(q + float2(-cloud.w, curl));
    float plume = amount * exp(-d / (0.035f + 0.19f * amount)) * (0.28f + 0.64f*billow);
    plume *= 1 - smoothstep(0.50f,0.95f,d);
    return mix(color, float3(0.77,0.51,0.27) * (0.68f + 0.45f*billow), plume);
}

fragment float4 waterComposite(float4 position [[position]], constant Uniforms &u [[buffer(1)]],
                               const device float4 *bed [[buffer(2)]],
                               texture2d<half> field [[texture(0)]]) {
    float2 uv = position.xy / u.viewportSize;
    float2 world = (float2(uv.x, 1-uv.y) - 0.5f) * u.domainSize / u.zoomLevel + u.domainSize * 0.5f + u.zoomOffset;
    float2 cell = world / u.domainSize * float2(u.gridRes);
    float2 cellPixel = float2(u.gridRes) / (u.viewportSize * u.zoomLevel);
    float grid = u.showGrid ? gridLines(cell, cellPixel) : 0.0f;
    float3 bg = environment(uv) + float3(0.047f,0.078f,0.096f) * grid;
    float4 column = 0;
    if (u.terrainCount) {
        column = terrainAt(bed, world.x, u);
        if (world.y < column.x) {
            float dx = u.domainSize.x / float(u.terrainCount);
            float slope = (terrainAt(bed, world.x+dx, u).x - terrainAt(bed, world.x-dx, u).x) / (2*dx);
            float original = terrainAt(bed+u.terrainCount, world.x, u).x;
            return float4(riverbedColor(world, column, original, slope, 1/worldToPixels(u)), 1);
        }
    }
    if (u.renderMode == 0) return float4(bg, 1);
    if (u.renderMode == 2) {
        float2 texel = max(float2(3), 0.5f * u.pixelSize / cellPixel);
        float2 center = (floor(position.xy / texel) + 0.5f) * texel;
        float4 state = float4(field.sample(linearField, center / u.viewportSize, level(0)));
        float2 local = abs(fract(position.xy / texel) - 0.5f) * texel;
        float2 size = texel * 0.5f - local;
        if (u.showTemperature) {
            float3 color = temperatureColor(state.a / max(state.g, 1e-5f));
            float coverage = step(0.22f, state.g) * smoothstep(0.05f, 0.95f, min(size.x, size.y));
            return float4(mix(bg, color, coverage), 1);
        }
        float3 color = mix(float3(0.04,0.32,0.89), float3(0.07,0.96,0.95), saturate(state.r * 0.8f));
        if (u.terrainCount) color = suspendedSilt(color, world, column, bed, u);
        color = mix(color, float3(0.85f,0.99f,1), saturate(state.g + state.b));
        color = mix(color, float3(0.11f,0.43f,0.61f), saturate(-state.a));
        return float4(mix(bg, color, smoothstep(0.05f, 0.95f, min(size.x,size.y)) * step(0.22f, state.r)), 1);
    }

    float4 state = float4(field.sample(linearField, uv, level(0)));
    float density = state.r;
    float aa = clamp(fwidth(density) * 0.58f, 0.012f, 0.155f);
    float coverage = smoothstep(0.235f - aa, 0.235f + aa, density);
    if (coverage <= 0) return float4(bg, 1);

    float px = worldToPixels(u);
    float2 texel = 1 / (u.viewportSize * u.surfaceScale);
    float radius = max(1.0f, u.particleRadius * px * u.surfaceScale);
    float band = max(radius * 2, 0.009f * px * u.surfaceScale);
    float lod = max(0.0f, log2(band) - 0.65f);
    float2 fine = densitySlope(field, uv, texel * radius * 0.8f, max(0.0f, lod - 1.85f));
    float2 broad = densitySlope(field, uv, texel * band * 1.8f, lod + 0.75f);
    float2 slope = fine * 0.84f + broad * 0.59f;
    float edge = saturate(length(slope));
    float2 outward = slope * rsqrt(max(dot(slope,slope), 1e-6f));
    if (u.showTemperature) {
        // Restrict highlights to the meniscus so the interior can be read
        // against the legend even under waves, foam and suspended sediment.
        float weight = max(state.g, 1e-5f);
        float3 color = temperatureColor(state.a / weight);
        float frozen = saturate(state.b / weight);
        if (frozen > 0) color *= 1 + 0.18f * frozen * (waterNoise(world * 105) - 0.5f);
        float highlight = saturate(dot(outward, float2(-0.39f, -0.921f)));
        color *= 1 - 0.14f * edge * (1 - highlight);
        color = mix(color, float3(1), 0.48f * edge * highlight * highlight);
        color += grid * 0.09f;
        return float4(mix(bg, color, coverage * smoothstep(0.01f, 0.16f, state.g)), 1);
    }
    float2 warp = outward * edge * u.refractStrength * float2(u.viewportSize.y / u.viewportSize.x, 1);

    // Estimate the optical path to the illuminated surface at several scales.
    // Empty space above a broken wave lets more light through than a deep pool.
    float2 ray = float2(-0.23f, -1) * px / u.viewportSize;
    float depth = 0;
    for (int j = 0; j < 7; ++j) {
        float h = 0.014f * exp2(float(j) * 1.09f);
        float2 at = uv + h * ray;
        float level = max(0.0f, log2(h * px * u.surfaceScale) - 1.5f);
        depth += saturate(fieldAt(field, at, level)) * h * 0.58f * saturate(at.y * 50);
    }
    float body = smoothstep(0.24f, 0.9f, fieldAt(field, uv, lod + 0.6f));
    float thickness = (0.12f * body + depth) * smoothstep(0.15f, 0.87f, density);
    float3 transmission = exp(-float3(6.2, 2.65, 1.35) * thickness);
    float3 deep = float3(0.008f,0.103f,0.23f);
    float3 lit = float3(0.23f,0.88f,0.99f);
    float3 color = mix(deep, lit, transmission);
    // Sample a blurred interface along the light ray. Adjacent refracted
    // rays gather or spread depending on the curvature overhead.
    float2 surfaceUV = uv + ray * min(depth * 1.34f, 1.4f);
    float focusBand = max(band * 3, px * u.surfaceScale * 0.046f);
    float2 lens = texel * focusBand;
    float surfaceLOD = log2(max(1.0f, focusBand));
    float left = fieldAt(field, surfaceUV - float2(lens.x, 0), surfaceLOD);
    float middle = fieldAt(field, surfaceUV, surfaceLOD);
    float right = fieldAt(field, surfaceUV + float2(lens.x, 0), surfaceLOD);
    float lensPower = saturate(depth * 4) * saturate(u.refractStrength * 12);
    float focus = clamp(2 * middle - left - right, -0.28f, 0.28f) * lensPower;
    color *= 1 + 0.48f * focus;
    float2 causticUV = world + float2(warp.x, -warp.y) * 0.8f;
    causticUV.x += (right - left) * 0.12f * lensPower;
    float beam = causticUV.x * 5.4f - causticUV.y * 1.2f;
    float caustic = waterNoise(float2(beam, u.time * 0.35f + causticUV.y * 0.55f))
                  + 0.42f * waterNoise(float2(beam * 2.3f, u.time * -0.45f + causticUV.y));
    float glow = u.sssIntensity;
    color *= 0.87f + 0.19f * caustic;
    color += float3(0.01f,0.12f,0.13f) * glow * smoothstep(0.84f, 1.4f, caustic) * body;
    float refracted = fieldAt(field, uv + warp, lod);
    color = mix(color, environment(uv + warp), 0.32f * edge * (1 - saturate(refracted)));
    if (u.showGrid) {
        float2 bent = cell + float2(warp.x, -warp.y) * u.viewportSize * cellPixel;
        color += gridLines(bent, cellPixel) * float3(0.025f, 0.085f, 0.105f);
    }

    // Two soft-box reflections and grazing light on the curved meniscus.
    float light = saturate(dot(outward, float2(-0.39f,-0.921f)));
    float back = saturate(dot(outward, float2(0.69f,0.724f)));
    float edgeLight = edge * (0.08f + 0.54f * pow(light, 7.0f) + 0.27f * pow(back, 12.0f));
    float3 normal = normalize(float3(slope * 1.6f, 0.3f + 0.7f * body));
    float3 reflected = reflect(float3(0, 0, -1), normal);
    float strip = 1 - smoothstep(0.025f, 0.12f, abs(reflected.y + 0.79f));
    edgeLight += strip * smoothstep(0.12f, 0.64f, edge) * 0.40f;
    float rim = 1 - smoothstep(0.24f, 0.49f, density);
    float fresnel = pow(1 - saturate(density * 0.94f), 3.0f);
    color = mix(color, float3(0.018f,0.19f,0.35f), 0.53f * edge * smoothstep(0.42f,0.78f,density));
    color += float3(0.86f,0.99f,1) * (edgeLight * (0.4f + glow * 0.6f) + 0.36f * rim + 0.32f * fresnel);

    if (u.terrainCount) color = suspendedSilt(color, world, column, bed, u);
    float3 channels = saturate(state.gba / max(0.08f, density));
    if (channels.x + channels.y > 0.001f) {
        float grain = waterHash(floor(causticUV * 245));
        float texture = waterNoise(causticUV * 105);
        float froth = saturate(channels.x * (0.58f + texture * 1.25f + grain * 0.42f));
        color = mix(color, float3(0.86f,0.97f,1), froth);
        float3 frost = mix(float3(0.31f,0.69f,0.92f), float3(0.9f,1,1), texture * 0.7f + grain * 0.3f);
        float crack = saturate(-state.a / max(0.08f, density));
        frost = mix(frost, float3(0.07f,0.36f,0.54f), 0.86f * smoothstep(0.12f,0.72f,crack));
        frost += float3(0.17f,0.19f,0.21f) * (1 - smoothstep(0.0f,0.13f,abs(crack - 0.17f)));
        color = mix(color, frost, channels.y);
    }
    color = mix(color, float3(1.0f, 0.76f, 0.40f), channels.z * 0.22f);
    float contact = min(min(world.x, u.domainSize.x - world.x), min(world.y, u.domainSize.y - world.y));
    color *= 0.73f + 0.27f * smoothstep(0.0f, 0.055f, contact);
    color += (waterHash(position.xy) - 0.5f) / 255;
    return float4(mix(bg, color, coverage), 1);
}

vertex Splat waterPointVertex(const device Particle *particles [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                              uint id [[vertex_id]]) {
    Particle p = particles[id];
    if (u.renderMode != 0 && p.phase < 2) return {float4(-10,-10,0,1), 1, half4(0)};
    float2 clip = waterClip(p.position, u);
    float size = particlePixels(u.particleRadius, u);
    if (p.phase == 3) {
        // Small nuclei grow to a stable per-particle diameter. Flatten the
        // larger bubbles slightly and keep the rim readable at low zoom.
        float growth = smoothstep(0.0f, 1.0f, p.foam);
        float variation = fract(p.seed * 37.19f);
        float scale = mix(1.55f, 3.25f + 3.6f * variation * variation * variation, growth);
        float diameter = clamp(size * scale, 3.0f + 1.5f * growth, 56.0f);
        float aspect = 1 + 0.15f * growth * variation;
        // Bubble temperatures exceed the condensation point, so they also
        // serve as a distinct tag above the usual phase codes 0 through 3.
        float tag = u.showTemperature ? p.heat : 3.0f;
        return {float4(clip, 0, 1), diameter, half4(1 / diameter, aspect, 0.48f + 0.52f * growth, tag)};
    }
    if (p.phase == 2) {
        size = clamp(size * (10.0f + p.seed * 8), 10.0f, 104.0f);
        half3 color = u.showTemperature ? half3(temperatureColor(p.heat)) : half3(0.78h, 0.91h, 1.0h);
        return {float4(clip, 0, 1), size, half4(color, 2.0h)};
    }
    float3 color = mix(float3(0.07,0.43,0.95), float3(0.18,0.93,1), saturate(length(p.velocity) * 0.28f));
    color = mix(color, float3(0.94,0.99,1), saturate(p.foam));
    if (p.phase == 1) color = float3(0.67f,0.9f,1);
    if (u.showTemperature) color = temperatureColor(p.heat);
    return {float4(clip, 0, 1), size, half4(half3(color), half(p.phase))};
}

fragment half4 waterPointFragment(Splat in [[stage_in]], float2 coord [[point_coord]]) {
    half2 q = half2(coord * 2 - 1);
    if (in.field.w >= 3) {
        half aa = in.field.x;
        q.y *= in.field.y;
        half r = length(q);
        half coverage = 1 - smoothstep(0.94h - aa, 0.94h + aa, r);
        // A clear center, dark silhouette, reflected sky and a small
        // lower caustic opposite the upper-left soft-box reflection.
        half facing = dot(q, half2(-0.55h, -0.835h));
        half side = dot(q, half2(0.835h, -0.55h));
        half glint = 1 - smoothstep(0.055h, 0.17h + aa, length(half2(facing - 0.57h, side * 0.53h)));
        half rim = smoothstep(0.58h - aa, 0.83h, r);
        half inner = 1 - smoothstep(0.75h - aa, 0.86h + aa, r);
        half arc = inner * (0.44h + 0.56h * smoothstep(0.3h, 0.73h, -facing));
        half3 tint = mix(half3(0.015h, 0.08h, 0.19h), half3(0.61h, 0.96h, 1), arc);
        if (in.field.w > 3) {
            half3 heat = half3(temperatureColor(float(in.field.w)));
            tint = mix(heat, mix(heat * 0.25h, half3(1), arc), rim);
        }
        half3 color = mix(tint, half3(1), glint);
        half alpha = max(0.045h + 0.59h * rim + 0.26h * arc * rim, glint);
        if (in.field.w > 3) alpha = max(alpha, 0.55h);
        return half4(color, coverage * alpha * in.field.z);
    }
    if (in.field.w == 2) {
        half w = saturate(1 - dot(q, q));
        return half4(in.field.rgb, 0.026h * w * w * w);
    }
    return half4(in.field.rgb, 1 - smoothstep(0.8h, 1.0h, length(q)));
}

struct Brush {
    float4 position [[position]];
    float2 local;
};
vertex Brush waterBrushVertex(constant Uniforms &u [[buffer(1)]], uint id [[vertex_id]]) {
    float2 local = float2(id & 1, id / 2) * 2.4f - 1.2f;
    return {float4(waterClip(u.obstaclePos + local * u.obstacleRadius, u), 0, 1), local};
}

fragment float4 waterBrushFragment(Brush in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    constexpr float3 colors[7] = {
        {1,0.61,0.27}, {0.78,0.43,1}, {1,0.85,0.22}, {0.14,0.8,1}, {0.6,1,0.96}, {1,0.34,0.11}, {1,0.78,0.43}
    };
    float r = length(in.local);
    float3 tint = colors[clamp(u.interactionMode,0,6)];
    if (u.interactionMode == 7)
        tint = u.terrainCarve ? float3(1,0.49,0.34) : float3(0.88,0.66,0.4);
    float aa = 1 / (u.obstacleRadius * worldToPixels(u));
    if (u.interactionMode == 0) {
        float3 normal = float3(in.local, sqrt(saturate(1-r*r)));
        float light = saturate(dot(normal, float3(-0.44,0.6,0.67)));
        float spec = pow(saturate(dot(normal, normalize(float3(-0.29,0.39,1)))), 74.0f);
        return float4(tint * (0.39f + light * 0.61f) + spec + 0.28f * pow(r,6.0f), 1 - smoothstep(1-aa,1+aa,r));
    }
    float ring = 1 - smoothstep(aa, 2.1f * aa, abs(r-1));
    float tick = 1 - smoothstep(aa, aa*2, abs(r-0.085f));
    if (u.interactionMode == 7) {
        float2 p = abs(in.local);
        float line = max(p.x - 0.24f, p.y);
        if (!u.terrainCarve) line = min(line, max(p.y - 0.24f, p.x));
        tick = 1 - smoothstep(aa, aa*2, line);
    }
    return float4(tint, 0.96f * ring + 0.68f * tick + 0.13f * saturate(1 - r*r));
}

// MARK: - Granular sediment in Water
// Grains follow the water spacing fitted at scene creation. Liquid volume
// expansion doesn't inflate the grains already resting on the floor.
struct SandGrain {
    float2 position, velocity;
    float radius, seed, wetness, support;
};

kernel void waterSandEmit(device SandGrain *grains [[buffer(0)]], constant EmitUniforms &e [[buffer(1)]],
                          constant Uniforms &u [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= e.count) return;
    uint i = e.startIndex + id;
    float seed = noise01(i + 1u);
    float diameter = 2 * u.visualParticleRadius;
    float radius = u.visualParticleRadius * (0.92f + 0.16f * seed);
    uint across = uint(clamp((u.domainSize.x / diameter - 0.5f) / 1.14f, 1.0f, 12.0f));
    uint rows = (e.count + across - 1u) / across;
    uint cols = (e.count + rows - 1u) / rows;
    float2 offset = float2(id % cols, id / cols) - 0.5f * float2(cols - 1u, rows - 1u);
    offset.x += 0.45f * (noise01(e.startIndex + 97u) - 0.5f);
    offset.y += (rows == 1 ? 1.65f : 0.75f) * (noise01(i + 41u) - 0.5f);
    float2 pad = min(0.5f * u.domainSize, diameter * (0.57f * float2(cols, rows) + float2(0.25f, 0.92f)));
    float2 pos = clamp(e.position, pad, u.domainSize - pad) + offset * (1.06f * diameter);
    pos = clamp(pos, float2(radius), u.domainSize - radius);
    float2 v = float2(0.35f * (noise01(i + 28u) - 0.5f), -1.45f - 0.35f * seed);
    grains[i] = {pos, v, radius, seed, 0, 0};
}

kernel void waterSandResize(device SandGrain *g [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                            constant float2 &scale [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.sandCount) return;
    float r = g[id].radius * sqrt(scale.x * scale.y);
    g[id].radius = r;
    g[id].position = clamp(g[id].position * scale, float2(r), u.domainSize - r);
    g[id].velocity *= scale;
}

kernel void waterSandShake(device SandGrain *g [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                           uint id [[thread_position_in_grid]]) {
    if (id >= u.sandCount) return;
    float2 q = g[id].position;
    g[id].velocity += float2(sin(q.y * 9 + u.time) + 0.4f * cos(q.x * 11), cos(q.x * 7 + u.time) + 0.6f) * 2.1f;
}

kernel void waterSandClear(constant Uniforms &u [[buffer(0)]], device int *heads [[buffer(1)]],
                           device SandDeposit *deposits [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id < u.sandBinSide * u.sandBinSide) heads[id] = -1;
    if (id < (u.gridRes.x + 2) * (u.gridRes.y + 2)) deposits[id] = {};
}

static int2 sandBin(float2 p, constant Uniforms &u) {
    return int2(p / (2.9f * u.visualParticleRadius));
}

// Wrap the lookup, not the tank. The exact distance test rejects unrelated
// grains sharing a bucket, including across a wrap boundary.
static uint sandBucket(int2 bin, constant Uniforms &u) {
    uint2 wrapped = uint2(bin) & (u.sandBinSide - 1u);
    return wrapped.x + wrapped.y * u.sandBinSide;
}

static float2 constrainSand(float2 p, float radius, constant Uniforms &u) {
    if (u.interactionMode == 0) {
        float2 d = p - u.obstaclePos;
        float r = u.obstacleRadius + radius;
        if (dot(d,d) < r*r) p = u.obstaclePos + r * (dot(d,d) > 1e-10f ? normalize(d) : float2(0,1));
    }
    return clamp(p, float2(radius), u.domainSize - radius);
}

// Deposit the counter-impulse on the staggered faces and solid area at cell
// centers. Use the same bilinear weights and fixed point scale as waterScatter.
static void sandTransfer(device SandAccum *out, float2 q, float2 impulse, float area, uint width) {
    uint cell = indexOf(uint2(q), width);
    uint xb = cell - (fract(q.y) < 0.5f ? width + 2 : 0);
    uint yb = cell - (fract(q.x) < 0.5f ? 1 : 0);
    float2 f = fract(q), h = fract(q - 0.5f);
    for (uint y = 0; y < 2; y++) {
        for (uint x = 0; x < 2; x++) {
            uint k = x + y * (width + 2);
            float2 face = float2(x ? f.x : 1-f.x, y ? f.y : 1-f.y);
            float2 center = float2(x ? h.x : 1-h.x, y ? h.y : 1-h.y);
            int2 amount = int2(round(impulse * face * center.yx * transferScale));
            atomic_fetch_add_explicit(&out[xb+k].x, amount.x, memory_order_relaxed);
            atomic_fetch_add_explicit(&out[yb+k].y, amount.y, memory_order_relaxed);
            uint volume = uint(round(area * center.x * center.y * transferScale));
            atomic_fetch_add_explicit(&out[xb+yb-cell+k].volume, volume, memory_order_relaxed);
        }
    }
}

kernel void waterSandPredict(constant Uniforms &u [[buffer(0)]], device SandGrain *grains [[buffer(1)]],
                             device float2 *positions [[buffer(2)]], device atomic_int *heads [[buffer(3)]],
                             device int *links [[buffer(4)]], const device Cell *grid [[buffer(5)]],
                             const device float4 *faces [[buffer(6)]], device SandAccum *out [[buffer(7)]],
                             uint id [[thread_position_in_grid]]) {
    if (id >= u.sandCount) return;
    SandGrain g = grains[id];
    float2 q = min(g.position / u.domainSize * float2(u.gridRes), float2(u.gridRes) - 0.0001f);
    Cell cell = grid[indexOf(uint2(q), u.gridRes.x)];
    float density = float(cell.density) / (transferScale * u.particleRestDensity);
    float wet = smoothstep(0.04f, 0.72f, density);
    g.wetness = max(smoothstep(0.02f, 0.28f, density), g.wetness - u.dt * 0.6f);
    float2 p = g.position;
    if (cell.kind & frozenCell) {
        // A trapped grain rides with the moving ice until the cell thaws.
        g.velocity = sampleMAC(faces, q, u.gridRes).zw;
        p = constrainSand(p + u.dt * g.velocity, g.radius, u);
        g.position = p;
        g.support = -1;
    } else {
        float2 flow = sampleMAC(faces, q, u.gridRes).zw; // Before external forces.
        float relativeSize = g.radius / u.visualParticleRadius;
        float drag = 1 - exp(-7.6f * wet * u.dt / relativeSize);
        float2 exchange = limitLength(flow - g.velocity, 5) * drag;
        float area = M_PI_F * g.radius * g.radius / (u.spacing * u.spacing);
        float mass = 2.6f * min(area, 1.5f) * u.particleRestDensity;
        sandTransfer(out, q, -exchange * mass, area, u.gridRes.x);
        g.velocity += exchange + u.gravity * (u.dt * (1 - wet / 2.6f));
        if (u.interactionMode == 1 || u.interactionMode == 2) {
            float2 d = p - u.obstaclePos;
            float distance = length(d);
            float2 n = d / max(distance, 1e-5f);
            float f = saturate(1 - distance / (u.obstacleRadius * 2.6f));
            float2 force = u.interactionMode == 1 ? float2(-n.y,n.x) * 33 : n * 55 + u.obstacleVel * 4;
            g.velocity += force * (f * f * u.dt * u.interactionStrength);
        }
        g.velocity = limitLength(g.velocity, min(6.0f, 1.62f * g.radius / u.dt));
        g.support = 0;
        p = constrainSand(p + u.dt * g.velocity, g.radius, u);
    }
    grains[id] = g;
    positions[id] = p;
    uint bucket = sandBucket(sandBin(p, u), u);
    links[id] = atomic_exchange_explicit(&heads[bucket], int(id), memory_order_relaxed);
}

kernel void waterSandReact(constant Uniforms &u [[buffer(0)]], const device Cell *grid [[buffer(1)]],
                           device float4 *faces [[buffer(2)]], const device SandDeposit *deposits [[buffer(3)]],
                           uint id [[thread_position_in_grid]]) {
    uint2 size = u.gridRes + 2;
    if (id >= size.x * size.y) return;
    int2 impulse = int2(deposits[id].x, deposits[id].y);
    if (!any(impulse != 0)) return;
    uint2 c = coords(id, size.x);
    Cell g = grid[id];
    uint2 masks = uint2(grid[id - uint(c.x > 0)].kind, grid[id - uint(c.y > 0) * size.x].kind) | g.kind;
    float2 mass = max(float2(g.wx, g.wy), 0.45f * transferScale * u.particleRestDensity);
    float2 kick = clamp(float2(impulse) / mass, -0.42f, 0.42f);
    // Keep the unforced reference in zw intact for FLIP.
    faces[id].xy += select(float2(0), kick, masks == water);
}

// Project disk contacts and oppose relative sliding up to a Coulomb limit.
// A lower grain carries more load, so a stack can support its top layers
// without a separate pressure solve. The support direction follows tilt.
kernel void waterSandRelax(constant Uniforms &u [[buffer(0)]], const device SandGrain *grains [[buffer(1)]],
                           const device float2 *positions [[buffer(2)]], device float2 *result [[buffer(3)]],
                           const device int *heads [[buffer(4)]], const device int *links [[buffer(5)]],
                           uint id [[thread_position_in_grid]]) {
    if (id >= u.sandCount) return;
    SandGrain g = grains[id];
    float2 p = positions[id];
    if (g.support < 0) { result[id] = p; return; }
    int2 bin = sandBin(p, u);
    float2 up = -u.gravity / max(0.1f, length(u.gravity));
    float2 correction = 0;
    float weight = 0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int j = heads[sandBucket(bin + int2(x,y), u)];
            // Bound the work when the nozzle is held inside an existing bed.
            for (int visit = 0; j >= 0 && visit < 32; visit++, j = links[j]) {
                if (j == int(id)) continue;
                float2 d = p - positions[j];
                float d2 = dot(d,d);
                float r = g.radius + grains[j].radius;
                if (d2 >= r*r) continue;
                float distance = sqrt(d2);
                float2 n = d / max(distance, 1e-7f);
                if (distance < 1e-7f) {
                    float angle = noise01(id ^ uint(j)) * (2*M_PI_F);
                    n = float2(cos(angle), sin(angle)) * (id < uint(j) ? -1.0f : 1.0f);
                }
                float depth = r - distance;
                float2 tangent = float2(-n.y,n.x);
                float slip = dot((p - g.position) - (positions[j] - grains[j].position), tangent);
                float friction = u.sandFriction * depth;
                float w = grains[j].support < 0 ? 1 : 0.5f + 0.36f * dot(n,up);
                correction += w * (n * depth - tangent * clamp(slip, -friction, friction));
                weight += w;
            }
        }
    }
    p += limitLength(correction / max(1.0f, weight * 0.68f), 0.55f * g.radius);
    result[id] = constrainSand(p, g.radius, u);
}

kernel void waterSandFinish(constant Uniforms &u [[buffer(0)]], device SandGrain *grains [[buffer(1)]],
                            const device float2 *positions [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.sandCount || grains[id].support < 0) return;
    SandGrain g = grains[id];
    float2 p = positions[id];
    float2 v = (p - g.position) / u.dt;
    float2 up = -u.gravity / max(0.1f, length(u.gravity));
    float support = saturate(dot(v - g.velocity, up) / max(0.001f, length(u.gravity) * u.dt));
    bool2 wall = p <= g.radius + 1e-6f || p >= u.domainSize - g.radius - 1e-6f;
    if (any(wall)) {
        float2 friction = abs(g.velocity.yx) * u.sandFriction;
        v -= select(float2(0), clamp(v, -friction, friction), wall.yx);
        v = select(v, float2(0), wall);
    }
    // Dissipate impact energy and arrest slow creep on supported grains.
    float speed = length(v);
    float resistance = support * u.sandFriction * length(u.gravity) * u.dt;
    v *= max(0.0f, 1 - 0.6f * resistance / max(speed, 1e-6f));
    g.velocity = limitLength(v, min(1.62f * g.radius / u.dt, length(g.velocity) + 0.55f));
    g.position = p;
    g.support = support;
    grains[id] = g;
}

// Include the submerged solid fraction when reconstructing the interface.
// Otherwise every patch of displaced water looks like a bright air bubble.
vertex Splat waterSandSplatVertex(const device SandGrain *grains [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                                  uint id [[vertex_id]]) {
    SandGrain g = grains[id];
    float radius = g.radius * worldToPixels(u) * u.surfaceScale;
    float support = max(2.0f, 3.6f * radius);
    float height = 4 * radius * radius / (support * support);
    return { float4(waterClip(g.position,u), 0, 1), 2 * support, half4(half(g.wetness * height), 0, 0, 0) };
}

// A stable mix of quartz, ochre and darker mineral chips. The cut faces
// travel with each grain, including when the camera zooms into the bed.
vertex Splat waterSandVertex(const device SandGrain *grains [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                             uint id [[vertex_id]]) {
    SandGrain g = grains[id];
    float pixels = particlePixels(g.radius, u);
    return { float4(waterClip(g.position,u), 0, 1), pixels,
             half4(g.seed, g.wetness, noise01(id + 521u), min(0.4f, 1.25f / pixels)) };
}

fragment half4 waterSandFragment(Splat in [[stage_in]], float2 coord [[point_coord]]) {
    float seed = float(in.field.x);
    float2 p = coord * 2 - 1;
    float a = float(in.field.z) * (2 * M_PI_F);
    float2 axis = float2(cos(a), sin(a));
    float2 q = abs(float2(dot(p, axis), dot(p, float2(-axis.y,axis.x))));
    float r = max(max(0.91f * q.x, (0.99f + seed * 0.14f) * q.y), (0.67f + seed * 0.09f) * (q.x + q.y));
    float edge = max(0.012f, float(in.field.w));
    float alpha = 1 - smoothstep(0.88f - edge, 0.88f + edge, r);
    float kind = fract(seed * 53.17f);
    float3 color = mix(float3(0.77,0.44,0.18), float3(1,0.86,0.55), kind);
    if (kind > 0.87f) color = float3(1,0.94,0.78);
    if (kind < 0.08f) color = float3(0.58,0.34,0.21);
    color = mix(color, color * float3(0.83,0.79,0.71) + float3(0.014,0.039,0.105), float(in.field.y));
    float cut = dot(p, float2(-0.57,-0.82));
    float light = 1.04f + 0.25f * cut + 0.08f * step(q.x,q.y) - 0.32f * smoothstep(0.58f,0.9f,r);
    color = color * light + float3(1,0.91,0.66) * (0.24f * smoothstep(0.45f,0.65f,cut));
    return half4(half3(color), half(alpha));
}

// MARK: - Editable riverbed and hydraulic erosion
struct TerrainStroke {
    float2 start, end;
    float radius;
    uint carve;
};

kernel void waterTerrainPaint(constant Uniforms &u [[buffer(0)]], device float4 *bed [[buffer(1)]],
                              device float4 *before [[buffer(2)]], const device TerrainStroke *strokes [[buffer(3)]],
                              constant uint &count [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.terrainCount) return;
    float x = (float(id) + 0.5f) * u.domainSize.x / float(u.terrainCount);
    float4 column = bed[id];
    before[id] = column;
    for (uint i = 0; i < count; i++) {
        TerrainStroke s = strokes[i];
        float dx = s.end.x - s.start.x;
        float t = abs(dx) < 1e-6f ? 1.0f : saturate((x - s.start.x) / dx);
        float2 point = mix(s.start, s.end, t);
        if (abs(x - point.x) >= s.radius) continue;
        float feather = smoothstep(0.08f, 1.0f, abs(x - point.x) / s.radius);
        float top = 0.92f * u.domainSize.y;
        float height = mix(clamp(point.y, 0.0f, top), s.carve ? top : 0.0f, feather);
        column.x = s.carve ? min(column.x, height) : max(column.x, height);
    }
    if (column.x != before[id].x) bed[id+u.terrainCount].x = column.x;
    bed[id] = column;
}

// Sample only wet cells just above the bed. Fast tangential flow and
// impinging jets entrain soil. A slowing current returns its excess load.
kernel void waterTerrainExchange(constant Uniforms &u [[buffer(0)]], const device float4 *bed [[buffer(1)]],
                                 device float4 *scratch [[buffer(2)]], const device Cell *grid [[buffer(3)]],
                                 const device float4 *faces [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.terrainCount) return;
    float4 c = bed[id];
    float dx = u.domainSize.x / float(u.terrainCount);
    float x = (float(id) + 0.5f) * dx;
    float2 scale = float2(u.gridRes) / u.domainSize;
    float2 velocity = 0;
    float weight = 0;
    for (uint k = 0; k < 4; k++) {
        float2 q = float2(x, c.x) * scale + float2(0, 0.58f + float(k));
        if (q.y >= float(u.gridRes.y)) break;
        uint cell = indexOf(uint2(q), u.gridRes.x);
        if (grid[cell].kind != water) continue;
        float density = float(grid[cell].density) / (transferScale * u.particleRestDensity);
        float w = saturate(density) * (1 - 0.23f * float(k));
        velocity += sampleMAC(faces, q, u.gridRes).xy * w;
        weight += w;
    }
    float wet = smoothstep(0.12f, 1.15f, weight);
    velocity *= wet / max(weight, 0.01f);
    float slope = (terrainAt(bed, x+dx, u).x - terrainAt(bed, x-dx, u).x) / (2*dx);
    float2 tangent = normalize(float2(1,slope));
    float shear = abs(dot(velocity, tangent));
    float impact = max(0.0f, -dot(velocity, float2(-tangent.y,tangent.x)));
    float capacity = 0.036f * u.domainSize.y * smoothstep(0.28f, 2.0f, shear + 0.65f * impact);
    float exchange = (capacity - c.y) * saturate(u.dt * u.erosionRate * (capacity > c.y ? 3.4f : 2.6f));
    exchange = clamp(exchange, max(-c.y, c.x - u.domainSize.y * 0.94f), c.x);
    c.x -= exchange;
    c.y += exchange;
    c.z = max(wet, c.z - u.dt * 0.35f);
    c.w = mix(c.w, velocity.x, saturate(24 * u.dt));
    scratch[id] = c;
}

// A signed flux belongs to a shared edge. Both adjacent columns evaluate
// the same flux, so soil cannot disappear in transit or leak at the walls.
static float2 terrainFlux(float4 a, float4 b, float dx, constant Uniforms &u) {
    float step = b.x - a.x;
    float speed = 0.5f * (a.w + b.w);
    float fraction = clamp(speed * u.dt / dx, -0.45f, 0.45f);
    float carried = fraction * (fraction > 0 ? a.y : b.y);
    // Turbulent mixing spreads load at convergences. Limit the two incoming
    // faces to the available space and each outgoing face to half the load.
    carried += (a.y - b.y) * min(0.16f, 20*u.dt) * min(a.z,b.z);
    float maximum = 0.052f * u.domainSize.y;
    carried = clamp(carried, -0.49f * min(b.y, maximum-a.y), 0.49f * min(a.y, maximum-b.y));
    if (step * sign(carried) > 2 * u.spacing) carried = 0;
    // Saturated banks slump when the local slope exceeds the repose angle.
    float loose = max(0.0f, abs(step) - 0.82f * dx);
    float slide = -sign(step) * loose * max(a.z,b.z) * min(0.22f, u.dt * u.erosionRate * 23);
    return float2(slide, carried);
}

kernel void waterTerrainTransport(constant Uniforms &u [[buffer(0)]], const device float4 *scratch [[buffer(1)]],
                                  device float4 *bed [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.terrainCount) return;
    float4 c = scratch[id];
    if (u.erosionRate > 0) {
        float dx = u.domainSize.x / float(u.terrainCount);
        float2 left = id > 0 ? terrainFlux(scratch[id-1], c, dx, u) : float2(0);
        float2 right = id+1 < u.terrainCount ? terrainFlux(c, scratch[id+1], dx, u) : float2(0);
        c.xy += left - right;
    }
    bed[id] = c;
}

kernel void waterTerrainResolve(constant Uniforms &u [[buffer(0)]], const device float4 *bed [[buffer(1)]],
                                const device float4 *before [[buffer(2)]], device Particle *particles [[buffer(3)]],
                                device SandGrain *grains [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    // Brush edits have dt == 0. During integration water contacts have
    // their own place in waterSeparate, so only the grains need this pass.
    if (u.dt == 0 && id < u.numParticles) {
        Particle p = particles[id];
        terrainContact(p.position, p.velocity, u.particleRadius, false, bed, before, u);
        particles[id].position = p.position;
        particles[id].velocity = p.velocity;
    }
    if (id < u.sandCount) {
        SandGrain g = grains[id];
        terrainContact(g.position, g.velocity, g.radius, true, bed, before, u);
        grains[id] = g;
    }
}
