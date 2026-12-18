import MetalKit
import ImageIO
import UniformTypeIdentifiers

// Simulate and render to a private texture. CPU readbacks and PNGs run outside
// the timed region. Unlike a display link we wait for every submitted frame.
@main
struct WaterBenchmark {
    static func main() throws {
        let args = CommandLine.arguments
        if args.dropFirst().first == "smoke" {
            try smokeTest()
            return
        }
        let frames = args.count > 1 ? Int(args[1]) ?? 0 : 240
        let target = args.count > 2 ? Int(args[2]) ?? 0 : 40_000
        precondition(frames > 0 && target > 0, "Expected a positive frame and particle count")
        let directory = args.count > 3 ? URL(fileURLWithPath: args[3], isDirectory: true) : nil
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let width = 2048, height = 1584
        let options = ProcessInfo.processInfo.environment
        let scene = options["WATER_SCENE"] ?? "pool"
        let engine = autoreleasepool { () -> WaterSimulationEngine in
            let engine = WaterSimulationEngine()
            engine.resizeDrawable(to: CGSize(width: width, height: height))
            engine.particleCountTarget = Float(target)
            engine.isPaused = false
            switch options["WATER_MODE"] ?? "liquid" {
            case "liquid": engine.settings.renderMode = .liquid
            case "particles": engine.settings.renderMode = .defaultView
            case "pixels": engine.settings.renderMode = .pixels
            default: fatalError("WATER_MODE must be liquid, particles or pixels")
            }
            let quality = options["WATER_QUALITY"] ?? "auto"
            if quality != "auto" {
                guard let mode = ParticleLabQualityMode.allCases.first(where: { $0.title.lowercased() == quality })
                else { fatalError("WATER_QUALITY must be auto, fast, balanced or ultra") }
                engine.setQualityMode(mode)
            }
            switch scene {
            case "pool": engine.resetToHexagonalPool()
            case "dam": engine.resetToDamBreak()
            case "splash": engine.resetToCenterSplash()
            case "random": engine.resetToRandom()
            default: fatalError("WATER_SCENE must be pool, dam, splash or random")
            }
            return engine
        }
        let count = Int(engine.uniforms.numParticles)
        precondition(count == ParticleCountPolicy.round(target))
        let pass = renderPass(device: engine.device, width: width, height: height)
        var firstFrame: [UInt8] = []
        let resolution = engine.uniforms.gridRes
        print(engine.device.name, scene, engine.settings.renderMode.name, "particles", count, "target", target,
              "pixels", width, height, "grid", resolution.x, resolution.y, "quality", engine.settings.qualityMode.title)

        let checkpoints = Set([1, 30, 60, 120, 240, frames])
        let warmup = min(10, frames / 4)
        var gpu = [Double]()
        var elapsed = 0.0
        for frame in 1...frames {
            let start = CACurrentMediaTime()
            let ms = try draw(engine, pass)
            if frame > warmup {
                elapsed += CACurrentMediaTime() - start
                gpu.append(ms)
            }
            if checkpoints.contains(frame) {
                try autoreleasepool {
                    precondition(Int(engine.uniforms.numParticles) == count)
                    let particles = try readParticles(engine)
                    inspectParticles(particles, uniforms: engine.uniforms, frame: frame, scene: scene)
                    if directory != nil || frame == 1 || frame == frames {
                        let output = directory?.appendingPathComponent("water-\(frame).png")
                        let samples = try inspectFrame(pass.colorAttachments[0].texture!, queue: engine.commandQueue, output: output)
                        if frame == 1 { firstFrame = samples }
                        if frame == frames && frame >= 30 {
                            let changes = zip(samples, firstFrame).filter { abs(Int($0) - Int($1)) > 16 }.count
                            precondition(changes > samples.count / 100, "Water image did not change")
                        }
                    }
                }
            }
        }
        gpu.sort()
        print(gpu.count, "timed frames after", warmup, "warmup, offscreen FPS", Double(gpu.count) / elapsed,
              "GPU ms median", gpu[gpu.count / 2], "p95", gpu[gpu.count * 95 / 100],
              "Metal bytes", engine.device.currentAllocatedSize)
    }

    private static func renderPass(device: MTLDevice, width: Int, height: Int) -> MTLRenderPassDescriptor {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = .renderTarget
        let texture = device.makeTexture(descriptor: descriptor)!
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    @discardableResult
    private static func draw(_ engine: WaterSimulationEngine, _ pass: MTLRenderPassDescriptor) throws -> Double {
        try autoreleasepool {
            let command = engine.commandQueue.makeCommandBuffer()!
            engine.encodeFrame(commandBuffer: command, renderPass: pass)
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            return (command.gpuEndTime - command.gpuStartTime) * 1_000
        }
    }

    private static func readParticles(_ engine: WaterSimulationEngine) throws -> [Particle] {
        let count = Int(engine.uniforms.numParticles)
        let bytes = count * MemoryLayout<Particle>.stride
        let output = engine.device.makeBuffer(length: bytes, options: .storageModeShared)!
        let command = engine.commandQueue.makeCommandBuffer()!
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: engine.particleBuffer!, sourceOffset: 0, to: output, destinationOffset: 0, size: bytes)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }

        return withExtendedLifetime(output) {
            let pointer = output.contents().bindMemory(to: Particle.self, capacity: count)
            return Array(UnsafeBufferPointer(start: pointer, count: count))
        }
    }

    private static func inspectParticles(_ particles: [Particle], uniforms: Uniforms, frame: Int, scene: String) {
        let count = particles.count
        let domain = uniforms.domainSize
        let spacing = uniforms.visualParticleRadius / 0.46
        let cutoff = 0.5 * spacing
        precondition(cutoff.isFinite && cutoff > 0)
        // Keep memory bounded for a very small spawn region. Wider bins still
        // yield exact pairs because we also check the true distance.
        let binSize = max(cutoff, max(domain.x, domain.y) / 4096)
        let dims = SIMD2<Int>(domain / binSize) &+ SIMD2(repeating: 3)
        var heads = [Int32](repeating: -1, count: dims.x * dims.y)
        var next = [Int32](repeating: -1, count: count)
        var minPos = domain, maxPos = SIMD2<Float>.zero
        var sumHeight = 0.0, energy = 0.0
        var peak: Float = 0
        var pairs = 0
        let limit = count * 20
        for index in 0..<count {
            let p = particles[index].position
            let speed = length(particles[index].velocity)
            precondition(all(p .>= .zero) && all(p .<= domain) && speed.isFinite,
                         "Invalid particle \(index) at frame \(frame)")
            minPos = min(minPos, p)
            maxPos = max(maxPos, p)
            sumHeight += Double(p.y)
            energy += Double(speed * speed)
            peak = max(peak, speed)
            guard pairs < limit else { continue }
            let cell = SIMD2<Int>(p / binSize) &+ SIMD2(repeating: 1)
            let bin = cell.x + cell.y * dims.x
            for y in -1...1 {
                for x in -1...1 {
                    var j = Int(heads[bin + y * dims.x + x])
                    while j >= 0 {
                        if distance_squared(p, particles[j].position) < cutoff * cutoff { pairs += 1 }
                        j = Int(next[j])
                    }
                }
            }
            next[index] = heads[bin]
            heads[bin] = Int32(index)
        }
        print("frame", frame, "width", maxPos.x - minPos.x, "top", maxPos.y, "mean y", sumHeight / Double(count),
              "rms speed", sqrt(energy / Double(count)), "peak", peak, "close pairs", pairs >= limit ? ">=\(limit)" : "\(pairs)",
              "cutoff", cutoff)

        if scene == "pool" && frame >= 240 {
            // A uniform pool with triangular packing has area sqrt(3)/2 * N * spacing².
            // Use broad bounds to catch collapse or a suspended block even with waves.
            let restDepth = sqrt(Float(3)) * 0.5 * Float(count) * spacing * spacing / domain.x
            let meanY = Float(sumHeight / Double(count))
            precondition(meanY > restDepth * 0.25, "Pool collapsed into a thin layer")
            precondition(maxPos.x - minPos.x > domain.x * 0.8, "Pool did not spread across the floor")
            precondition(pairs < count / 4, "Excessive subcell clustering")
        }
    }

    private static func inspectFrame(_ texture: MTLTexture, queue: MTLCommandQueue, output: URL?) throws -> [UInt8] {
        let width = texture.width, height = texture.height
        let bytes = width * height * 4
        let pixels = texture.device.makeBuffer(length: bytes, options: .storageModeShared)!
        let command = queue.makeCommandBuffer()!
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: pixels, destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: bytes)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        defer { withExtendedLifetime(pixels) {} }
        let bgra = pixels.contents().bindMemory(to: UInt8.self, capacity: bytes)
        var blue = 0
        for i in stride(from: 0, to: bytes, by: 4) {
            if Int(bgra[i]) - Int(bgra[i + 2]) > 32 { blue += 1 }
        }
        print("blue pixels", blue)
        precondition(blue > 1_000, "Missing water in the render target")
        // Sample one blue channel per 16×16 tile to catch static backgrounds.
        var samples = [UInt8]()
        for y in stride(from: 0, to: height, by: 16) {
            for x in stride(from: 0, to: width, by: 16) {
                samples.append(bgra[4 * (x + y * width)])
            }
        }
        guard let output else { return samples }
        let data = Data(bytes: pixels.contents(), count: bytes)
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: format), provider: CGDataProvider(data: data as CFData)!,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        precondition(CGImageDestinationFinalize(destination), "Could not write \(output.path)")
        return samples
    }

    private static func smokeTest() throws {
        let engine = WaterSimulationEngine()
        func resize(_ width: Int, _ height: Int) -> MTLRenderPassDescriptor {
            engine.resizeDrawable(to: CGSize(width: width, height: height))
            let size = engine.uniforms.viewportSize
            precondition(size == SIMD2<Float>(Float(width), Float(height)))
            return renderPass(device: engine.device, width: width, height: height)
        }
        var pass = resize(768, 576)
        // The first pour crosses a power-of-two capacity and exercises the
        // GPU copy that preserves existing particles when the buffer grows.
        engine.particleCountTarget = 65_536
        engine.settings.useGravity = false
        engine.settings.volumeExpansion = 1
        engine.settings.interactionStrength = 1.5
        engine.isPaused = false
        engine.resetToHexagonalPool()

        func advance(_ frames: Int) throws -> [Particle] {
            for _ in 0..<frames { try draw(engine, pass) }
            let particles = try readParticles(engine)
            for particle in particles {
                precondition(all(particle.position .>= .zero) && all(particle.position .<= engine.uniforms.domainSize))
                precondition(length(particle.velocity).isFinite)
                precondition(particle.heat.isFinite && particle.foam.isFinite)
                precondition(particle.phase == 0 || particle.phase == 1 || particle.phase == 2)
            }
            return particles
        }
        func sameState(_ a: [Particle], _ b: [Particle]) -> Bool {
            a.elementsEqual(b) {
                $0.position == $1.position && $0.velocity == $1.velocity && $0.phase == $1.phase
                    && $0.heat == $1.heat && $0.foam == $1.foam && $0.seed == $1.seed
            }
        }
        func meanY(_ particles: [Particle]) -> Double {
            particles.reduce(0.0) { $0 + Double($1.position.y) } / Double(particles.count)
        }
        func brush(_ mode: Int, at point: SIMD2<Float>, frames: Int) throws -> [Particle] {
            engine.settings.interactionMode = mode
            try draw(engine, pass)
            engine.setObstacle(x: point.x, y: point.y, reset: true)
            defer { engine.hideObstacle() }
            return try advance(frames)
        }

        let initial = try readParticles(engine)
        let resting = try advance(30)
        precondition(abs(meanY(resting) - meanY(initial)) < 0.02, "Unexpected drift with gravity off")
        let region = engine.editableSpawnRegion
        let center = (region.min + region.max) * 0.5
        let radius = engine.uniforms.obstacleRadius
        let displaced = try brush(0, at: center, frames: 3)
        precondition(displaced.allSatisfy { distance($0.position, center) >= radius }, "Particles entered the solid body")

        // Start from rest for each impulse, so motion left by a different
        // tool cannot accidentally satisfy either direction check.
        func localSpeed(mode: Int, frames: Int) throws -> Float {
            engine.resetToHexagonalPool()
            let moved = try brush(mode, at: center, frames: frames)
            var count = 0, total: Float = 0
            for particle in moved {
                let delta = particle.position - center
                let r = length(delta)
                guard r > radius * 0.2 && r < radius else { continue }
                let axis = mode == 1 ? SIMD2(-delta.y, delta.x) : delta
                total += dot(axis / r, particle.velocity)
                count += 1
            }
            precondition(count > 0, "No particles in the brush test region")
            return total / Float(count)
        }
        let circulation = try localSpeed(mode: 1, frames: 5)
        let radialSpeed = try localSpeed(mode: 2, frames: 1)
        precondition(circulation > 0.1, "Vortex did not impart circulation")
        precondition(radialSpeed > 0.01, "Repel did not push particles outward")
        engine.resetToHexagonalPool()
        let frozen = try brush(4, at: center, frames: 24)
        let ice = frozen.filter { $0.phase == 1 }.count
        precondition(ice > 0 && ice < initial.count / 4, "Freeze brush failed to freeze a local region")
        let heated = try brush(5, at: center, frames: 24)
        let vapor = heated.filter { $0.phase == 2 }.count
        precondition(heated.filter { $0.phase == 1 }.count < ice && vapor > 0, "Heat brush did not melt and boil")
        let beforeGrowth = engine.particleBuffer!.length
        let poured = try brush(3, at: SIMD2(center.x, region.max.y + 0.1), frames: 6)
        precondition(poured.count > initial.count, "Pour tool did not emit particles")
        precondition(engine.particleBuffer!.length > beforeGrowth, "Buffer growth path was not exercised")
        precondition(zip(heated, poured).allSatisfy { $0.seed == $1.seed }, "Pour lost existing particles")

        engine.isPaused = true
        let paused = try advance(3)
        precondition(sameState(paused, poured), "Pause advanced the simulation")
        engine.settings.timeScale = 0
        engine.isPaused = false
        let stopped = try advance(3)
        precondition(sameState(paused, stopped), "Zero time scale advanced the simulation")
        engine.settings.timeScale = 1
        engine.settings.useGravity = true
        let resumed = try advance(15)
        precondition(!sameState(stopped, resumed) && meanY(resumed) < meanY(stopped) - 0.05,
                     "Simulation did not resume under gravity")
        pass = resize(640, 768)
        let resized = try advance(10)
        precondition(resized.count == poured.count, "Resize lost particles")
        // A hot bath should fill the headspace, not squeeze all the vapor
        // onto the ceiling. Cooling should return these same particles.
        engine.particleCountTarget = 8192
        engine.resetToHexagonalPool()
        engine.settings.temperature = -30
        let solid = try advance(60)
        precondition(solid.allSatisfy { $0.phase == 1 && $0.velocity == .zero })
        engine.settings.temperature = 110
        let steam = try advance(240)
        let heights = steam.map { $0.position.y }
        precondition(steam.allSatisfy { $0.phase == 2 } && heights.max()! - heights.min()! > 0.25)
        engine.settings.temperature = 20
        let condensed = try advance(90)
        precondition(condensed.count == solid.count && condensed.allSatisfy { $0.phase == 0 })

        engine.resetToRandom()
        let original = try readParticles(engine)
        engine.resetSimulation()
        let restarted = try readParticles(engine)
        precondition(sameState(original, restarted), "Restart changed the random seed")
        engine.resetToCenterSplash()
        let splash = try readParticles(engine)
        let d = engine.uniforms.domainSize
        precondition(splash.count == original.count && splash.contains { $0.position.y > d.y * 0.7 }
                     && splash.contains { $0.position.y < d.y * 0.2 })
        print("Water smoke passed, solid body, swirl", circulation, "repel", radialSpeed,
              "local ice", ice, "vapor", vapor, "emitted", poured.count - initial.count,
              "gravity, pause, zero time scale, resume, resize, thermal cycle, random restart and splash")
    }
}
