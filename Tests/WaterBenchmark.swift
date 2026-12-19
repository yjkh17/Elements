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
        if args.dropFirst().first == "sand" {
            try sandTest()
            return
        }
        if args.dropFirst().first == "ice" {
            try iceTest()
            return
        }
        if args.dropFirst().first == "thermal" {
            let directory = args.dropFirst(2).first.map { URL(fileURLWithPath: $0, isDirectory: true) }
            try thermalTest(directory: directory)
            return
        }
        if args.dropFirst().first == "terrain" {
            let directory = args.dropFirst(2).first.map { URL(fileURLWithPath: $0, isDirectory: true) }
            try terrainTest(directory: directory)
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
            case "river": engine.resetToRiver()
            case "dam": engine.resetToDamBreak()
            case "splash": engine.resetToCenterSplash()
            case "random": engine.resetToRandom()
            default: fatalError("WATER_SCENE must be pool, river, dam, splash or random")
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
        var physicsSteps = 0
        var elapsed = 0.0
        for frame in 1...frames {
            let start = CACurrentMediaTime()
            let ms = try draw(engine, pass)
            if frame > warmup {
                elapsed += CACurrentMediaTime() - start
                gpu.append(ms)
                physicsSteps += engine.subSteps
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
              "Metal bytes", engine.device.currentAllocatedSize, "physics substeps", physicsSteps)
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
        try readBuffer(engine, engine.particleBuffer!, count: Int(engine.uniforms.numParticles))
    }

    private static func readBuffer<T>(_ engine: WaterSimulationEngine, _ buffer: MTLBuffer, count: Int) throws -> [T] {
        let bytes = count * MemoryLayout<T>.stride
        precondition(bytes > 0 && bytes <= buffer.length)
        let output = engine.device.makeBuffer(length: bytes, options: .storageModeShared)!
        let command = engine.commandQueue.makeCommandBuffer()!
        let blit = command.makeBlitCommandEncoder()!
        blit.copy(from: buffer, sourceOffset: 0, to: output, destinationOffset: 0, size: bytes)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }

        return withExtendedLifetime(output) {
            let pointer = output.contents().bindMemory(to: T.self, capacity: count)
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

        if scene == "bonded" {
            precondition(pairs < count / 100, "Bonded water developed excessive close pairs")
        }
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

    private static func inspectFrame(_ texture: MTLTexture, queue: MTLCommandQueue, output: URL?,
                                     expectSand: Bool = false, expectHeat: Bool = false) throws -> [UInt8] {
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
        var blue = 0, amber = 0
        for i in stride(from: 0, to: bytes, by: 4) {
            if Int(bgra[i]) - Int(bgra[i + 2]) > 32 { blue += 1 }
            if (expectSand || expectHeat) && Int(bgra[i + 2]) - Int(bgra[i]) > 42 { amber += 1 }
        }
        print("blue pixels", blue)
        precondition(blue > 1_000, "Missing water in the render target")
        if expectHeat { precondition(amber > 100, "Missing hot area in temperature map") }
        if expectSand { precondition(amber > 100, "Missing sand in the render target") }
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

    private static func sameState(_ a: [Particle], _ b: [Particle]) -> Bool {
        a.elementsEqual(b) {
            $0.position == $1.position && $0.velocity == $1.velocity && $0.phase == $1.phase
                && $0.heat == $1.heat && $0.foam == $1.foam && $0.seed == $1.seed
        }
    }

    private static func mean(_ values: [Float]) -> Float {
        precondition(!values.isEmpty)
        return values.reduce(0, +) / Float(values.count)
    }

    private static func pieces(_ sample: [Particle]) -> [[Particle]] {
        // Ignore tiny chips when tracking independently moving pieces.
        Dictionary(grouping: sample.filter { $0.phase == 1 }, by: { $0.foam })
            .values.filter { $0.count >= 64 }
    }

    private static func iceTest() throws {
        let engine = WaterSimulationEngine()
        let width = 896, height = 560
        engine.resizeDrawable(to: CGSize(width: width, height: height))
        let pass = renderPass(device: engine.device, width: width, height: height)
        engine.particleCountTarget = 16_384
        let center = engine.uniforms.domainSize.x / 2

        @discardableResult func advance(_ frames: Int) throws -> [Particle] {
            for _ in 0..<frames { try draw(engine, pass) }
            let sample = try readParticles(engine)
            precondition(sample.count == 16_384 && sample.allSatisfy {
                $0.heat.isFinite && length($0.velocity).isFinite && $0.foam.isFinite
                    && all($0.position .>= .zero) && all($0.position .<= engine.uniforms.domainSize)
            }, "Lost or invalid ice particle")
            return sample
        }

        // The default pool falls a short distance. Track the excursion at
        // intervals so a block returning to the middle still fails the test.
        engine.settings.temperature = -30
        engine.resetToHexagonalPool()
        let initialX = mean(try readParticles(engine).map { $0.position.x })
        var drift: Float = 0, speed: Float = 0
        for _ in 1...10 {
            let ice = try advance(60)
            precondition(ice.allSatisfy { $0.phase == 1 && $0.foam == ice[0].foam }
                         && ice.contains { $0.position.y < 2 * engine.uniforms.particleRadius },
                         "Cold block fractured or did not land on the floor")
            drift = max(drift, abs(mean(ice.map { $0.position.x }) - initialX))
            speed = max(speed, mean(ice.map { length($0.velocity) }))
        }
        print("Ice on floor, peak sampled displacement", drift, "speed", speed)
        precondition(drift < 0.02 && speed < 0.02, "Resting ice slid or shook without an applied force")

        func slab(_ temperature: Float, gravity: Bool) {
            engine.settings = SettingsState()
            engine.settings.useGravity = gravity
            engine.settings.temperature = temperature
            engine.setEditableRegion(min: SIMD2(center - 1.2, 1.85), max: SIMD2(center + 1.2, 2.40))
            engine.resetToEditableRegion()
        }
        // A half-second drop from this height reaches impact speed in midair.
        // Even warm, weak ice should remain intact until actual contact.
        slab(-0.5, gravity: true)
        let falling = try advance(30)
        let velocity = mean(falling.map { $0.velocity.y })
        print("Free fall, mean vertical speed", velocity, "bottom", falling.map { $0.position.y }.min()!)
        precondition(velocity < -4 && falling.allSatisfy {
            $0.position.y > 0.3 && $0.phase == 1 && $0.foam == falling[0].foam
        }, "Ice failed to fall freely or broke before impact")

        // Compare the same load and geometry at two temperatures.
        func framesToBreak(_ temperature: Float) throws -> Int {
            slab(temperature, gravity: false)
            let initial = try advance(3)
            precondition(pieces(initial).count == 1)
            engine.settings.interactionMode = 2
            engine.settings.interactionStrength = 1.5
            engine.settings.brushScale = 2.5
            engine.setObstacle(x: center, y: 2.125, reset: true)
            defer { engine.hideObstacle() }
            for frame in 1...60 {
                if pieces(try advance(1)).count > 1 { return frame }
            }
            return 61
        }
        let cold = try framesToBreak(-30), warm = try framesToBreak(-0.5)
        print("Frames to fracture under Push, cold", cold, "warm", warm, "(61 means intact)")
        precondition(cold > 4 && warm + 1 < cold, "Warm ice did not weaken under sustained pressure")

        // Freeze an inclined patch below the surface. Track the same material
        // on both ends so asymmetric growth cannot masquerade as rotation.
        engine.settings = SettingsState()
        engine.settings.temperature = 1
        engine.settings.useGravity = false
        engine.setEditableRegion(min: SIMD2(0.01, 0.01), max: SIMD2(center * 2 - 0.01, 1.8))
        engine.resetToEditableRegion()
        engine.settings.interactionMode = 4
        engine.settings.brushScale = 2
        for frame in 0...49 {
            let t = Float(frame) / 49 - 0.5
            engine.setObstacle(x: center + 1.25 * t, y: 0.88 + 0.55 * t, reset: frame == 0)
            try draw(engine, pass)
        }
        engine.hideObstacle()
        let painted = try readParticles(engine)
        let left = painted.indices.filter { painted[$0].phase == 1 && painted[$0].position.x < center - 0.3 }
        let right = painted.indices.filter { painted[$0].phase == 1 && painted[$0].position.x > center + 0.3 }
        precondition(left.count > 100 && right.count > 100)
        let initialTilt = mean(right.map { painted[$0].position.y }) - mean(left.map { painted[$0].position.y })
        precondition(initialTilt > 0.3, "Expected an inclined ice patch")
        engine.settings.useGravity = true
        var immersion = [Float](), rise = [Float](), tilt = [Float]()
        var bobbing: Float = 0
        // Average over several oscillations. Use the upper liquid percentile
        // beside the floe so stray droplets have little effect on the waterline.
        for step in 0...6 {
            let sample = try advance(step == 0 ? 300 : 30)
            guard let floe = pieces(sample).max(by: { $0.count < $1.count }) else {
                preconditionFailure("Freeze stroke disappeared")
            }
            let levels = sample.filter { $0.phase == 0 && abs($0.position.x - center) > 1.3 }
                .map { $0.position.y }.sorted()
            precondition(!levels.isEmpty, "Missing liquid beside the ice")
            let surface = levels[levels.count * 199 / 200] + engine.uniforms.particleRadius
            immersion.append(Float(floe.filter { $0.position.y < surface }.count) / Float(floe.count))
            bobbing = max(bobbing, abs(mean(floe.map { $0.velocity.y })))
            func markers(_ indices: [Int]) -> [Int] {
                let kept = indices.filter { sample[$0].phase == 1 && sample[$0].foam == floe[0].foam }
                precondition(kept.count > indices.count / 3, "Floating ice disintegrated")
                return kept
            }
            let a = markers(left), b = markers(right)
            rise.append(mean((a + b).map { sample[$0].position.y - painted[$0].position.y }))
            tilt.append(abs(mean(b.map { sample[$0].position.y }) - mean(a.map { sample[$0].position.y })))
        }
        print("Floating ice, mean rise", mean(rise), "end height difference", initialTilt, "to", mean(tilt),
              "immersion", mean(immersion), "peak late vertical speed", bobbing)
        precondition(mean(rise) > 0.3 && mean(tilt) < 0.22, "Inclined ice failed to rise and level")
        precondition(bobbing < 0.15, "Ice still diving or bouncing in a calm pool")
        precondition((0.80...0.99).contains(mean(immersion)), "Unexpected submerged fraction of floating ice")
        print("Water ice checks passed")
    }

    private static func thermalTest(directory: URL?) throws {
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let engine = WaterSimulationEngine()
        engine.resizeDrawable(to: CGSize(width: 1024, height: 768))
        let pass = renderPass(device: engine.device, width: 1024, height: 768)
        engine.particleCountTarget = 16_384
        let center = SIMD2<Float>(2, 1.325)

        func slab(_ temperature: Float, bottom: Float = 1.05) {
            engine.settings = SettingsState()
            engine.settings.useGravity = false
            engine.settings.temperature = temperature
            engine.settings.brushScale = 2.5
            engine.setEditableRegion(min: SIMD2(0.8, bottom), max: SIMD2(3.2, bottom + 0.55))
            engine.resetToEditableRegion()
        }

        @discardableResult func advance(_ frames: Int) throws -> [Particle] {
            for _ in 0..<frames { try draw(engine, pass) }
            let sample = try readParticles(engine)
            precondition(sample.count == 16_384)
            precondition(sample.allSatisfy {
                $0.heat.isFinite && length($0.velocity).isFinite && $0.foam.isFinite
                    && all($0.position .>= .zero) && all($0.position .<= engine.uniforms.domainSize)
            }, "Invalid thermal particle")
            return sample
        }
        func snapshot(_ name: String, checkHeat: Bool = false) throws {
            let output = directory?.appendingPathComponent("\(name).png")
            if output != nil || checkHeat {
                _ = try inspectFrame(pass.colorAttachments[0].texture!, queue: engine.commandQueue,
                                     output: output, expectHeat: checkHeat)
            }
        }

        // A short, sub-boiling pulse spreads past the brush even without flow.
        // The only net loss should be relaxation to the 20-degree bath.
        slab(20)
        engine.settings.interactionMode = 5
        engine.settings.interactionStrength = 0.4
        engine.setObstacle(x: center.x, y: center.y, reset: true)
        let pulse = try advance(12)
        engine.hideObstacle()
        precondition(pulse.allSatisfy { $0.phase == 0 && $0.heat < 100 })
        engine.isPaused = true
        engine.settings.showTemperature = true
        for mode in RenderMode.allCases {
            engine.settings.renderMode = mode
            let paused = try advance(1)
            precondition(sameState(paused, pulse), "Temperature display advanced physics")
            try snapshot("map-\(mode.name)", checkHeat: true)
        }
        engine.settings.renderMode = .liquid
        engine.isPaused = false
        let spread = try advance(30)
        let outside = spread.filter {
            let r = distance($0.position, center) - engine.brushRadius
            return r > 0.025 && r < 0.075
        }
        let ring = mean(outside.map { $0.heat })
        let ratio = mean(spread.map { $0.heat - 20 }) / mean(pulse.map { $0.heat - 20 })
        print("Heat pulse, unbrushed ring", ring, "remaining heat", ratio)
        precondition(ring > 20.25 && abs(ratio - exp(-0.4 * 0.5)) < 0.005, "Heat exchange imbalance")

        slab(20)
        try advance(1)
        engine.settings.temperature = -30
        let freezing = try advance(59)
        let crystals = freezing.filter { $0.phase == 1 }
        precondition(!crystals.isEmpty && crystals.count < freezing.count / 2, "Expected a partial freeze")
        precondition(crystals.contains { abs($0.position.y - center.y) > 0.22 })
        let frozen = try advance(90)
        precondition(frozen.allSatisfy { $0.phase == 1 }, "Freezing did not reach the core")

        slab(-15)
        try advance(1)
        engine.settings.temperature = 55
        let melting = try advance(119)
        let core = melting.filter { abs($0.position.x - 2) < 0.8 && abs($0.position.y - center.y) < 0.09 }
        let skin = melting.filter { abs($0.position.y - center.y) > 0.235 }
        precondition(!core.isEmpty && !skin.isEmpty)
        precondition(core.filter { $0.phase == 1 }.count > core.count * 9 / 10
                     && skin.filter { $0.phase == 0 }.count > skin.count / 2, "Ice failed to melt from outside")
        print("Freeze front", crystals.count, "frozen core", core.count, "melting skin", skin.count)

        slab(-15)
        let intact = try advance(3)
        precondition(pieces(intact).count == 1)
        engine.settings.interactionMode = 5
        engine.settings.interactionStrength = 1.5
        engine.setObstacle(x: center.x, y: center.y, reset: true)
        try advance(17)
        engine.hideObstacle()
        let split = try advance(4)
        precondition(pieces(split).count == 2, "A melted gap still joins the two halves")
        try snapshot("melt-cut")

        slab(-15)
        try advance(3)
        engine.settings.interactionMode = 2
        engine.settings.interactionStrength = 1.5
        engine.setObstacle(x: center.x, y: center.y, reset: true)
        let brief = try advance(4)
        precondition(pieces(brief).count == 1, "A short push shattered a cold slab")
        let loaded = try advance(23)
        precondition(pieces(loaded).count > 1, "Sustained pressure did not crack ice")
        try snapshot("pressure")

        slab(-15, bottom: 1.6)
        engine.settings.useGravity = true
        let falling = try advance(24)
        precondition(pieces(falling).count == 1)
        let broken = try advance(21)
        let shards = pieces(broken)
        let speeds = shards.map { mean($0.map { $0.velocity.x }) }
        print("Melt cut", pieces(split).count, "pressure fragments", pieces(loaded).count,
              "impact fragments", shards.count)
        precondition(shards.count >= 3 && speeds.max()! - speeds.min()! > 0.2, "Missing independent shard motion")
        precondition(zip(broken, falling).allSatisfy { $0.seed == $1.seed && $0.phase == 1 })
        try snapshot("impact")

        slab(20)
        engine.settings.compensateDrift = false
        engine.settings.useGravity = true
        engine.settings.showTemperature = true
        engine.settings.brushScale = 1.7
        engine.settings.interactionMode = 5
        engine.settings.interactionStrength = 0.35
        engine.setEditableRegion(min: SIMD2(0.01, 0.01), max: SIMD2(3.99, 1.6))
        engine.resetToEditableRegion()
        try advance(100)
        engine.setObstacle(x: 2, y: 0.21, reset: true)
        let heated = try advance(19)
        engine.hideObstacle()
        let convection = try advance(71)
        let warm = convection.filter { $0.heat > 30 }
        let rise = mean(warm.map { $0.position.y }) - mean(heated.filter { $0.heat > 30 }.map { $0.position.y })
        let vertical = mean(warm.map { $0.velocity.y })
        print("Warm plume rise", rise, "vertical speed", vertical)
        precondition(rise > 0.04 && vertical > 0.05 && convection.allSatisfy { $0.phase == 0 },
                     "Expected convection below the boiling point")
        try snapshot("convection")
        print("Water thermal and fracture checks passed")
    }

    private static func terrainTest(directory: URL?) throws {
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let engine = WaterSimulationEngine()
        func resize(_ width: Int, _ height: Int) -> MTLRenderPassDescriptor {
            engine.resizeDrawable(to: CGSize(width: width, height: height))
            return renderPass(device: engine.device, width: width, height: height)
        }
        var pass = resize(960, 600)
        engine.particleCountTarget = 32_000
        engine.resetToRiver()
        engine.isPaused = true
        let domain = engine.uniforms.domainSize
        let waterCount = UInt32(ParticleCountPolicy.round(32_000))
        func advance(_ frames: Int) throws {
            for _ in 0..<frames { try draw(engine, pass) }
            precondition(engine.uniforms.numParticles == waterCount, "Terrain changed the water count")
        }
        typealias Column = SIMD4<Float> // Bed, suspended sediment, wetness, velocity.
        func columns() throws -> [Column] {
            let n = Int(engine.uniforms.terrainCount)
            guard n > 1, let buffer = engine.terrainBuffer else { fatalError("Missing riverbed") }
            let bed: [Column] = try readBuffer(engine, buffer, count: n)
            precondition(bed.allSatisfy {
                $0.x >= 0 && $0.x <= domain.y && $0.y >= 0 && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite
            }, "Invalid terrain column")
            return bed
        }
        func mass(_ bed: [Column]) -> Double {
            bed.reduce(0.0) { $0 + Double($1.x) + Double($1.y) }
        }
        func floorHeight(_ x: Float, _ bed: [Column]) -> Float {
            let u = x * Float(bed.count) / engine.uniforms.domainSize.x - 0.5
            let cell = min(max(Int(u), 0), bed.count - 2)
            let fraction = min(1, max(0, u - Float(cell)))
            return bed[cell].x * (1 - fraction) + bed[cell + 1].x * fraction
        }
        func checkFloor(_ bed: [Column]) throws {
            let particles = try readParticles(engine)
            precondition(particles.allSatisfy {
                $0.position.y + 0.0001 >= floorHeight($0.position.x, bed) + engine.uniforms.particleRadius
            }, "Water penetrated the terrain")
            if let buffer = engine.sandBuffer {
                let grains: [SandGrain] = try readBuffer(engine, buffer, count: engine.sandCount)
                precondition(grains.allSatisfy {
                    $0.position.y + 0.0001 >= floorHeight($0.position.x, bed) + $0.radius
                }, "Sand penetrated the terrain")
            }
        }
        func snapshot(_ name: String) throws {
            guard let directory else { return }
            _ = try inspectFrame(pass.colorAttachments[0].texture!, queue: engine.commandQueue,
                                 output: directory.appendingPathComponent("river-\(name).png"))
        }

        try advance(1)
        let start = try columns()
        let total = mass(start)
        precondition(total > 0)
        try snapshot("0")
        engine.isPaused = false
        var loss: Float = 0, gain: Float = 0, load: Float = 0
        var previous = 0
        for frame in [15, 30, 60, 120, 240, 360] {
            try advance(frame - previous)
            previous = frame
            let bed = try columns()
            precondition(bed.count == start.count)
            for i in bed.indices {
                loss = max(loss, start[i].x - bed[i].x)
                load = max(load, bed[i].y)
                if i >= bed.count / 2 { gain = max(gain, bed[i].x - start[i].x) }
            }
            // Column width is constant, so it cancels from the relative mass error.
            let error = abs(mass(bed) - total) / total
            try checkFloor(bed)
            print("River", frame, "peak erosion", loss, "suspension", load, "downstream gain", gain, "mass error", error)
            precondition(error < 0.0001, "Sediment mass drifted")
            try snapshot(String(frame))
        }
        precondition(loss > 0.002 && load > 0.0001 && gain > 0.001, "Expected erosion, transport and downstream deposits")
        inspectParticles(try readParticles(engine), uniforms: engine.uniforms, frame: previous, scene: "river")

        engine.isPaused = true
        engine.resetSimulation()
        try advance(1)
        let restarted = try columns()
        precondition(restarted == start, "Restart did not restore River")
        engine.settings.erosionRate = 0
        engine.isPaused = false
        try advance(90)
        let fixed = try columns()
        precondition(fixed.elementsEqual(start) { $0.x == $1.x }, "Zero erosion rate moved the bed")

        // Bed contact must also work when the particle neighbor lists are disabled.
        let saved = engine.settings
        engine.settings.separateParticles = false
        engine.settings.useHydrogenMod = false
        engine.settings.surfaceTension = 0
        try advance(12)
        try checkFloor(fixed)
        engine.settings = saved

        // Pour grains below the surface, then lift them with a paused stroke.
        engine.settings.interactionMode = 6
        engine.setObstacle(x: 0.71 * domain.x, y: 0.04 * domain.y, reset: true)
        try advance(4)
        engine.hideObstacle()
        precondition(engine.sandCount > 0)
        try checkFloor(fixed)

        // Deliver both endpoints and mouse-up before a single paused redraw.
        engine.isPaused = true
        engine.settings.interactionMode = 7
        let time = engine.uniforms.time
        func stroke(_ height: Float, carve: Bool) throws {
            engine.setObstacle(x: 0.60 * domain.x, y: height, reset: true, invertTerrain: carve)
            engine.setObstacle(x: 0.82 * domain.x, y: height, reset: false, invertTerrain: carve)
            engine.hideObstacle()
            try advance(1)
            let bed = try columns()
            try checkFloor(bed)
            let middle = bed[(bed.count * 64 / 100)...(bed.count * 78 / 100)]
            precondition(middle.allSatisfy { abs($0.x - height) < 0.05 * domain.y }, "Gap in terrain stroke")
            precondition(engine.uniforms.time == time, "Editing resumed the simulation")
        }
        try stroke(0.62 * domain.y, carve: false)
        try snapshot("raised")
        try stroke(0.12 * domain.y, carve: true)
        try snapshot("carved")
        pass = resize(800, 640)
        try advance(1)
        let resized = try columns()
        precondition(abs(resized[resized.count * 71 / 100].x - 0.12 * domain.y) < 0.05 * domain.y,
                     "Resizing misplaced the carved channel")
        let water = try readParticles(engine)
        engine.clearTerrain()
        try advance(1)
        let afterClear = try readParticles(engine)
        precondition(engine.uniforms.terrainCount == 0 && sameState(water, afterClear), "Clear terrain changed water")
        print("Water terrain passed, water", waterCount, "columns", start.count)
    }

    private static func sandTest() throws {
        let engine = WaterSimulationEngine()
        func resize(_ width: Int, _ height: Int) -> MTLRenderPassDescriptor {
            engine.resizeDrawable(to: CGSize(width: width, height: height))
            return renderPass(device: engine.device, width: width, height: height)
        }
        var pass = resize(432, 864)
        let domain = engine.uniforms.domainSize
        var waterCount = 16_384
        engine.particleCountTarget = Float(waterCount)
        engine.settings.interactionMode = 6
        engine.settings.sandFriction = 0.8
        engine.isPaused = false
        // Start with a flat pool so the sand enters calm water, without a dam-break wave.
        engine.setEditableRegion(min: SIMD2(repeating: 0.01), max: domain * SIMD2(0.995, 0.45))
        engine.resetSimulation()

        func advance(_ frames: Int) throws {
            for _ in 0..<frames {
                try draw(engine, pass)
                precondition(engine.uniforms.numParticles == UInt32(waterCount), "Sand changed the water count")
                precondition((0...engine.sandLimit).contains(engine.sandCount), "Sand count outside budget")
            }
        }
        func grains() throws -> [SandGrain] {
            guard engine.sandCount > 0, let buffer = engine.sandBuffer else { fatalError("Missing sand") }
            let result: [SandGrain] = try readBuffer(engine, buffer, count: engine.sandCount)
            for g in result {
                precondition(all(g.position .>= .zero) && all(g.position .<= engine.uniforms.domainSize)
                             && length(g.velocity).isFinite && g.radius.isFinite && g.radius > 0
                             && g.wetness.isFinite && g.support.isFinite && g.seed.isFinite, "Invalid sand grain")
            }
            return result
        }
        func mean(_ grains: [SandGrain], _ value: (SandGrain) -> Float) -> Float {
            grains.reduce(Float.zero) { $0 + value($1) } / Float(grains.count)
        }
        func waterHeight(_ particles: [Particle]) -> Float {
            particles.reduce(Float.zero) { $0 + $1.position.y } / Float(particles.count)
        }

        // Use the same elapsed simulation time for the water-only reference.
        try advance(90 + 24 + 240 + 30)
        let water = try readParticles(engine)
        precondition(engine.sandCount == 0, "Selecting Sand poured without contact")
        engine.resetSimulation()
        try advance(90)
        engine.settings.sandRate = 0.5
        engine.setObstacle(x: domain.x * 0.5, y: domain.y * 0.31, reset: true)
        try advance(12)
        let first = try grains()
        engine.settings.sandRate = 1.5
        try advance(12)
        let poured = try grains()
        precondition(poured.count - first.count > 2 * first.count, "Pour rate did not increase")
        precondition(zip(first, poured).allSatisfy { $0.seed == $1.seed }, "Pour replaced existing grains")
        precondition(mean(poured) { $0.wetness } > 0.1, "Underwater grains never contacted water")
        engine.isPaused = true
        try advance(3)
        let paused = try grains()
        precondition(paused.elementsEqual(poured) {
            $0.position == $1.position && $0.velocity == $1.velocity && $0.wetness == $1.wetness
                && $0.support == $1.support && $0.radius == $1.radius && $0.seed == $1.seed
        }, "Pause advanced sand or emitted new grains")
        engine.hideObstacle()
        engine.isPaused = false

        try advance(240)
        let resting = try grains()
        try advance(30)
        let pile = try grains()
        precondition(resting.count == poured.count && pile.count == poured.count, "Lost grains during settling")
        let radius = mean(pile) { $0.radius }
        let fall = mean(poured) { $0.position.y } - mean(pile) { $0.position.y }
        let drift = zip(resting, pile).reduce(Float.zero) { $0 + distance($1.0.position, $1.1.position) } / Float(pile.count)
        // Compare the middle and outer thirds by horizontal distance from the pile's center.
        // A single layer or a uniform slab would have nearly equal heights in both regions.
        let center = mean(pile) { $0.position.x }
        let byDistance = pile.sorted { abs($0.position.x - center) < abs($1.position.x - center) }
        let core = mean(Array(byDistance.prefix(pile.count / 3))) { $0.position.y }
        let edge = mean(Array(byDistance.suffix(pile.count / 3))) { $0.position.y }
        let settledWater = try readParticles(engine)
        let rise = waterHeight(settledWater) - waterHeight(water)
        print("sand", pile.count, "fall", fall, "core", core, "edge", edge, "radius", radius,
              "settled drift", drift, "water mean height change", rise)
        precondition(fall > domain.y * 0.12 && pile.contains { $0.position.y < 1.5 * $0.radius },
                     "Grains did not sink to the floor")
        precondition(core > 3 * radius && core > edge + radius, "Grains failed to form a mound")
        precondition(drift < 2 * radius, "Mound continued moving after settling")
        precondition(zip(water, settledWater).allSatisfy { $0.seed == $1.seed && length($1.velocity).isFinite },
                     "Pouring damaged the water particles")
        precondition(rise > 0, "The submerged mound displaced no water")

        engine.isPaused = true
        for mode in RenderMode.allCases {
            engine.settings.renderMode = mode
            try advance(1)
            _ = try inspectFrame(pass.colorAttachments[0].texture!, queue: engine.commandQueue, output: nil, expectSand: true)
        }
        engine.settings.renderMode = .liquid
        engine.isPaused = false
        engine.settings.interactionMode = 2
        engine.settings.interactionStrength = 1.5
        engine.setObstacle(x: center, y: 0, reset: true)
        try advance(10)
        engine.hideObstacle()
        let pushed = try grains()
        let moved = zip(pile, pushed).filter { distance($0.position, $1.position) > 2 * radius }.count
        precondition(pushed.count == pile.count && moved > pile.count / 10, "Push did not disturb the bed")

        engine.isPaused = true
        pass = resize(640, 480)
        try advance(1)
        let resized = try grains()
        let scale = engine.uniforms.domainSize / domain
        precondition(resized.elementsEqual(pushed) {
            $0.seed == $1.seed && distance($0.position, $1.position * scale) < 2 * $0.radius
                && abs($0.radius - $1.radius * sqrt(scale.x * scale.y)) < 1e-6
        }, "Resize lost or misplaced sand")
        let beforeClear = try readParticles(engine)
        engine.clearSand()
        try advance(1)
        let afterClear = try readParticles(engine)
        precondition(engine.sandCount == 0 && sameState(beforeClear, afterClear), "Clear sand altered water")
        engine.isPaused = false
        engine.settings.interactionMode = 6
        engine.settings.timeScale = 2
        engine.settings.sandRate = 3
        engine.setQualityMode(.fast)
        engine.setObstacle(x: 0, y: 2.5, reset: true)
        try advance(engine.sandLimit / 60 + 6)
        let full = try grains()
        precondition(full.count == engine.sandLimit, "Pour did not stop at the sand budget")
        engine.applyShakeImpulse()
        pass = resize(432, 864)
        engine.setQualityMode(.ultra)
        try advance(8)
        let rotated = try grains()
        precondition(full.elementsEqual(rotated) { $0.seed == $1.seed }, "Rotation or shake lost grains")
        engine.setObstacle(x: 0.3, y: 1.5, reset: true)
        engine.resetSimulation()
        try advance(1)
        precondition(engine.sandCount == 0, "Restart retained sand or active pour")
        print("Water sand passed, water", waterCount, "grains moved by Push", moved, "pause, resize, clear and restart")

        // The applied water count sets both physical radii, even after the
        // pressure grid reaches its cap. Compare actual GPU-emitted grains.
        engine.settings.timeScale = 1
        engine.settings.sandRate = 1
        engine.setAutomaticQuality()
        var previousRadius = Float.infinity
        for count in [512, 4_096, 39_936, 159_744, 1_000_000] {
            waterCount = count
            engine.particleCountTarget = Float(count)
            engine.resetToHexagonalPool()
            engine.setObstacle(x: 0, y: domain.y, reset: true)
            try advance(2)
            let sample = try grains()
            let waterRadius = engine.uniforms.particleRadius
            let sandRadius = mean(sample) { $0.radius }
            print("water count", count, "water radius", waterRadius, "mean grain radius", sandRadius)
            precondition(sample.allSatisfy { (0.91...1.09).contains($0.radius / waterRadius) },
                         "Sand size diverged from Water")
            precondition(sandRadius < previousRadius, "Increasing water count did not shrink grains")
            previousRadius = sandRadius
        }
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
                precondition(particle.phase == 0 || particle.phase == 1 || particle.phase == 2 || particle.phase == 3)
            }
            return particles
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

        // Isolate the bond force on identical, initially stationary pools.
        let saved = engine.settings
        engine.settings.surfaceTension = 0
        engine.settings.compensateDrift = false
        func bondSpeed(_ temperature: Float, _ strength: Float) throws -> Float {
            engine.settings.temperature = temperature
            engine.settings.useHydrogenMod = strength > 0
            engine.settings.hydrogenStrength = strength
            engine.resetToHexagonalPool()
            let sample = try advance(1)
            return sample.reduce(Float.zero) { $0 + length($1.velocity) } / Float(sample.count)
        }
        let off = try bondSpeed(10, 0)
        let warm = try bondSpeed(90, 1)
        let cold = try bondSpeed(10, 1)
        let strong = try bondSpeed(10, 1.8)
        print("Bond speeds, off", off, "warm", warm, "cold", cold, "strong", strong)
        precondition(warm > off && cold > warm && strong > cold, "Bond response to heat or strength failed")
        engine.settings.compensateDrift = saved.compensateDrift
        let bonded = try advance(60)
        inspectParticles(bonded, uniforms: engine.uniforms, frame: 61, scene: "bonded")
        engine.settings = saved
        engine.resetToHexagonalPool()
        let frozen = try brush(4, at: center, frames: 24)
        let ice = frozen.filter { $0.phase == 1 }.count
        precondition(ice > 0 && ice < initial.count / 4, "Freeze brush failed to freeze a local region")
        let heated = try brush(5, at: center, frames: 24)
        let bubbles = heated.filter { $0.phase == 3 }.count
        precondition(heated.filter { $0.phase == 1 }.count < ice && bubbles > 0, "Heat brush did not melt and boil")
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
        // Freeze in midair. While gravity is off the block should hold still.
        // After release it should fall, land and retain its width.
        engine.particleCountTarget = 8192
        engine.settings.useGravity = false
        engine.settings.temperature = -30
        engine.resetToHexagonalPool()
        let solid = try advance(8)
        let held = try advance(8)
        precondition(solid.allSatisfy { $0.phase == 1 } && abs(meanY(solid) - meanY(held)) < 0.01)
        engine.settings.useGravity = true
        let falling = try advance(10)
        let landed = try advance(50)
        func width(_ a: [Particle]) -> Float {
            let x = a.map { $0.position.x }
            return x.max()! - x.min()!
        }
        precondition(meanY(falling) < meanY(held) - 0.08 && falling.contains { $0.velocity.y < -0.8 },
                     "Ice did not accelerate under gravity")
        precondition(landed.allSatisfy { $0.phase == 1 } && meanY(landed) < meanY(falling)
                     && abs(width(landed) / width(held) - 1) < 0.08, "Ice lost its shape on impact")
        print("Ice center height", meanY(held), meanY(falling), meanY(landed), "width", width(held), width(landed))

        // Heating melts ice first. Water then stays at the boiling point
        // while absorbing energy, followed by bubbles and rising steam.
        engine.settings.temperature = 110
        let melted = try advance(40)
        precondition(melted.allSatisfy { $0.phase == 0 && $0.heat < 100 })
        let hot = try advance(34)
        precondition(hot.allSatisfy { $0.phase == 0 && $0.heat <= 100 }
                     && hot.contains { $0.heat == 100 }, "Missing boiling plateau")
        let boiling = try advance(100)
        let rising = boiling.filter { $0.phase == 3 }
        let plume = boiling.filter { $0.phase == 2 }
        precondition(boiling.filter { $0.phase == 0 }.count > boiling.count / 2
                     && rising.count > 10 && plume.count > 10 && meanY(plume) > meanY(rising),
                     "Expected bubbles below a steam plume with water still in the tank")
        let steam = try advance(820)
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
              "local ice", ice, "brush bubbles", bubbles, "bath bubbles", rising.count, "steam", plume.count,
              "emitted", poured.count - initial.count,
              "gravity, pause, zero time scale, resume, resize, thermal cycle, random restart and splash")
    }
}
