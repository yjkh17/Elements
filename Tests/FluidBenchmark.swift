import MetalKit

// No NSApplication, window or display link. The MTKView supplies formats only.
@main
struct FluidBenchmark {
    static func main() throws {
        let device = MetalContext.shared.device
        let queue = MetalContext.shared.commandQueue
        let view = MTKView(frame: .zero, device: device)
        view.isPaused = true
        view.depthStencilPixelFormat = .depth32Float
        let renderer = FluidRenderer(device: device, view: view)
        let seconds = Double(CommandLine.arguments.dropFirst().first ?? "30") ?? 30
        let count = Int(CommandLine.arguments.dropFirst(2).first ?? "1000000") ?? 1_000_000
        let preset = FluidPreset.damBreak
        renderer.configure(resetToken: UUID(), gravityEnabled: true, gravityVector: [0,-1,0],
                           viscosity: 0.99, transferMode: .hybrid, renderMode: .surfaceMesh,
                           particleDensity: preset.density(forParticleCount: count), speed: 1/60,
                           isSimulating: true, qualityMode: ParticleLabQualityProfile.automaticMode(for: count),
                           shadowsEnabled: true, ambientOcclusionEnabled: true, preset: preset,
                           showObstacle: false, orbitObstacle: false, obstacleRadius: 3.5,
                           material: .fluid, materialFriction: 0, swipePushForce: 1)
        precondition(renderer.hasSurfaceRenderer && renderer.particleCount >= count)
        let width = 2048, height = 1584
        func target(_ format: MTLPixelFormat) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.storageMode = .private
            d.usage = .renderTarget
            return device.makeTexture(descriptor: d)!
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target(view.colorPixelFormat)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = target(view.depthStencilPixelFormat)
        pass.depthAttachment.loadAction = .clear
        print(device.name, renderer.particleCount, width, height)
        func frame() throws -> Double {
            try autoreleasepool {
                let buffer = queue.makeCommandBuffer()!
                let size = CGSize(width: width, height: height)
                precondition(renderer.encodeFrame(drawableSize: size, descriptor: pass, commandBuffer: buffer))
                buffer.commit()
                buffer.waitUntilCompleted()
                if let error = buffer.error { throw error }
                return (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            }
        }
        for _ in 0..<30 { _ = try frame() }
        var times = [Double]()
        let start = CACurrentMediaTime()
        var checkpoint = start
        var previous = 0
        repeat {
            times.append(try frame())
            let now = CACurrentMediaTime()
            if now - checkpoint >= 10 {
                print("elapsed", Int(now-start), "fps", Double(times.count-previous)/(now-checkpoint),
                      "Metal bytes", device.currentAllocatedSize)
                checkpoint = now
                previous = times.count
            }
        } while CACurrentMediaTime() - start < seconds
        let elapsed = CACurrentMediaTime() - start
        // Check the final BGRA frame outside the timing window. A clear or
        // background-only frame would make a misleadingly fast benchmark.
        let bytes = width * height * 4
        let pixels = device.makeBuffer(length: bytes, options: .storageModeShared)!
        let copy = queue.makeCommandBuffer()!
        let blit = copy.makeBlitCommandEncoder()!
        blit.copy(from: pass.colorAttachments[0].texture!, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: pixels, destinationOffset: 0, destinationBytesPerRow: width * 4,
                  destinationBytesPerImage: bytes)
        blit.endEncoding()
        copy.commit()
        copy.waitUntilCompleted()
        if let error = copy.error { throw error }
        let bgra = pixels.contents().bindMemory(to: UInt8.self, capacity: bytes)
        var blue = 0
        for i in stride(from: 0, to: bytes, by: 4) {
            if Int(bgra[i]) - Int(bgra[i + 2]) > 24 { blue += 1 }
        }
        print("Blue surface pixels", blue)
        precondition(blue > 1000, "Missing visible fluid surface")
        times.sort()
        print(times.count, "frames in", elapsed, "seconds, offscreen FPS", Double(times.count)/elapsed,
              "GPU ms median", times[times.count/2], "p95", times[times.count*95/100], "max", times.last!)
        if count == 1_000_000 { try renderer.checkGap() }
    }
}
