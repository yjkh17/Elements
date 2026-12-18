import Metal
import simd

// Pass the macOS build's default.metallib as the first argument.
@main
struct ParticleSmoke {
    static func main() throws {
        let device = MTLCreateSystemDefaultDevice()!
        let library = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[1]))
        let simulation = try MetalFluidSimulation(device: device, library: library)
        let queue = device.makeCommandQueue()!
        simulation.reset(boxes: [], density: 1)
        precondition(simulation.particleCount == 0)
        for material in [ParticleLabMaterial.fluid, .sand] {
            for target in [40_000, 250_000, 1_000_000] {
                try autoreleasepool {
                    let preset = FluidPreset.blockDrop
                    let density = preset.density(forParticleCount: target, material: material)
                    let start = Date()
                    simulation.reset(boxes: preset.boxes(for: material), density: density,
                                     packing: material == .sand ? .compact : .random)
                    let resetMS = Date().timeIntervalSince(start) * 1000
                    let count = simulation.particleCount
                    precondition(count == preset.estimatedParticleCount(density: density, material: material))
                    precondition(count >= target && count <= 1_000_000)
                    let quality = ParticleLabQualityProfile.profile(for: ParticleLabQualityProfile.automaticMode(for: count), particleCount: count)
                    let frames = target == 40_000 ? 600 : (target == 1_000_000 && material == .fluid ? 240 : 30)
                    var gpuTime = 0.0
                    let center = SIMD3<Float>(20, 8, 10)
                    for frame in 0..<frames {
                        let command = queue.makeCommandBuffer()!
                        simulation.encode(into: command, deltaTime: 1/60, elapsedTime: Float(frame)/60,
                                          flipness: 0.95, transferMode: .hybrid, speed: 1/60,
                                          gravityEnabled: true, gravityVector: [0,-1,0], qualityProfile: quality,
                                          interaction: FluidInteraction(mouseRayOrigin: .zero, mouseRayDirection: [0,0,1],
                                                                        mouseVelocity: .zero, strength: 0),
                                          obstacleCenter: center, obstacleRadius: 3, obstacleVelocity: .zero,
                                          showObstacle: true, materialGranularity: material.granularity, materialFriction: 0.72)
                        command.commit()
                        command.waitUntilCompleted()
                        if let error = command.error { throw error }
                        gpuTime += command.gpuEndTime - command.gpuStartTime
                    }
                    let bytes = count * MemoryLayout<SIMD4<Float>>.stride
                    let output = device.makeBuffer(length: bytes * 2, options: .storageModeShared)!
                    let command = queue.makeCommandBuffer()!
                    let blit = command.makeBlitCommandEncoder()!
                    for (index, source) in [simulation.positionBuffer, simulation.velocityBuffer].enumerated() {
                        blit.copy(from: source, sourceOffset: 0, to: output, destinationOffset: index * bytes, size: bytes)
                    }
                    blit.endEncoding()
                    command.commit()
                    command.waitUntilCompleted()
                    if let error = command.error { throw error }
                    let data = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count * 2)
                    for i in 0..<count {
                        let p = SIMD3(data[i].x, data[i].y, data[i].z)
                        precondition(all(p .>= .zero) && all(p .<= simulation.gridSize))
                        precondition(distance(p, center) >= 2.999 && length(data[count+i]).isFinite)
                    }
                    if material == .fluid && target == 1_000_000 {
                        // Count neighbors closer than half the nominal particle spacing.
                        // The cell width is the cutoff, so only adjacent cells can overlap.
                        let cutoff = pow(preset.boxes.reduce(Float(0)) { $0 + $1.volume } / Float(count), Float(1) / 3) * 0.5
                        let dims = SIMD3<Int>(simulation.gridSize / cutoff) &+ SIMD3(repeating: 3)
                        let plane = dims.x * dims.y
                        var heads = [Int32](repeating: -1, count: plane * dims.z)
                        var next = [Int32](repeating: -1, count: count)
                        var pairs = 0
                        for i in 0..<count {
                            let p = SIMD3(data[i].x, data[i].y, data[i].z)
                            let c = SIMD3<Int>(p / cutoff) &+ SIMD3(repeating: 1)
                            let bin = c.x + c.y * dims.x + c.z * plane
                            for z in -1...1 {
                                for y in -1...1 {
                                    for x in -1...1 {
                                        var j = Int(heads[bin + z * plane + y * dims.x + x])
                                        while j >= 0 {
                                            let q = SIMD3(data[j].x, data[j].y, data[j].z)
                                            if distance_squared(p, q) < cutoff * cutoff { pairs += 1 }
                                            j = Int(next[j])
                                        }
                                    }
                                }
                            }
                            next[i] = heads[bin]
                            heads[bin] = Int32(i)
                        }
                        print("Close pairs", pairs, "cutoff", cutoff)
                        // Before separation this scene had about 310k close pairs.
                        precondition(pairs < count / 10, "Excessive subcell clustering")
                    }
                    print(material, count, frames, "steps, reset ms", Int(resetMS), "GPU ms/step", gpuTime * 1000 / Double(frames))
                }
            }
        }
    }
}
