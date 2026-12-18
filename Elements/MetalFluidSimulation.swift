//
//  MetalFluidSimulation.swift
//  Fluid
//
//  Created by Yousef Jawdat on 19/05/2026.
//

import Metal
import simd

struct FluidInteraction {
    var mouseRayOrigin: SIMD3<Float>
    var mouseRayDirection: SIMD3<Float>
    var mouseVelocity: SIMD3<Float>
    var strength: Float
}

private struct FluidSimulationUniforms {
    var gridSize: SIMD3<Float>
    var timeStep: Float
    var gridResolution: SIMD3<UInt32>
    var particleCount: UInt32
    var particlesResolution: SIMD2<UInt32>
    var pad0: SIMD2<UInt32> = .zero
    var mouseRayOrigin: SIMD3<Float>
    var flipness: Float
    var mouseRayDirection: SIMD3<Float>
    var gravityEnabled: UInt32
    var gravityVector: SIMD4<Float>
    var mouseVelocity: SIMD3<Float>
    var frameNumber: UInt32
    var elapsedTime: Float
    var mouseStrength: Float
    var maxDensity: Float
    var obstacleCenter: SIMD3<Float>
    var obstacleRadius: Float
    var obstacleVelocity: SIMD3<Float>
    var showObstacle: UInt32
    var materialGranularity: Float
    var materialFriction: Float
    var transferMode: UInt32
    var pad1: SIMD3<UInt32> = .zero
}

final class MetalFluidSimulation {
    static let defaultDensity: Float = 0.5
    static let maxDensity: Float = 64.0
    static let particlePolicy = ParticleCountPolicy(defaultCount: 40_000)
    static let descriptor = ParticleLabDescriptor(dimension: .threeD, particlePolicy: particlePolicy)
    static let maxParticleCount = particlePolicy.maximumCount
    static let defaultSpeed: Float = 1.0 / 60.0

    let gridSize = SIMD3<Float>(40, 20, 20)
    private(set) var gridResolution = SIMD3<UInt32>(32, 16, 16)
    private(set) var particleCount = 0
    private(set) var restNumberDensity: Float = 0
    private(set) var sphereRadius: Float = 7.0 / 32.0
    private(set) var positionBuffer: MTLBuffer
    private(set) var velocityBuffer: MTLBuffer
    private var particlesResolution = SIMD2<UInt32>(512, 1)

    private let device: MTLDevice
    private let uploadCommandQueue: MTLCommandQueue
    private let binPipeline: MTLComputePipelineState
    private let separationPipeline: MTLComputePipelineState
    private var separationBins: MTLBuffer?
    private var separationLinks: MTLBuffer?
    private let clearGridPipeline: MTLComputePipelineState
    private let particleToGridPipeline: MTLComputePipelineState
    private let normalizeGridPipeline: MTLComputePipelineState
    private let addForcePipeline: MTLComputePipelineState
    private let enforceBoundariesPipeline: MTLComputePipelineState
    private let divergencePipeline: MTLComputePipelineState
    private let jacobiPipeline: MTLComputePipelineState
    private let subtractPressurePipeline: MTLComputePipelineState
    private let advectParticlesPipeline: MTLComputePipelineState

    private var randomBuffer: MTLBuffer
    private var gridVelocityBuffer: MTLBuffer
    private var originalGridVelocityBuffer: MTLBuffer
    private var divergenceBuffer: MTLBuffer
    private var pressureBuffer: MTLBuffer
    private var pressureTempBuffer: MTLBuffer
    private var velocitySumXBuffer: MTLBuffer
    private var velocitySumYBuffer: MTLBuffer
    private var velocitySumZBuffer: MTLBuffer
    private var weightXBuffer: MTLBuffer
    private var weightYBuffer: MTLBuffer
    private var weightZBuffer: MTLBuffer
    private var densityWeightBuffer: MTLBuffer
    private var markerBuffer: MTLBuffer
    private var frameNumber: UInt32 = 0

    enum SpawnPacking {
        case random
        case compact
    }

    private var scalarCellCount: Int {
        Int(gridResolution.x * gridResolution.y * gridResolution.z)
    }

    private var velocityCellCount: Int {
        Int((gridResolution.x + 1) * (gridResolution.y + 1) * (gridResolution.z + 1))
    }

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        guard let uploadCommandQueue = device.makeCommandQueue() else {
            throw NSError(domain: "Fluid", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to create Metal upload command queue."])
        }
        self.uploadCommandQueue = uploadCommandQueue
        binPipeline = try Self.pipeline(named: "binFluidParticles", library: library, device: device)
        separationPipeline = try Self.pipeline(named: "separateFluidPairs", library: library, device: device)
        clearGridPipeline = try Self.pipeline(named: "clearFluidGrid", library: library, device: device)
        particleToGridPipeline = try Self.pipeline(named: "particleToGrid", library: library, device: device)
        normalizeGridPipeline = try Self.pipeline(named: "normalizeGrid", library: library, device: device)
        addForcePipeline = try Self.pipeline(named: "addForce", library: library, device: device)
        enforceBoundariesPipeline = try Self.pipeline(named: "enforceBoundaries", library: library, device: device)
        divergencePipeline = try Self.pipeline(named: "computeDivergence", library: library, device: device)
        jacobiPipeline = try Self.pipeline(named: "jacobiPressure", library: library, device: device)
        subtractPressurePipeline = try Self.pipeline(named: "subtractPressure", library: library, device: device)
        advectParticlesPipeline = try Self.pipeline(named: "advectParticles", library: library, device: device)

        positionBuffer = Self.makeBuffer(device: device, byteCount: MemoryLayout<SIMD4<Float>>.stride)
        velocityBuffer = Self.makeBuffer(device: device, byteCount: MemoryLayout<SIMD4<Float>>.stride)
        randomBuffer = Self.makeBuffer(device: device, byteCount: MemoryLayout<SIMD4<Float>>.stride)

        gridVelocityBuffer = Self.makeBuffer(device: device, byteCount: 1)
        originalGridVelocityBuffer = Self.makeBuffer(device: device, byteCount: 1)
        divergenceBuffer = Self.makeBuffer(device: device, byteCount: 1)
        pressureBuffer = Self.makeBuffer(device: device, byteCount: 1)
        pressureTempBuffer = Self.makeBuffer(device: device, byteCount: 1)
        velocitySumXBuffer = Self.makeBuffer(device: device, byteCount: 1)
        velocitySumYBuffer = Self.makeBuffer(device: device, byteCount: 1)
        velocitySumZBuffer = Self.makeBuffer(device: device, byteCount: 1)
        weightXBuffer = Self.makeBuffer(device: device, byteCount: 1)
        weightYBuffer = Self.makeBuffer(device: device, byteCount: 1)
        weightZBuffer = Self.makeBuffer(device: device, byteCount: 1)
        densityWeightBuffer = Self.makeBuffer(device: device, byteCount: 1)
        markerBuffer = Self.makeBuffer(device: device, byteCount: 1)

    }

    func reset(boxes: [FluidBox], density: Float, packing: SpawnPacking = .random) {
        // A deleted or unfinished box must never produce a nonzero dispatch
        // backed by an empty particle buffer.
        let boxes = boxes.filter { all($0.max .> $0.min) }
        guard !boxes.isEmpty else {
            particleCount = 0
            return
        }
        let clampedDensity = min(max(density, 0.2), Self.maxDensity)
        let resolution = Self.gridResolution(for: clampedDensity)
        if resolution != gridResolution || gridVelocityBuffer.length == 1 {
            gridResolution = resolution
            allocateGridResources()
        }
        sphereRadius = 7.0 / Float(gridResolution.x)
        frameNumber = 0

        let totalVolume = boxes.reduce(Float(0)) { partial, box in
            partial + box.volume
        }
        let gridVolume = gridSize.x * gridSize.y * gridSize.z
        let totalGridCells = Float(gridResolution.x * gridResolution.y * gridResolution.z)
        let desiredParticleCount = (totalVolume / gridVolume) * totalGridCells * 10.0
        let particlesHeight = Int(ceil(desiredParticleCount / 512.0))
        particleCount = Self.particlePolicy.rounded(Float(particlesHeight * ParticleCountPolicy.sliderStep))
        restNumberDensity = Float(particleCount) / max(totalVolume, 0.0001)
        let particleStorageHeight = max(Int(ceil(Float(particleCount) / 512.0)), 1)
        let particleStorageCount = particleStorageHeight * 512
        particlesResolution = SIMD2<UInt32>(512, UInt32(particleStorageHeight))

        var positions = [SIMD4<Float>]()
        var randoms = [SIMD4<Float>]()
        positions.reserveCapacity(particleCount)
        randoms.reserveCapacity(particleCount)

        let spawnRegions = boxes.map {
            ParticleSpawnRegion3D(min: $0.min, max: $0.max)
        }
        let spawnSeed = UInt64(clampedDensity * 10_000) ^ UInt64(boxes.count * 0x9E37)
        let samples: [ParticleSpawnSample3D]
        switch packing {
        case .random:
            samples = ParticleSpawn3D.randomSamples(
                in: spawnRegions,
                targetCount: particleCount,
                seed: spawnSeed
            )
        case .compact:
            samples = ParticleSpawn3D.compactSamples(
                in: spawnRegions,
                targetCount: particleCount,
                seed: spawnSeed
            )
        }

        for sample in samples {
            positions.append(SIMD4<Float>(sample.position.x, sample.position.y, sample.position.z, sample.seed))
            randoms.append(SIMD4<Float>(sample.direction.x, sample.direction.y, sample.direction.z, 0))
        }

        var randomGenerator = ParticleLabRandomGenerator(
            seed: UInt64(clampedDensity * 100_000) ^ UInt64(particleStorageCount)
        )
        while randoms.count < particleStorageCount {
            let random = ParticleSpawn3D.randomUnitVector(generator: &randomGenerator)
            randoms.append(SIMD4<Float>(random.x, random.y, random.z, 0))
        }

        positionBuffer = device.makePrivateBuffer(copying: positions, commandQueue: uploadCommandQueue)
        velocityBuffer = Self.makeBuffer(device: device, byteCount: particleCount * MemoryLayout<SIMD4<Float>>.stride)
        randomBuffer = device.makePrivateBuffer(copying: randoms, commandQueue: uploadCommandQueue)
    }

    func encode(
        into commandBuffer: MTLCommandBuffer,
        deltaTime: Float,
        elapsedTime: Float,
        flipness: Float,
        transferMode: FluidTransferMode,
        speed: Float,
        gravityEnabled: Bool,
        gravityVector: SIMD3<Float>,
        qualityProfile: ParticleLabQualityProfile,
        interaction: FluidInteraction,
        obstacleCenter: SIMD3<Float>,
        obstacleRadius: Float,
        obstacleVelocity: SIMD3<Float>,
        showObstacle: Bool,
        materialGranularity: Float,
        materialFriction: Float
    ) {
        let timeStep = min(max(speed, 0), Self.defaultSpeed) * min(max(deltaTime, 0) / Self.defaultSpeed, 1)
        guard particleCount > 0, timeStep > 0 else { return }
        // Each bin owns a disjoint list. Shifting the lattice each pass lets
        // particles on opposite sides of a bin boundary meet on later steps.
        let separate = materialGranularity < 0.5
        let bins = gridResolution &* 2 &+ 1
        let binCount = Int(bins.x * bins.y * bins.z)
        if separate {
            if separationBins?.length != binCount * 4 {
                separationBins = Self.makeBuffer(device: device, byteCount: binCount * 4)
            }
            if separationLinks?.length != particleCount * 4 {
                separationLinks = Self.makeBuffer(device: device, byteCount: particleCount * 4)
            }
        }
        // Initialize on the GPU without a staging array or a synchronous upload.
        if frameNumber == 0 || separate {
            guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
            if frameNumber == 0 {
                blit.fill(buffer: velocityBuffer, range: 0..<velocityBuffer.length, value: 0)
            }
            if separate, let separationBins {
                blit.fill(buffer: separationBins, range: 0..<separationBins.length, value: 0xff)
            }
            blit.endEncoding()
        }
        frameNumber &+= 1

        var uniforms = FluidSimulationUniforms(
            gridSize: gridSize,
            timeStep: timeStep,
            gridResolution: gridResolution,
            particleCount: UInt32(particleCount),
            particlesResolution: particlesResolution,
            mouseRayOrigin: interaction.mouseRayOrigin,
            flipness: min(max(flipness, 0.5), 0.99),
            mouseRayDirection: interaction.mouseRayDirection,
            gravityEnabled: gravityEnabled ? 1 : 0,
            gravityVector: SIMD4<Float>(gravityVector.x, gravityVector.y, gravityVector.z, 0),
            mouseVelocity: interaction.mouseVelocity,
            frameNumber: frameNumber,
            elapsedTime: elapsedTime,
            mouseStrength: interaction.strength,
            maxDensity: 10.0,
            obstacleCenter: obstacleCenter,
            obstacleRadius: obstacleRadius,
            obstacleVelocity: obstacleVelocity,
            showObstacle: showObstacle ? 1 : 0,
            materialGranularity: min(max(materialGranularity, 0), 1),
            materialFriction: min(max(materialFriction, 0), 1),
            transferMode: transferMode.rawValue
        )

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        defer { encoder.endEncoding() }

        if separate {
            for (pipeline, count) in [(binPipeline, particleCount), (separationPipeline, binCount)] {
                encodeKernel(pipeline, encoder: encoder, count: count, uniforms: &uniforms) { encoder in
                    encoder.setBuffer(positionBuffer, offset: 0, index: 1)
                    encoder.setBuffer(separationBins, offset: 0, index: 2)
                    encoder.setBuffer(separationLinks, offset: 0, index: 3)
                }
            }
        }

        encodeKernel(clearGridPipeline, encoder: encoder, count: max(velocityCellCount, scalarCellCount), uniforms: &uniforms) { encoder in
            encoder.setBuffer(gridVelocityBuffer, offset: 0, index: 1)
            encoder.setBuffer(originalGridVelocityBuffer, offset: 0, index: 2)
            encoder.setBuffer(divergenceBuffer, offset: 0, index: 3)
            encoder.setBuffer(pressureBuffer, offset: 0, index: 4)
            encoder.setBuffer(pressureTempBuffer, offset: 0, index: 5)
            encoder.setBuffer(velocitySumXBuffer, offset: 0, index: 6)
            encoder.setBuffer(velocitySumYBuffer, offset: 0, index: 7)
            encoder.setBuffer(velocitySumZBuffer, offset: 0, index: 8)
            encoder.setBuffer(weightXBuffer, offset: 0, index: 9)
            encoder.setBuffer(weightYBuffer, offset: 0, index: 10)
            encoder.setBuffer(weightZBuffer, offset: 0, index: 11)
            encoder.setBuffer(densityWeightBuffer, offset: 0, index: 12)
            encoder.setBuffer(markerBuffer, offset: 0, index: 13)
        }

        encodeKernel(particleToGridPipeline, encoder: encoder, count: particleCount, uniforms: &uniforms) { encoder in
            encoder.setBuffer(positionBuffer, offset: 0, index: 1)
            encoder.setBuffer(velocityBuffer, offset: 0, index: 2)
            encoder.setBuffer(velocitySumXBuffer, offset: 0, index: 3)
            encoder.setBuffer(velocitySumYBuffer, offset: 0, index: 4)
            encoder.setBuffer(velocitySumZBuffer, offset: 0, index: 5)
            encoder.setBuffer(weightXBuffer, offset: 0, index: 6)
            encoder.setBuffer(weightYBuffer, offset: 0, index: 7)
            encoder.setBuffer(weightZBuffer, offset: 0, index: 8)
            encoder.setBuffer(densityWeightBuffer, offset: 0, index: 9)
            encoder.setBuffer(markerBuffer, offset: 0, index: 10)
        }

        encodeKernel(normalizeGridPipeline, encoder: encoder, count: velocityCellCount, uniforms: &uniforms) { encoder in
            encoder.setBuffer(gridVelocityBuffer, offset: 0, index: 1)
            encoder.setBuffer(velocitySumXBuffer, offset: 0, index: 2)
            encoder.setBuffer(velocitySumYBuffer, offset: 0, index: 3)
            encoder.setBuffer(velocitySumZBuffer, offset: 0, index: 4)
            encoder.setBuffer(weightXBuffer, offset: 0, index: 5)
            encoder.setBuffer(weightYBuffer, offset: 0, index: 6)
            encoder.setBuffer(weightZBuffer, offset: 0, index: 7)
            encoder.setBuffer(originalGridVelocityBuffer, offset: 0, index: 8)
        }

        encodeKernel(addForcePipeline, encoder: encoder, count: velocityCellCount, uniforms: &uniforms) { encoder in
            encoder.setBuffer(gridVelocityBuffer, offset: 0, index: 1)
        }

        encodeKernel(enforceBoundariesPipeline, encoder: encoder, count: velocityCellCount, uniforms: &uniforms) { encoder in
            encoder.setBuffer(gridVelocityBuffer, offset: 0, index: 1)
        }

        encodeKernel(divergencePipeline, encoder: encoder, count: scalarCellCount, uniforms: &uniforms) { encoder in
            encoder.setBuffer(gridVelocityBuffer, offset: 0, index: 1)
            encoder.setBuffer(divergenceBuffer, offset: 0, index: 2)
            encoder.setBuffer(markerBuffer, offset: 0, index: 3)
            encoder.setBuffer(densityWeightBuffer, offset: 0, index: 4)
        }

        for _ in 0..<qualityProfile.pressureIterations3D {
            encodeKernel(jacobiPipeline, encoder: encoder, count: scalarCellCount, uniforms: &uniforms) { encoder in
                encoder.setBuffer(pressureBuffer, offset: 0, index: 1)
                encoder.setBuffer(pressureTempBuffer, offset: 0, index: 2)
                encoder.setBuffer(divergenceBuffer, offset: 0, index: 3)
                encoder.setBuffer(markerBuffer, offset: 0, index: 4)
            }
            swap(&pressureBuffer, &pressureTempBuffer)
        }

        encodeKernel(subtractPressurePipeline, encoder: encoder, count: velocityCellCount, uniforms: &uniforms) { encoder in
            encoder.setBuffer(gridVelocityBuffer, offset: 0, index: 1)
            encoder.setBuffer(pressureBuffer, offset: 0, index: 2)
        }

        encodeKernel(advectParticlesPipeline, encoder: encoder, count: particleCount, uniforms: &uniforms) { encoder in
            encoder.setBuffer(positionBuffer, offset: 0, index: 1)
            encoder.setBuffer(velocityBuffer, offset: 0, index: 2)
            encoder.setBuffer(randomBuffer, offset: 0, index: 3)
            encoder.setBuffer(gridVelocityBuffer, offset: 0, index: 4)
            encoder.setBuffer(originalGridVelocityBuffer, offset: 0, index: 5)
        }
    }

    private func allocateGridResources() {
        let scalarBytes = scalarCellCount * MemoryLayout<Float>.stride
        let velocityVectorBytes = velocityCellCount * MemoryLayout<SIMD4<Float>>.stride
        let velocityIntBytes = velocityCellCount * MemoryLayout<Int32>.stride
        let velocityUIntBytes = velocityCellCount * MemoryLayout<UInt32>.stride
        let scalarUIntBytes = scalarCellCount * MemoryLayout<UInt32>.stride

        gridVelocityBuffer = Self.makeBuffer(device: device, byteCount: velocityVectorBytes)
        originalGridVelocityBuffer = Self.makeBuffer(device: device, byteCount: velocityVectorBytes)
        divergenceBuffer = Self.makeBuffer(device: device, byteCount: scalarBytes)
        pressureBuffer = Self.makeBuffer(device: device, byteCount: scalarBytes)
        pressureTempBuffer = Self.makeBuffer(device: device, byteCount: scalarBytes)
        velocitySumXBuffer = Self.makeBuffer(device: device, byteCount: velocityIntBytes)
        velocitySumYBuffer = Self.makeBuffer(device: device, byteCount: velocityIntBytes)
        velocitySumZBuffer = Self.makeBuffer(device: device, byteCount: velocityIntBytes)
        weightXBuffer = Self.makeBuffer(device: device, byteCount: velocityUIntBytes)
        weightYBuffer = Self.makeBuffer(device: device, byteCount: velocityUIntBytes)
        weightZBuffer = Self.makeBuffer(device: device, byteCount: velocityUIntBytes)
        densityWeightBuffer = Self.makeBuffer(device: device, byteCount: velocityUIntBytes)
        markerBuffer = Self.makeBuffer(device: device, byteCount: scalarUIntBytes)
    }

    private func encodeKernel(
        _ pipeline: MTLComputePipelineState,
        commandBuffer: MTLCommandBuffer,
        count: Int,
        uniforms: inout FluidSimulationUniforms,
        bind: (MTLComputeCommandEncoder) -> Void
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<FluidSimulationUniforms>.stride, index: 0)
        bind(encoder)
        dispatch(count: count, pipeline: pipeline, encoder: encoder)
        encoder.endEncoding()
    }

    private func encodeKernel(
        _ pipeline: MTLComputePipelineState,
        encoder: MTLComputeCommandEncoder,
        count: Int,
        uniforms: inout FluidSimulationUniforms,
        bind: (MTLComputeCommandEncoder) -> Void
    ) {
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<FluidSimulationUniforms>.stride, index: 0)
        bind(encoder)
        dispatch(count: count, pipeline: pipeline, encoder: encoder)
    }

    private func dispatch(count: Int, pipeline: MTLComputePipelineState, encoder: MTLComputeCommandEncoder) {
        encoder.dispatchLinear(count: count, pipeline: pipeline)
    }

    private static func gridResolution(for density: Float) -> SIMD3<UInt32> {
        let gridCells = 40.0 * 20.0 * 20.0 * density
        let y = UInt32(ceil(pow(gridCells / 2.0, 1.0 / 3.0)))
        return SIMD3<UInt32>(y * 2, y, y)
    }

    private static func pipeline(named name: String, library: MTLLibrary, device: MTLDevice) throws -> MTLComputePipelineState {
        guard let function = library.makeFunction(name: name) else {
            throw NSError(domain: "Fluid", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing Metal function \(name)."])
        }
        return try device.makeComputePipelineState(function: function)
    }

    private static func makeBuffer(device: MTLDevice, byteCount: Int) -> MTLBuffer {
        guard let buffer = device.makeBuffer(length: max(byteCount, 1), options: [.storageModePrivate]) else {
            fatalError("Unable to allocate Metal buffer.")
        }
        return buffer
    }
}
