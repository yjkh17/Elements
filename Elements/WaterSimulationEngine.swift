import SwiftUI
import Combine
import MetalKit
#if os(iOS)
import CoreMotion
#endif

// GPU layouts shared with Shaders.metal. Seed and foam move with each particle.
struct Particle {
    var position: SIMD2<Float>
    var velocity: SIMD2<Float> = .zero
    var heat: Float = 20
    var foam: Float = 0
    var phase: Float = 0 // phase: 0 liquid, 1 ice, 2 vapor
    var seed: Float = 0
}

struct Uniforms {
    var domainSize = SIMD2<Float>(4.5, 3)
    var viewportSize = SIMD2<Float>(1200, 800)
    var gravity = SIMD2<Float>(0, -9.81)
    var obstaclePos = SIMD2<Float>(repeating: -100)
    var obstacleVel = SIMD2<Float>.zero
    var zoomOffset = SIMD2<Float>.zero
    var gridRes = SIMD2<UInt32>.zero
    var numParticles: UInt32 = 0
    var binMask: UInt32 = 0
    var dt: Float = 1 / 60
    var time: Float = 0
    var spacing: Float = 0.02
    var particleRestDensity: Float = 5
    var visualParticleRadius: Float = 0.006
    var particleRadius: Float = 0.006
    #if os(iOS)
    var obstacleRadius: Float = 0.25
    #else
    var obstacleRadius: Float = 0.15
    #endif
    var interactionStrength: Float = 1
    var temperature: Float = 20
    var surfaceTension: Float = 0
    var hydrogenStrength: Float = 1
    var flipRatio: Float = 0.95
    var zoomLevel: Float = 1
    var refractStrength: Float = 0.05
    var sssIntensity: Float = 0.8
    var pixelSize: Float = 2
    var interactionMode: Int32 = 0
    var renderMode: Int32 = 0
    var showGrid: Int32 = 0
    var compensateDrift: Int32 = 1
    var separateParticles: Int32 = 1
    var useHydrogenMod: Int32 = 0
    var warmStart: Float = 0
    var surfaceScale: Float = 1
    var sampleSpeed: UInt32 = 0
}
enum RenderMode: Int, CaseIterable, Identifiable {
    case defaultView = 0
    case liquid = 1
    case pixels = 2

    var id: Int { self.rawValue }
    var name: String {
        switch self {
        case .defaultView: return "PARTICLES"
        case .liquid: return "LIQUID"
        case .pixels: return "PIXELS"
        }
    }

    var icon: String {
        switch self {
        case .defaultView: return "circle.grid.3x3.fill"
        case .liquid: return "drop.fill"
        case .pixels: return "square.grid.2x2.fill"
        }
    }
}

enum WaterPreset: String, CaseIterable, Identifiable {
    case calm = "Calm"
    case dynamic = "Dynamic"
    case crystal = "Crystal"

    var id: String { rawValue }
}


struct SettingsState: Equatable {
    #if os(macOS)
    static let brushRange: ClosedRange<Float> = 0.3...2.5
    var brushScale: Float = 1
    #endif
    var preset: WaterPreset = .dynamic
    #if os(macOS)
    var renderMode: RenderMode = .liquid
    #else
    var renderMode: RenderMode = .defaultView
    #endif
    var pixelSize: Float = 2.0
    var surfaceTension: Float = 0.0
    var showGrid: Bool = false
    var useGravity: Bool = true
    var useGyro: Bool = false // Tilt-to-Steer
    var useHydrogenMod: Bool = false
    var hydrogenStrength: Float = 1.0
    var refractStrength: Float = 0.05
    var sssIntensity: Float = 0.8
    var interactionMode: Int = 0
    var compensateDrift: Bool = true
    var separateParticles: Bool = true
    var volumeExpansion: Float = 1.0 // 1.0 is default, up to 4.0
    var interactionStrength: Float = 1.0 // Force/Vortex Multiplier
    var timeScale: Float = 1.0
    var zoomLevel: Float = 1.0
    var zoomOffset: SIMD2<Float> = SIMD2<Float>(0, 0)
    var temperature: Float = 20.0
    var qualityMode: ParticleLabQualityMode = .balanced
}

struct EmitUniforms {
    var position: SIMD2<Float>
    var startIndex: UInt32
    var count: UInt32
}

private struct WaterPipelines {
    let clear, scatter, forces, divergence, relax, restrict, prolong, project: MTLComputePipelineState
    let advect, separate, emit, shake, resize: MTLComputePipelineState
    let surface, composite, points, brush: MTLRenderPipelineState

    init(_ context: MetalContext) {
        func compute(_ name: String) -> MTLComputePipelineState {
            try! context.device.makeComputePipelineState(function: context.library.makeFunction(name: name)!)
        }
        clear = compute("waterClear")
        scatter = compute("waterScatter")
        forces = compute("waterForces")
        divergence = compute("waterDivergence")
        relax = compute("waterRelax")
        restrict = compute("waterRestrict")
        prolong = compute("waterProlong")
        project = compute("waterProject")
        advect = compute("waterAdvect")
        separate = compute("waterSeparate")
        emit = compute("emitParticles")
        shake = compute("shakeParticles")
        resize = compute("waterResize")

        func render(_ vertex: String, _ fragment: String, additive: Bool = false) -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = context.library.makeFunction(name: vertex)
            descriptor.fragmentFunction = context.library.makeFunction(name: fragment)
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = additive ? .rgba16Float : .bgra8Unorm
            color.isBlendingEnabled = additive || fragment != "waterComposite"
            color.sourceRGBBlendFactor = additive ? .one : .sourceAlpha
            color.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
            return try! context.device.makeRenderPipelineState(descriptor: descriptor)
        }
        surface = render("waterSplatVertex", "waterSplatFragment", additive: true)
        composite = render("waterScreenVertex", "waterComposite")
        points = render("waterPointVertex", "waterPointFragment")
        brush = render("waterBrushVertex", "waterBrushFragment")
    }
}

private struct PressureLevel {
    let size: SIMD2<UInt32>
    let equations, pressure: MTLBuffer
    var count: Int { Int(size.x * size.y) }
    var paddedCount: Int { Int((size.x + 2) * (size.y + 2)) }

    init(device: MTLDevice, size: SIMD2<UInt32>) {
        self.size = size
        let cells = Int((size.x + 2) * (size.y + 2))
        equations = device.makeBuffer(length: cells * 16, options: .storageModePrivate)!
        pressure = device.makeBuffer(length: cells * 4, options: .storageModePrivate)!
    }
}

final class WaterSimulationEngine: NSObject, ObservableObject, MTKViewDelegate {
    #if os(macOS)
    static let particlePolicy = ParticleCountPolicy(defaultCount: 196_608)
    #else
    static let particlePolicy = ParticleCountPolicy(defaultCount: 40_000)
    #endif
    static let descriptor = ParticleLabDescriptor(dimension: .twoD, particlePolicy: particlePolicy)
    static let defaultParticleCount = particlePolicy.defaultCount
    static let maxParticleCount = particlePolicy.maximumCount

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    private let gpu: WaterPipelines
    private(set) var particleBuffer: MTLBuffer?
    private var neighbors, heads, grid, faces: MTLBuffer?
    private var levels = [PressureLevel]()
    private var surfaceTexture: MTLTexture?
    private var previousStep: Float = 0
    // Poll completed GPU samples only. Nothing in the frame loop waits for a
    // readback, even if Metal is several frames behind the display link.
    private struct FlowSample {
        let sum: MTLBuffer
        var command: MTLCommandBuffer?
        var count: UInt32 = 0
    }
    private var samples: [FlowSample]
    private var sampleIndex = 0
    private var fastFlow = false
    private var expansion: Float = 1
    private var emissionRemainder: Float = 0
    private var previousBrush: SIMD2<Float>?
    private var contact: SIMD2<Float>?
    private enum SpawnShape {
        case box, random(UInt64), splash
    }
    private var spawnShape = SpawnShape.box
    private var lastPerformanceUpdate = CACurrentMediaTime()
    private var performanceFrameCount = 0
    private var pausedFrameSettings: SettingsState?
    private var hasDrawableSize = false
    #if os(iOS)
    private let motionManager = CMMotionManager()
    #endif
    var uniforms = Uniforms()
    @Published var settings = SettingsState()
    @Published var macOSKeyGravity = SIMD2<Float>(0, -9.8)
    @Published var particleCountTarget = Float(defaultParticleCount)
    @Published private(set) var framesPerSecond: Double = 0
    @Published private(set) var automaticQualityEnabled = true
    @Published var isPaused = false
    @Published private(set) var editRegionMin = SIMD2<Float>.zero
    @Published private(set) var editRegionMax = SIMD2<Float>.zero
    private(set) var subSteps = 1
    var particleCountLimit: Int { Self.maxParticleCount }
    var selectedParticleCount: Int { Self.particlePolicy.rounded(particleCountTarget) }

    override init() {
        let context = MetalContext.shared
        device = context.device
        commandQueue = context.commandQueue
        gpu = WaterPipelines(context)
        samples = (0..<4).map { _ in
            FlowSample(sum: context.device.makeBuffer(length: 4, options: .storageModeShared)!)
        }
        super.init()
        applyPreset(settings.preset)
        resetToHexagonalPool()
        #if os(iOS)
        if motionManager.isAccelerometerAvailable {
            motionManager.accelerometerUpdateInterval = 1 / 60
            motionManager.startAccelerometerUpdates()
        }
        #endif
    }

    // MARK: - Grid and particle storage

    // A grid cell normally holds about five particles. The cap also covers a
    // million particles placed in the smallest draggable box, on a Retina display.
    private func configureGrid() {
        let d = uniforms.domainSize
        let budget: Float
        switch settings.qualityMode {
        case .fast: budget = 144_000
        case .balanced: budget = 320_000
        #if os(macOS)
        case .ultra: budget = 560_000
        #else
        case .ultra: budget = 320_000
        #endif
        }
        let h = max(uniforms.visualParticleRadius / 0.46 * 2.15, sqrt(d.x * d.y / budget))
        let size = SIMD2<UInt32>(max(8, UInt32((d.x / h).rounded())), max(8, UInt32((d.y / h).rounded())))
        uniforms.spacing = sqrt(d.x * d.y / Float(size.x * size.y))
        previousStep = 0
        guard uniforms.gridRes != size else { return }
        uniforms.gridRes = size
        var levelSize = size
        levels.removeAll(keepingCapacity: true)
        while true {
            levels.append(PressureLevel(device: device, size: levelSize))
            if min(levelSize.x, levelSize.y) <= 12 { break }
            levelSize = (levelSize &+ 1) / 2
        }
        let count = levels[0].paddedCount
        grid = device.makeBuffer(length: count * 24, options: .storageModePrivate)
        faces = device.makeBuffer(length: count * 16, options: .storageModePrivate)
    }

    // Grow geometrically while pouring. Copies and simulation use the same
    // queue, so there is no need to block the UI on a GPU fence at reset.
    private func reserveParticles(_ count: Int, command: MTLCommandBuffer, preserving: Bool) {
        let stride = MemoryLayout<Particle>.stride
        if let particleBuffer, particleBuffer.length >= count * stride,
           preserving || particleBuffer.length < count * stride * 3 { return }
        let powerOfTwo = 1 << (Int.bitWidth - (count - 1).leadingZeroBitCount)
        let capacity = min(Self.maxParticleCount, powerOfTwo)
        let newBuffer = device.makeBuffer(length: stride * capacity, options: .storageModePrivate)!
        if preserving, let particleBuffer {
            let copy = command.makeBlitCommandEncoder()!
            copy.copy(from: particleBuffer, sourceOffset: 0, to: newBuffer, destinationOffset: 0,
                      size: Int(uniforms.numParticles) * stride)
            copy.endEncoding()
        }
        particleBuffer = newBuffer
        neighbors = device.makeBuffer(length: 16 * capacity, options: .storageModePrivate)
        heads = device.makeBuffer(length: 4 * powerOfTwo, options: .storageModePrivate)
        uniforms.binMask = UInt32(powerOfTwo - 1)
    }

    private func updateParticleBuffer(with particles: [Particle]) {
        let command = commandQueue.makeCommandBuffer()!
        reserveParticles(particles.count, command: command, preserving: false)
        let bytes = particles.count * MemoryLayout<Particle>.stride
        let staging = particles.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: bytes, options: .storageModeShared)! }
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: staging, sourceOffset: 0, to: particleBuffer!, destinationOffset: 0, size: bytes)
        blit.endEncoding()
        command.commit()
        pausedFrameSettings = nil
        objectWillChange.send()
    }

    // MARK: - Multigrid pressure projection

    private func solvePressure(_ encoder: MTLComputeCommandEncoder, level: Int = 0) {
        let fine = levels[level]
        var size = fine.size
        let sweeps: Int
        switch settings.qualityMode {
        case .ultra: sweeps = 3
        case .balanced: sweeps = 2
        case .fast: sweeps = 1
        }
        func smooth(_ iterations: Int) {
            encoder.setComputePipelineState(gpu.relax)
            encoder.setBuffer(fine.equations, offset: 0, index: 1)
            encoder.setBuffer(fine.pressure, offset: 0, index: 2)
            let halfCount = Int((size.x + 1) / 2 * size.y)
            for pass in 0..<(iterations * 2) {
                var color = UInt32(pass & 1)
                encoder.setBytes(&color, length: 4, index: 3)
                encoder.dispatchLinear(count: halfCount, pipeline: gpu.relax)
            }
        }
        encoder.setBytes(&size, length: 8, index: 0)
        if level == levels.count - 1 {
            smooth(6 + sweeps)
            return
        }
        smooth(sweeps)
        let coarse = levels[level + 1]
        encoder.setComputePipelineState(gpu.restrict)
        encoder.setBuffer(coarse.equations, offset: 0, index: 3)
        encoder.setBuffer(coarse.pressure, offset: 0, index: 4)
        encoder.dispatchLinear(count: coarse.paddedCount, pipeline: gpu.restrict)
        solvePressure(encoder, level: level + 1)
        encoder.setComputePipelineState(gpu.prolong)
        encoder.setBytes(&size, length: 8, index: 0)
        encoder.setBuffer(fine.equations, offset: 0, index: 1)
        encoder.setBuffer(fine.pressure, offset: 0, index: 2)
        encoder.setBuffer(coarse.pressure, offset: 0, index: 3)
        encoder.setBuffer(coarse.equations, offset: 0, index: 4)
        encoder.dispatchLinear(count: fine.count, pipeline: gpu.prolong)
        smooth(sweeps)
    }

    private func integrate(_ command: MTLCommandBuffer, step: inout Uniforms) {
        guard let encoder = command.makeComputeCommandEncoder(),
              let particles = particleBuffer, let grid, let faces, let heads, let neighbors else { return }
        encoder.label = "Water • FLIP and pressure projection"
        let level = levels[0]
        let n = Int(step.numParticles)
        func run(_ pipeline: MTLComputePipelineState, _ count: Int, _ buffers: MTLBuffer...) {
            encoder.setComputePipelineState(pipeline)
            for (index, buffer) in buffers.enumerated() {
                encoder.setBuffer(buffer, offset: 0, index: index + 1)
            }
            encoder.dispatchLinear(count: count, pipeline: pipeline)
        }
        step.warmStart = previousStep == step.dt ? 0.8 : 0
        previousStep = step.dt
        encoder.setBytes(&step, length: MemoryLayout<Uniforms>.stride, index: 0)
        run(gpu.clear, max(level.paddedCount, Int(step.binMask) + 1), grid, heads)
        run(gpu.scatter, n, particles, grid)
        run(gpu.forces, level.paddedCount, grid, faces)
        run(gpu.divergence, level.paddedCount, grid, faces, level.equations, level.pressure)
        solvePressure(encoder)
        encoder.setBytes(&step, length: MemoryLayout<Uniforms>.stride, index: 0)
        run(gpu.project, level.paddedCount, grid, faces, level.pressure)
        run(gpu.advect, n, particles, faces, grid, heads, neighbors, samples[sampleIndex].sum)
        if step.separateParticles != 0 || step.surfaceTension > 0 || step.useHydrogenMod != 0 {
            run(gpu.separate, n, particles, heads, neighbors)
        }
        encoder.endEncoding()
    }

    // MARK: - Frame loop

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // SwiftUI can still be laying out controls during this delegate call.
        DispatchQueue.main.async { [weak self] in self?.resizeDrawable(to: size) }
    }

    func resizeDrawable(to size: CGSize) {
        guard size.width >= 1, size.height >= 1, size.width.isFinite, size.height.isFinite else { return }
        let viewport = SIMD2<Float>(Float(size.width), Float(size.height))
        guard !hasDrawableSize || viewport != uniforms.viewportSize else { return }
        #if os(iOS)
        let height: Float = 5
        #else
        let height: Float = 3
        #endif
        let newDomain = SIMD2<Float>(height * max(0.2, min(viewport.x / viewport.y, 8)), height)
        let scale = newDomain / uniforms.domainSize
        uniforms.viewportSize = viewport
        uniforms.domainSize = newDomain
        pausedFrameSettings = nil
        editRegionMin *= scale
        editRegionMax *= scale
        if !hasDrawableSize {
            hasDrawableSize = true
            resetSimulation()
            return
        }
        // Preserve all phases and momentum across a live resize. The area of
        // each particle follows the area of the domain.
        hideObstacle()
        uniforms.visualParticleRadius *= sqrt(scale.x * scale.y)
        settings.zoomOffset *= scale
        configureGrid()
        syncSettings()
        guard let command = commandQueue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else { return }
        var factor = scale
        encoder.setComputePipelineState(gpu.resize)
        encoder.setBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setBytes(&factor, length: 8, index: 2)
        encoder.dispatchLinear(count: Int(uniforms.numParticles), pipeline: gpu.resize)
        encoder.endEncoding()
        command.commit()
    }

    func draw(in view: MTKView) {
        // MTKView can already have its final drawable size when its delegate
        // is attached. It may never issue the initial resize callback.
        if !hasDrawableSize { resizeDrawable(to: view.drawableSize) }
        guard hasDrawableSize else { return }
        let stopped = isPaused || settings.timeScale <= 0
        if stopped && pausedFrameSettings == settings { return }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = commandQueue.makeCommandBuffer() else { return }
        if !stopped && pausedFrameSettings != nil {
            performanceFrameCount = 0
            lastPerformanceUpdate = CACurrentMediaTime()
        }
        encodeFrame(commandBuffer: command, renderPass: pass)
        command.present(drawable)
        command.commit()
        pausedFrameSettings = stopped ? settings : nil
        let now = CACurrentMediaTime()
        if stopped {
            performanceFrameCount = 0
            lastPerformanceUpdate = now
        } else {
            performanceFrameCount += 1
            if now - lastPerformanceUpdate >= 0.5 {
                let fps = Double(performanceFrameCount) / (now - lastPerformanceUpdate)
                performanceFrameCount = 0
                lastPerformanceUpdate = now
                DispatchQueue.main.async { [weak self] in self?.framesPerSecond = fps }
            }
        }
    }

    private func sampleFlow(_ command: MTLCommandBuffer) -> Bool {
        // Consume the newest completed sample. A stale scene's results are
        // invalidated on restart without reusing its in-flight storage.
        for offset in 1...samples.count {
            let i = (sampleIndex + samples.count - offset) % samples.count
            let sample = samples[i]
            guard sample.count > 0, sample.command?.status == .completed else { continue }
            let sum = sample.sum.contents().load(as: UInt32.self)
            let meanSquare = Float(sum) / (16 * Float(sample.count))
            fastFlow = meanSquare > (fastFlow ? 1.0 : 2.25)
            break
        }
        if let pending = samples[sampleIndex].command, pending.status != .completed && pending.status != .error {
            return false
        }
        samples[sampleIndex].sum.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        samples[sampleIndex].command = command
        samples[sampleIndex].count = uniforms.numParticles
        return true
    }

    func encodeFrame(commandBuffer: MTLCommandBuffer, renderPass: MTLRenderPassDescriptor) {
        let measure = !isPaused && settings.timeScale > 0 && sampleFlow(commandBuffer)
        syncSettings()
        if !isPaused && uniforms.dt > 0 {
            if let contact, settings.interactionMode == 3 {
                emitWater(at: contact, within: commandBuffer)
            }
            let target = uniforms.obstaclePos
            let start = previousBrush ?? target
            let delta = target - start
            let velocity = delta / uniforms.dt
            uniforms.obstacleVel = velocity * min(1, 8 / max(0.001, length(velocity)))
            var step = uniforms
            step.dt /= Float(subSteps)
            for n in 1...subSteps {
                step.obstaclePos = start + delta * (Float(n) / Float(subSteps))
                step.sampleSpeed = measure && n == subSteps ? 1 : 0
                integrate(commandBuffer, step: &step)
                step.time += step.dt
            }
            if measure { sampleIndex = (sampleIndex + 1) % samples.count }
            previousBrush = contact == nil ? nil : target
            uniforms.time += uniforms.dt
            expansion += (settings.volumeExpansion - expansion) * min(1, 2.4 * uniforms.dt)
        }
        render(commandBuffer, pass: renderPass)
    }

    // MARK: - Surface reconstruction
    // Accumulate a smooth kernel per particle, once per displayed frame. The
    // mip chain provides filtered density at several world-space length scales.
    private func render(_ command: MTLCommandBuffer, pass: MTLRenderPassDescriptor) {
        let viewport = uniforms.viewportSize
        let reconstruct = settings.renderMode != .defaultView
        let scale = min(1, max(0.32, uniforms.domainSize.y / (uniforms.particleRadius * uniforms.zoomLevel * viewport.y)))
        let width = reconstruct ? max(1, Int(viewport.x * scale)) : 1
        let height = reconstruct ? max(1, Int(viewport.y * scale)) : 1
        uniforms.surfaceScale = Float(height) / viewport.y
        if surfaceTexture?.width != width || surfaceTexture?.height != height {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height,
                                                                 mipmapped: reconstruct)
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private
            surfaceTexture = device.makeTexture(descriptor: desc)
        }
        let byteCount = MemoryLayout<Uniforms>.stride
        let count = Int(uniforms.numParticles)
        if reconstruct, let surfaceTexture {
            let splat = MTLRenderPassDescriptor()
            splat.colorAttachments[0].texture = surfaceTexture
            splat.colorAttachments[0].loadAction = .clear
            splat.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            splat.colorAttachments[0].storeAction = .store
            if let encoder = command.makeRenderCommandEncoder(descriptor: splat) {
                encoder.label = "Water • surface, aeration and temperature"
                encoder.setRenderPipelineState(gpu.surface)
                encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: byteCount, index: 1)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
                encoder.endEncoding()
            }
            if let filter = command.makeBlitCommandEncoder() {
                filter.generateMipmaps(for: surfaceTexture)
                filter.endEncoding()
            }
        }
        pass.colorAttachments[0].clearColor = MTLClearColorMake(8 / 255, 19 / 255, 33 / 255, 1)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Water • lighting and particles"
        encoder.setRenderPipelineState(gpu.composite)
        encoder.setFragmentTexture(surfaceTexture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: byteCount, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setRenderPipelineState(gpu.points)
        encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: byteCount, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        if contact != nil {
            encoder.setRenderPipelineState(gpu.brush)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
    }

    // MARK: - Tools and settings

    func applyShakeImpulse() {
        guard let command = commandQueue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(gpu.shake)
        encoder.setBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.dispatchLinear(count: Int(uniforms.numParticles), pipeline: gpu.shake)
        encoder.endEncoding()
        command.commit()
        pausedFrameSettings = nil
    }

    #if os(macOS)
    var brushRadius: Float {
        // Pour uses the particle spacing for its nozzle and a fixed cursor.
        let scale: Float = settings.interactionMode == 3 ? 1 : settings.brushScale
        return min(0.15 * scale, min(uniforms.domainSize.x, uniforms.domainSize.y) * 0.4)
    }
    #endif

    func brushCenter(_ point: SIMD2<Float>) -> SIMD2<Float> {
        #if os(macOS)
        let radius = brushRadius
        #else
        let radius = uniforms.obstacleRadius
        #endif
        let margin = SIMD2<Float>(repeating: settings.interactionMode == 0 ? radius + uniforms.particleRadius * 2 : 0)
        return simd_clamp(point, margin, uniforms.domainSize - margin)
    }

    func setObstacle(x: Float, y: Float, reset: Bool) {
        guard x.isFinite && y.isFinite else { return }
        #if os(macOS)
        uniforms.obstacleRadius = brushRadius
        #endif
        let point = brushCenter(SIMD2(x, y))
        if reset || contact == nil { previousBrush = point }
        contact = point
        uniforms.obstaclePos = point
    }

    func hideObstacle() {
        previousBrush = nil
        contact = nil
        emissionRemainder = 0
        uniforms.obstaclePos = SIMD2(repeating: -100)
        uniforms.obstacleVel = .zero
    }

    private func emitWater(at position: SIMD2<Float>, within command: MTLCommandBuffer) {
        let poolStart = Int(uniforms.numParticles)
        let rate = min(12_000, max(320, 55 / uniforms.visualParticleRadius))
        emissionRemainder += uniforms.dt * rate
        let count = min(Int(emissionRemainder), particleCountLimit - poolStart)
        emissionRemainder -= floor(emissionRemainder)
        guard count > 0 else { return }
        reserveParticles(poolStart + count, command: command, preserving: true)
        guard let encoder = command.makeComputeCommandEncoder() else { return }
        var emit = EmitUniforms(position: position, startIndex: UInt32(poolStart), count: UInt32(count))
        encoder.setComputePipelineState(gpu.emit)
        encoder.setBuffer(particleBuffer, offset: 0, index: 0)
        encoder.setBytes(&emit, length: MemoryLayout<EmitUniforms>.stride, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.dispatchLinear(count: count, pipeline: gpu.emit)
        encoder.endEncoding()
        uniforms.numParticles += UInt32(count)
        if automaticQualityEnabled {
            let mode = ParticleLabResetPolicy.automaticQualityMode(forParticleCount: poolStart + count)
            if mode != settings.qualityMode {
                settings.qualityMode = mode
                configureGrid()
                syncSettings()
            }
        }
    }

    private func syncSettings() {
        let scale = min(2, max(0, settings.timeScale))
        uniforms.dt = scale / 60
        let nominalSpacing = uniforms.visualParticleRadius / 0.46
        let nominalArea = 0.8660254 * nominalSpacing * nominalSpacing
        let occupiedArea = Float(uniforms.numParticles) * nominalArea
        let available = 0.92 * uniforms.domainSize.x * uniforms.domainSize.y
        let growth = max(1, min(expansion, available / max(occupiedArea, 0.0001)))
        uniforms.particleRadius = uniforms.visualParticleRadius * sqrt(growth)
        uniforms.particleRestDensity = uniforms.spacing * uniforms.spacing / (nominalArea * growth)
        // Bound particle travel at normal flow speeds without changing gravity
        // or reducing the projection as the requested particle count grows.
        let maxSteps: Float = settings.qualityMode == .fast ? 2 : (settings.qualityMode == .balanced ? 3 : 4)
        let steps = min(maxSteps, max(2, 0.038 / uniforms.spacing))
        // Use a shorter step during impacts. Hysteresis avoids oscillating
        // between rates as the pool settles.
        let boost: Float = (fastFlow || contact != nil) && uniforms.spacing < 0.018 ? 1 : 0
        subSteps = max(1, Int(ceil((steps + boost) * scale)))
        uniforms.flipRatio = settings.preset == .calm ? 0.84 : (settings.preset == .crystal ? 0.9 : 0.955)
        uniforms.gravity = settings.useGravity ? SIMD2(0, -9.8) : .zero
        #if os(iOS)
        if settings.useGyro, let data = motionManager.accelerometerData {
            let a = data.acceleration
            uniforms.gravity = SIMD2(Float(a.x), Float(a.y)) * 14.7
            if a.x * a.x + a.y * a.y + a.z * a.z > 6.25 && !isPaused && scale > 0 {
                applyShakeImpulse()
            }
        }
        #else
        if settings.useGyro {
            uniforms.gravity = macOSKeyGravity
        } else if macOSKeyGravity != SIMD2<Float>(0, -9.8) {
            macOSKeyGravity = SIMD2(0, -9.8)
        }
        #endif
        uniforms.renderMode = Int32(settings.renderMode.rawValue)
        uniforms.showGrid = settings.showGrid ? 1 : 0
        uniforms.pixelSize = settings.pixelSize
        uniforms.surfaceTension = settings.surfaceTension
        uniforms.zoomLevel = settings.zoomLevel
        uniforms.zoomOffset = settings.zoomOffset
        uniforms.useHydrogenMod = settings.useHydrogenMod ? 1 : 0
        uniforms.hydrogenStrength = settings.hydrogenStrength
        uniforms.refractStrength = settings.refractStrength
        uniforms.sssIntensity = settings.sssIntensity
        #if os(macOS)
        uniforms.obstacleRadius = brushRadius
        if let contact { uniforms.obstaclePos = brushCenter(contact) }
        #endif
        uniforms.interactionMode = Int32(settings.interactionMode)
        uniforms.interactionStrength = settings.interactionStrength
        uniforms.compensateDrift = settings.compensateDrift ? 1 : 0
        uniforms.separateParticles = settings.separateParticles ? 1 : 0
        uniforms.temperature = settings.temperature
    }

    func setQualityMode(_ mode: ParticleLabQualityMode) {
        automaticQualityEnabled = false
        settings.qualityMode = mode
        configureGrid()
        syncSettings()
    }

    func setAutomaticQuality() {
        automaticQualityEnabled = true
        settings.qualityMode = ParticleLabResetPolicy.automaticQualityMode(forParticleCount: Int(uniforms.numParticles))
        configureGrid()
        syncSettings()
    }

    func resetViewport() {
        settings.zoomLevel = 1.0
        settings.zoomOffset = .zero
    }

    func applyPreset(_ preset: WaterPreset) {
        settings.preset = preset

        switch preset {
        case .calm:
            settings.surfaceTension = 0.18
            settings.refractStrength = 0.035
            settings.sssIntensity = 0.65
            settings.interactionMode = 0
            settings.interactionStrength = 0.8
            settings.volumeExpansion = 1.0
            settings.timeScale = 0.7
            settings.useHydrogenMod = false
            settings.hydrogenStrength = 0.8
        case .dynamic:
            settings.surfaceTension = 0.45
            settings.refractStrength = 0.055
            settings.sssIntensity = 0.9
            settings.interactionMode = 2
            settings.interactionStrength = 1.5
            settings.volumeExpansion = 1.0
            settings.timeScale = 1.0
            settings.useHydrogenMod = false
            settings.hydrogenStrength = 1.0
        case .crystal:
            settings.surfaceTension = 0.9
            settings.refractStrength = 0.08
            settings.sssIntensity = 1.15
            settings.interactionMode = 1
            settings.interactionStrength = 1.2
            settings.volumeExpansion = 1.1
            settings.timeScale = 0.85
            settings.useHydrogenMod = true
            settings.hydrogenStrength = 1.1
        }
    }

    // MARK: - Scene setup

    func resetSystem() {
        settings = SettingsState()
        automaticQualityEnabled = true
        applyPreset(settings.preset)
        resetToHexagonalPool()
    }

    func resetSimulation() {
        resetToEditableRegion()
    }

    func resetToEditableRegion() {
        hideObstacle()
        uniforms.time = 0
        fastFlow = false
        for i in samples.indices { samples[i].count = 0 }
        expansion = 1
        let target = selectedParticleCount
        if automaticQualityEnabled {
            settings.qualityMode = ParticleLabResetPolicy.automaticQualityMode(forParticleCount: target)
        }
        let region = editableSpawnRegion
        let spawn: (positions: [SIMD2<Float>], spacing: Float)
        switch spawnShape {
        case .box:
            spawn = fittedHexagonalPositions(in: region, targetCount: target)
        case .random(let seed):
            let spacing = ParticleSpawn2D.hexSpacing(for: region.area, targetCount: target, minimumSpacing: 0)
            spawn = (ParticleSpawn2D.randomPositions(in: region, targetCount: target, seed: seed), spacing)
        case .splash:
            spawn = splashPositions(in: region, count: target)
        }
        uniforms.numParticles = UInt32(spawn.positions.count)
        uniforms.visualParticleRadius = spawn.spacing * 0.46
        configureGrid()
        syncSettings()
        var rng = ParticleLabRandomGenerator(seed: 0xD09E)
        let particles = spawn.positions.map {
            Particle(position: $0, heat: settings.temperature, seed: rng.nextFloat())
        }
        updateParticleBuffer(with: particles)
    }

    func resetToHexagonalPool() {
        spawnShape = .box
        resetEditableRegionToDefault()
        resetSimulation()
    }

    func resetToRandom() {
        spawnShape = .random(UInt64.random(in: 1...UInt64.max))
        let inset = uniforms.domainSize * 0.23
        setEditableRegion(min: inset, max: uniforms.domainSize - inset)
        resetSimulation()
    }

    func resetToDamBreak() {
        spawnShape = .box
        let d = uniforms.domainSize
        setEditableRegion(min: d * SIMD2(0.01, 0.01), max: d * SIMD2(0.38, 0.84))
        resetSimulation()
    }

    func resetToCenterSplash() {
        spawnShape = .splash
        let d = uniforms.domainSize
        setEditableRegion(min: d * SIMD2(0.005, 0.005), max: d * SIMD2(0.995, 0.95))
        resetSimulation()
    }

    // Fill a circular drop and a shallow bed at the same rest density. Derive
    // the bed count from the actual disk lattice to preserve the requested N.
    private func splashPositions(in region: ParticleSpawnRegion2D, count: Int) -> (positions: [SIMD2<Float>], spacing: Float) {
        let size = region.size
        let radius = min(size.x * 0.21, size.y * 0.16)
        let center = region.max - SIMD2(size.x / 2, radius)
        let pool = ParticleSpawnRegion2D(min: region.min, max: region.min + size * SIMD2(1, 0.29))
        let area = pool.area + .pi * radius * radius
        let spacing = ParticleSpawn2D.hexSpacing(for: area, targetCount: count, minimumSpacing: 0)
        let rowHeight = spacing * sqrt(3) * 0.5
        let radiusInRows = Int(radius / rowHeight)
        var drop = [SIMD2<Float>]()
        for row in -radiusInRows...radiusInRows {
            let dy = Float(row) * rowHeight
            let extent = sqrt(max(0, radius * radius - dy * dy)) / spacing
            let offset: Float = row.isMultiple(of: 2) ? 0 : 0.5
            let first = Int(ceil(-extent - offset))
            let last = Int(floor(extent - offset))
            guard last >= first else { continue }
            for column in first...last {
                drop.append(center + SIMD2((Float(column) + offset) * spacing, dy))
            }
        }
        var bed = fittedHexagonalPositions(in: pool, targetCount: count - drop.count)
        bed.positions.append(contentsOf: drop)
        return bed
    }

    private func fittedHexagonalPositions(in region: ParticleSpawnRegion2D, targetCount: Int) -> (positions: [SIMD2<Float>], spacing: Float) {
        guard targetCount > 0 else { return ([], uniforms.spacing) }
        let size = region.size
        guard size.x > 0, size.y > 0 else { return ([], uniforms.spacing) }

        var bestRows = 1
        var bestColumns = targetCount
        var bestSpacing: Float = 0
        let rowScale = sqrt(Float(3.0)) * 0.5
        let maxRows = max(1, min(targetCount, Int(ceil(sqrt(Float(targetCount)) * max(size.y / max(size.x, 0.001), 0.25) * 3.0)) + 16))

        for rows in 1...maxRows {
            let columns = Int(ceil(Float(targetCount) / Float(rows)))
            let widthDivisor = max(Float(columns) - 0.5, 1.0)
            let heightDivisor = max(Float(rows - 1) * rowScale, 1.0)
            let spacing = min(size.x / widthDivisor, size.y / heightDivisor)
            if spacing > bestSpacing {
                bestSpacing = spacing
                bestRows = rows
                bestColumns = columns
            }
        }

        let rowSpacing = bestSpacing * rowScale
        let usedWidth = (Float(bestColumns) - 0.5) * bestSpacing
        let usedHeight = max(Float(bestRows - 1) * rowSpacing, 0)
        let origin = SIMD2<Float>(
            region.min.x + max(size.x - usedWidth, 0) * 0.5,
            region.min.y + max(size.y - usedHeight, 0) * 0.5
        )

        var positions: [SIMD2<Float>] = []
        positions.reserveCapacity(targetCount)
        for row in 0..<bestRows {
            for column in 0..<bestColumns {
                guard positions.count < targetCount else { break }
                let offsetX = row.isMultiple(of: 2) ? Float(0) : bestSpacing * 0.5
                positions.append(
                    SIMD2<Float>(
                        origin.x + Float(column) * bestSpacing + offsetX,
                        origin.y + Float(row) * rowSpacing
                    )
                )
            }
        }
        return (positions, bestSpacing)
    }

    var editableSpawnRegion: ParticleSpawnRegion2D {
        if editRegionMax.x <= editRegionMin.x || editRegionMax.y <= editRegionMin.y {
            return defaultPoolRegion()
        }
        return ParticleSpawnRegion2D(min: editRegionMin, max: editRegionMax)
    }

    private func defaultPoolRegion() -> ParticleSpawnRegion2D {
        let wallMargin: Float = 0.01
        let poolHeight: Float = uniforms.domainSize.y * 0.75
        return compactedSpawnRegion(ParticleSpawnRegion2D(
            min: SIMD2<Float>(wallMargin, wallMargin),
            max: SIMD2<Float>(uniforms.domainSize.x - wallMargin, poolHeight - wallMargin)
        ))
    }

    private func compactedSpawnRegion(_ region: ParticleSpawnRegion2D) -> ParticleSpawnRegion2D {
        let spawnBoxScale: Float = 0.66
        let center = (region.min + region.max) * 0.5
        let halfSize = region.size * (spawnBoxScale * 0.5)
        return ParticleSpawnRegion2D(min: center - halfSize, max: center + halfSize)
    }

    func resetEditableRegionToDefault() {
        let region = defaultPoolRegion()
        editRegionMin = region.min
        editRegionMax = region.max
    }

    func setEditableRegion(min proposedMin: SIMD2<Float>, max proposedMax: SIMD2<Float>) {
        let sortedMin = SIMD2<Float>(
            Swift.min(proposedMin.x, proposedMax.x),
            Swift.min(proposedMin.y, proposedMax.y)
        )
        let sortedMax = SIMD2<Float>(
            Swift.max(proposedMin.x, proposedMax.x),
            Swift.max(proposedMin.y, proposedMax.y)
        )
        let clamped = clampEditableRegion(ParticleSpawnRegion2D(min: sortedMin, max: sortedMax))
        editRegionMin = clamped.min
        editRegionMax = clamped.max
    }

    private func clampEditableRegion(_ region: ParticleSpawnRegion2D) -> ParticleSpawnRegion2D {
        let margin: Float = max(uniforms.particleRadius, 0.005)
        let minSize = SIMD2<Float>(
            uniforms.domainSize.x * 0.06,
            uniforms.domainSize.y * 0.06
        )
        var minPoint = SIMD2<Float>(
            Swift.max(margin, Swift.min(region.min.x, uniforms.domainSize.x - margin - minSize.x)),
            Swift.max(margin, Swift.min(region.min.y, uniforms.domainSize.y - margin - minSize.y))
        )
        var maxPoint = SIMD2<Float>(
            Swift.min(uniforms.domainSize.x - margin, Swift.max(region.max.x, margin + minSize.x)),
            Swift.min(uniforms.domainSize.y - margin, Swift.max(region.max.y, margin + minSize.y))
        )

        if maxPoint.x - minPoint.x < minSize.x {
            let center = (minPoint.x + maxPoint.x) * 0.5
            minPoint.x = center - minSize.x * 0.5
            maxPoint.x = center + minSize.x * 0.5
        }
        if maxPoint.y - minPoint.y < minSize.y {
            let center = (minPoint.y + maxPoint.y) * 0.5
            minPoint.y = center - minSize.y * 0.5
            maxPoint.y = center + minSize.y * 0.5
        }

        if minPoint.x < margin {
            maxPoint.x += margin - minPoint.x
            minPoint.x = margin
        }
        if maxPoint.x > uniforms.domainSize.x - margin {
            minPoint.x -= maxPoint.x - (uniforms.domainSize.x - margin)
            maxPoint.x = uniforms.domainSize.x - margin
        }
        if minPoint.y < margin {
            maxPoint.y += margin - minPoint.y
            minPoint.y = margin
        }
        if maxPoint.y > uniforms.domainSize.y - margin {
            minPoint.y -= maxPoint.y - (uniforms.domainSize.y - margin)
            maxPoint.y = uniforms.domainSize.y - margin
        }

        minPoint.x = Swift.max(margin, minPoint.x)
        minPoint.y = Swift.max(margin, minPoint.y)
        maxPoint.x = Swift.min(uniforms.domainSize.x - margin, maxPoint.x)
        maxPoint.y = Swift.min(uniforms.domainSize.y - margin, maxPoint.y)
        return ParticleSpawnRegion2D(min: minPoint, max: maxPoint)
    }

}
