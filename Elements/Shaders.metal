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
};

struct EmitUniforms {
    float2 position;
    uint startIndex, count;
    float time;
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

static float weightedNeighbors(const device float *p, Equation e, uint i, uint w) {
    return dot(float4(e.links), float4(p[i-1], p[i+1], p[i-w], p[i+w]));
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
    float target = (e.rhs + weightedNeighbors(pressure, e, i, size.x + 2)) / float(e.diagonal);
    pressure[i] = mix(pressure[i], target, 1.2f);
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
            rhs += e.rhs + weightedNeighbors(pressure, e, i, w) - pressure[i] * (dot(l, float4(1)) + float(e.freeSurface));
        }
    }
    coarseEq[id] = equation(links * 0.5f, a * 0.5f, rhs);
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
    pressure[i] += 0.82f * (9 * center + 3 * (x+y) + xy) / 16.0f;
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
// exact distance and cell tests.
struct Neighbor { float2 position; int next; float phase; };
static uint bucket(int2 c, constant Uniforms &u) {
    return ((uint(c.x) * 73856093u) ^ (uint(c.y) * 19349663u)) & u.binMask;
}

kernel void waterAdvect(constant Uniforms &u [[buffer(0)]], device Particle *particles [[buffer(1)]],
                        const device float4 *faces [[buffer(2)]], const device Cell *grid [[buffer(3)]],
                        device atomic_int *heads [[buffer(4)]], device Neighbor *nodes [[buffer(5)]],
                        uint id [[thread_position_in_grid]]) {
    if (id >= u.numParticles) return;
    Particle p = particles[id];
    float2 scale = float2(u.gridRes) / u.domainSize;
    if (p.phase == 2) {
        float drift = sin(p.seed * 63 + u.time * 3 + p.position.y * 6);
        p.velocity += (float2(drift * 1.2f, 1.6f) - p.velocity) * (2.2f * u.dt);
        p.position += p.velocity * u.dt;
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
        p.velocity = limitLength(v, 12);
        p.position += limitLength(transport, 12) * u.dt;
        confine(p, u);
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
                if (j != int(id) && r2 < reach * reach && all(int2(b.position / reach) == key)) {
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
