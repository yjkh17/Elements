//
//  FluidRenderer.swift
//  Fluid
//
//  Created by Yousef Jawdat on 19/05/2026.
//

import MetalKit
import simd

struct FluidBox {
    var min: SIMD3<Float>
    var max: SIMD3<Float>

    var volume: Float {
        let size = max - min
        return size.x * size.y * size.z
    }

    var surfaceArea: Float {
        let size = max - min
        guard size.x >= 0, size.y >= 0, size.z >= 0 else { return 0 }
        return 2.0 * (size.x * size.y + size.x * size.z + size.y * size.z)
    }
}

enum FluidPreset: String, CaseIterable, Identifiable {
    case damBreak
    case blockDrop
    case doubleSplash

    var id: Self { self }

    var title: String {
        switch self {
        case .damBreak: "Dam"
        case .blockDrop: "Drop"
        case .doubleSplash: "Splash"
        }
    }

    var boxes: [FluidBox] {
        switch self {
        case .damBreak:
            [
                FluidBox(min: SIMD3<Float>(0, 0, 0), max: SIMD3<Float>(10, 20, 20)),
                FluidBox(min: SIMD3<Float>(30, 0, 0), max: SIMD3<Float>(40, 20, 20))
            ]
        case .blockDrop:
            [
                FluidBox(min: SIMD3<Float>(0, 0, 0), max: SIMD3<Float>(40, 7, 20)),
                FluidBox(min: SIMD3<Float>(12, 12, 5), max: SIMD3<Float>(28, 20, 15))
            ]
        case .doubleSplash:
            [
                FluidBox(min: SIMD3<Float>(0, 0, 0), max: SIMD3<Float>(10, 20, 15)),
                FluidBox(min: SIMD3<Float>(30, 0, 5), max: SIMD3<Float>(40, 20, 20))
            ]
        }
    }

    func boxes(for material: ParticleLabMaterial) -> [FluidBox] {
        switch material {
        case .fluid:
            return boxes
        case .sand:
            switch self {
            case .damBreak:
                return [FluidBox(min: .zero, max: SIMD3(40, 3.2, 20))]
            case .blockDrop:
                return [FluidBox(min: SIMD3(12, 8, 2), max: SIMD3(28, 18, 18))]
            case .doubleSplash:
                return [
                    FluidBox(min: SIMD3(0, 0, 2), max: SIMD3(8, 10, 18)),
                    FluidBox(min: SIMD3(32, 0, 2), max: SIMD3(40, 10, 18))
                ]
            }
        }
    }

    var next: FluidPreset {
        let cases = Self.allCases
        guard let index = cases.firstIndex(of: self) else { return .damBreak }
        return cases[(index + 1) % cases.count]
    }

    func estimatedParticleCount(density: Float, material: ParticleLabMaterial = .fluid) -> Int {
        let clampedDensity = min(max(density, 0.2), MetalFluidSimulation.maxDensity)
        let gridCells = 40.0 * 20.0 * 20.0 * clampedDensity
        let gridResolutionY = ceil(pow(gridCells / 2.0, 1.0 / 3.0))
        let totalGridCells = (gridResolutionY * 2.0) * gridResolutionY * gridResolutionY
        let totalVolume = boxes(for: material).reduce(Float(0)) { $0 + $1.volume }
        let filledFraction = totalVolume / (40.0 * 20.0 * 20.0)
        let desiredParticleCount = filledFraction * totalGridCells * 10.0
        let particlesHeight = ceil(desiredParticleCount / 512.0)
        return MetalFluidSimulation.particlePolicy.rounded(Float(Int(particlesHeight) * ParticleCountPolicy.sliderStep))
    }

    func density(forParticleCount particleCount: Int, material: ParticleLabMaterial = .fluid) -> Float {
        let target = MetalFluidSimulation.particlePolicy.rounded(Float(particleCount))
        var low: Float = 0.2
        var high: Float = MetalFluidSimulation.maxDensity

        for _ in 0..<24 {
            let mid = (low + high) * 0.5
            if estimatedParticleCount(density: mid, material: material) < target {
                low = mid
            } else {
                high = mid
            }
        }

        return high
    }
}

enum ParticleLabMaterial {
    case fluid
    case sand

    var granularity: Float {
        switch self {
        case .fluid: return 0
        case .sand: return 1
        }
    }
}

enum FluidTransferMode: UInt32, CaseIterable, Identifiable {
    case hybrid = 0
    case flip = 1
    case pic = 2

    var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .hybrid: return "HYBRID"
        case .flip: return "FLIP"
        case .pic: return "PIC"
        }
    }
}

enum FluidRenderMode: String, CaseIterable, Identifiable {
    case surfaceMesh
    case particleSpheres
    case debugSurface

    var id: Self { self }

    var title: String {
        switch self {
        case .surfaceMesh: return "SURFACE"
        case .particleSpheres: return "PARTICLES"
        case .debugSurface: return "DEBUG"
        }
    }
}

private struct FluidRenderUniforms {
    var viewportSize: SIMD2<Float>
    var pointSize: Float
    var time: Float
    var gridSize: SIMD3<Float>
    var obstacleRadius: Float
    var obstacleCenter: SIMD3<Float>
    var showObstacle: UInt32
    var materialGranularity: Float
    var projectionMatrix: simd_float4x4
    var viewMatrix: simd_float4x4
}

private struct FluidSurfaceUniforms {
    var gridSize: SIMD3<Float>
    var particleCount: UInt32
    var surfaceResolution: SIMD3<UInt32>
    var maxVertices: UInt32
    var particleRadius: Float
    var isoLevel: Float
    var time: Float
    var debugMode: UInt32
    var projectionMatrix: simd_float4x4
    var viewMatrix: simd_float4x4
    var lightProjectionViewMatrix: simd_float4x4
}

private struct CompositeUniforms {
    var resolution: SIMD2<Float>
    var fov: Float
    var shadowsEnabled: UInt32
    var ambientOcclusionEnabled: UInt32
    var time: Float
    var materialGranularity: Float
    var inverseViewMatrix: simd_float4x4
    var lightProjectionViewMatrix: simd_float4x4
}

private struct CameraMatrices {
    var projection: simd_float4x4
    var view: simd_float4x4
    var inverseView: simd_float4x4
}

struct FluidPerformanceStats {
    var particleCount: Int = 0
    var framesPerSecond: Double = 0
}

private final class FluidSurfaceRenderer {
    private struct SurfaceVertex {
        var position: SIMD4<Float>
        var normalSpeed: SIMD4<Float>
    }

    private let device: MTLDevice
    private let clearPipeline: MTLComputePipelineState
    private let splatPipeline: MTLComputePipelineState
    private let filterPipeline: MTLComputePipelineState
    private let emitPipeline: MTLComputePipelineState
    private let finalizePipeline: MTLComputePipelineState
    let dataPipelineState: MTLRenderPipelineState
    let debugPipelineState: MTLRenderPipelineState
    let shadowPipelineState: MTLRenderPipelineState
    let debugParticlePipelineState: MTLRenderPipelineState

    private let scatterPipeline: MTLComputePipelineState
    private var scratch: (density: MTLBuffer, speed: MTLBuffer)?
    private var densityBuffer: MTLBuffer
    private var speedBuffer: MTLBuffer
    private var vertexBuffer: MTLBuffer
    private var vertexCounterBuffer: MTLBuffer
    private var indirectArgsBuffer: MTLBuffer
    private var surfaceResolution = SIMD3<UInt32>(0, 0, 0)
    private var maxVertices = 0

    init(device: MTLDevice, library: MTLLibrary, view: MTKView) throws {
        self.device = device
        clearPipeline = try Self.computePipeline(named: "clearFluidSurfaceField", library: library, device: device)
        scatterPipeline = try Self.computePipeline(named: "scatterFluidSurface", library: library, device: device)
        splatPipeline = try Self.computePipeline(named: "splatFluidSurfaceParticles", library: library, device: device)
        filterPipeline = try Self.computePipeline(named: "filterFluidSurface", library: library, device: device)
        emitPipeline = try Self.computePipeline(named: "emitFluidSurfaceMesh", library: library, device: device)
        finalizePipeline = try Self.computePipeline(named: "finalizeFluidSurfaceIndirectArgs", library: library, device: device)

        guard let surfaceVertex = library.makeFunction(name: "fluidSurfaceVertex"),
              let surfaceDataFragment = library.makeFunction(name: "fluidSurfaceDataFragment"),
              let surfaceDebugFragment = library.makeFunction(name: "fluidSurfaceDebugFragment"),
              let surfaceShadowVertex = library.makeFunction(name: "fluidSurfaceShadowVertex"),
              let sphereDepthFragment = library.makeFunction(name: "sphereDepthFragment"),
              let debugParticleVertex = library.makeFunction(name: "fluidDebugParticleVertex"),
              let debugParticleFragment = library.makeFunction(name: "fluidDebugParticleFragment") else {
            throw NSError(domain: "FluidSurface", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing fluid surface shader functions."])
        }

        let dataDescriptor = MTLRenderPipelineDescriptor()
        dataDescriptor.vertexFunction = surfaceVertex
        dataDescriptor.fragmentFunction = surfaceDataFragment
        dataDescriptor.colorAttachments[0].pixelFormat = .rgba16Float
        dataDescriptor.depthAttachmentPixelFormat = .depth32Float
        dataPipelineState = try device.makeRenderPipelineState(descriptor: dataDescriptor)

        let debugDescriptor = MTLRenderPipelineDescriptor()
        debugDescriptor.vertexFunction = surfaceVertex
        debugDescriptor.fragmentFunction = surfaceDebugFragment
        debugDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        debugDescriptor.colorAttachments[0].isBlendingEnabled = true
        debugDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        debugDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        debugDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
        debugDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        debugDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        debugPipelineState = try device.makeRenderPipelineState(descriptor: debugDescriptor)

        let shadowDescriptor = MTLRenderPipelineDescriptor()
        shadowDescriptor.vertexFunction = surfaceShadowVertex
        shadowDescriptor.fragmentFunction = sphereDepthFragment
        shadowDescriptor.depthAttachmentPixelFormat = .depth32Float
        shadowPipelineState = try device.makeRenderPipelineState(descriptor: shadowDescriptor)

        let particleDescriptor = MTLRenderPipelineDescriptor()
        particleDescriptor.vertexFunction = debugParticleVertex
        particleDescriptor.fragmentFunction = debugParticleFragment
        particleDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        particleDescriptor.colorAttachments[0].isBlendingEnabled = true
        particleDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        particleDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        particleDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
        particleDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        particleDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        debugParticlePipelineState = try device.makeRenderPipelineState(descriptor: particleDescriptor)

        densityBuffer = Self.makeBuffer(device: device, byteCount: 1)
        speedBuffer = Self.makeBuffer(device: device, byteCount: 1)
        vertexBuffer = Self.makeBuffer(device: device, byteCount: 1)
        vertexCounterBuffer = Self.makeBuffer(device: device, byteCount: MemoryLayout<UInt32>.stride)
        indirectArgsBuffer = Self.makeBuffer(device: device, byteCount: MemoryLayout<UInt32>.stride * 4)
    }

    func prepare(
        commandBuffer: MTLCommandBuffer,
        simulation: MetalFluidSimulation,
        qualityMode: ParticleLabQualityMode,
        elapsedTime: Float,
        cameraMatrices: CameraMatrices,
        lightProjectionViewMatrix: simd_float4x4,
        debugMode: Bool
    ) -> FluidSurfaceUniforms? {
        ensureResources(for: qualityMode)
        let useFilter = simulation.particleCount >= 200_000
        // Express the isosurface as a fraction of the nominal interior
        // density, independent of mesh resolution and particle count.
        let cells = surfaceResolution &- 1
        let volume = simulation.gridSize.x * simulation.gridSize.y * simulation.gridSize.z
        let samplesPerCell = simulation.restNumberDensity * volume / Float(cells.x * cells.y * cells.z)
        let threshold = useFilter ? max(0.46, 0.10 * 8 * samplesPerCell) : 0.46
        var uniforms = FluidSurfaceUniforms(
            gridSize: simulation.gridSize,
            particleCount: UInt32(simulation.particleCount),
            surfaceResolution: surfaceResolution,
            maxVertices: UInt32(maxVertices),
            particleRadius: simulation.sphereRadius,
            isoLevel: threshold,
            time: elapsedTime,
            debugMode: debugMode ? 1 : 0,
            projectionMatrix: cameraMatrices.projection,
            viewMatrix: cameraMatrices.view,
            lightProjectionViewMatrix: lightProjectionViewMatrix
        )

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(clearPipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<FluidSurfaceUniforms>.stride, index: 0)
        encoder.setBuffer(densityBuffer, offset: 0, index: 1)
        encoder.setBuffer(speedBuffer, offset: 0, index: 2)
        encoder.setBuffer(vertexCounterBuffer, offset: 0, index: 3)
        encoder.setBuffer(indirectArgsBuffer, offset: 0, index: 4)
        encoder.dispatchLinear(count: max(surfaceCellCount, 1), pipeline: clearPipeline)

        // At high counts, smooth the field once per grid cell instead of
        // evaluating the full radial kernel for each particle.
        let deposit = useFilter ? scatterPipeline : splatPipeline
        encoder.setComputePipelineState(deposit)
        encoder.setBytes(&uniforms, length: MemoryLayout<FluidSurfaceUniforms>.stride, index: 0)
        encoder.setBuffer(simulation.positionBuffer, offset: 0, index: 1)
        encoder.setBuffer(simulation.velocityBuffer, offset: 0, index: 2)
        encoder.setBuffer(densityBuffer, offset: 0, index: 3)
        encoder.setBuffer(speedBuffer, offset: 0, index: 4)
        encoder.dispatchLinear(count: simulation.particleCount, pipeline: deposit)

        if useFilter {
            var output = scratch ?? (
                density: Self.makeBuffer(device: device, byteCount: densityBuffer.length),
                speed: Self.makeBuffer(device: device, byteCount: speedBuffer.length)
            )
            encoder.setComputePipelineState(filterPipeline)
            for axis in UInt32(0)..<3 {
                var direction = axis
                encoder.setBuffer(densityBuffer, offset: 0, index: 1)
                encoder.setBuffer(speedBuffer, offset: 0, index: 2)
                encoder.setBuffer(output.density, offset: 0, index: 3)
                encoder.setBuffer(output.speed, offset: 0, index: 4)
                encoder.setBytes(&direction, length: 4, index: 5)
                encoder.dispatchLinear(count: surfaceCellCount, pipeline: filterPipeline)
                swap(&densityBuffer, &output.density)
                swap(&speedBuffer, &output.speed)
            }
            scratch = output
        }

        encoder.setComputePipelineState(emitPipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<FluidSurfaceUniforms>.stride, index: 0)
        encoder.setBuffer(densityBuffer, offset: 0, index: 1)
        encoder.setBuffer(speedBuffer, offset: 0, index: 2)
        encoder.setBuffer(vertexBuffer, offset: 0, index: 3)
        encoder.setBuffer(vertexCounterBuffer, offset: 0, index: 4)
        encoder.dispatchLinear(count: surfaceCellCount, pipeline: emitPipeline)

        encoder.setComputePipelineState(finalizePipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<FluidSurfaceUniforms>.stride, index: 0)
        encoder.setBuffer(vertexCounterBuffer, offset: 0, index: 1)
        encoder.setBuffer(indirectArgsBuffer, offset: 0, index: 2)
        encoder.dispatchLinear(count: 1, pipeline: finalizePipeline)
        encoder.endEncoding()
        return uniforms
    }

    func drawData(encoder: MTLRenderCommandEncoder, uniforms: inout FluidSurfaceUniforms) {
        encoder.setRenderPipelineState(dataPipelineState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidSurfaceUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, indirectBuffer: indirectArgsBuffer, indirectBufferOffset: 0)
    }

    func drawShadow(encoder: MTLRenderCommandEncoder, uniforms: inout FluidSurfaceUniforms) {
        encoder.setRenderPipelineState(shadowPipelineState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidSurfaceUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, indirectBuffer: indirectArgsBuffer, indirectBufferOffset: 0)
    }

    func drawDebug(encoder: MTLRenderCommandEncoder, uniforms: inout FluidSurfaceUniforms) {
        encoder.setRenderPipelineState(debugPipelineState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidSurfaceUniforms>.stride, index: 1)
        encoder.setTriangleFillMode(.lines)
        encoder.drawPrimitives(type: .triangle, indirectBuffer: indirectArgsBuffer, indirectBufferOffset: 0)
        encoder.setTriangleFillMode(.fill)
    }

    func drawDebugParticles(
        encoder: MTLRenderCommandEncoder,
        simulation: MetalFluidSimulation,
        uniforms: inout FluidRenderUniforms
    ) {
        encoder.setRenderPipelineState(debugParticlePipelineState)
        encoder.setVertexBuffer(simulation.positionBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(simulation.velocityBuffer, offset: 0, index: 1)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 2)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: simulation.particleCount)
    }

    private var surfaceCellCount: Int {
        Int(surfaceResolution.x * surfaceResolution.y * surfaceResolution.z)
    }

    private func ensureResources(for qualityMode: ParticleLabQualityMode) {
        let targetResolution: SIMD3<UInt32>
        let targetMaxVertices: Int
        switch qualityMode {
        case .fast:
            targetResolution = SIMD3<UInt32>(112, 56, 56)
            targetMaxVertices = 2_400_000
        case .balanced:
            targetResolution = SIMD3<UInt32>(128, 64, 64)
            targetMaxVertices = 4_500_000
        case .ultra:
            targetResolution = SIMD3<UInt32>(160, 80, 80)
            targetMaxVertices = 7_000_000
        }

        guard targetResolution != surfaceResolution || targetMaxVertices != maxVertices else { return }
        scratch = nil
        surfaceResolution = targetResolution
        maxVertices = targetMaxVertices
        let cellBytes = surfaceCellCount * MemoryLayout<UInt32>.stride
        densityBuffer = Self.makeBuffer(device: device, byteCount: cellBytes)
        speedBuffer = Self.makeBuffer(device: device, byteCount: cellBytes)
        vertexBuffer = Self.makeBuffer(device: device, byteCount: maxVertices * MemoryLayout<SurfaceVertex>.stride)
        vertexCounterBuffer = Self.makeBuffer(device: device, byteCount: MemoryLayout<UInt32>.stride)
        indirectArgsBuffer = Self.makeBuffer(device: device, byteCount: MemoryLayout<UInt32>.stride * 4)
    }

    private static func computePipeline(named name: String, library: MTLLibrary, device: MTLDevice) throws -> MTLComputePipelineState {
        guard let function = library.makeFunction(name: name) else {
            throw NSError(domain: "FluidSurface", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing Metal function \(name)."])
        }
        return try device.makeComputePipelineState(function: function)
    }

    private static func makeBuffer(device: MTLDevice, byteCount: Int) -> MTLBuffer {
        guard let buffer = device.makeBuffer(length: max(byteCount, 1), options: [.storageModePrivate]) else {
            fatalError("Unable to allocate fluid surface buffer.")
        }
        return buffer
    }
}

final class FluidRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let sphereDataPipelineState: MTLRenderPipelineState
    private let obstaclePipelineState: MTLRenderPipelineState
    private let occlusionPipelineState: MTLRenderPipelineState
    private let shadowPipelineState: MTLRenderPipelineState
    private let obstacleShadowPipelineState: MTLRenderPipelineState
    private let compositePipelineState: MTLRenderPipelineState
    private let fxaaPipelineState: MTLRenderPipelineState
    private let linePipelineState: MTLRenderPipelineState
    private let backgroundPipelineState: MTLRenderPipelineState
    private let boxPipelineState: MTLRenderPipelineState
    private let gridLinePipelineState: MTLRenderPipelineState
    private let indicatorPipelineState: MTLRenderPipelineState
    private let particleDepthState: MTLDepthStencilState
    private let occlusionDepthState: MTLDepthStencilState
    private let shadowDepthState: MTLDepthStencilState
    private let lineDepthState: MTLDepthStencilState
    private let boxDepthState: MTLDepthStencilState

    private let simulation: MetalFluidSimulation
    private let surfaceRenderer: FluidSurfaceRenderer?
    private var sphereVertexBuffer: MTLBuffer?
    private var sphereIndexBuffer: MTLBuffer?
    private var sphereIndexCount = 0
    private var quadBuffer: MTLBuffer?
    private var lineBuffer: MTLBuffer?
    private var editingBoxLineBuffer: MTLBuffer?
    private var editingBoxLineVertexCount = 0
    private var unitCubeVertexBuffer: MTLBuffer?
    private var unitCubeIndexBuffer: MTLBuffer?
    private var unitCubeIndexCount = 0
    private var gridLinesBuffer: MTLBuffer?
    private var gridLinesVertexCount = 0
    private var renderingTexture: MTLTexture?
    private var occlusionTexture: MTLTexture?
    private var compositingTexture: MTLTexture?
    private var renderingDepthTexture: MTLTexture?
    private var shadowDepthTexture: MTLTexture?
    private var samplerState: MTLSamplerState?
    private var lastFrameTime = CACurrentMediaTime()
    private var elapsedTime: Float = 0
    private var pointer = SIMD2<Float>(0, 0)
    private var lastMousePlane = SIMD2<Float>(0, 0)
    private var isCameraDragging = false
    #if os(iOS)
    private var cameraAzimuth: Float = .pi / 2
    private var cameraElevation: Float = .pi / 2
    private var cameraDistance: Float = 52.0
    #else
    private var cameraAzimuth: Float = 0.0
    private var cameraElevation: Float = 0.25
    private var cameraDistance: Float = 40.0
    #endif
    #if os(iOS)
    private var minCameraElevation: Float = .pi / 2
    private var maxCameraElevation: Float = .pi / 2
    #else
    private var minCameraElevation: Float = -.pi / 4
    private var maxCameraElevation: Float = .pi / 4
    #endif
    private var gravityEnabled = true
    private var gravityVector = SIMD3<Float>(0, -1, 0)
    private var flipness: Float = 0.99
    private var transferMode: FluidTransferMode = .hybrid
    private var renderMode: FluidRenderMode = .surfaceMesh
    private var particleDensity = MetalFluidSimulation.defaultDensity
    private var speed = MetalFluidSimulation.defaultSpeed
    private var isSimulating = false
    private var qualityMode: ParticleLabQualityMode = .balanced
    private var shadowsEnabled = true
    private var ambientOcclusionEnabled = true
    private var material: ParticleLabMaterial = .fluid
    private var materialFriction: Float = 0.72
    private var swipePushForce: Float = 1.0
    private var showObstacle = false
    private var orbitObstacle = false
    private var obstacleCenter = SIMD3<Float>(20, 10, 10)
    private var previousObstacleCenter = SIMD3<Float>(20, 10, 10)
    private var obstacleRadius: Float = 3.5
    private var obstacleVelocity = SIMD3<Float>(0, 0, 0)
    private var isDraggingObstacle = false
    private var obstacleDragPlaneNormal = SIMD3<Float>(0, 0, 1)
    private var obstacleDragOffset = SIMD3<Float>(0, 0, 0)

    private var preset = FluidPreset.damBreak
    private var previousMaterial: ParticleLabMaterial = .fluid
    private var lastResetToken: UUID?
    var performanceHandler: ((FluidPerformanceStats) -> Void)?
    private var lastPerformanceUpdate = CACurrentMediaTime()
    private var performanceFrameCount = 0
    private var offscreenRenderScale: Float = 1.0
    private var lowFPSDuration: Double = 0
    private var highFPSDuration: Double = 0

    
    private(set) var boxEditor: BoxEditor!
    private var activeBoxes: [FluidBox] = []
    private weak var view: MTKView?

    init(device: MTLDevice, view: MTKView) {
        self.device = device
        self.view = view
        self.commandQueue = MetalContext.shared.commandQueue

        let library = MetalContext.shared.library
        guard let vertexFunction = library.makeFunction(name: "meshFluidVertex"),
              let fragmentFunction = library.makeFunction(name: "meshFluidFragment"),
              let obstacleVertexFunction = library.makeFunction(name: "fluidObstacleVertex"),
              let obstacleFragmentFunction = library.makeFunction(name: "fluidObstacleFragment"),
              let occlusionVertexFunction = library.makeFunction(name: "sphereAOVertex"),
              let occlusionFragmentFunction = library.makeFunction(name: "sphereAOFragment"),
              let shadowVertexFunction = library.makeFunction(name: "sphereDepthVertex"),
              let shadowFragmentFunction = library.makeFunction(name: "sphereDepthFragment"),
              let obstacleShadowVertexFunction = library.makeFunction(name: "fluidObstacleShadowVertex"),
              let obstacleShadowFragmentFunction = library.makeFunction(name: "fluidObstacleShadowFragment"),
              let compositeVertexFunction = library.makeFunction(name: "fullscreenVertex"),
              let compositeFragmentFunction = library.makeFunction(name: "compositeFragment"),
              let fxaaFragmentFunction = library.makeFunction(name: "fxaaFragment"),
              let lineVertexFunction = library.makeFunction(name: "boxLineVertex"),
              let lineFragmentFunction = library.makeFunction(name: "boxLineFragment"),
              let backgroundFragmentFunction = library.makeFunction(name: "backgroundFragment"),
              let boxVertexFunction = library.makeFunction(name: "boxVertex"),
              let boxFragmentFunction = library.makeFunction(name: "boxFragment"),
              let gridLineVertexFunction = library.makeFunction(name: "gridLineVertex"),
              let gridLineFragmentFunction = library.makeFunction(name: "gridLineFragment"),
              let indicatorFragmentFunction = library.makeFunction(name: "indicatorFragment") else {
            fatalError("Unable to load Metal shader functions.")
        }

        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.colorAttachments[0].pixelFormat = .rgba16Float
        pipelineDescriptor.depthAttachmentPixelFormat = .depth32Float

        do {
            sphereDataPipelineState = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)

            let obstacleDescriptor = MTLRenderPipelineDescriptor()
            obstacleDescriptor.vertexFunction = obstacleVertexFunction
            obstacleDescriptor.fragmentFunction = obstacleFragmentFunction
            obstacleDescriptor.colorAttachments[0].pixelFormat = .rgba16Float
            obstacleDescriptor.depthAttachmentPixelFormat = .depth32Float
            obstaclePipelineState = try device.makeRenderPipelineState(descriptor: obstacleDescriptor)

            let occlusionDescriptor = MTLRenderPipelineDescriptor()
            occlusionDescriptor.vertexFunction = occlusionVertexFunction
            occlusionDescriptor.fragmentFunction = occlusionFragmentFunction
            occlusionDescriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
            occlusionDescriptor.colorAttachments[0].isBlendingEnabled = true
            occlusionDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            occlusionDescriptor.colorAttachments[0].destinationRGBBlendFactor = .one
            occlusionDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            occlusionDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .one
            occlusionDescriptor.depthAttachmentPixelFormat = .depth32Float
            occlusionPipelineState = try device.makeRenderPipelineState(descriptor: occlusionDescriptor)

            let shadowDescriptor = MTLRenderPipelineDescriptor()
            shadowDescriptor.vertexFunction = shadowVertexFunction
            shadowDescriptor.fragmentFunction = shadowFragmentFunction
            shadowDescriptor.depthAttachmentPixelFormat = .depth32Float
            shadowPipelineState = try device.makeRenderPipelineState(descriptor: shadowDescriptor)

            let obstacleShadowDescriptor = MTLRenderPipelineDescriptor()
            obstacleShadowDescriptor.vertexFunction = obstacleShadowVertexFunction
            obstacleShadowDescriptor.fragmentFunction = obstacleShadowFragmentFunction
            obstacleShadowDescriptor.depthAttachmentPixelFormat = .depth32Float
            obstacleShadowPipelineState = try device.makeRenderPipelineState(descriptor: obstacleShadowDescriptor)

            let compositeDescriptor = MTLRenderPipelineDescriptor()
            compositeDescriptor.vertexFunction = compositeVertexFunction
            compositeDescriptor.fragmentFunction = compositeFragmentFunction
            compositeDescriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
            compositePipelineState = try device.makeRenderPipelineState(descriptor: compositeDescriptor)

            let fxaaDescriptor = MTLRenderPipelineDescriptor()
            fxaaDescriptor.vertexFunction = compositeVertexFunction
            fxaaDescriptor.fragmentFunction = fxaaFragmentFunction
            fxaaDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            fxaaDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            fxaaPipelineState = try device.makeRenderPipelineState(descriptor: fxaaDescriptor)

            let lineDescriptor = MTLRenderPipelineDescriptor()
            lineDescriptor.vertexFunction = lineVertexFunction
            lineDescriptor.fragmentFunction = lineFragmentFunction
            lineDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            lineDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            lineDescriptor.colorAttachments[0].isBlendingEnabled = true
            lineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            lineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            lineDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
            lineDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            linePipelineState = try device.makeRenderPipelineState(descriptor: lineDescriptor)
            
            let bgDescriptor = MTLRenderPipelineDescriptor()
            bgDescriptor.vertexFunction = compositeVertexFunction
            bgDescriptor.fragmentFunction = backgroundFragmentFunction
            bgDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            bgDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            backgroundPipelineState = try device.makeRenderPipelineState(descriptor: bgDescriptor)
            
            let boxDescriptor = MTLRenderPipelineDescriptor()
            boxDescriptor.vertexFunction = boxVertexFunction
            boxDescriptor.fragmentFunction = boxFragmentFunction
            boxDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            boxDescriptor.colorAttachments[0].isBlendingEnabled = true
            boxDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            boxDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            boxDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
            boxDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            boxDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            boxPipelineState = try device.makeRenderPipelineState(descriptor: boxDescriptor)
            
            let gridLineDescriptor = MTLRenderPipelineDescriptor()
            gridLineDescriptor.vertexFunction = gridLineVertexFunction
            gridLineDescriptor.fragmentFunction = gridLineFragmentFunction
            gridLineDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            gridLineDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            gridLineDescriptor.colorAttachments[0].isBlendingEnabled = true
            gridLineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            gridLineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            gridLineDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .sourceAlpha
            gridLineDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            gridLinePipelineState = try device.makeRenderPipelineState(descriptor: gridLineDescriptor)
            
            let indDescriptor = MTLRenderPipelineDescriptor()
            indDescriptor.vertexFunction = boxVertexFunction
            indDescriptor.fragmentFunction = indicatorFragmentFunction
            indDescriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
            indDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
            indicatorPipelineState = try device.makeRenderPipelineState(descriptor: indDescriptor)
        } catch {
            fatalError("Unable to create Metal render pipeline: \(error)")
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        samplerState = device.makeSamplerState(descriptor: samplerDescriptor)

        let particleDepthDescriptor = MTLDepthStencilDescriptor()
        particleDepthDescriptor.depthCompareFunction = .less
        particleDepthDescriptor.isDepthWriteEnabled = true
        guard let particleDepthState = device.makeDepthStencilState(descriptor: particleDepthDescriptor) else {
            fatalError("Unable to create particle depth state.")
        }
        self.particleDepthState = particleDepthState

        let occlusionDepthDescriptor = MTLDepthStencilDescriptor()
        occlusionDepthDescriptor.depthCompareFunction = .less
        occlusionDepthDescriptor.isDepthWriteEnabled = false
        guard let occlusionDepthState = device.makeDepthStencilState(descriptor: occlusionDepthDescriptor) else {
            fatalError("Unable to create occlusion depth state.")
        }
        self.occlusionDepthState = occlusionDepthState

        let shadowDepthDescriptor = MTLDepthStencilDescriptor()
        shadowDepthDescriptor.depthCompareFunction = .less
        shadowDepthDescriptor.isDepthWriteEnabled = true
        guard let shadowDepthState = device.makeDepthStencilState(descriptor: shadowDepthDescriptor) else {
            fatalError("Unable to create shadow depth state.")
        }
        self.shadowDepthState = shadowDepthState

        let lineDepthDescriptor = MTLDepthStencilDescriptor()
        lineDepthDescriptor.depthCompareFunction = .lessEqual
        lineDepthDescriptor.isDepthWriteEnabled = false
        guard let lineDepthState = device.makeDepthStencilState(descriptor: lineDepthDescriptor) else {
            fatalError("Unable to create line depth state.")
        }
        self.lineDepthState = lineDepthState
        
        let boxDepthDescriptor = MTLDepthStencilDescriptor()
        boxDepthDescriptor.depthCompareFunction = .less
        boxDepthDescriptor.isDepthWriteEnabled = true
        guard let boxDepthState = device.makeDepthStencilState(descriptor: boxDepthDescriptor) else {
            fatalError("Unable to create box depth state.")
        }
        self.boxDepthState = boxDepthState

        do {
            simulation = try MetalFluidSimulation(device: device, library: library)
        } catch {
            fatalError("Unable to create Metal fluid simulation: \(error)")
        }

        do {
            surfaceRenderer = try FluidSurfaceRenderer(device: device, library: library, view: view)
        } catch {
            surfaceRenderer = nil
            print("Fluid surface renderer unavailable: \(error)")
        }

        super.init()
        
        self.activeBoxes = preset.boxes
        self.boxEditor = BoxEditor(gridSize: simulation.gridSize)
        self.boxEditor.boxes = activeBoxes
        self.boxEditor.onChange = { [weak self] in
            self?.rebuildEditingBoxLines()
        }
        
        rebuildQuad()
        rebuildBoxLines()
        rebuildEditingBoxLines()
        buildUnitCube()
        
        // Allocate space for up to 2000 grid vertices
        gridLinesBuffer = device.makeBuffer(length: 2000 * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
    }

    func configure(resetToken: UUID, gravityEnabled: Bool, gravityVector: SIMD3<Float>, viscosity: Float, transferMode: FluidTransferMode, renderMode: FluidRenderMode, particleDensity: Float, speed: Float, isSimulating: Bool, qualityMode: ParticleLabQualityMode, shadowsEnabled: Bool, ambientOcclusionEnabled: Bool, preset: FluidPreset, showObstacle: Bool, orbitObstacle: Bool, obstacleRadius: Float, material: ParticleLabMaterial, materialFriction: Float, swipePushForce: Float) {
        self.gravityEnabled = gravityEnabled
        self.gravityVector = normalizedGravityVector(gravityVector)
        flipness = min(max(viscosity, 0.5), 0.99)
        self.transferMode = transferMode
        self.renderMode = renderMode
        self.speed = min(max(speed, 0), MetalFluidSimulation.defaultSpeed)
        self.isSimulating = isSimulating
        self.qualityMode = qualityMode
        self.shadowsEnabled = shadowsEnabled
        self.ambientOcclusionEnabled = ambientOcclusionEnabled
        self.material = material
        self.materialFriction = min(max(materialFriction, 0), 1)
        self.swipePushForce = min(max(swipePushForce, 0), 4)
        #if os(iOS)
        self.showObstacle = false
        self.orbitObstacle = false
        #else
        self.showObstacle = showObstacle
        self.orbitObstacle = orbitObstacle
        #endif
        self.obstacleRadius = min(max(obstacleRadius, 1.5), 6.0)
        obstacleCenter = clampObstacleCenter(obstacleCenter)
        setCameraElevationBounds(
            min: isSimulating ? 0 : -.pi / 4,
            max: isSimulating ? .pi / 2 : .pi / 4
        )

        let clampedDensity = min(max(particleDensity, 0.2), MetalFluidSimulation.maxDensity)
        let sceneChanged = preset != self.preset || material != previousMaterial
        guard sceneChanged || clampedDensity != self.particleDensity || resetToken != lastResetToken else { return }
        if sceneChanged {
            self.preset = preset
            previousMaterial = material
            activeBoxes = preset.boxes(for: material)
            boxEditor.boxes = activeBoxes
            rebuildEditingBoxLines()
        }
        self.particleDensity = clampedDensity
        lastResetToken = resetToken
        simulation.reset(boxes: boxEditor.boxes, density: particleDensity, packing: material == .sand ? .compact : .random)
        rebuildSphereGeometry()
    }

    func setPointer(_ point: SIMD2<Float>) {
        pointer = SIMD2<Float>(min(max(point.x, -1), 1), min(max(point.y, -1), 1))
    }

    func setCameraDragging(_ dragging: Bool) {
        isCameraDragging = dragging
    }

    func rotateCamera(delta: SIMD2<Float>) {
        #if os(iOS)
        cameraAzimuth = .pi / 2
        cameraElevation = .pi / 2
        #else
        cameraAzimuth += delta.x * 0.005
        cameraElevation = min(max(cameraElevation + delta.y * 0.005, minCameraElevation), maxCameraElevation)
        #endif
    }

    func zoomCamera(deltaY: Float) {
        guard abs(deltaY) > 0.0001 else { return }
        cameraDistance += deltaY > 0 ? 2.0 : -2.0
        cameraDistance = min(max(cameraDistance, 25), 60)
    }

    func pinchZoom(magnification: Float) {
        guard abs(magnification) > 0.0001 else { return }
        cameraDistance = min(max(cameraDistance - magnification * 40.0, 25), 60)
    }

    func handleCameraDrag(delta: SIMD2<Float>) {
        #if os(iOS)
        return
        #else
        if isSimulating && !isDraggingObstacle {
            rotateCamera(delta: delta)
        }
        #endif
    }

    private func getMouseRay(normPoint: SIMD2<Float>) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        guard let view = self.view else {
            return (.zero, SIMD3<Float>(0, 0, -1))
        }
        let cameraMatrices = makeCameraMatrices(drawableSize: view.drawableSize)
        let fovScale = tan(Float.pi / 6)
        let aspect = Float(view.drawableSize.width / max(view.drawableSize.height, 1))
        let viewSpaceMouseRay = SIMD3<Float>(normPoint.x * fovScale * aspect, normPoint.y * fovScale, -1)
        let rayDirection4 = cameraMatrices.inverseView * SIMD4<Float>(viewSpaceMouseRay.x, viewSpaceMouseRay.y, viewSpaceMouseRay.z, 0)
        let rayDirection = normalizeOrZero(SIMD3<Float>(rayDirection4.x, rayDirection4.y, rayDirection4.z))
        return (cameraPosition(), rayDirection)
    }

    func handleMouseDown(norm: SIMD2<Float>, isSpace: Bool, isShift: Bool) {
        setPointer(norm)
        let ray = getMouseRay(normPoint: norm)
        if showObstacle, raySphereIntersection(rayOrigin: ray.origin, rayDirection: ray.direction, center: obstacleCenter, radius: obstacleRadius) != nil {
            isDraggingObstacle = true
            obstacleDragPlaneNormal = normalizeOrZero(cameraPosition() - obstacleCenter)
            if let point = intersectRayWithPlane(rayOrigin: ray.origin, rayDirection: ray.direction, planePoint: obstacleCenter, planeNormal: obstacleDragPlaneNormal) {
                obstacleDragOffset = obstacleCenter - point
            } else {
                obstacleDragOffset = .zero
            }
            return
        }
        if isSimulating { return }
        boxEditor.mouseDown(rayOrigin: ray.origin, rayDirection: ray.direction, isSpacePressed: isSpace, isShiftPressed: isShift)
    }

    func handleMouseUp(norm: SIMD2<Float>, isSpace: Bool, isShift: Bool) {
        setPointer(norm)
        if isDraggingObstacle {
            isDraggingObstacle = false
            obstacleVelocity = .zero
            return
        }
        if isSimulating { return }
        let ray = getMouseRay(normPoint: norm)
        boxEditor.mouseUp(rayOrigin: ray.origin, rayDirection: ray.direction)
    }

    func handleMouseMoved(norm: SIMD2<Float>, isSpace: Bool, isShift: Bool) {
        if isSimulating { return }
        setPointer(norm)
        let ray = getMouseRay(normPoint: norm)
        boxEditor.mouseMoved(rayOrigin: ray.origin, rayDirection: ray.direction)
    }

    func handleMouseDragged(norm: SIMD2<Float>, delta: CGPoint, isSpace: Bool, isShift: Bool) {
        setPointer(norm)
        let ray = getMouseRay(normPoint: norm)
        if isDraggingObstacle {
            if let point = intersectRayWithPlane(rayOrigin: ray.origin, rayDirection: ray.direction, planePoint: obstacleCenter, planeNormal: obstacleDragPlaneNormal) {
                obstacleCenter = clampObstacleCenter(point + obstacleDragOffset)
            }
            return
        }
        if !isSimulating {
            if isSpace {
                #if os(macOS)
                rotateCamera(delta: SIMD2<Float>(Float(delta.x), Float(-delta.y)))
                #endif
            } else {
                boxEditor.mouseMoved(rayOrigin: ray.origin, rayDirection: ray.direction)
            }
        }
    }

    private func setCameraElevationBounds(min: Float, max: Float) {
        minCameraElevation = min
        maxCameraElevation = max
        cameraElevation = Swift.min(Swift.max(cameraElevation, minCameraElevation), maxCameraElevation)
    }

    private func normalizedGravityVector(_ vector: SIMD3<Float>) -> SIMD3<Float> {
        let vectorLength = length(vector)
        return vectorLength > 0.001 ? vector / vectorLength : SIMD3<Float>(0, -1, 0)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        guard encodeFrame(drawableSize: view.drawableSize, descriptor: descriptor, commandBuffer: commandBuffer) else { return }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        publishPerformanceIfNeeded()
    }

    // The same simulation and render passes can target an offscreen texture.
    var particleCount: Int { simulation.particleCount }
    var hasSurfaceRenderer: Bool { surfaceRenderer != nil }

    func encodeFrame(drawableSize: CGSize, descriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) -> Bool {
        let drawStartTime = CACurrentMediaTime()
        let now = drawStartTime
        let frameInterval = now - lastFrameTime
        let deltaTime = min(Float(frameInterval), 1 / 30)
        lastFrameTime = now
        elapsedTime += deltaTime
        updateObstacleMotion(deltaTime: deltaTime)

        let cameraMatrices = makeCameraMatrices(drawableSize: drawableSize)
        let lightProjectionViewMatrix = makeLightProjectionViewMatrix()
        let interaction = makeInteraction(drawableSize: drawableSize, cameraMatrices: cameraMatrices)
        simulation.encode(
            into: commandBuffer,
            deltaTime: deltaTime,
            elapsedTime: elapsedTime,
            flipness: flipness,
            transferMode: transferMode,
            speed: isSimulating ? speed : 0,
            gravityEnabled: gravityEnabled,
            gravityVector: gravityVector,
            qualityProfile: ParticleLabQualityProfile.profile(for: qualityMode, particleCount: simulation.particleCount),
            interaction: interaction,
            obstacleCenter: obstacleCenter,
            obstacleRadius: obstacleRadius,
            obstacleVelocity: obstacleVelocity,
            showObstacle: showObstacle && isSimulating,
            materialGranularity: material.granularity,
            materialFriction: materialFriction
        )

        let offscreenSize = offscreenTargetSize(for: drawableSize)
        var uniforms = FluidRenderUniforms(
            viewportSize: SIMD2<Float>(Float(offscreenSize.width), Float(offscreenSize.height)),
            pointSize: pointSize(for: drawableSize),
            time: elapsedTime,
            gridSize: simulation.gridSize,
            obstacleRadius: obstacleRadius,
            obstacleCenter: obstacleCenter,
            showObstacle: showObstacle ? 1 : 0,
            materialGranularity: material.granularity,
            projectionMatrix: cameraMatrices.projection,
            viewMatrix: cameraMatrices.view
        )

        if !isSimulating || simulation.particleCount == 0 {
            // First, update grid lines buffer based on camera position
            rebuildGridLines()
            
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
            
            // 1. Draw vignette background (no depth test)
            encoder.setRenderPipelineState(backgroundPipelineState)
            encoder.setDepthStencilState(lineDepthState)
            if let quadBuffer {
                encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            
            // 2. Draw back-face grids
            encoder.setRenderPipelineState(gridLinePipelineState)
            encoder.setDepthStencilState(boxDepthState) // We want grid lines to write/test depth
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
            if let gridLinesBuffer, gridLinesVertexCount > 0 {
                encoder.setVertexBuffer(gridLinesBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: gridLinesVertexCount)
            }
            
            // 3. Draw solid boxes
            encoder.setRenderPipelineState(boxPipelineState)
            encoder.setDepthStencilState(boxDepthState)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
            
            // Find hovered face
            let ray = getMouseRay(normPoint: pointer)
            let hoveredIntersection = boxEditor.getBoxIntersection(rayOrigin: ray.origin, rayDirection: ray.direction)
            
            if let unitCubeVertexBuffer, let unitCubeIndexBuffer {
                encoder.setVertexBuffer(unitCubeVertexBuffer, offset: 0, index: 0)
                
                for (index, box) in boxEditor.boxes.enumerated() {
                    let translation = box.min
                    let scale = box.max - box.min
                    
                    var trans = translation
                    var sc = scale
                    encoder.setVertexBytes(&trans, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
                    encoder.setVertexBytes(&sc, length: MemoryLayout<SIMD3<Float>>.stride, index: 3)
                    
                    // Determine highlighting for this box
                    var highlightSide = SIMD3<Float>(-2, -2, -2)
                    var highlightColor = SIMD3<Float>(0, 0, 0)
                    
                    if let state = boxEditor.interactionState, state.boxIndex == index {
                        if state.mode == .resizing || state.mode == .translating {
                            highlightSide[state.axis] = state.side
                            highlightColor = SIMD3<Float>(1.0, 0.25, 0.1) // Orange/Red for dragging
                        }
                    } else if let hovered = hoveredIntersection, hovered.boxIndex == index, boxEditor.interactionState == nil {
                        highlightSide[hovered.axis] = hovered.side
                        highlightColor = SIMD3<Float>(0.0, 0.6, 0.9) // Cyan/Blue for hovering
                    }
                    
                    encoder.setFragmentBytes(&highlightSide, length: MemoryLayout<SIMD3<Float>>.stride, index: 0)
                    encoder.setFragmentBytes(&highlightColor, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
                    
                    encoder.drawIndexedPrimitives(
                        type: .triangle,
                        indexCount: unitCubeIndexCount,
                        indexType: .uint16,
                        indexBuffer: unitCubeIndexBuffer,
                        indexBufferOffset: 0
                    )
                }
            }
            
            // 4. Draw wireframe outlines around boxes
            encoder.setRenderPipelineState(linePipelineState)
            encoder.setDepthStencilState(lineDepthState)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
            if let editingBoxLineBuffer {
                encoder.setVertexBuffer(editingBoxLineBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: editingBoxLineVertexCount)
            }
            
            // 5. Draw snapped cursor indicator
            var indicatorPos: SIMD3<Float>? = nil
            if let state = boxEditor.interactionState, (state.mode == .drawing || state.mode == .resizing || state.mode == .extruding || state.mode == .translating) {
                if state.boxIndex < boxEditor.boxes.count {
                    let box = boxEditor.boxes[state.boxIndex]
                    if state.mode == .drawing || state.mode == .extruding {
                        indicatorPos = (state.side == -1.0) ? box.min : box.max
                    } else if state.mode == .resizing {
                        var p = state.point
                        p[state.axis] = (state.side == -1.0) ? box.min[state.axis] : box.max[state.axis]
                        indicatorPos = p
                    }
                }
            } else if let hovered = hoveredIntersection {
                indicatorPos = hovered.point
            } else if let planeInt = boxEditor.getBoundingPlaneIntersection(rayOrigin: ray.origin, rayDirection: ray.direction) {
                var snappedPoint = planeInt.point
                snappedPoint = SIMD3<Float>(round(snappedPoint.x), round(snappedPoint.y), round(snappedPoint.z))
                indicatorPos = snappedPoint
            }
            
            if let indicatorPos, let unitCubeVertexBuffer, let unitCubeIndexBuffer {
                encoder.setRenderPipelineState(indicatorPipelineState)
                encoder.setDepthStencilState(lineDepthState)
                
                let translation = indicatorPos - SIMD3<Float>(0.1, 0.1, 0.1)
                let scale = SIMD3<Float>(0.2, 0.2, 0.2)
                
                var trans = translation
                var sc = scale
                encoder.setVertexBytes(&trans, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
                encoder.setVertexBytes(&sc, length: MemoryLayout<SIMD3<Float>>.stride, index: 3)
                
                encoder.setVertexBuffer(unitCubeVertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: unitCubeIndexCount,
                    indexType: .uint16,
                    indexBuffer: unitCubeIndexBuffer,
                    indexBufferOffset: 0
                )
            }
            
            // 6. Draw outer boundary lines
            encoder.setRenderPipelineState(linePipelineState)
            encoder.setDepthStencilState(lineDepthState)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
            if let lineBuffer {
                encoder.setVertexBuffer(lineBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 24)
            }
            
            encoder.endEncoding()
            
            return true
        }

        let usesSurfaceMesh = material == .fluid && renderMode != .particleSpheres && surfaceRenderer != nil
        let screenSpaceAO = usesSurfaceMesh && simulation.particleCount >= 200_000
        let sphereAO = ambientOcclusionEnabled && !screenSpaceAO
        ensureRenderingTargets(for: offscreenSize, sphereAO: sphereAO)
        guard let renderingTexture, let occlusionTexture, let compositingTexture, let renderingDepthTexture else { return false }
        let renderResolution = SIMD2<Float>(Float(renderingTexture.width), Float(renderingTexture.height))
        var surfaceUniforms = usesSurfaceMesh ? surfaceRenderer?.prepare(
            commandBuffer: commandBuffer,
            simulation: simulation,
            qualityMode: qualityMode,
            elapsedTime: elapsedTime,
            cameraMatrices: cameraMatrices,
            lightProjectionViewMatrix: lightProjectionViewMatrix,
            debugMode: renderMode == .debugSurface
        ) : nil

        let dataPassDescriptor = MTLRenderPassDescriptor()
        dataPassDescriptor.colorAttachments[0].texture = renderingTexture
        dataPassDescriptor.colorAttachments[0].loadAction = .clear
        dataPassDescriptor.colorAttachments[0].storeAction = .store
        dataPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: -1, green: -1, blue: -1, alpha: -1)
        dataPassDescriptor.depthAttachment.texture = renderingDepthTexture
        dataPassDescriptor.depthAttachment.loadAction = .clear
        dataPassDescriptor.depthAttachment.storeAction = sphereAO ? .store : .dontCare
        dataPassDescriptor.depthAttachment.clearDepth = 1

        guard let dataEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: dataPassDescriptor) else { return false }
        if usesSurfaceMesh, let surfaceRenderer, var preparedSurfaceUniforms = surfaceUniforms {
            dataEncoder.setDepthStencilState(particleDepthState)
            dataEncoder.setCullMode(.none)
            surfaceRenderer.drawData(encoder: dataEncoder, uniforms: &preparedSurfaceUniforms)
            surfaceUniforms = preparedSurfaceUniforms
        } else if let sphereVertexBuffer, let sphereIndexBuffer {
            dataEncoder.setRenderPipelineState(sphereDataPipelineState)
            dataEncoder.setDepthStencilState(particleDepthState)
            dataEncoder.setCullMode(.back)
            dataEncoder.setVertexBuffer(simulation.positionBuffer, offset: 0, index: 0)
            dataEncoder.setVertexBuffer(simulation.velocityBuffer, offset: 0, index: 1)
            dataEncoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 2)
            dataEncoder.setVertexBuffer(sphereVertexBuffer, offset: 0, index: 3)
            dataEncoder.drawIndexedPrimitives(
                type: .triangle,
                indexCount: sphereIndexCount,
                indexType: .uint16,
                indexBuffer: sphereIndexBuffer,
                indexBufferOffset: 0,
                instanceCount: simulation.particleCount
            )
        }
        if showObstacle, let sphereVertexBuffer, let sphereIndexBuffer {
            dataEncoder.setRenderPipelineState(obstaclePipelineState)
            dataEncoder.setDepthStencilState(particleDepthState)
            dataEncoder.setCullMode(.back)
            dataEncoder.setVertexBuffer(sphereVertexBuffer, offset: 0, index: 0)
            dataEncoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
            dataEncoder.drawIndexedPrimitives(
                type: .triangle,
                indexCount: sphereIndexCount,
                indexType: .uint16,
                indexBuffer: sphereIndexBuffer,
                indexBufferOffset: 0
            )
        }

        dataEncoder.endEncoding()

        if sphereAO {
            let occlusionPassDescriptor = MTLRenderPassDescriptor()
            occlusionPassDescriptor.colorAttachments[0].texture = occlusionTexture
            occlusionPassDescriptor.colorAttachments[0].loadAction = .clear
            occlusionPassDescriptor.colorAttachments[0].storeAction = .store
            occlusionPassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            occlusionPassDescriptor.depthAttachment.texture = renderingDepthTexture
            occlusionPassDescriptor.depthAttachment.loadAction = .load
            occlusionPassDescriptor.depthAttachment.storeAction = .dontCare

            guard let occlusionEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: occlusionPassDescriptor) else { return false }
            if let sphereVertexBuffer, let sphereIndexBuffer, let samplerState {
                occlusionEncoder.setRenderPipelineState(occlusionPipelineState)
                occlusionEncoder.setDepthStencilState(occlusionDepthState)
                occlusionEncoder.setCullMode(.back)
                occlusionEncoder.setVertexBuffer(simulation.positionBuffer, offset: 0, index: 0)
                occlusionEncoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
                occlusionEncoder.setVertexBuffer(sphereVertexBuffer, offset: 0, index: 2)
                occlusionEncoder.setFragmentTexture(renderingTexture, index: 0)
                occlusionEncoder.setFragmentSamplerState(samplerState, index: 0)
                occlusionEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 0)
                occlusionEncoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: sphereIndexCount,
                    indexType: .uint16,
                    indexBuffer: sphereIndexBuffer,
                    indexBufferOffset: 0,
                    instanceCount: simulation.particleCount
                )
            }
            occlusionEncoder.endEncoding()
        }

        ensureShadowTarget()
        if shadowsEnabled, let shadowDepthTexture {
            let shadowPassDescriptor = MTLRenderPassDescriptor()
            shadowPassDescriptor.depthAttachment.texture = shadowDepthTexture
            shadowPassDescriptor.depthAttachment.loadAction = .clear
            shadowPassDescriptor.depthAttachment.storeAction = .store
            shadowPassDescriptor.depthAttachment.clearDepth = 1

            guard let shadowEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: shadowPassDescriptor) else { return false }
            shadowEncoder.setDepthStencilState(shadowDepthState)
            shadowEncoder.setCullMode(.back)
            shadowEncoder.setScissorRect(MTLScissorRect(x: 1, y: 1, width: 254, height: 254))
            if usesSurfaceMesh, let surfaceRenderer, var preparedSurfaceUniforms = surfaceUniforms {
                shadowEncoder.setCullMode(.none)
                surfaceRenderer.drawShadow(encoder: shadowEncoder, uniforms: &preparedSurfaceUniforms)
                surfaceUniforms = preparedSurfaceUniforms
            } else if let sphereVertexBuffer, let sphereIndexBuffer {
                shadowEncoder.setRenderPipelineState(shadowPipelineState)
                shadowEncoder.setVertexBuffer(simulation.positionBuffer, offset: 0, index: 0)
                shadowEncoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
                var lightMatrix = lightProjectionViewMatrix
                shadowEncoder.setVertexBytes(&lightMatrix, length: MemoryLayout<simd_float4x4>.stride, index: 2)
                shadowEncoder.setVertexBuffer(sphereVertexBuffer, offset: 0, index: 3)
                shadowEncoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: sphereIndexCount,
                    indexType: .uint16,
                    indexBuffer: sphereIndexBuffer,
                    indexBufferOffset: 0,
                    instanceCount: simulation.particleCount
                )
            }
            if showObstacle, let sphereVertexBuffer, let sphereIndexBuffer {
                shadowEncoder.setRenderPipelineState(obstacleShadowPipelineState)
                shadowEncoder.setVertexBuffer(sphereVertexBuffer, offset: 0, index: 0)
                shadowEncoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
                var lightMatrix = lightProjectionViewMatrix
                shadowEncoder.setVertexBytes(&lightMatrix, length: MemoryLayout<simd_float4x4>.stride, index: 2)
                shadowEncoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: sphereIndexCount,
                    indexType: .uint16,
                    indexBuffer: sphereIndexBuffer,
                    indexBufferOffset: 0
                )
            }
            shadowEncoder.endEncoding()
        }

        let compositePassDescriptor = MTLRenderPassDescriptor()
        compositePassDescriptor.colorAttachments[0].texture = compositingTexture
        compositePassDescriptor.colorAttachments[0].loadAction = .clear
        compositePassDescriptor.colorAttachments[0].storeAction = .store
        compositePassDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        guard let compositeEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: compositePassDescriptor) else { return false }
        if let quadBuffer, let samplerState {
            var compositeUniforms = CompositeUniforms(
                resolution: renderResolution,
                fov: .pi / 3,
                shadowsEnabled: shadowsEnabled ? 1 : 0,
                ambientOcclusionEnabled: ambientOcclusionEnabled ? (screenSpaceAO ? 2 : 1) : 0,
                time: elapsedTime,
                materialGranularity: material.granularity,
                inverseViewMatrix: cameraMatrices.inverseView,
                lightProjectionViewMatrix: lightProjectionViewMatrix
            )
            compositeEncoder.setRenderPipelineState(compositePipelineState)
            compositeEncoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
            compositeEncoder.setFragmentTexture(renderingTexture, index: 0)
            compositeEncoder.setFragmentTexture(occlusionTexture, index: 1)
            compositeEncoder.setFragmentTexture(shadowDepthTexture, index: 2)
            compositeEncoder.setFragmentSamplerState(samplerState, index: 0)
            compositeEncoder.setFragmentBytes(&compositeUniforms, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
            compositeEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        compositeEncoder.endEncoding()

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        if let quadBuffer, let samplerState {
            var fxaaUniforms = CompositeUniforms(
                resolution: renderResolution,
                fov: .pi / 3,
                shadowsEnabled: shadowsEnabled ? 1 : 0,
                ambientOcclusionEnabled: ambientOcclusionEnabled ? (screenSpaceAO ? 2 : 1) : 0,
                time: elapsedTime,
                materialGranularity: material.granularity,
                inverseViewMatrix: cameraMatrices.inverseView,
                lightProjectionViewMatrix: lightProjectionViewMatrix
            )
            encoder.setRenderPipelineState(fxaaPipelineState)
            encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
            encoder.setFragmentTexture(compositingTexture, index: 0)
            encoder.setFragmentSamplerState(samplerState, index: 0)
            encoder.setFragmentBytes(&fxaaUniforms, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        if renderMode == .debugSurface, usesSurfaceMesh, let surfaceRenderer, var preparedSurfaceUniforms = surfaceUniforms {
            encoder.setDepthStencilState(lineDepthState)
            surfaceRenderer.drawDebug(encoder: encoder, uniforms: &preparedSurfaceUniforms)
            surfaceRenderer.drawDebugParticles(encoder: encoder, simulation: simulation, uniforms: &uniforms)
            surfaceUniforms = preparedSurfaceUniforms
        }

        if let lineBuffer {
            encoder.setRenderPipelineState(linePipelineState)
            encoder.setDepthStencilState(lineDepthState)
            encoder.setVertexBuffer(lineBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<FluidRenderUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: 24)
        }
        encoder.endEncoding()

        return true
    }

    private func publishPerformanceIfNeeded() {
        let now = CACurrentMediaTime()
        performanceFrameCount += 1

        let measurementWindow = now - lastPerformanceUpdate
        guard measurementWindow >= 0.5, performanceFrameCount > 0 else { return }
        lastPerformanceUpdate = now

        let frameCount = Double(performanceFrameCount)
        let framesPerSecond = frameCount / measurementWindow
        updateAdaptiveRenderScale(framesPerSecond: framesPerSecond, measurementWindow: measurementWindow)
        guard performanceHandler != nil else {
            performanceFrameCount = 0
            return
        }
        let stats = FluidPerformanceStats(
            particleCount: simulation.particleCount,
            framesPerSecond: framesPerSecond
        )
        performanceHandler?(stats)
        
        performanceFrameCount = 0
    }

    private func updateAdaptiveRenderScale(framesPerSecond: Double, measurementWindow: Double) {
        guard isSimulating else {
            if offscreenRenderScale < 1.0 {
                offscreenRenderScale = min(1.0, offscreenRenderScale + 0.02)
            }
            lowFPSDuration = 0
            highFPSDuration = 0
            return
        }

        if framesPerSecond < 55 {
            lowFPSDuration += measurementWindow
            highFPSDuration = 0
        } else if framesPerSecond > 59 {
            highFPSDuration += measurementWindow
            lowFPSDuration = 0
        } else {
            lowFPSDuration = 0
            highFPSDuration = 0
        }

        if lowFPSDuration >= 1.0 {
            if offscreenRenderScale > 0.9 {
                offscreenRenderScale = 0.9
            } else if offscreenRenderScale > 0.82 {
                offscreenRenderScale = 0.82
            }
            lowFPSDuration = 0
        } else if highFPSDuration >= 2.0, offscreenRenderScale < 1.0 {
            if offscreenRenderScale < 0.9 {
                offscreenRenderScale = 0.9
            } else {
                offscreenRenderScale = 1.0
            }
            highFPSDuration = 0
        }
    }

    private func updateObstacleMotion(deltaTime: Float) {
        previousObstacleCenter = obstacleCenter
        if showObstacle, orbitObstacle, !isDraggingObstacle {
            let center = simulation.gridSize * 0.5
            let t = elapsedTime * 0.72
            obstacleCenter = clampObstacleCenter(SIMD3<Float>(
                center.x + sin(t) * 10.5,
                10.0 + sin(t * 2.0) * 3.0,
                center.z + sin(t) * cos(t) * 8.0
            ))
        } else {
            obstacleCenter = clampObstacleCenter(obstacleCenter)
        }

        if deltaTime > 0.0001 {
            obstacleVelocity = (obstacleCenter - previousObstacleCenter) / deltaTime
        } else {
            obstacleVelocity = .zero
        }
    }

    private func clampObstacleCenter(_ center: SIMD3<Float>) -> SIMD3<Float> {
        let padding = obstacleRadius + 0.15
        return min(max(center, SIMD3<Float>(repeating: padding)), simulation.gridSize - SIMD3<Float>(repeating: padding))
    }

    private func raySphereIntersection(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>, center: SIMD3<Float>, radius: Float) -> Float? {
        let oc = rayOrigin - center
        let a = dot(rayDirection, rayDirection)
        let b = 2.0 * dot(oc, rayDirection)
        let c = dot(oc, oc) - radius * radius
        let discriminant = b * b - 4.0 * a * c
        guard discriminant >= 0 else { return nil }
        let sqrtDiscriminant = sqrt(discriminant)
        let nearest = (-b - sqrtDiscriminant) / (2.0 * a)
        if nearest >= 0 { return nearest }
        let farthest = (-b + sqrtDiscriminant) / (2.0 * a)
        return farthest >= 0 ? farthest : nil
    }

    private func intersectRayWithPlane(rayOrigin: SIMD3<Float>, rayDirection: SIMD3<Float>, planePoint: SIMD3<Float>, planeNormal: SIMD3<Float>) -> SIMD3<Float>? {
        let denominator = dot(rayDirection, planeNormal)
        guard abs(denominator) > 0.0001 else { return nil }
        let distance = dot(planePoint - rayOrigin, planeNormal) / denominator
        guard distance >= 0 else { return nil }
        return rayOrigin + rayDirection * distance
    }

    private func makeInteraction(drawableSize: CGSize, cameraMatrices: CameraMatrices) -> FluidInteraction {
        let fovScale = tan(Float.pi / 6)
        let aspect = Float(drawableSize.width / max(drawableSize.height, 1))
        let viewSpaceMouseRay = SIMD3<Float>(pointer.x * fovScale * aspect, pointer.y * fovScale, -1)
        let mousePlane = SIMD2<Float>(viewSpaceMouseRay.x, viewSpaceMouseRay.y) * cameraDistance
        let mousePlaneVelocity = isCameraDragging ? .zero : mousePlane - lastMousePlane
        lastMousePlane = mousePlane

        let rayDirection4 = cameraMatrices.inverseView * SIMD4<Float>(viewSpaceMouseRay.x, viewSpaceMouseRay.y, viewSpaceMouseRay.z, 0)
        let rayDirection = normalizeOrZero(SIMD3<Float>(rayDirection4.x, rayDirection4.y, rayDirection4.z))
        let cameraRight = normalizeOrZero(SIMD3<Float>(
            cameraMatrices.view.columns.0.x,
            cameraMatrices.view.columns.1.x,
            cameraMatrices.view.columns.2.x
        ))
        let cameraUp = normalizeOrZero(SIMD3<Float>(
            cameraMatrices.view.columns.0.y,
            cameraMatrices.view.columns.1.y,
            cameraMatrices.view.columns.2.y
        ))
        let mouseVelocity = cameraRight * mousePlaneVelocity.x + cameraUp * mousePlaneVelocity.y
        return FluidInteraction(
            mouseRayOrigin: cameraPosition(),
            mouseRayDirection: rayDirection,
            mouseVelocity: mouseVelocity,
            strength: isCameraDragging ? 0 : swipePushForce
        )
    }

    private func cameraPosition() -> SIMD3<Float> {
        let orbit = SIMD3<Float>(simulation.gridSize.x * 0.5, simulation.gridSize.y / 3.0, simulation.gridSize.z * 0.5)
        #if os(iOS)
        return orbit + SIMD3<Float>(0, cameraDistance, 0)
        #else
        let horizontal = cos(cameraElevation)
        return orbit + SIMD3<Float>(
            sin(-cameraAzimuth) * horizontal,
            sin(cameraElevation),
            cos(cameraAzimuth) * horizontal
        ) * cameraDistance
        #endif
    }

    private func makeCameraMatrices(drawableSize: CGSize) -> CameraMatrices {
        let orbit = SIMD3<Float>(simulation.gridSize.x * 0.5, simulation.gridSize.y / 3.0, simulation.gridSize.z * 0.5)
        let aspect = Float(drawableSize.width / max(drawableSize.height, 1))
        let projection = makePerspectiveMatrix(fovy: .pi / 3, aspect: aspect, near: 0.1, far: 100)
        #if os(iOS)
        let view = makeLookAtMatrix(
            eye: cameraPosition(),
            target: orbit,
            up: SIMD3<Float>(1, 0, 0)
        )
        return CameraMatrices(projection: projection, view: view, inverseView: view.inverse)
        #else
        let orbitTranslation = makeTranslationMatrix(SIMD3<Float>(-orbit.x, -orbit.y, -orbit.z))
        let yRotation = makeYRotationMatrix(cameraAzimuth)
        let xRotation = makeXRotationMatrix(cameraElevation)
        let distanceTranslation = makeTranslationMatrix(SIMD3<Float>(0, 0, -cameraDistance))
        let view = distanceTranslation * xRotation * yRotation * orbitTranslation
        return CameraMatrices(projection: projection, view: view, inverseView: view.inverse)
        #endif
    }

    private func pointSize(for drawableSize: CGSize) -> Float {
        simulation.sphereRadius
    }

    private func normalizeOrZero(_ value: SIMD3<Float>) -> SIMD3<Float> {
        let valueLength = length(value)
        guard valueLength > 0.0001 else { return SIMD3<Float>(0, 0, 0) }
        return value / valueLength
    }

    private func makePerspectiveMatrix(fovy: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let f = 1 / tan(fovy * 0.5)
        let range = near - far
        return simd_float4x4(columns: (
            SIMD4<Float>(f / aspect, 0, 0, 0),
            SIMD4<Float>(0, f, 0, 0),
            SIMD4<Float>(0, 0, far / range, -1),
            SIMD4<Float>(0, 0, (far * near) / range, 0)
        ))
    }

    private func makeTranslationMatrix(_ translation: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(translation.x, translation.y, translation.z, 1)
        ))
    }

    private func makeXRotationMatrix(_ angle: Float) -> simd_float4x4 {
        let c = cos(angle)
        let s = sin(angle)
        return simd_float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, c, s, 0),
            SIMD4<Float>(0, -s, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }

    private func makeYRotationMatrix(_ angle: Float) -> simd_float4x4 {
        let c = cos(angle)
        let s = sin(angle)
        return simd_float4x4(columns: (
            SIMD4<Float>(c, 0, -s, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(s, 0, c, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }

    private func makeLightProjectionViewMatrix() -> simd_float4x4 {
        let midpoint = SIMD3<Float>(simulation.gridSize.x * 0.5, simulation.gridSize.y * 0.5, simulation.gridSize.z * 0.5)
        let view = makeLookAtMatrix(eye: midpoint, target: SIMD3<Float>(midpoint.x, midpoint.y - 1, midpoint.z), up: SIMD3<Float>(0, 0, 1))
        let spherePadding = simulation.sphereRadius
        let projection = makeOrthographicMatrix(
            left: -simulation.gridSize.x * 0.5 - spherePadding,
            right: simulation.gridSize.x * 0.5 + spherePadding,
            bottom: -simulation.gridSize.z * 0.5 - spherePadding,
            top: simulation.gridSize.z * 0.5 + spherePadding,
            near: -simulation.gridSize.y * 0.5 - spherePadding,
            far: simulation.gridSize.y * 0.5 + spherePadding
        )
        return projection * view
    }

    private func makeLookAtMatrix(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let forward = normalize(eye - target)
        let right = normalize(cross(up, forward))
        let newUp = normalize(cross(forward, right))
        return simd_float4x4(columns: (
            SIMD4<Float>(right.x, newUp.x, forward.x, 0),
            SIMD4<Float>(right.y, newUp.y, forward.y, 0),
            SIMD4<Float>(right.z, newUp.z, forward.z, 0),
            SIMD4<Float>(-dot(right, eye), -dot(newUp, eye), -dot(forward, eye), 1)
        ))
    }

    private func makeOrthographicMatrix(left: Float, right: Float, bottom: Float, top: Float, near: Float, far: Float) -> simd_float4x4 {
        simd_float4x4(columns: (
            SIMD4<Float>(2 / (right - left), 0, 0, 0),
            SIMD4<Float>(0, 2 / (top - bottom), 0, 0),
            SIMD4<Float>(0, 0, -2 / (far - near), 0),
            SIMD4<Float>(-(right + left) / (right - left), -(top + bottom) / (top - bottom), -(far + near) / (far - near), 1)
        ))
    }

    private func offscreenTargetSize(for drawableSize: CGSize) -> CGSize {
        let scale = CGFloat(offscreenRenderScale)
        return CGSize(
            width: max(floor(drawableSize.width * scale), 1),
            height: max(floor(drawableSize.height * scale), 1)
        )
    }

    private func ensureRenderingTargets(for drawableSize: CGSize, sphereAO: Bool) {
        let width = max(Int(drawableSize.width), 1)
        let height = max(Int(drawableSize.height), 1)
        if renderingTexture?.width == width, renderingTexture?.height == height,
           occlusionTexture?.width == (sphereAO ? width : 1) {
            return
        }

        let renderingDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        renderingDescriptor.usage = [.renderTarget, .shaderRead]
        renderingTexture = device.makeTexture(descriptor: renderingDescriptor)

        // Keep a valid binding for the composite pass even when it skips sphere AO.
        let occlusionDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: sphereAO ? width : 1,
            height: sphereAO ? height : 1,
            mipmapped: false
        )
        occlusionDescriptor.usage = [.renderTarget, .shaderRead]
        occlusionTexture = device.makeTexture(descriptor: occlusionDescriptor)

        let compositingDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        compositingDescriptor.usage = [.renderTarget, .shaderRead]
        compositingTexture = device.makeTexture(descriptor: compositingDescriptor)

        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        depthDescriptor.usage = [.renderTarget]
        depthDescriptor.storageMode = .private
        renderingDepthTexture = device.makeTexture(descriptor: depthDescriptor)
    }

    private func ensureShadowTarget() {
        if shadowDepthTexture?.width == 256, shadowDepthTexture?.height == 256 {
            return
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: 256,
            height: 256,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        shadowDepthTexture = device.makeTexture(descriptor: descriptor)
    }

    private func rebuildQuad() {
        let vertices: [SIMD2<Float>] = [
            SIMD2<Float>(-1, -1),
            SIMD2<Float>(-1, 1),
            SIMD2<Float>(1, -1),
            SIMD2<Float>(1, 1)
        ]
        quadBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SIMD2<Float>>.stride)
    }

    private func rebuildBoxLines() {
        let x = simulation.gridSize.x
        let y = simulation.gridSize.y
        let z = simulation.gridSize.z
        let vertices = Self.boxLineVertices(min: SIMD3<Float>(0, 0, 0), max: SIMD3<Float>(x, y, z))
        lineBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SIMD4<Float>>.stride)
    }

    private func rebuildEditingBoxLines() {
        let vertices = boxEditor.boxes.flatMap { box in
            Self.boxLineVertices(min: box.min, max: box.max)
        }
        editingBoxLineVertexCount = vertices.count
        editingBoxLineBuffer = vertices.isEmpty ? nil : device.makeBuffer(
            bytes: vertices,
            length: vertices.count * MemoryLayout<SIMD4<Float>>.stride
        )
    }

    private static func boxLineVertices(min: SIMD3<Float>, max: SIMD3<Float>) -> [SIMD4<Float>] {
        let corners = [
            SIMD4<Float>(min.x, min.y, min.z, 1), SIMD4<Float>(max.x, min.y, min.z, 1),
            SIMD4<Float>(max.x, min.y, max.z, 1), SIMD4<Float>(min.x, min.y, max.z, 1),
            SIMD4<Float>(min.x, max.y, min.z, 1), SIMD4<Float>(max.x, max.y, min.z, 1),
            SIMD4<Float>(max.x, max.y, max.z, 1), SIMD4<Float>(min.x, max.y, max.z, 1)
        ]
        let indices = [0, 1, 1, 2, 2, 3, 3, 0, 4, 5, 5, 6, 6, 7, 7, 4, 0, 4, 1, 5, 2, 6, 3, 7]
        return indices.map { corners[$0] }
    }

    private func rebuildSphereGeometry() {
        var vertices: [SIMD4<Float>] = []
        var indices: [UInt16] = []

        func addVertex(_ value: SIMD3<Float>) -> UInt16 {
            let normal = normalize(value)
            vertices.append(SIMD4<Float>(normal.x, normal.y, normal.z, 0))
            return UInt16(vertices.count - 1)
        }

        func midpoint(_ a: UInt16, _ b: UInt16) -> UInt16 {
            let av = vertices[Int(a)]
            let bv = vertices[Int(b)]
            let middle = normalize(SIMD3<Float>(av.x + bv.x, av.y + bv.y, av.z + bv.z) * 0.5)
            if let existing = vertices.firstIndex(where: { vertex in
                abs(vertex.x - middle.x) < 0.001 &&
                abs(vertex.y - middle.y) < 0.001 &&
                abs(vertex.z - middle.z) < 0.001
            }) {
                return UInt16(existing)
            }
            return addVertex(middle)
        }

        let t = (1.0 + sqrt(Float(5.0))) / 2.0
        _ = addVertex(SIMD3<Float>(-1, t, 0))
        _ = addVertex(SIMD3<Float>(1, t, 0))
        _ = addVertex(SIMD3<Float>(-1, -t, 0))
        _ = addVertex(SIMD3<Float>(1, -t, 0))
        _ = addVertex(SIMD3<Float>(0, -1, t))
        _ = addVertex(SIMD3<Float>(0, 1, t))
        _ = addVertex(SIMD3<Float>(0, -1, -t))
        _ = addVertex(SIMD3<Float>(0, 1, -t))
        _ = addVertex(SIMD3<Float>(t, 0, -1))
        _ = addVertex(SIMD3<Float>(t, 0, 1))
        _ = addVertex(SIMD3<Float>(-t, 0, -1))
        _ = addVertex(SIMD3<Float>(-t, 0, 1))

        var faces: [[UInt16]] = [
            [0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
            [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
            [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
            [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]
        ]

        // Dynamically select subdivision level based on particle count
        // - High count (>40k): 0 subdivisions (20 triangles)
        // - Medium count (15k-40k): 1 subdivision (80 triangles)
        // - Low count (<15k): 2 subdivisions (320 triangles)
        let particleCount = simulation.particleCount
        let subdivisions = particleCount > 40000 ? 0 : (particleCount > 15000 ? 1 : 2)

        for _ in 0..<subdivisions {
            var subdivided: [[UInt16]] = []
            for face in faces {
                let a = midpoint(face[0], face[1])
                let b = midpoint(face[1], face[2])
                let c = midpoint(face[2], face[0])
                subdivided.append([face[0], a, c])
                subdivided.append([face[1], b, a])
                subdivided.append([face[2], c, b])
                subdivided.append([a, b, c])
            }
            faces = subdivided
        }

        for face in faces {
            indices += face
        }

        sphereVertexBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SIMD4<Float>>.stride)
        sphereIndexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt16>.stride)
        sphereIndexCount = indices.count
    }

    private func buildUnitCube() {
        let vertices: [SIMD3<Float>] = [
            SIMD3<Float>(0, 0, 0),
            SIMD3<Float>(1, 0, 0),
            SIMD3<Float>(1, 1, 0),
            SIMD3<Float>(0, 1, 0),
            SIMD3<Float>(0, 0, 1),
            SIMD3<Float>(1, 0, 1),
            SIMD3<Float>(1, 1, 1),
            SIMD3<Float>(0, 1, 1)
        ]
        let indices: [UInt16] = [
            0, 2, 3, 0, 1, 2,
            4, 5, 6, 4, 6, 7,
            3, 4, 7, 3, 0, 4,
            1, 5, 6, 1, 6, 2,
            0, 5, 4, 0, 1, 5,
            3, 6, 7, 3, 2, 6
        ]
        unitCubeVertexBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SIMD3<Float>>.stride, options: [])
        unitCubeIndexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt16>.stride, options: [])
        unitCubeIndexCount = indices.count
    }

    private func rebuildGridLines() {
        guard let gridLinesBuffer else { return }
        
        let orbit = SIMD3<Float>(simulation.gridSize.x * 0.5, simulation.gridSize.y / 3.0, simulation.gridSize.z * 0.5)
        let camPos = cameraPosition()
        let cameraDirection = normalizeOrZero(orbit - camPos)
        
        var vertices: [SIMD4<Float>] = []
        let grid = simulation.gridSize
        
        for axis in 0..<3 {
            for sideVal in [-1.0, 1.0] {
                let side = Float(sideVal)
                var normal = SIMD3<Float>.zero
                normal[axis] = side
                
                let isBackFacing = dot(cameraDirection, normal) >= 0.0
                if isBackFacing {
                    let planeCoordinate = (side == -1.0) ? 0.0 : grid[axis]
                    
                    // Draw vertical & horizontal lines on this plane
                    let uAxis = (axis + 1) % 3
                    let vAxis = (axis + 2) % 3
                    
                    let uSize = Int(grid[uAxis])
                    let vSize = Int(grid[vAxis])
                    
                    // Lines parallel to vAxis
                    for u in 0...uSize {
                        var start = SIMD3<Float>.zero
                        start[axis] = planeCoordinate
                        start[uAxis] = Float(u)
                        start[vAxis] = 0.0
                        
                        var end = SIMD3<Float>.zero
                        end[axis] = planeCoordinate
                        end[uAxis] = Float(u)
                        end[vAxis] = Float(vSize)
                        
                        vertices.append(SIMD4<Float>(start.x, start.y, start.z, 1.0))
                        vertices.append(SIMD4<Float>(end.x, end.y, end.z, 1.0))
                    }
                    
                    // Lines parallel to uAxis
                    for v in 0...vSize {
                        var start = SIMD3<Float>.zero
                        start[axis] = planeCoordinate
                        start[uAxis] = 0.0
                        start[vAxis] = Float(v)
                        
                        var end = SIMD3<Float>.zero
                        end[axis] = planeCoordinate
                        end[uAxis] = Float(uSize)
                        end[vAxis] = Float(v)
                        
                        vertices.append(SIMD4<Float>(start.x, start.y, start.z, 1.0))
                        vertices.append(SIMD4<Float>(end.x, end.y, end.z, 1.0))
                    }
                }
            }
        }
        
        gridLinesVertexCount = min(vertices.count, 2000)
        if gridLinesVertexCount > 0 {
            let ptr = gridLinesBuffer.contents().assumingMemoryBound(to: SIMD4<Float>.self)
            for i in 0..<gridLinesVertexCount {
                ptr[i] = vertices[i]
            }
        }
    }
}
