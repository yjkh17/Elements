#include <metal_stdlib>
using namespace metal;

struct FluidSimulationUniforms {
    float3 gridSize;
    float timeStep;
    uint3 gridResolution;
    uint particleCount;
    uint2 particlesResolution;
    uint2 pad0;
    float3 mouseRayOrigin;
    float flipness;
    float3 mouseRayDirection;
    uint gravityEnabled;
    float4 gravityVector;
    float3 mouseVelocity;
    uint frameNumber;
    float elapsedTime;
    float mouseStrength;
    float maxDensity;
    float3 obstacleCenter;
    float obstacleRadius;
    float3 obstacleVelocity;
    uint showObstacle;
    float materialGranularity;
    float materialFriction;
    uint transferMode;
    uint3 pad1;
};

struct FluidRenderUniforms {
    float2 viewportSize;
    float pointSize;
    float time;
    float3 gridSize;
    float obstacleRadius;
    float3 obstacleCenter;
    uint showObstacle;
    float materialGranularity;
    float4x4 projectionMatrix;
    float4x4 viewMatrix;
};

struct CompositeUniforms {
    float2 resolution;
    float fov;
    uint shadowsEnabled;
    uint ambientOcclusionEnabled;
    float time;
    float materialGranularity;
    float4x4 inverseViewMatrix;
    float4x4 lightProjectionViewMatrix;
};

struct FluidSurfaceUniforms {
    float3 gridSize;
    uint particleCount;
    uint3 surfaceResolution;
    uint maxVertices;
    float particleRadius;
    float isoLevel;
    float time;
    uint debugMode;
    float4x4 projectionMatrix;
    float4x4 viewMatrix;
    float4x4 lightProjectionViewMatrix;
};

struct FluidSurfaceVertex {
    float4 position;
    float4 normalSpeed;
};

constant float velocityScale = 4096.0;
constant float weightScale = 4096.0;
constant float surfaceDensityScale = 1024.0;
constant float surfaceSpeedScale = 128.0;

static uint scalarCellCount(constant FluidSimulationUniforms &u) {
    return u.gridResolution.x * u.gridResolution.y * u.gridResolution.z;
}

static uint velocityCellCount(constant FluidSimulationUniforms &u) {
    uint3 r = u.gridResolution + 1;
    return r.x * r.y * r.z;
}

static uint scalarIndex(uint3 cell, constant FluidSimulationUniforms &u) {
    return cell.x + cell.y * u.gridResolution.x + cell.z * u.gridResolution.x * u.gridResolution.y;
}

static uint velocityIndex(uint3 cell, constant FluidSimulationUniforms &u) {
    uint3 r = u.gridResolution + 1;
    return cell.x + cell.y * r.x + cell.z * r.x * r.y;
}

static uint3 scalarCellFromIndex(uint index, constant FluidSimulationUniforms &u) {
    uint x = index % u.gridResolution.x;
    uint y = (index / u.gridResolution.x) % u.gridResolution.y;
    uint z = index / (u.gridResolution.x * u.gridResolution.y);
    return uint3(x, y, z);
}

static uint3 velocityCellFromIndex(uint index, constant FluidSimulationUniforms &u) {
    uint3 r = u.gridResolution + 1;
    uint x = index % r.x;
    uint y = (index / r.x) % r.y;
    uint z = index / (r.x * r.y);
    return uint3(x, y, z);
}

static uint3 scalarCellForPosition(float3 position, constant FluidSimulationUniforms &u) {
    float3 normalized = clamp(position / u.gridSize, float3(0.0), float3(0.99999));
    return uint3(normalized * float3(u.gridResolution));
}

static float smoothstep01(float edge0, float edge1, float x) {
    float t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

static float3 readGridVelocity(const device float4 *gridVelocity, int3 cell, constant FluidSimulationUniforms &u) {
    int3 maxCell = int3(u.gridResolution);
    uint3 clampedCell = uint3(clamp(cell, int3(0), maxCell));
    return gridVelocity[velocityIndex(clampedCell, u)].xyz;
}

static float readPressure(const device float *pressure, int3 cell, constant FluidSimulationUniforms &u) {
    int3 maxCell = int3(u.gridResolution) - 1;
    uint3 clampedCell = uint3(clamp(cell, int3(0), maxCell));
    return pressure[scalarIndex(clampedCell, u)];
}

static float sampleVelocityComponent(const device float4 *gridVelocity, float3 gridPosition, uint component, constant FluidSimulationUniforms &u) {
    gridPosition = clamp(gridPosition, float3(0.0), float3(u.gridResolution));
    // Clamp the lower corner once. At the far wall the fraction is
    // exactly one, so the upper tap remains on the last valid face.
    uint3 baseCell = min(uint3(gridPosition), u.gridResolution - 1);
    float3 fraction = gridPosition - float3(baseCell);
    uint base = velocityIndex(baseCell, u);
    uint row = u.gridResolution.x + 1;
    uint plane = row * (u.gridResolution.y + 1);
    float c000 = gridVelocity[base][component];
    float c100 = gridVelocity[base + 1][component];
    float c010 = gridVelocity[base + row][component];
    float c110 = gridVelocity[base + row + 1][component];
    float c001 = gridVelocity[base + plane][component];
    float c101 = gridVelocity[base + plane + 1][component];
    float c011 = gridVelocity[base + plane + row][component];
    float c111 = gridVelocity[base + plane + row + 1][component];

    float x00 = mix(c000, c100, fraction.x);
    float x10 = mix(c010, c110, fraction.x);
    float x01 = mix(c001, c101, fraction.x);
    float x11 = mix(c011, c111, fraction.x);
    float y0 = mix(x00, x10, fraction.y);
    float y1 = mix(x01, x11, fraction.y);
    return mix(y0, y1, fraction.z);
}

static float3 sampleGridVelocity(const device float4 *gridVelocity, float3 position, constant FluidSimulationUniforms &u) {
    float3 gridPosition = position / u.gridSize * float3(u.gridResolution);
    return float3(
        sampleVelocityComponent(gridVelocity, float3(gridPosition.x, gridPosition.y - 0.5, gridPosition.z - 0.5), 0, u),
        sampleVelocityComponent(gridVelocity, float3(gridPosition.x - 0.5, gridPosition.y, gridPosition.z - 0.5), 1, u),
        sampleVelocityComponent(gridVelocity, float3(gridPosition.x - 0.5, gridPosition.y - 0.5, gridPosition.z), 2, u)
    );
}

kernel void binFluidParticles(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    const device float4 *positions [[buffer(1)]],
    device atomic_uint *heads [[buffer(2)]],
    device uint *links [[buffer(3)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= u.particleCount) { return; }
    uint3 size = 2 * u.gridResolution + 1;
    float3 shift = fract(float(u.frameNumber & 4095u) * float3(0.754878, 0.569840, 0.438579));
    uint3 cell = min(uint3(positions[id].xyz * float3(size - 1) / u.gridSize + shift), size - 1);
    uint index = cell.x + size.x * (cell.y + size.y * cell.z);
    links[id] = atomic_exchange_explicit(&heads[index], id, memory_order_relaxed);
}

// A single writer per bin can move each pair symmetrically without floating
// point atomics or a second position buffer. Bound work in dense cells.
kernel void separateFluidPairs(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    device float4 *positions [[buffer(1)]],
    const device uint *heads [[buffer(2)]],
    const device uint *links [[buffer(3)]],
    uint id [[thread_position_in_grid]]
) {
    uint3 size = 2 * u.gridResolution + 1;
    if (id >= size.x * size.y * size.z) { return; }
    uint a = heads[id];
    float spacing = 0.35 * u.gridSize.x / float(u.gridResolution.x);
    float relaxation = min(0.34, 20.4 * u.timeStep);
    for (uint pair = 0; pair < 4 && a < u.particleCount; ++pair) {
        uint b = links[a];
        if (b >= u.particleCount) { break; }
        float3 pa = positions[a].xyz;
        float3 pb = positions[b].xyz;
        float3 delta = pa - pb;
        float distanceSquared = dot(delta, delta);
        if (distanceSquared < spacing * spacing) {
            float d = sqrt(distanceSquared);
            float3 direction = d > 1e-6 ? delta / d : normalize(float3(
                (a & 1) ? 1.0 : -1.0, (b & 2) ? 1.0 : -1.0, (a & 4) ? 1.0 : -1.0));
            float3 offset = direction * ((spacing - d) * relaxation);
            positions[a].xyz = clamp(pa + offset, float3(0.01), u.gridSize - 0.01);
            positions[b].xyz = clamp(pb - offset, float3(0.01), u.gridSize - 0.01);
        }
        a = links[b];
    }
}

kernel void clearFluidGrid(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    device float4 *gridVelocity [[buffer(1)]],
    device float4 *originalGridVelocity [[buffer(2)]],
    device float *divergence [[buffer(3)]],
    device float *pressure [[buffer(4)]],
    device float *pressureTemp [[buffer(5)]],
    device int *velocitySumX [[buffer(6)]],
    device int *velocitySumY [[buffer(7)]],
    device int *velocitySumZ [[buffer(8)]],
    device uint *weightX [[buffer(9)]],
    device uint *weightY [[buffer(10)]],
    device uint *weightZ [[buffer(11)]],
    device uint *densityWeight [[buffer(12)]],
    device uint *marker [[buffer(13)]],
    uint id [[thread_position_in_grid]]
) {
    if (id < velocityCellCount(u)) {
        gridVelocity[id] = float4(0.0);
        originalGridVelocity[id] = float4(0.0);
        velocitySumX[id] = 0;
        velocitySumY[id] = 0;
        velocitySumZ[id] = 0;
        weightX[id] = 0;
        weightY[id] = 0;
        weightZ[id] = 0;
    }
    if (id < scalarCellCount(u)) {
        divergence[id] = 0.0;
        pressure[id] = 0.0;
        pressureTemp[id] = 0.0;
        marker[id] = 0;
    }
    if (id < velocityCellCount(u)) {
        densityWeight[id] = 0;
    }
}

// Each staggered face component has its own eight-node support.
// Unsigned comparisons reject negative indices at the lower walls too.
static inline void scatterFace(float3 p, float v, device atomic_int *sum,
                               device atomic_uint *weights, constant FluidSimulationUniforms &u) {
    int3 base = int3(floor(p));
    float3 f = fract(p);
    for (int i = 0; i < 8; ++i) {
        int3 offset = int3(i & 1, (i >> 1) & 1, i >> 2);
        uint3 cell = uint3(base + offset);
        if (any(cell > u.gridResolution)) { continue; }
        float3 w = select(1.0 - f, f, offset != 0);
        float weight = w.x * w.y * w.z;
        uint index = velocityIndex(cell, u);
        atomic_fetch_add_explicit(&sum[index], int(round(v * weight * velocityScale)), memory_order_relaxed);
        atomic_fetch_add_explicit(&weights[index], uint(round(weight * weightScale)), memory_order_relaxed);
    }
}

kernel void particleToGrid(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    const device float4 *positions [[buffer(1)]],
    const device float4 *velocities [[buffer(2)]],
    device atomic_int *velocitySumX [[buffer(3)]],
    device atomic_int *velocitySumY [[buffer(4)]],
    device atomic_int *velocitySumZ [[buffer(5)]],
    device atomic_uint *weightX [[buffer(6)]],
    device atomic_uint *weightY [[buffer(7)]],
    device atomic_uint *weightZ [[buffer(8)]],
    device atomic_uint *densityWeight [[buffer(9)]],
    device atomic_uint *marker [[buffer(10)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= u.particleCount) { return; }
    float3 position = positions[id].xyz;
    float3 p = position / u.gridSize * float3(u.gridResolution);
    float3 v = velocities[id].xyz;
    atomic_store_explicit(&marker[scalarIndex(scalarCellForPosition(position, u), u)], 1u, memory_order_relaxed);
    scatterFace(p - float3(0, 0.5, 0.5), v.x, velocitySumX, weightX, u);
    scatterFace(p - float3(0.5, 0, 0.5), v.y, velocitySumY, weightY, u);
    scatterFace(p - float3(0.5, 0.5, 0), v.z, velocitySumZ, weightZ, u);

    int3 base = int3(floor(p - 0.5));
    float3 f = fract(p - 0.5);
    for (int i = 0; i < 8; ++i) {
        int3 offset = int3(i & 1, (i >> 1) & 1, i >> 2);
        uint3 cell = uint3(base + offset);
        if (any(cell >= u.gridResolution)) { continue; }
        float3 w = select(1.0 - f, f, offset != 0);
        uint weight = uint(round(w.x * w.y * w.z * weightScale));
        atomic_fetch_add_explicit(&densityWeight[velocityIndex(cell, u)], weight, memory_order_relaxed);
    }
}

kernel void normalizeGrid(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    device float4 *gridVelocity [[buffer(1)]],
    const device int *velocitySumX [[buffer(2)]],
    const device int *velocitySumY [[buffer(3)]],
    const device int *velocitySumZ [[buffer(4)]],
    const device uint *weightX [[buffer(5)]],
    const device uint *weightY [[buffer(6)]],
    const device uint *weightZ [[buffer(7)]],
    device float4 *originalGridVelocity [[buffer(8)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= velocityCellCount(u)) { return; }
    float3 velocity = float3(0.0);
    if (weightX[id] > 0) {
        velocity.x = float(velocitySumX[id]) * weightScale / (velocityScale * float(weightX[id]));
    }
    if (weightY[id] > 0) {
        velocity.y = float(velocitySumY[id]) * weightScale / (velocityScale * float(weightY[id]));
    }
    if (weightZ[id] > 0) {
        velocity.z = float(velocitySumZ[id]) * weightScale / (velocityScale * float(weightZ[id]));
    }
    gridVelocity[id] = float4(velocity, 0.0);
    originalGridVelocity[id] = float4(velocity, 0.0);
}

kernel void addForce(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    device float4 *gridVelocity [[buffer(1)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= velocityCellCount(u)) { return; }
    float3 velocity = gridVelocity[id].xyz;
    if (u.gravityEnabled != 0) {
        velocity += u.gravityVector.xyz * mix(40.0, 54.0, u.materialGranularity) * u.timeStep;
    }

    uint3 cell = velocityCellFromIndex(id, u);
    float3 xPosition = float3(float(cell.x), float(cell.y) + 0.5, float(cell.z) + 0.5) / float3(u.gridResolution) * u.gridSize;
    float3 yPosition = float3(float(cell.x) + 0.5, float(cell.y), float(cell.z) + 0.5) / float3(u.gridResolution) * u.gridSize;
    float3 zPosition = float3(float(cell.x) + 0.5, float(cell.y) + 0.5, float(cell.z)) / float3(u.gridResolution) * u.gridSize;
    float3 ray = normalize(u.mouseRayDirection);
    float3 influence = float3(
        smoothstep01(1.0, 0.9, max(0.0, length(cross(ray, xPosition - u.mouseRayOrigin)) / 5.0)),
        smoothstep01(1.0, 0.9, max(0.0, length(cross(ray, yPosition - u.mouseRayOrigin)) / 5.0)),
        smoothstep01(1.0, 0.9, max(0.0, length(cross(ray, zPosition - u.mouseRayOrigin)) / 5.0))
    );
    float timeRamp = smoothstep01(0.0, 1.0 / 200.0, u.timeStep);
    velocity += u.mouseVelocity * influence * mix(3.0, 1.45, u.materialGranularity) * timeRamp * u.mouseStrength;
    gridVelocity[id] = float4(velocity, 0.0);
}

kernel void enforceBoundaries(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    device float4 *gridVelocity [[buffer(1)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= velocityCellCount(u)) { return; }
    uint3 cell = velocityCellFromIndex(id, u);
    float3 velocity = gridVelocity[id].xyz;
    if (cell.x == 0) { velocity.x = 0.0; }
    if (cell.x >= u.gridResolution.x) { velocity.x = 0.0; }
    if (cell.y == 0) { velocity.y = 0.0; }
    if (cell.y >= u.gridResolution.y) { velocity.y = min(velocity.y, 0.0); }
    if (cell.z == 0) { velocity.z = 0.0; }
    if (cell.z >= u.gridResolution.z) { velocity.z = 0.0; }
    gridVelocity[id] = float4(velocity, 0.0);
}

kernel void computeDivergence(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    const device float4 *gridVelocity [[buffer(1)]],
    device float *divergence [[buffer(2)]],
    const device uint *marker [[buffer(3)]],
    const device uint *densityWeight [[buffer(4)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= scalarCellCount(u)) { return; }
    if (marker[id] == 0) {
        divergence[id] = 0.0;
        return;
    }

    int3 cell = int3(scalarCellFromIndex(id, u));
    float leftX = readGridVelocity(gridVelocity, cell, u).x;
    float rightX = readGridVelocity(gridVelocity, cell + int3(1, 0, 0), u).x;
    float bottomY = readGridVelocity(gridVelocity, cell, u).y;
    float topY = readGridVelocity(gridVelocity, cell + int3(0, 1, 0), u).y;
    float backZ = readGridVelocity(gridVelocity, cell, u).z;
    float frontZ = readGridVelocity(gridVelocity, cell + int3(0, 0, 1), u).z;
    float velocityDivergence = (rightX - leftX) + (topY - bottomY) + (frontZ - backZ);
    float density = float(densityWeight[velocityIndex(uint3(cell), u)]) / weightScale;
    float densityLimit = mix(u.maxDensity, u.maxDensity * 2.4, u.materialGranularity);
    divergence[id] = velocityDivergence - max(density - densityLimit, 0.0) * mix(1.0, 0.24, u.materialGranularity);
}

kernel void jacobiPressure(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    const device float *pressure [[buffer(1)]],
    device float *pressureTemp [[buffer(2)]],
    const device float *divergence [[buffer(3)]],
    const device uint *marker [[buffer(4)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= scalarCellCount(u)) { return; }
    if (marker[id] == 0) {
        pressureTemp[id] = 0.0;
        return;
    }

    int3 cell = int3(scalarCellFromIndex(id, u));
    float sum = readPressure(pressure, cell + int3(1, 0, 0), u)
        + readPressure(pressure, cell - int3(1, 0, 0), u)
        + readPressure(pressure, cell + int3(0, 1, 0), u)
        + readPressure(pressure, cell - int3(0, 1, 0), u)
        + readPressure(pressure, cell + int3(0, 0, 1), u)
        + readPressure(pressure, cell - int3(0, 0, 1), u);
    pressureTemp[id] = (sum - divergence[id]) / 6.0;
}

kernel void subtractPressure(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    device float4 *gridVelocity [[buffer(1)]],
    const device float *pressure [[buffer(2)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= velocityCellCount(u)) { return; }
    int3 cell = int3(velocityCellFromIndex(id, u));
    float left = readPressure(pressure, cell + int3(-1, 0, 0), u);
    float right = readPressure(pressure, cell, u);
    float bottom = readPressure(pressure, cell + int3(0, -1, 0), u);
    float top = readPressure(pressure, cell, u);
    float back = readPressure(pressure, cell + int3(0, 0, -1), u);
    float front = readPressure(pressure, cell, u);
    float3 gradient = float3(right - left, top - bottom, front - back);
    gridVelocity[id] = float4(gridVelocity[id].xyz - gradient * mix(1.0, 0.34, u.materialGranularity), 0.0);
}

static inline float transferBlend(constant FluidSimulationUniforms &u) {
    float materialFlipness = mix(u.flipness, 0.34, u.materialGranularity);
    if (u.transferMode == 1) {
        return 1.0;
    }
    if (u.transferMode == 2) {
        return 0.0;
    }
    return materialFlipness;
}

static inline float advectionParticleBlend(constant FluidSimulationUniforms &u) {
    if (u.transferMode == 1 && u.materialGranularity < 0.5) {
        return 0.18;
    }
    return 0.0;
}

kernel void advectParticles(
    constant FluidSimulationUniforms &u [[buffer(0)]],
    device float4 *positions [[buffer(1)]],
    device float4 *velocities [[buffer(2)]],
    const device float4 *randoms [[buffer(3)]],
    const device float4 *gridVelocity [[buffer(4)]],
    const device float4 *originalGridVelocity [[buffer(5)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= u.particleCount) { return; }
    float3 position = positions[id].xyz;
    float blend = advectionParticleBlend(u);
    float3 gridVelocityAtParticle = sampleGridVelocity(gridVelocity, position, u);
    // Reuse the first advection sample for the PIC/FLIP update.
    float3 particleVelocity = gridVelocityAtParticle;
    float ratio = transferBlend(u);
    if (ratio > 0.0) {
        float3 before = sampleGridVelocity(originalGridVelocity, position, u);
        float3 flip = velocities[id].xyz + (gridVelocityAtParticle - before);
        particleVelocity = mix(gridVelocityAtParticle, flip, ratio);
    }
    float gridSpeed = length(gridVelocityAtParticle);
    float particleSpeed = length(particleVelocity);
    if (particleSpeed > gridSpeed * 1.8 + 0.35) {
        particleVelocity *= (gridSpeed * 1.8 + 0.35) / max(particleSpeed, 0.0001);
    }
    float3 velocity = mix(gridVelocityAtParticle, particleVelocity, blend);
    float3 halfwayPosition = position + velocity * u.timeStep * 0.5;
    float3 halfwayGridVelocity = sampleGridVelocity(gridVelocity, halfwayPosition, u);
    float3 halfwayVelocity = mix(halfwayGridVelocity, velocity, blend * 0.5);
    uint x = id % u.particlesResolution.x;
    uint y = id / u.particlesResolution.x;
    uint randomX = (x + u.frameNumber) % u.particlesResolution.x;
    uint randomY = (y + u.frameNumber) % u.particlesResolution.y;
    uint randomIndex = randomY * u.particlesResolution.x + randomX;
    float granularJitter = mix(0.012, 0.004, u.materialGranularity);
    float3 step = halfwayVelocity * u.timeStep + randoms[randomIndex].xyz * granularJitter * length(velocity) * u.timeStep;
    float3 newPosition = clamp(position + step, float3(0.01), u.gridSize - 0.01);
    // Advect along the midpoint grid field, but retain the PIC/FLIP
    // momentum computed above for the next grid scatter.
    float3 newVelocity = particleVelocity;

    float floorContact = 1.0 - smoothstep(0.08, 1.65, newPosition.y);
    float wallContact = max(
        max(1.0 - smoothstep(0.08, 0.9, newPosition.x), 1.0 - smoothstep(0.08, 0.9, u.gridSize.x - newPosition.x)),
        max(1.0 - smoothstep(0.08, 0.9, newPosition.z), 1.0 - smoothstep(0.08, 0.9, u.gridSize.z - newPosition.z))
    );
    float friction = mix(0.72, u.materialFriction, u.materialGranularity);
    float contactFriction = u.materialGranularity * friction * (0.10 + floorContact * 0.78 + wallContact * 0.34);
    newVelocity.xz *= max(0.0, 1.0 - contactFriction);
    newVelocity.y *= mix(1.0, 1.0 - friction * 0.34, u.materialGranularity * floorContact);

    if (u.showObstacle != 0 && u.obstacleRadius > 0.01) {
        float3 fromObstacle = newPosition - u.obstacleCenter;
        float distanceFromCenter = length(fromObstacle);
        if (distanceFromCenter < u.obstacleRadius) {
            float3 normal = distanceFromCenter > 0.0001 ? fromObstacle / distanceFromCenter : normalize(randoms[id].xyz + float3(0.13, 0.47, 0.29));
            newPosition = u.obstacleCenter + normal * (u.obstacleRadius + 0.015);

            float3 relativeVelocity = newVelocity - u.obstacleVelocity;
            float normalSpeed = dot(relativeVelocity, normal);
            if (normalSpeed < 0.0) {
                float3 tangentialVelocity = relativeVelocity - normal * normalSpeed;
                relativeVelocity = tangentialVelocity * 0.76 - normal * normalSpeed * 0.38;
            }
            newVelocity = relativeVelocity + u.obstacleVelocity;
        }
    }

    // Cancel only momentum directed into the wall, preserving sliding.
    newVelocity = select(newVelocity, max(newVelocity, 0.0), newPosition <= 0.01);
    newVelocity = select(newVelocity, min(newVelocity, 0.0), newPosition >= u.gridSize - 0.01);
    positions[id] = float4(newPosition, positions[id].w);
    velocities[id] = float4(newVelocity, velocities[id].w);
}

struct VertexOut {
    float4 position [[position]];
    float pointSize [[point_size]];
    float speed;
    float depth;
    float seed;
};

struct MeshVertexOut {
    float4 position [[position]];
    float3 normal;
    float speed;
    float depth;
    float seed;
};

static float3 palette(float t) {
    float3 deep = float3(0.025, 0.145, 0.30);
    float3 blue = float3(0.16, 0.42, 0.86);
    float3 cyan = float3(0.29, 0.82, 0.96);
    return mix(mix(deep, blue, smoothstep(0.0, 0.72, t)), cyan, smoothstep(0.58, 1.0, t) * 0.7);
}

static float3 redPalette(float t) {
    float3 deep = float3(0.35, 0.03, 0.05);
    float3 red = float3(0.86, 0.16, 0.20);
    float3 coral = float3(0.98, 0.45, 0.35);
    return mix(mix(deep, red, smoothstep(0.0, 0.72, t)), coral, smoothstep(0.58, 1.0, t) * 0.7);
}

static float4 projectWorld(float3 worldPosition, constant FluidRenderUniforms &u, thread float &depth) {
    float4 viewPosition = u.viewMatrix * float4(worldPosition, 1.0);
    depth = -viewPosition.z;
    return u.projectionMatrix * viewPosition;
}

vertex VertexOut fluidVertex(
    uint vertexID [[vertex_id]],
    const device float4 *positions [[buffer(0)]],
    const device float4 *velocities [[buffer(1)]],
    constant FluidRenderUniforms &uniforms [[buffer(2)]]
) {
    float depth = 0.0;
    float4 clip = projectWorld(positions[vertexID].xyz, uniforms, depth);
    float speed = length(velocities[vertexID].xyz);
    float perspective = 40.0 / max(depth, 1.0);

    VertexOut out;
    out.position = clip;
    out.pointSize = uniforms.pointSize * perspective * (1.0 + min(speed * 0.015, 0.75));
    out.speed = speed;
    out.depth = depth;
    out.seed = positions[vertexID].w;
    return out;
}

fragment float4 fluidFragment(VertexOut in [[stage_in]], float2 pointCoord [[point_coord]]) {
    float2 uv = pointCoord * 2.0 - 1.0;
    float radius = dot(uv, uv);
    if (radius > 1.0) {
        discard_fragment();
    }

    float3 normal = normalize(float3(uv.x, uv.y, sqrt(max(0.0, 1.0 - radius))));
    float3 color;
    if (in.seed >= 0.5) {
        float hue = min(0.08, 0.0 + in.speed * 0.0025) + (in.seed - 0.5) * 0.025;
        color = redPalette(fract(hue));
    } else {
        float hue = max(0.52, 0.60 - in.speed * 0.0025) + in.seed * 0.025;
        color = palette(fract(hue));
    }
    float light = 0.52 + max(dot(normal, normalize(float3(-0.35, 0.65, 0.68))), 0.0) * 0.58;
    float highlight = pow(max(dot(normal, normalize(float3(-0.55, 0.55, 0.63))), 0.0), 16.0) * 0.42;
    return float4(color * light + highlight, 1.0);
}

vertex MeshVertexOut meshFluidVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    const device float4 *positions [[buffer(0)]],
    const device float4 *velocities [[buffer(1)]],
    constant FluidRenderUniforms &uniforms [[buffer(2)]],
    const device float4 *sphereVertices [[buffer(3)]]
) {
    float3 sphereNormal = sphereVertices[vertexID].xyz;
    float radius = uniforms.pointSize * mix(1.0, 1.72, uniforms.materialGranularity);
    float depth = 0.0;
    float3 worldPosition = positions[instanceID].xyz + sphereNormal * radius;
    float4 clip = projectWorld(worldPosition, uniforms, depth);
    float4 viewNormal = uniforms.viewMatrix * float4(sphereNormal, 0.0);

    MeshVertexOut out;
    out.position = clip;
    out.normal = normalize(viewNormal.xyz);
    out.speed = length(velocities[instanceID].xyz);
    out.depth = depth;
    out.seed = positions[instanceID].w;
    return out;
}

vertex MeshVertexOut fluidObstacleVertex(
    uint vertexID [[vertex_id]],
    const device float4 *sphereVertices [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]]
) {
    float3 sphereNormal = sphereVertices[vertexID].xyz;
    float depth = 0.0;
    float3 worldPosition = uniforms.obstacleCenter + sphereNormal * uniforms.obstacleRadius;
    float4 clip = projectWorld(worldPosition, uniforms, depth);
    float4 viewNormal = uniforms.viewMatrix * float4(sphereNormal, 0.0);

    MeshVertexOut out;
    out.position = clip;
    out.normal = normalize(viewNormal.xyz);
    out.speed = 5000.0;
    out.depth = depth;
    out.seed = 0.0;
    return out;
}

fragment float4 meshFluidFragment(MeshVertexOut in [[stage_in]]) {
    float3 normal = normalize(in.normal);
    float speedOut = in.speed + (in.seed >= 0.5 ? 1000.0 : 0.0);
    return float4(normal.x, normal.y, speedOut, -in.depth);
}

fragment float4 fluidObstacleFragment(MeshVertexOut in [[stage_in]]) {
    float3 normal = normalize(in.normal);
    return float4(normal.x, normal.y, 5000.0, -in.depth);
}

struct FullscreenOut {
    float4 position [[position]];
    float2 textureUV;
    float2 screenUV;
};

struct SphereAOOut {
    float4 position [[position]];
    float3 viewSpaceSpherePosition;
    float sphereRadius;
    float extrudedSphereRadius;
};

static float2 screenUVForClipQuad(float2 clipPosition) {
    return clipPosition * 0.5 + 0.5;
}

static float2 textureUVForScreenUV(float2 screenUV) {
    return float2(screenUV.x, 1.0 - screenUV.y);
}

static float2 textureUVForFragmentPosition(float4 fragmentPosition, float2 resolution) {
    return fragmentPosition.xy / max(resolution, float2(1.0));
}

static float2 screenUVForFragmentPosition(float4 fragmentPosition, float2 resolution) {
    return float2(textureUVForFragmentPosition(fragmentPosition, resolution).x,
                  1.0 - textureUVForFragmentPosition(fragmentPosition, resolution).y);
}

static float3 reconstructViewPosition(float2 screenUV, float viewSpaceZ, float2 resolution, float fov) {
    float tanHalfFOV = tan(fov * 0.5);
    float3 viewRay = float3(
        (screenUV.x * 2.0 - 1.0) * tanHalfFOV * resolution.x / max(resolution.y, 1.0),
        (screenUV.y * 2.0 - 1.0) * tanHalfFOV,
        -1.0
    );
    return viewRay * -viewSpaceZ;
}

vertex FullscreenOut fullscreenVertex(
    uint vertexID [[vertex_id]],
    const device float2 *vertices [[buffer(0)]]
) {
    float2 position = vertices[vertexID];
    FullscreenOut out;
    out.position = float4(position, 0.0, 1.0);
    out.screenUV = screenUVForClipQuad(position);
    out.textureUV = textureUVForScreenUV(out.screenUV);
    return out;
}

vertex SphereAOOut sphereAOVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    const device float4 *positions [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]],
    const device float4 *sphereVertices [[buffer(2)]]
) {
    float3 spherePosition = positions[instanceID].xyz;
    float sphereRadius = uniforms.pointSize * mix(1.0, 1.72, uniforms.materialGranularity);
    float extrudedSphereRadius = sphereRadius * mix(5.0, 3.4, uniforms.materialGranularity);
    float3 worldPosition = spherePosition + sphereVertices[vertexID].xyz * extrudedSphereRadius;

    SphereAOOut out;
    out.position = uniforms.projectionMatrix * uniforms.viewMatrix * float4(worldPosition, 1.0);
    out.viewSpaceSpherePosition = (uniforms.viewMatrix * float4(spherePosition, 1.0)).xyz;
    out.sphereRadius = sphereRadius;
    out.extrudedSphereRadius = extrudedSphereRadius;
    return out;
}

static float3 hsvToRGB(float3 c) {
    float4 K = float4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0);
    float3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
    return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
}

static float pseudo_noise(float2 p) {
    return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
}

static float smooth_noise(float2 p) {
    float c = cos(1.0); float s = sin(1.0);
    float2x2 m = float2x2(c, -s, s, c);
    p = m * p;
    
    float2 i = floor(p);
    float2 f = fract(p);
    
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    
    float a = pseudo_noise(i);
    float b = pseudo_noise(i + float2(1.0, 0.0));
    float c_noise = pseudo_noise(i + float2(0.0, 1.0));
    float d = pseudo_noise(i + float2(1.0, 1.0));
    
    return mix(mix(a, b, f.x), mix(c_noise, d, f.x), f.y);
}

// Estimate local occlusion from the visible surface instead of drawing
// every hidden particle again. Reject background and distant depth edges.
static float surfaceOcclusion(texture2d<float> field, sampler samp, float2 uv,
                              float3 position, float3 normal, constant CompositeUniforms &u) {
    float sum = 0.0;
    for (int i = 0; i < 8; ++i) {
        float angle = float(i) * 2.399963;
        float2 delta = float2(cos(angle), sin(angle)) * (3.0 + 2.0 * float(i)) / u.resolution;
        float2 sampleUV = uv + delta;
        float4 data = field.sample(samp, sampleUV, level(0));
        float3 point = reconstructViewPosition(float2(sampleUV.x, 1.0 - sampleUV.y), data.w, u.resolution, u.fov);
        float3 v = point - position;
        float distance = max(length(v), 0.001);
        float facing = max(dot(normal, v) / distance - 0.10, 0.0);
        sum += data.z < 0.0 ? 0.0 : facing * (1.0 - smoothstep(0.2, 1.4, distance));
    }
    return saturate(sum * 0.25);
}

fragment float4 compositeFragment(
    FullscreenOut in [[stage_in]],
    texture2d<float> renderingTexture [[texture(0)]],
    texture2d<float> occlusionTexture [[texture(1)]],
    depth2d<float> shadowDepthTexture [[texture(2)]],
    sampler renderingSampler [[sampler(0)]],
    constant CompositeUniforms &uniforms [[buffer(0)]]
) {
    float4 data = renderingTexture.sample(renderingSampler, in.textureUV);
    if (data.z < 0.0) {
        if (uniforms.materialGranularity > 0.5) {
            float2 texel = 1.0 / uniforms.resolution;
            float4 fillData = float4(0.0);
            float fillWeight = 0.0;
            for (int dx = -3; dx <= 3; ++dx) {
                for (int dy = -3; dy <= 3; ++dy) {
                    float2 offset = float2(float(dx), float(dy));
                    float distanceWeight = 1.0 - smoothstep(0.0, 4.25, length(offset));
                    float4 neighbor = renderingTexture.sample(renderingSampler, in.textureUV + offset * texel);
                    if (neighbor.z >= 0.0 && distanceWeight > 0.0) {
                        fillData += neighbor * distanceWeight;
                        fillWeight += distanceWeight;
                    }
                }
            }
            if (fillWeight > 0.2) {
                data = fillData / fillWeight;
            } else {
                float vignette = length(in.screenUV * 2.0 - 1.0) * 0.1;
                return float4(float3(1.0 - vignette), 1.0);
            }
        } else {
            float vignette = length(in.screenUV * 2.0 - 1.0) * 0.1;
            return float4(float3(1.0 - vignette), 1.0);
        }
    }

    if (data.z < 0.0) {
        float vignette = length(in.screenUV * 2.0 - 1.0) * 0.1;
        return float4(float3(1.0 - vignette), 1.0);
    }

    float3 viewSpacePosition = reconstructViewPosition(in.screenUV, data.w, uniforms.resolution, uniforms.fov);
    float3 worldSpacePosition = (uniforms.inverseViewMatrix * float4(viewSpacePosition, 1.0)).xyz;

    float rawSpeed = data.z;
    float3 normal = float3(data.x, data.y, sqrt(max(0.0, 1.0 - dot(data.xy, data.xy))));
    normal = normalize(mix(normal, float3(0.0, 0.0, 1.0), uniforms.materialGranularity * 0.74));
    float3 lightDir = normalize(float3(-0.35, 0.65, 0.68));

    if (rawSpeed >= 5000.0) {
        float ndl = max(dot(normal, lightDir), 0.0);
        float3 viewDir = normalize(-viewSpacePosition);
        float3 halfDir = normalize(lightDir + viewDir);
        float fresnel = pow(1.0 - max(dot(normal, viewDir), 0.0), 2.6);
        float specular = pow(max(dot(normal, halfDir), 0.0), 72.0) * 1.25;
        float innerGlow = 0.32 + 0.2 * sin(uniforms.time * 3.1 + worldSpacePosition.y * 0.7);
        float3 orangeGlass = float3(1.0, 0.38, 0.055);
        float3 yellowCore = float3(1.0, 0.84, 0.16);
        float3 color = mix(orangeGlass, yellowCore, fresnel * 0.78 + innerGlow * 0.25);

        float occlusion = 0.0;
        if (uniforms.ambientOcclusionEnabled != 0) {
            occlusion = uniforms.ambientOcclusionEnabled == 2
            ? surfaceOcclusion(renderingTexture, renderingSampler, in.textureUV, viewSpacePosition, normal, uniforms)
            : occlusionTexture.sample(renderingSampler, in.textureUV).r;
        }

        float shadow = 1.0;
        if (uniforms.shadowsEnabled != 0) {
            float4 lightSpacePosition = uniforms.lightProjectionViewMatrix * float4(worldSpacePosition, 1.0);
            lightSpacePosition /= lightSpacePosition.w;
            lightSpacePosition = lightSpacePosition * 0.5 + 0.5;

            constexpr sampler shadowSampler(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 shadowUV = textureUVForScreenUV(lightSpacePosition.xy);
            const int pcfWidth = 2;
            const float normalization = 25.0;
            for (int xOffset = -pcfWidth; xOffset <= pcfWidth; ++xOffset) {
                for (int yOffset = -pcfWidth; yOffset <= pcfWidth; ++yOffset) {
                    float2 offset = 5.0 * float2(float(xOffset), float(yOffset)) / float2(256.0);
                    float shadowSample = shadowDepthTexture.sample(shadowSampler, shadowUV + offset);
                    if (lightSpacePosition.z > shadowSample + 0.001) {
                        shadow -= 1.0 / normalization;
                    }
                }
            }
        }

        float ambient = 1.0 - occlusion * 0.45;
        float diffuse = 0.38 + ndl * 0.62;
        float direct = 1.0 - (1.0 - shadow) * 0.55;
        float3 finalColor = color * diffuse * ambient * direct + yellowCore * (fresnel * 0.45 + specular) * direct;
        return float4(finalColor, 1.0);
    }

    bool isRed = (rawSpeed >= 500.0);
    float speed = isRed ? (rawSpeed - 1000.0) : rawSpeed;
    float3 color = isRed ? hsvToRGB(float3(min(0.0 + speed * 0.0025, 0.08), 0.85, 1.0))
                         : hsvToRGB(float3(max(0.6 - speed * 0.0025, 0.52), 0.75, 1.0));
    if (uniforms.materialGranularity > 0.0) {
        float coarseGrain = smooth_noise(worldSpacePosition.xz * 5.7 + worldSpacePosition.xy * 0.08);
        float fineGrain = smooth_noise(worldSpacePosition.xz * 24.0 + float2(uniforms.time * 0.015, -uniforms.time * 0.01));
        float microGrain = pseudo_noise(floor(worldSpacePosition.xz * 95.0));
        float grainNoise = mix(coarseGrain, fineGrain, 0.42);
        grainNoise = mix(grainNoise, microGrain, 0.10);
        float speedDust = saturate(speed / 8.0);
        float3 sandDark = float3(0.62, 0.49, 0.29);
        float3 sandMid = float3(0.84, 0.69, 0.42);
        float3 sandLight = float3(0.98, 0.84, 0.55);
        float3 sandColor = mix(mix(sandDark, sandMid, smoothstep(0.16, 0.82, grainNoise)), sandLight, 0.18 + speedDust * 0.10);
        sandColor *= 0.94 + fineGrain * 0.12;
        color = mix(color, sandColor, uniforms.materialGranularity);
    }

    // 1. Boundary Edge Detection (Screen-space edge checking)
    float2 texel = 1.0 / uniforms.resolution;
    float emptyNeighbors = 0.0;
    for (int dx = -2; dx <= 2; ++dx) {
        for (int dy = -2; dy <= 2; ++dy) {
            float neighborSpeed = renderingTexture.sample(renderingSampler, in.textureUV + float2(float(dx), float(dy)) * texel).z;
            if (neighborSpeed < 0.0) {
                emptyNeighbors += 1.0;
            }
        }
    }
    float boundaryFactor = emptyNeighbors / 25.0;

    // 2. White Surface Tension Highlights (Rim light effect near boundary)
    float3 surfaceHighlightColor = float3(0.92, 0.96, 1.0);
    float surfaceTensionHighlight = smoothstep(0.04, 0.48, boundaryFactor);
    color = mix(color, surfaceHighlightColor, surfaceTensionHighlight * mix(0.85, 0.03, uniforms.materialGranularity));

    // 3. Turbulent Tension Foam Logic
    float boundaryWeight = mix(0.25f, 1.0f, smoothstep(0.01, 0.3, boundaryFactor));
    float foamIntensity = saturate((speed - 1.5f) / 6.0f) * boundaryWeight;

    float bubbleNoise = smooth_noise(in.textureUV * 160.0 + uniforms.time * 1.6);
    float fineBubbleNoise = smooth_noise(in.textureUV * 360.0 - uniforms.time * 2.4);
    float foamTexture = smoothstep(0.28, 0.72, mix(bubbleNoise, fineBubbleNoise, 0.48));

    float finalFoam = foamIntensity * (0.24 + 0.76 * foamTexture) * (1.0 - uniforms.materialGranularity);
    color = mix(color, float3(0.96, 0.98, 1.0), finalFoam * 0.94);

    // Diffuse Shading
    float ndl = max(dot(normal, lightDir), 0.0);
    float diffuseIntensity = 0.52 + ndl * 0.48;

    // Specular highlight (Glassy shine)
    float3 viewDir = normalize(-viewSpacePosition);
    float3 halfDir = normalize(lightDir + viewDir);
    float specular = pow(max(dot(normal, halfDir), 0.0), 52.0) * mix(0.82, 0.012, uniforms.materialGranularity);

    float occlusion = 0.0;
    if (uniforms.ambientOcclusionEnabled != 0) {
        occlusion = uniforms.ambientOcclusionEnabled == 2
            ? surfaceOcclusion(renderingTexture, renderingSampler, in.textureUV, viewSpacePosition, normal, uniforms)
            : occlusionTexture.sample(renderingSampler, in.textureUV).r;
    }
    float ambient = 1.0 - occlusion * 0.7;

    float shadow = 1.0;
    if (uniforms.shadowsEnabled != 0) {
        float4 lightSpacePosition = uniforms.lightProjectionViewMatrix * float4(worldSpacePosition, 1.0);
        lightSpacePosition /= lightSpacePosition.w;
        lightSpacePosition = lightSpacePosition * 0.5 + 0.5;

        constexpr sampler shadowSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 shadowUV = textureUVForScreenUV(lightSpacePosition.xy);
        const int pcfWidth = 2;
        const float normalization = 25.0;
        for (int xOffset = -pcfWidth; xOffset <= pcfWidth; ++xOffset) {
            for (int yOffset = -pcfWidth; yOffset <= pcfWidth; ++yOffset) {
                float2 offset = 5.0 * float2(float(xOffset), float(yOffset)) / float2(256.0);
                float shadowSample = shadowDepthTexture.sample(shadowSampler, shadowUV + offset);
                if (lightSpacePosition.z > shadowSample + 0.001) {
                    shadow -= 1.0 / normalization;
                }
            }
        }
    }
    float direct = 1.0 - (1.0 - shadow) * 0.8;
    float3 finalColor = (color * diffuseIntensity) * ambient * direct + float3(1.0) * specular * direct;
    float backgroundVignette = length(in.screenUV * 2.0 - 1.0) * 0.1;
    float3 backgroundColor = float3(1.0 - backgroundVignette);
    float glassAlpha = saturate(0.76 + specular * 0.28 + finalFoam * 0.28 + boundaryFactor * 0.14);
    float3 glassColor = mix(backgroundColor, finalColor, glassAlpha);
    glassColor += float3(0.58, 0.86, 1.0) * pow(max(1.0 - dot(normal, viewDir), 0.0), 2.0) * 0.34;
    finalColor = mix(glassColor, finalColor, uniforms.materialGranularity);
    return float4(finalColor, 1.0);
}

fragment float4 fxaaFragment(
    FullscreenOut in [[stage_in]],
    texture2d<float> inputTexture [[texture(0)]],
    sampler inputSampler [[sampler(0)]],
    constant CompositeUniforms &uniforms [[buffer(0)]]
) {
    float2 delta = 1.0 / max(uniforms.resolution, float2(1.0));

    float3 rgbNW = inputTexture.sample(inputSampler, in.textureUV + float2(-1.0, -1.0) * delta).rgb;
    float3 rgbNE = inputTexture.sample(inputSampler, in.textureUV + float2(1.0, -1.0) * delta).rgb;
    float3 rgbSW = inputTexture.sample(inputSampler, in.textureUV + float2(-1.0, 1.0) * delta).rgb;
    float3 rgbSE = inputTexture.sample(inputSampler, in.textureUV + float2(1.0, 1.0) * delta).rgb;
    float3 rgbM = inputTexture.sample(inputSampler, in.textureUV).rgb;

    float3 luma = float3(0.299, 0.587, 0.114);
    float lumaNW = dot(rgbNW, luma);
    float lumaNE = dot(rgbNE, luma);
    float lumaSW = dot(rgbSW, luma);
    float lumaSE = dot(rgbSE, luma);
    float lumaM = dot(rgbM, luma);

    float lumaMin = min(lumaM, min(min(lumaNW, lumaNE), min(lumaSW, lumaSE)));
    float lumaMax = max(lumaM, max(max(lumaNW, lumaNE), max(lumaSW, lumaSE)));

    float2 direction = float2(
        -((lumaNW + lumaNE) - (lumaSW + lumaSE)),
        ((lumaNW + lumaSW) - (lumaNE + lumaSE))
    );

    const float fxaaSpanMax = 8.0;
    const float fxaaReduceMul = 1.0 / 8.0;
    const float fxaaReduceMin = 1.0 / 128.0;
    float directionReduce = max((lumaNW + lumaNE + lumaSW + lumaSE) * (0.25 * fxaaReduceMul), fxaaReduceMin);
    float reciprocalDirectionMin = 1.0 / (min(abs(direction.x), abs(direction.y)) + directionReduce);
    direction = clamp(direction * reciprocalDirectionMin, float2(-fxaaSpanMax), float2(fxaaSpanMax)) * delta;

    float3 rgbA = 0.5 * (
        inputTexture.sample(inputSampler, in.textureUV + direction * (1.0 / 3.0 - 0.5)).rgb +
        inputTexture.sample(inputSampler, in.textureUV + direction * (2.0 / 3.0 - 0.5)).rgb
    );
    float3 rgbB = rgbA * 0.5 + 0.25 * (
        inputTexture.sample(inputSampler, in.textureUV + direction * -0.5).rgb +
        inputTexture.sample(inputSampler, in.textureUV + direction * 0.5).rgb
    );
    float lumaB = dot(rgbB, luma);
    if (lumaB < lumaMin || lumaB > lumaMax) {
        return float4(rgbA, 1.0);
    }
    return float4(rgbB, 1.0);
}

vertex float4 sphereDepthVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    const device float4 *positions [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]],
    constant float4x4 &lightProjectionViewMatrix [[buffer(2)]],
    const device float4 *sphereVertices [[buffer(3)]]
) {
    float3 worldPosition = positions[instanceID].xyz + sphereVertices[vertexID].xyz * uniforms.pointSize;
    float4 clip = lightProjectionViewMatrix * float4(worldPosition, 1.0);
    clip.z = clip.z * 0.5 + clip.w * 0.5;
    return clip;
}

vertex float4 fluidObstacleShadowVertex(
    uint vertexID [[vertex_id]],
    const device float4 *sphereVertices [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]],
    constant float4x4 &lightProjectionViewMatrix [[buffer(2)]]
) {
    float3 worldPosition = uniforms.obstacleCenter + sphereVertices[vertexID].xyz * uniforms.obstacleRadius;
    float4 clip = lightProjectionViewMatrix * float4(worldPosition, 1.0);
    clip.z = clip.z * 0.5 + clip.w * 0.5;
    return clip;
}

fragment void sphereDepthFragment() {}
fragment void fluidObstacleShadowFragment() {}

static uint surfaceCellCount(constant FluidSurfaceUniforms &u) {
    return u.surfaceResolution.x * u.surfaceResolution.y * u.surfaceResolution.z;
}

static uint surfaceIndex(uint3 cell, constant FluidSurfaceUniforms &u) {
    return cell.x + cell.y * u.surfaceResolution.x + cell.z * u.surfaceResolution.x * u.surfaceResolution.y;
}

static uint3 surfaceCellFromIndex(uint index, constant FluidSurfaceUniforms &u) {
    uint x = index % u.surfaceResolution.x;
    uint y = (index / u.surfaceResolution.x) % u.surfaceResolution.y;
    uint z = index / (u.surfaceResolution.x * u.surfaceResolution.y);
    return uint3(x, y, z);
}

static float surfaceDensityAt(int3 cell, const device uint *density, constant FluidSurfaceUniforms &u) {
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= int(u.surfaceResolution.x) ||
        cell.y >= int(u.surfaceResolution.y) ||
        cell.z >= int(u.surfaceResolution.z)) {
        return 0.0;
    }
    return float(density[surfaceIndex(uint3(cell), u)]) / surfaceDensityScale;
}

static float3 surfaceGradient(int3 cell, const device uint *density, constant FluidSurfaceUniforms &u) {
    float dx = surfaceDensityAt(cell + int3(1, 0, 0), density, u) - surfaceDensityAt(cell + int3(-1, 0, 0), density, u);
    float dy = surfaceDensityAt(cell + int3(0, 1, 0), density, u) - surfaceDensityAt(cell + int3(0, -1, 0), density, u);
    float dz = surfaceDensityAt(cell + int3(0, 0, 1), density, u) - surfaceDensityAt(cell + int3(0, 0, -1), density, u);
    float3 gradient = float3(dx, dy, dz);
    return length(gradient) > 0.0001 ? normalize(gradient) : float3(0.0, 1.0, 0.0);
}

kernel void clearFluidSurfaceField(
    constant FluidSurfaceUniforms &u [[buffer(0)]],
    device uint *density [[buffer(1)]],
    device uint *speed [[buffer(2)]],
    device atomic_uint *vertexCounter [[buffer(3)]],
    device uint *indirectArgs [[buffer(4)]],
    uint id [[thread_position_in_grid]]
) {
    uint count = surfaceCellCount(u);
    if (id < count) {
        density[id] = 0;
        speed[id] = 0;
    }
    if (id == 0) {
        atomic_store_explicit(vertexCounter, 0, memory_order_relaxed);
        indirectArgs[0] = 0;
        indirectArgs[1] = 1;
        indirectArgs[2] = 0;
        indirectArgs[3] = 0;
    }
}

kernel void splatFluidSurfaceParticles(
    constant FluidSurfaceUniforms &u [[buffer(0)]],
    const device float4 *positions [[buffer(1)]],
    const device float4 *velocities [[buffer(2)]],
    device atomic_uint *density [[buffer(3)]],
    device atomic_uint *speed [[buffer(4)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= u.particleCount) { return; }
    float3 gridPosition = positions[id].xyz / u.gridSize * float3(u.surfaceResolution - 1) + 0.5;
    int3 base = int3(floor(gridPosition));
    float velocityMagnitude = length(velocities[id].xyz);
    for (int z = -3; z <= 3; ++z) {
        for (int y = -3; y <= 3; ++y) {
            for (int x = -3; x <= 3; ++x) {
                int3 cell = base + int3(x, y, z);
                if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
                    cell.x >= int(u.surfaceResolution.x) ||
                    cell.y >= int(u.surfaceResolution.y) ||
                    cell.z >= int(u.surfaceResolution.z)) {
                    continue;
                }
                float distanceToCell = length((float3(cell) + 0.5) - gridPosition);
                float weight = smoothstep(3.05, 0.08, distanceToCell);
                if (weight <= 0.0) { continue; }
                uint index = surfaceIndex(uint3(cell), u);
                uint densityContribution = uint(round(weight * surfaceDensityScale));
                atomic_fetch_add_explicit(&density[index], densityContribution, memory_order_relaxed);
                atomic_fetch_add_explicit(&speed[index], uint(round(weight * velocityMagnitude * surfaceSpeedScale)), memory_order_relaxed);
            }
        }
    }
}

// Deposit density and speed with the same trilinear weights so that
// filtering leaves the density-weighted velocity magnitude unbiased.
kernel void scatterFluidSurface(
    constant FluidSurfaceUniforms &u [[buffer(0)]],
    const device float4 *positions [[buffer(1)]],
    const device float4 *velocities [[buffer(2)]],
    device atomic_uint *density [[buffer(3)]],
    device atomic_uint *speed [[buffer(4)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= u.particleCount) { return; }
    float3 p = positions[id].xyz * (float3(u.surfaceResolution - 1) / u.gridSize);
    int3 base = int3(floor(p));
    float3 f = fract(p);
    float magnitude = length(velocities[id].xyz) * surfaceSpeedScale;
    for (int i = 0; i < 8; ++i) {
        int3 offset = int3(i & 1, (i >> 1) & 1, i >> 2);
        uint3 cell = uint3(base + offset);
        if (any(cell >= u.surfaceResolution)) { continue; }
        float3 w = select(1.0 - f, f, offset != 0);
        float weight = w.x * w.y * w.z;
        uint index = surfaceIndex(cell, u);
        atomic_fetch_add_explicit(&density[index], uint(round(weight * surfaceDensityScale)), memory_order_relaxed);
        atomic_fetch_add_explicit(&speed[index], uint(round(weight * magnitude)), memory_order_relaxed);
    }
}

// Compact three-tap filter. Each axis has gain two. The renderer uses
// the resulting eightfold gain to set a density-relative surface threshold.
kernel void filterFluidSurface(
    constant FluidSurfaceUniforms &u [[buffer(0)]],
    const device uint *density [[buffer(1)]],
    const device uint *speed [[buffer(2)]],
    device uint *outDensity [[buffer(3)]],
    device uint *outSpeed [[buffer(4)]],
    constant uint &axis [[buffer(5)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= surfaceCellCount(u)) { return; }
    int coordinate = int(surfaceCellFromIndex(id, u)[axis]);
    int stride = axis == 0 ? 1 : int(u.surfaceResolution.x) * (axis == 1 ? 1 : int(u.surfaceResolution.y));
    float2 sum = float2(density[id], speed[id]);
    for (int k = -1; k <= 1; k += 2) {
        if (uint(coordinate + k) >= u.surfaceResolution[axis]) { continue; }
        uint neighbor = uint(int(id) + k * stride);
        sum += float2(density[neighbor], speed[neighbor]) * 0.5;
    }
    outDensity[id] = uint(round(sum.x));
    outSpeed[id] = uint(round(sum.y));
}

static void emitSurfaceVertex(
    device FluidSurfaceVertex *vertices,
    uint index,
    float3 position,
    float3 normal,
    float speed
) {
    vertices[index].position = float4(position, 1.0);
    vertices[index].normalSpeed = float4(normal, speed);
}

static void emitSurfaceTriangle(
    device FluidSurfaceVertex *vertices,
    device atomic_uint *vertexCounter,
    constant FluidSurfaceUniforms &u,
    float3 p0,
    float3 p1,
    float3 p2,
    float3 normal,
    float speed
) {
    uint base = atomic_fetch_add_explicit(vertexCounter, 3, memory_order_relaxed);
    if (base + 2 >= u.maxVertices) { return; }
    emitSurfaceVertex(vertices, base + 0, p0, normal, speed);
    emitSurfaceVertex(vertices, base + 1, p1, normal, speed);
    emitSurfaceVertex(vertices, base + 2, p2, normal, speed);
}

static void emitSurfaceQuad(
    device FluidSurfaceVertex *vertices,
    device atomic_uint *vertexCounter,
    constant FluidSurfaceUniforms &u,
    float3 p0,
    float3 p1,
    float3 p2,
    float3 p3,
    float3 normal,
    float speed
) {
    uint base = atomic_fetch_add_explicit(vertexCounter, 6, memory_order_relaxed);
    if (base + 5 >= u.maxVertices) { return; }
    emitSurfaceVertex(vertices, base + 0, p0, normal, speed);
    emitSurfaceVertex(vertices, base + 1, p1, normal, speed);
    emitSurfaceVertex(vertices, base + 2, p2, normal, speed);
    emitSurfaceVertex(vertices, base + 3, p0, normal, speed);
    emitSurfaceVertex(vertices, base + 4, p2, normal, speed);
    emitSurfaceVertex(vertices, base + 5, p3, normal, speed);
}

static float3 isoEdgePosition(float3 a, float da, float3 b, float db, constant FluidSurfaceUniforms &u) {
    float denominator = db - da;
    float t = abs(denominator) > 0.0001 ? (u.isoLevel - da) / denominator : 0.5;
    return mix(a, b, clamp(t, 0.0, 1.0));
}

static float3 blendedSurfaceNormal(float3 triangleNormal, float3 fieldNormal) {
    float3 safeTriangleNormal = length(triangleNormal) > 0.001 ? normalize(triangleNormal) : float3(0.0, 1.0, 0.0);
    float3 safeFieldNormal = length(fieldNormal) > 0.001 ? normalize(fieldNormal) : safeTriangleNormal;
    return normalize(mix(safeTriangleNormal, safeFieldNormal, 0.74));
}

static void emitSurfaceTetrahedron(
    device FluidSurfaceVertex *vertices,
    device atomic_uint *vertexCounter,
    constant FluidSurfaceUniforms &u,
    thread const float3 *p,
    thread const float *d,
    float3 normal,
    float speed
) {
    int inside[4];
    int outside[4];
    int insideCount = 0;
    int outsideCount = 0;
    for (int i = 0; i < 4; ++i) {
        if (d[i] >= u.isoLevel) {
            inside[insideCount++] = i;
        } else {
            outside[outsideCount++] = i;
        }
    }

    if (insideCount == 0 || insideCount == 4) { return; }

    if (insideCount == 1 || insideCount == 3) {
        bool invert = insideCount == 3;
        int a = invert ? outside[0] : inside[0];
        int b = invert ? inside[0] : outside[0];
        int c = invert ? inside[1] : outside[1];
        int e = invert ? inside[2] : outside[2];

        float3 p0 = isoEdgePosition(p[a], d[a], p[b], d[b], u);
        float3 p1 = isoEdgePosition(p[a], d[a], p[c], d[c], u);
        float3 p2 = isoEdgePosition(p[a], d[a], p[e], d[e], u);
        float3 triNormal = normalize(cross(p1 - p0, p2 - p0));
        if (dot(triNormal, normal) < 0.0) {
            emitSurfaceTriangle(vertices, vertexCounter, u, p0, p2, p1, blendedSurfaceNormal(-triNormal, normal), speed);
        } else {
            emitSurfaceTriangle(vertices, vertexCounter, u, p0, p1, p2, blendedSurfaceNormal(triNormal, normal), speed);
        }
        return;
    }

    int a = inside[0];
    int b = inside[1];
    int c = outside[0];
    int e = outside[1];
    float3 p0 = isoEdgePosition(p[a], d[a], p[c], d[c], u);
    float3 p1 = isoEdgePosition(p[a], d[a], p[e], d[e], u);
    float3 p2 = isoEdgePosition(p[b], d[b], p[c], d[c], u);
    float3 p3 = isoEdgePosition(p[b], d[b], p[e], d[e], u);
    float3 n0 = normalize(cross(p1 - p0, p2 - p0));
    if (dot(n0, normal) < 0.0) {
        emitSurfaceTriangle(vertices, vertexCounter, u, p0, p2, p1, blendedSurfaceNormal(-n0, normal), speed);
        float3 n1 = normalize(cross(p2 - p1, p3 - p1));
        float3 outN1 = dot(n1, normal) < 0.0 ? -n1 : n1;
        emitSurfaceTriangle(vertices, vertexCounter, u, p1, p2, p3, blendedSurfaceNormal(outN1, normal), speed);
    } else {
        emitSurfaceTriangle(vertices, vertexCounter, u, p0, p1, p2, blendedSurfaceNormal(n0, normal), speed);
        float3 n1 = normalize(cross(p3 - p1, p2 - p1));
        float3 outN1 = dot(n1, normal) < 0.0 ? -n1 : n1;
        emitSurfaceTriangle(vertices, vertexCounter, u, p1, p3, p2, blendedSurfaceNormal(outN1, normal), speed);
    }
}

kernel void emitFluidSurfaceMesh(
    constant FluidSurfaceUniforms &u [[buffer(0)]],
    const device uint *density [[buffer(1)]],
    const device uint *speed [[buffer(2)]],
    device FluidSurfaceVertex *vertices [[buffer(3)]],
    device atomic_uint *vertexCounter [[buffer(4)]],
    uint id [[thread_position_in_grid]]
) {
    if (id >= surfaceCellCount(u)) { return; }
    uint3 cell = surfaceCellFromIndex(id, u);
    uint isoThreshold = uint(u.isoLevel * surfaceDensityScale);
    if (cell.x >= u.surfaceResolution.x - 1 ||
        cell.y >= u.surfaceResolution.y - 1 ||
        cell.z >= u.surfaceResolution.z - 1) {
        return;
    }

    int3 icell = int3(cell);
    float3 stepSize = u.gridSize / float3(u.surfaceResolution - 1);
    float3 base = float3(cell) * stepSize;
    float3 p[8] = {
        base + float3(0.0, 0.0, 0.0) * stepSize,
        base + float3(1.0, 0.0, 0.0) * stepSize,
        base + float3(1.0, 1.0, 0.0) * stepSize,
        base + float3(0.0, 1.0, 0.0) * stepSize,
        base + float3(0.0, 0.0, 1.0) * stepSize,
        base + float3(1.0, 0.0, 1.0) * stepSize,
        base + float3(1.0, 1.0, 1.0) * stepSize,
        base + float3(0.0, 1.0, 1.0) * stepSize
    };
    int3 offsets[8] = {
        int3(0, 0, 0), int3(1, 0, 0), int3(1, 1, 0), int3(0, 1, 0),
        int3(0, 0, 1), int3(1, 0, 1), int3(1, 1, 1), int3(0, 1, 1)
    };
    float d[8];
    float speedSum = 0.0;
    float densitySum = 0.0;
    bool hasInside = false;
    bool hasOutside = false;
    for (int i = 0; i < 8; ++i) {
        int3 cornerCell = icell + offsets[i];
        uint cornerIndex = surfaceIndex(uint3(cornerCell), u);
        d[i] = float(density[cornerIndex]) / surfaceDensityScale;
        densitySum += float(density[cornerIndex]);
        speedSum += float(speed[cornerIndex]);
        hasInside = hasInside || d[i] >= u.isoLevel;
        hasOutside = hasOutside || d[i] < u.isoLevel;
    }
    // Interior cells cannot emit triangles except at the tank walls.
    if (!hasInside) { return; }
    if (!hasOutside && cell.x > 0 && cell.z > 0 && all(cell < u.surfaceResolution - 2)) { return; }
    float averagedSpeed = speedSum / max(densitySum, 1.0) * surfaceDensityScale / surfaceSpeedScale;

    bool filled = density[id] >= isoThreshold;
    if (filled && cell.y > 0) {
        bool bottomFilled = density[surfaceIndex(uint3(cell.x, cell.y - 1, cell.z), u)] >= isoThreshold;
        if (bottomFilled) {
            bool leftEmpty = cell.x == 0;
            bool rightEmpty = cell.x >= u.surfaceResolution.x - 2;
            bool backEmpty = cell.z == 0;
            bool frontEmpty = cell.z >= u.surfaceResolution.z - 2;
            bool topEmpty = cell.y >= u.surfaceResolution.y - 2;
            float sideSpeed = max(averagedSpeed, 0.35);

            if (leftEmpty) {
                emitSurfaceQuad(vertices, vertexCounter, u,
                                base + float3(0, 0, 1) * stepSize,
                                base + float3(0, 0, 0) * stepSize,
                                base + float3(0, 1, 0) * stepSize,
                                base + float3(0, 1, 1) * stepSize,
                                float3(-1, 0, 0), sideSpeed);
            }
            if (rightEmpty) {
                emitSurfaceQuad(vertices, vertexCounter, u,
                                base + float3(1, 0, 0) * stepSize,
                                base + float3(1, 0, 1) * stepSize,
                                base + float3(1, 1, 1) * stepSize,
                                base + float3(1, 1, 0) * stepSize,
                                float3(1, 0, 0), sideSpeed);
            }
            if (backEmpty) {
                emitSurfaceQuad(vertices, vertexCounter, u,
                                base + float3(0, 0, 0) * stepSize,
                                base + float3(1, 0, 0) * stepSize,
                                base + float3(1, 1, 0) * stepSize,
                                base + float3(0, 1, 0) * stepSize,
                                float3(0, 0, -1), sideSpeed);
            }
            if (frontEmpty) {
                emitSurfaceQuad(vertices, vertexCounter, u,
                                base + float3(1, 0, 1) * stepSize,
                                base + float3(0, 0, 1) * stepSize,
                                base + float3(0, 1, 1) * stepSize,
                                base + float3(1, 1, 1) * stepSize,
                                float3(0, 0, 1), sideSpeed);
            }
            if (topEmpty) {
                emitSurfaceQuad(vertices, vertexCounter, u,
                                base + float3(0, 1, 0) * stepSize,
                                base + float3(1, 1, 0) * stepSize,
                                base + float3(1, 1, 1) * stepSize,
                                base + float3(0, 1, 1) * stepSize,
                                float3(0, 1, 0), sideSpeed);
            }
        }
    }

    if (!hasOutside) { return; }
    float3 smoothNormal = surfaceGradient(icell, density, u);

    int tetrahedra[6][4] = {
        {0, 5, 1, 6},
        {0, 1, 2, 6},
        {0, 2, 3, 6},
        {0, 3, 7, 6},
        {0, 7, 4, 6},
        {0, 4, 5, 6}
    };

    for (int t = 0; t < 6; ++t) {
        float3 tp[4] = {
            p[tetrahedra[t][0]],
            p[tetrahedra[t][1]],
            p[tetrahedra[t][2]],
            p[tetrahedra[t][3]]
        };
        float td[4] = {
            d[tetrahedra[t][0]],
            d[tetrahedra[t][1]],
            d[tetrahedra[t][2]],
            d[tetrahedra[t][3]]
        };
        emitSurfaceTetrahedron(vertices, vertexCounter, u, tp, td, smoothNormal, averagedSpeed);
    }
}

kernel void finalizeFluidSurfaceIndirectArgs(
    constant FluidSurfaceUniforms &u [[buffer(0)]],
    device atomic_uint *vertexCounter [[buffer(1)]],
    device uint *indirectArgs [[buffer(2)]]
) {
    uint count = min(atomic_load_explicit(vertexCounter, memory_order_relaxed), u.maxVertices);
    indirectArgs[0] = count;
    indirectArgs[1] = 1;
    indirectArgs[2] = 0;
    indirectArgs[3] = 0;
}

struct FluidSurfaceOut {
    float4 position [[position]];
    float3 normal;
    float speed;
    float depth;
    float3 worldPosition;
};

vertex FluidSurfaceOut fluidSurfaceVertex(
    uint vertexID [[vertex_id]],
    const device FluidSurfaceVertex *vertices [[buffer(0)]],
    constant FluidSurfaceUniforms &u [[buffer(1)]]
) {
    FluidSurfaceVertex surfaceVertex = vertices[vertexID];
    float4 viewPosition = u.viewMatrix * float4(surfaceVertex.position.xyz, 1.0);
    float4 viewNormal = u.viewMatrix * float4(surfaceVertex.normalSpeed.xyz, 0.0);
    FluidSurfaceOut out;
    out.position = u.projectionMatrix * viewPosition;
    out.normal = normalize(viewNormal.xyz);
    out.speed = surfaceVertex.normalSpeed.w;
    out.depth = -viewPosition.z;
    out.worldPosition = surfaceVertex.position.xyz;
    return out;
}

fragment float4 fluidSurfaceDataFragment(FluidSurfaceOut in [[stage_in]]) {
    float3 normal = normalize(in.normal);
    return float4(normal.x, normal.y, in.speed, -in.depth);
}

fragment float4 fluidSurfaceDebugFragment(FluidSurfaceOut in [[stage_in]]) {
    float fresnel = pow(1.0 - abs(normalize(in.normal).z), 1.5);
    return float4(0.25, 0.86, 1.0, 0.28 + fresnel * 0.36);
}

vertex float4 fluidSurfaceShadowVertex(
    uint vertexID [[vertex_id]],
    const device FluidSurfaceVertex *vertices [[buffer(0)]],
    constant FluidSurfaceUniforms &u [[buffer(1)]]
) {
    float4 clip = u.lightProjectionViewMatrix * float4(vertices[vertexID].position.xyz, 1.0);
    clip.z = clip.z * 0.5 + clip.w * 0.5;
    return clip;
}

vertex VertexOut fluidDebugParticleVertex(
    uint vertexID [[vertex_id]],
    const device float4 *positions [[buffer(0)]],
    const device float4 *velocities [[buffer(1)]],
    constant FluidRenderUniforms &uniforms [[buffer(2)]]
) {
    float depth = 0.0;
    float4 clip = projectWorld(positions[vertexID].xyz, uniforms, depth);
    float speed = length(velocities[vertexID].xyz);
    float perspective = 40.0 / max(depth, 1.0);

    VertexOut out;
    out.position = clip;
    out.pointSize = uniforms.pointSize * perspective * 0.42 * (1.0 + min(speed * 0.015, 0.75));
    out.speed = speed;
    out.depth = depth;
    out.seed = positions[vertexID].w;
    return out;
}

fragment float4 fluidDebugParticleFragment(VertexOut in [[stage_in]], float2 pointCoord [[point_coord]]) {
    float2 uv = pointCoord * 2.0 - 1.0;
    if (dot(uv, uv) > 1.0) {
        discard_fragment();
    }
    return float4(0.72, 0.94, 1.0, 0.18);
}

fragment float4 sphereAOFragment(
    SphereAOOut in [[stage_in]],
    texture2d<float> renderingTexture [[texture(0)]],
    sampler renderingSampler [[sampler(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(0)]]
) {
    float2 textureCoordinates = textureUVForFragmentPosition(in.position, uniforms.viewportSize);
    float2 screenCoordinates = screenUVForFragmentPosition(in.position, uniforms.viewportSize);
    float4 data = renderingTexture.sample(renderingSampler, textureCoordinates);
    if (data.z < 0.0) {
        return float4(0.0);
    }

    float3 viewSpaceNormal = float3(data.x, data.y, sqrt(max(0.0, 1.0 - data.x * data.x - data.y * data.y)));
    float3 viewSpacePosition = reconstructViewPosition(screenCoordinates, data.w, uniforms.viewportSize, 3.14159265 / 3.0);

    float3 di = in.viewSpaceSpherePosition - viewSpacePosition;
    float l = length(di);
    if (l < 0.0001) {
        return float4(0.0);
    }

    float nl = dot(viewSpaceNormal, di / l);
    float h = l / in.sphereRadius;
    float h2 = h * h;
    float k2 = 1.0 - h2 * nl * nl;
    float result = max(0.0, nl) / h2;

    if (k2 > 0.0 && l > in.sphereRadius) {
        result = nl * acos(-nl * sqrt((h2 - 1.0) / (1.0 - nl * nl))) - sqrt(k2 * (h2 - 1.0));
        result = result / h2 + atan(sqrt(k2 / (h2 - 1.0)));
        result /= 3.14159265;
    }

    return float4(result, 0.0, 0.0, 1.0);
}

struct LineOut {
    float4 position [[position]];
    float depth;
};

vertex LineOut boxLineVertex(
    uint vertexID [[vertex_id]],
    const device float4 *vertices [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]]
) {
    float depth = 0.0;
    LineOut out;
    out.position = projectWorld(vertices[vertexID].xyz, uniforms, depth);
    out.depth = depth;
    return out;
}

fragment float4 boxLineFragment(LineOut in [[stage_in]]) {
    float fade = smoothstep(18.0, 60.0, in.depth);
    return float4(0.14, 0.28, 0.45, 0.48 + fade * 0.18);
}

fragment float4 backgroundFragment(FullscreenOut in [[stage_in]]) {
    float2 position = in.screenUV * 2.0 - 1.0;
    float vignette = length(position) * 0.1;
    return float4(float3(1.0 - vignette), 1.0);
}

struct BoxVertexOut {
    float4 position [[position]];
    float3 cubePosition;
};

vertex BoxVertexOut boxVertex(
    uint vertexID [[vertex_id]],
    const device float3 *vertices [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]],
    constant float3 &translation [[buffer(2)]],
    constant float3 &scale [[buffer(3)]]
) {
    float3 pos = vertices[vertexID] * scale + translation;
    BoxVertexOut out;
    out.position = uniforms.projectionMatrix * uniforms.viewMatrix * float4(pos, 1.0);
    out.cubePosition = vertices[vertexID];
    return out;
}

fragment float4 boxFragment(
    BoxVertexOut in [[stage_in]],
    constant float3 &highlightSide [[buffer(0)]],
    constant float3 &highlightColor [[buffer(1)]]
) {
    float epsilon = 0.001;
    float3 normalizedCubePosition = in.cubePosition * 2.0 - 1.0;
    float sideMask = max(smoothstep(0.72, 0.98, abs(normalizedCubePosition.x)),
                         smoothstep(0.72, 0.98, abs(normalizedCubePosition.z)));
    float topMask = smoothstep(0.82, 0.995, normalizedCubePosition.y);
    
    if (abs(normalizedCubePosition.x - highlightSide.x) < epsilon ||
        abs(normalizedCubePosition.y - highlightSide.y) < epsilon ||
        abs(normalizedCubePosition.z - highlightSide.z) < epsilon) {
        return float4(highlightColor, 1.0);
    } else {
        float3 topColor = float3(0.93, 0.96, 0.98);
        float3 wallColor = float3(0.62, 0.74, 0.86);
        float3 rimColor = float3(0.20, 0.38, 0.56);
        float wallBlend = max(sideMask, 1.0 - topMask);
        float3 color = mix(topColor, wallColor, wallBlend * 0.72);
        color = mix(color, rimColor, sideMask * 0.42);
        return float4(color, 0.72);
    }
}

vertex LineOut gridLineVertex(
    uint vertexID [[vertex_id]],
    const device float4 *vertices [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]]
) {
    float depth = 0.0;
    LineOut out;
    out.position = projectWorld(vertices[vertexID].xyz, uniforms, depth);
    out.depth = depth;
    return out;
}

fragment float4 gridLineFragment(LineOut in [[stage_in]]) {
    return float4(0.36, 0.48, 0.58, 0.55);
}

vertex float4 indicatorVertex(
    uint vertexID [[vertex_id]],
    const device float3 *vertices [[buffer(0)]],
    constant FluidRenderUniforms &uniforms [[buffer(1)]]
) {
    return uniforms.projectionMatrix * uniforms.viewMatrix * float4(vertices[vertexID], 1.0);
}

fragment float4 indicatorFragment() {
    return float4(0.6, 0.6, 0.6, 1.0);
}
