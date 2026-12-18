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
    if (id >= u.numParticles || p[id].phase == 1) return;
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
constant uint air = 0, water = 1, ice = 2, body = 4;
struct Accum {
    atomic_int vx, vy;
    atomic_uint wx, wy, density, kind;
};
struct Cell {
    int vx, vy;
    uint wx, wy, density, kind;
};

static uint indexOf(uint2 c, uint width) { return c.x + 1 + (c.y + 1) * (width + 2); }
static uint2 coords(uint id, uint width) { return uint2(id % width, id / width); }

kernel void waterClear(constant Uniforms &u [[buffer(0)]], device Cell *grid [[buffer(1)]],
                       device int *heads [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id <= u.binMask) heads[id] = -1;
    uint2 size = u.gridRes + 2;
    if (id >= size.x * size.y) return;
    uint2 c = coords(id, size.x);
    uint kind = any(c == 0) || any(c == size - 1) ? ice : air;
    if (kind == air && u.interactionMode == 0) {
        float2 d = (float2(c) - 0.5f) * (u.domainSize / float2(u.gridRes)) - u.obstaclePos;
        if (dot(d, d) < u.obstacleRadius * u.obstacleRadius) kind = body;
    }
    grid[id] = {0, 0, 0, 0, 0, kind};
}

// Local heat is carried by particles. Hysteresis prevents rapid flipping at the
// phase boundaries. Vapor cools at the ceiling and returns to the pool as rain.
static void thermalStep(thread Particle &p, constant Uniforms &u) {
    float2 d = p.position - u.obstaclePos;
    float brush = saturate(1 - dot(d, d) / (u.obstacleRadius * u.obstacleRadius));
    float source = u.interactionMode == 4 ? -620.0f : (u.interactionMode == 5 ? 1500.0f : 0.0f);
    float bath = u.temperature + (p.seed - 0.5f) * 1.5f;
    float exchange = p.phase == 2 ? 0.34f : (u.temperature <= 0 || u.temperature >= 100 ? 2.1f : 0.65f);
    p.heat += u.dt * ((bath - p.heat) * exchange + source * brush * u.interactionStrength);
    p.heat = clamp(p.heat, -38.0f, 155.0f);
    if (p.phase == 2 && p.position.y > u.domainSize.y - u.particleRadius * 2.1f && u.temperature < 100)
        p.heat = min(p.heat, 78.0f);
    if (p.heat <= 0 || (p.phase == 1 && p.heat < 1)) {
        p.phase = 1;
        p.velocity = 0;
        p.foam = 0;
    } else if (p.heat >= 100 || (p.phase == 2 && p.heat > 87)) {
        if (p.phase != 2) p.velocity = float2(p.seed - 0.5f, 1.1f + p.seed);
        p.phase = 2;
    } else {
        p.phase = 0;
    }
}

constant float transferScale = 16384.0f;
kernel void waterScatter(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                         device Accum *grid [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    Particle p = particles[id];
    thermalStep(p, u);
    particles[id] = p;
    if (p.phase == 2) return;

    float2 q = clamp(p.position / u.domainSize * float2(u.gridRes), float2(0), float2(u.gridRes) - 0.0001f);
    uint width = u.gridRes.x;
    uint cell = indexOf(min(uint2(q), u.gridRes - 1), width);
    atomic_fetch_or_explicit(&grid[cell].kind, p.phase == 1 ? uint(ice) : uint(water), memory_order_relaxed);
    if (p.phase == 1) return;

    // Four bilinear deposits per component. Fixed-point sums are independent of
    // thread scheduling and avoid floating-point compare/exchange loops.
    float2 fx = fract(q - float2(0, 0.5f));
    float2 fy = fract(q - float2(0.5f, 0));
    float2 fd = fract(q - 0.5f);
    uint xBase = cell - (fract(q.y) < 0.5f ? width + 2 : 0);
    uint yBase = cell - (fract(q.x) < 0.5f ? 1 : 0);
    uint dBase = xBase + yBase - cell;
    for (uint y = 0; y <= 1; y++) {
        for (uint x = 0; x <= 1; x++) {
            uint k = x + y * (width + 2);
            float wx = (x ? fx.x : 1 - fx.x) * (y ? fx.y : 1 - fx.y);
            float wy = (x ? fy.x : 1 - fy.x) * (y ? fy.y : 1 - fy.y);
            float wd = (x ? fd.x : 1 - fd.x) * (y ? fd.y : 1 - fd.y);
            atomic_fetch_add_explicit(&grid[xBase+k].vx, int(round(p.velocity.x * wx * transferScale)), memory_order_relaxed);
            atomic_fetch_add_explicit(&grid[yBase+k].vy, int(round(p.velocity.y * wy * transferScale)), memory_order_relaxed);
            atomic_fetch_add_explicit(&grid[xBase+k].wx, uint(round(wx * transferScale)), memory_order_relaxed);
            atomic_fetch_add_explicit(&grid[yBase+k].wy, uint(round(wy * transferScale)), memory_order_relaxed);
            atomic_fetch_add_explicit(&grid[dBase+k].density, uint(round(wd * transferScale)), memory_order_relaxed);
        }
    }
}

static float2 wallVelocity(uint2 mask, constant Uniforms &u) {
    return select(float2(0), u.obstacleVel, (mask & body) != 0 && (mask & ice) == 0);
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
    v = select(v, wallVelocity(masks, u), masks >= ice);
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
                            device float *pressure [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    uint stride = u.gridRes.x + 2;
    if (id >= stride * (u.gridRes.y + 2)) return;
    if (grid[id].kind != water) {
        pressure[id] = 0;
        eq[id] = {};
        return;
    }
    uint4 neighbors(grid[id-1].kind, grid[id+1].kind, grid[id-stride].kind, grid[id+stride].kind);
    float2 scale = float2(u.gridRes) * u.spacing / u.domainSize;
    float4 metric = scale.xxyy * scale.xxyy;
    float4 links = select(float4(0), metric, neighbors == water);
    float a = dot(select(float4(0), metric, neighbors == air), float4(1));
    float div = dot(float2(faces[id+1].x, faces[id+stride].y) - faces[id].xy, scale);
    float density = float(grid[id].density) / (transferScale * u.particleRestDensity);
    float drift = u.compensateDrift ? min(3.5f, max(density - 1.035f, 0.0f) * 12.0f) * u.spacing : 0;
    eq[id] = equation(links, a, drift - div);
    pressure[id] = u.warmStart > 0 ? pressure[id] * u.warmStart : 0;
}

// Difference form preserves a constant pressure exactly, even when diagonal
// and link coefficients are rounded independently to half precision.
static float residual(const device float *p, Equation e, uint i, uint w) {
    float4 neighborDelta = float4(p[i-1], p[i+1], p[i-w], p[i+w]) - p[i];
    return e.rhs + dot(float4(e.links), neighborDelta) - float(e.freeSurface) * p[i];
}

// Red / black Gauss-Seidel. Every dispatch writes only one parity and only
// reads neighbors of the other parity. A serial Metal encoder orders the colors.
kernel void waterRelax(constant uint2 &size [[buffer(0)]], const device Equation *eq [[buffer(1)]],
                       device float *pressure [[buffer(2)]], constant uint &parity [[buffer(3)]],
                       uint id [[thread_position_in_grid]]) {
    uint2 c = coords(id, (size.x + 1) / 2);
    c.x = c.x * 2 + ((c.y + parity) & 1);
    if (any(c >= size)) return;
    uint i = indexOf(c, size.x);
    Equation e = eq[i];
    if (e.diagonal == 0) return;
    pressure[i] += 1.2f * residual(pressure, e, i, size.x + 2) / float(e.diagonal);
}

// Restrict the residual over a 2x2 block. Coarse edges only connect wet
// children that actually share an open face. This preserves solid barriers.
kernel void waterRestrict(constant uint2 &fine [[buffer(0)]], const device Equation *eq [[buffer(1)]],
                          const device float *pressure [[buffer(2)]], device Equation *coarseEq [[buffer(3)]],
                          device float *correction [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    uint2 size = (fine + 1) / 2;
    uint2 c = coords(id, size.x + 2);
    if (c.y >= size.y + 2) return;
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
                         const device Equation *coarseEq [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    if (id >= fine.x * fine.y) return;
    uint2 c = coords(id, fine.x);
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
    float2 projected = select(f.xy - grad, f.xy, masks >= ice);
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
struct Neighbor { float2 position; int next; float phase; };
static uint bucket(int2 c, constant Uniforms &u) {
    // Keep adjacent bins contiguous for coherent SIMD gathers. Restrict the
    // pitch to avoid repeating a bucket inside a single 3x3 search.
    uint pitch = min(uint(ceil(u.domainSize.x / (u.particleRadius * 3.4f))) + 1, u.binMask / 3);
    return (uint(c.x) + uint(c.y) * pitch) & u.binMask;
}

kernel void waterAdvect(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                        const device float4 *faces [[buffer(2)]], const device Cell *grid [[buffer(3)]],
                        device atomic_int *heads [[buffer(4)]], device Neighbor *nodes [[buffer(5)]],
                        device atomic_uint *energy [[buffer(6)]],
                        uint id [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]]) {
    if (id >= u.numParticles) return;
    Particle p = particles[id];
    float2 scale = float2(u.gridRes) / u.domainSize;
    if (p.phase == 2) {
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
    } else if (p.phase == 0) {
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
        float breaking = surface * smoothstep(0.09f, 0.85f, shear + 0.08f * length(pic));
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
    if (p.phase != 2 && (u.separateParticles != 0 || u.surfaceTension > 0 || u.useHydrogenMod != 0)) {
        int2 bin = int2(p.position / (u.particleRadius * 3.4f));
        int next = atomic_exchange_explicit(&heads[bucket(bin, u)], int(id), memory_order_relaxed);
        nodes[id] = {p.position, next, p.phase};
    }
}

kernel void waterSeparate(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                          const device int *heads [[buffer(2)]], const device Neighbor *nodes [[buffer(3)]],
                          uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    Particle p = particles[id];
    if (p.phase != 0) return;
    float reach = 3.4f * u.particleRadius;
    int2 bin = int2(p.position / reach);
    float2 delta = 0, cohesion = 0;
    float diameter = 2 * u.particleRadius;
    float contacts = 0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 key = bin + int2(x, y);
            int j = heads[bucket(key, u)];
            for (uint visit = 0; j >= 0 && visit < 32; ++visit) {
                Neighbor b = nodes[j];
                float2 d = p.position - b.position;
                float r2 = dot(d, d);
                if (j != int(id) && r2 < reach * reach) {
                    float r = sqrt(r2);
                    float2 n = d * rsqrt(max(r2, 1e-16f));
                    if (r < 1e-8f) {
                        float angle = noise01(id ^ uint(j)) * 6.2831853f;
                        n = float2(cos(angle), sin(angle)) * (id < uint(j) ? 1.0f : -1.0f);
                    }
                    if (r < diameter) {
                        if (u.separateParticles || b.phase == 1) {
                            delta += n * (diameter - r) * (b.phase == 1 ? 0.95f : 0.46f);
                            contacts++;
                        }
                    } else {
                        float f = (r - diameter) / (reach - diameter);
                        float bond = u.surfaceTension;
                        if (u.useHydrogenMod) {
                            // Directional attraction favors four local bond axes.
                            float lobe = 1 - 8 * n.x * n.x * n.y * n.y;
                            bond += u.hydrogenStrength * (0.45f + 0.8f * lobe * lobe);
                        }
                        cohesion -= n * (4 * f * (1 - f) * bond);
                    }
                }
                j = b.next;
            }
        }
    }
    p.position += limitLength(delta / max(1.0f, contacts * 0.45f), u.particleRadius);
    p.velocity += limitLength(cohesion, 4.0f) * (u.dt * 0.73f);
    confine(p, u);
    particles[id] = p;
}

// MARK: - Surface reconstruction and lighting
static float2 waterClip(float2 world, constant Uniforms &u) {
    return ((world - u.zoomOffset) * 2 / u.domainSize - 1) * u.zoomLevel;
}
static float worldToPixels(constant Uniforms &u) {
    return u.viewportSize.y * u.zoomLevel / u.domainSize.y;
}

struct Splat {
    float4 position [[position]];
    float size [[point_size]];
    half4 field;
};

vertex Splat waterSplatVertex(const device Particle *particles [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                              uint id [[vertex_id]]) {
    Particle p = particles[id];
    float2 clip = waterClip(p.position, u);
    float radius = u.particleRadius * worldToPixels(u) * u.surfaceScale;
    float support = max(2.0f, 3.8f * radius);
    // Normalize a compact cubic kernel to unit density at hexagonal packing.
    float weight = 5.21f * radius * radius / (support * support);
    if (p.phase == 2) clip = -100;
    return { float4(clip, 0, 1), 2 * support,
             half4(float4(1, p.foam, p.phase == 1 ? 1 : 0, saturate((p.heat - 45) / 65)) * weight) };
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

fragment float4 waterComposite(float4 position [[position]], constant Uniforms &u [[buffer(1)]],
                               texture2d<half> field [[texture(0)]]) {
    float2 uv = position.xy / u.viewportSize;
    float2 world = (float2(uv.x, 1-uv.y) - 0.5f) * u.domainSize / u.zoomLevel + u.domainSize * 0.5f + u.zoomOffset;
    float2 cell = world / u.domainSize * float2(u.gridRes);
    float2 cellPixel = float2(u.gridRes) / (u.viewportSize * u.zoomLevel);
    float grid = u.showGrid ? gridLines(cell, cellPixel) : 0.0f;
    float3 bg = environment(uv) + float3(0.047f,0.078f,0.096f) * grid;
    if (u.renderMode == 0) return float4(bg, 1);
    if (u.renderMode == 2) {
        float2 texel = max(float2(3), 0.5f * u.pixelSize / cellPixel);
        float2 center = (floor(position.xy / texel) + 0.5f) * texel;
        float4 state = float4(field.sample(linearField, center / u.viewportSize, level(0)));
        float2 local = abs(fract(position.xy / texel) - 0.5f) * texel;
        float2 size = texel * 0.5f - local;
        float3 color = mix(float3(0.04,0.32,0.89), float3(0.07,0.96,0.95), saturate(state.r * 0.8f));
        color = mix(color, float3(0.85f,0.99f,1), saturate(state.g + state.b));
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

    float3 channels = saturate(state.gba / max(0.08f, density));
    if (channels.x + channels.y > 0.001f) {
        float grain = waterHash(floor(causticUV * 245));
        float texture = waterNoise(causticUV * 105);
        float froth = saturate(channels.x * (0.58f + texture * 1.25f + grain * 0.42f));
        color = mix(color, float3(0.86f,0.97f,1), froth);
        float3 frost = mix(float3(0.31f,0.69f,0.92f), float3(0.9f,1,1), texture * 0.7f + grain * 0.3f);
        color = mix(color, frost, channels.y);
    }
    color = mix(color, float3(1,0.52f,0.21f), channels.z * 0.58f);
    float contact = min(min(world.x, u.domainSize.x - world.x), min(world.y, u.domainSize.y - world.y));
    color *= 0.73f + 0.27f * smoothstep(0.0f, 0.055f, contact);
    color += (waterHash(position.xy) - 0.5f) / 255;
    return float4(mix(bg, color, coverage), 1);
}

vertex Splat waterPointVertex(const device Particle *particles [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                              uint id [[vertex_id]]) {
    Particle p = particles[id];
    if (u.renderMode != 0 && p.phase != 2) return {float4(-10,-10,0,1), 1, half4(0)};
    float2 clip = waterClip(p.position, u);
    float size = max(1.5f, 2 * u.particleRadius * worldToPixels(u));
    float3 color = mix(float3(0.07,0.43,0.95), float3(0.18,0.93,1), saturate(length(p.velocity) * 0.28f));
    color = mix(color, float3(0.94,0.99,1), p.foam);
    if (p.phase == 1) color = float3(0.67f,0.9f,1);
    if (p.phase == 2) {
        size = clamp(size * (4.5f + p.seed * 4), 5.0f, 72.0f);
        color = float3(0.78f,0.91f,1);
    }
    return {float4(clip, 0, 1), size, half4(half3(color), p.phase == 2 ? 0.078h : 1.0h)};
}

fragment half4 waterPointFragment(Splat in [[stage_in]], float2 coord [[point_coord]]) {
    half r = length(half2(coord - 0.5f)) * 2;
    half alpha = in.field.a < 0.2h ? pow(saturate(1-r*r), 3.0h) : 1 - smoothstep(0.8h, 1.0h, r);
    return half4(in.field.rgb, in.field.a * alpha);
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
    constexpr float3 colors[6] = {
        {1,0.61,0.27}, {0.78,0.43,1}, {1,0.85,0.22}, {0.14,0.8,1}, {0.6,1,0.96}, {1,0.34,0.11}
    };
    float r = length(in.local);
    float3 tint = colors[clamp(u.interactionMode,0,5)];
    float aa = 1 / (u.obstacleRadius * worldToPixels(u));
    if (u.interactionMode == 0) {
        float3 normal = float3(in.local, sqrt(saturate(1-r*r)));
        float light = saturate(dot(normal, float3(-0.44,0.6,0.67)));
        float spec = pow(saturate(dot(normal, normalize(float3(-0.29,0.39,1)))), 74.0f);
        return float4(tint * (0.39f + light * 0.61f) + spec + 0.28f * pow(r,6.0f), 1 - smoothstep(1-aa,1+aa,r));
    }
    float ring = 1 - smoothstep(aa, 2.1f * aa, abs(r-1));
    float tick = 1 - smoothstep(aa, aa*2, abs(r-0.085f));
    return float4(tint, 0.96f * ring + 0.68f * tick + 0.13f * saturate(1 - r*r));
}
