
// Compiled in the same file as WaterSimulationEngine by run-water-pressure.sh.
// Measure physical divergence (1/s) on the GPU's actual wet cells. Disable
// volume compensation because its desired divergence is deliberately nonzero.
@main
private enum WaterPressure {
    static func main() throws {
        let engine = WaterSimulationEngine()
        engine.particleCountTarget = 8192
        engine.settings.compensateDrift = false
        engine.settings.interactionMode = 0
        for mode in ParticleLabQualityMode.allCases {
            engine.setQualityMode(mode)
            engine.resetToDamBreak()
            engine.applyShakeImpulse()
            for i in 0..<5 {
                try engine.checkProjection(movingBody: false, iteration: i)
            }
            try engine.checkLocalRelaxation()
            engine.resetToHexagonalPool()
            engine.setObstacle(x: 2.25, y: 1.2, reset: true)
            engine.uniforms.obstacleVel = SIMD2(1.25, -0.75)
            engine.applyShakeImpulse()
            try engine.checkProjection(movingBody: true, iteration: 0)
        }
    }
}

extension WaterSimulationEngine {
    // Reuse actual coarse equations, with a one-cell halo. An odd width puts
    // the final red or black lane outside the domain on alternating rows.
    fileprivate func checkLocalRelaxation() throws {
        guard let level = levels.first(where: { $0.localBytes > 0 && $0.size.x % 2 == 1 }) else {
            preconditionFailure("Expected an odd-width coarse grid that fits one threadgroup")
        }
        var size = level.size
        var sweeps: UInt32 = 8
        let command = commandQueue.makeCommandBuffer()!
        let copy = command.makeBlitCommandEncoder()!
        func snapshot() -> MTLBuffer {
            let result = device.makeBuffer(length: level.pressure.length, options: .storageModeShared)!
            copy.copy(from: level.pressure, sourceOffset: 0, to: result, destinationOffset: 0, size: result.length)
            return result
        }
        let reference = snapshot(), local = snapshot()
        copy.endEncoding()
        let encoder = command.makeComputeCommandEncoder()!
        encoder.setBytes(&size, length: 8, index: 0)
        encoder.setBuffer(level.equations, offset: 0, index: 1)
        encoder.setBuffer(reference, offset: 0, index: 2)
        encoder.setComputePipelineState(gpu.relax)
        for pass in 0..<(2 * sweeps) {
            var parity = pass % 2
            encoder.setBytes(&parity, length: 4, index: 3)
            encoder.dispatchThreads(MTLSize(width: Int((size.x + 1) / 2), height: Int(size.y), depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 32, height: 4, depth: 1))
        }
        encoder.setComputePipelineState(gpu.relaxLocal)
        encoder.setBuffer(local, offset: 0, index: 2)
        encoder.setBytes(&sweeps, length: 4, index: 3)
        encoder.setThreadgroupMemoryLength(level.localBytes, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: level.pairCount, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let a = reference.contents().assumingMemoryBound(to: Float.self)
        let b = local.contents().assumingMemoryBound(to: Float.self)
        defer { withExtendedLifetime((reference, local)) {} }
        for i in 0..<level.paddedCount {
            precondition(abs(a[i] - b[i]) <= 1e-6 * max(1, abs(a[i])), "Pressure mismatch at cell \(i)")
        }
        print(settings.qualityMode.title, "local pressure matched serial passes", size.x, size.y)
    }

    fileprivate func checkProjection(movingBody: Bool, iteration: Int) throws {
        var step = uniforms
        step.dt /= Float(subSteps)
        let command = commandQueue.makeCommandBuffer()!
        integrate(command, step: &step)

        // The grid deposits are unchanged after scatter. Replay just the force
        // kernel into a separate buffer to recover velocities before projection.
        let grid = grid!, faces = faces!
        let before = device.makeBuffer(length: faces.length, options: .storageModeShared)!
        let encoder = command.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(gpu.forces)
        encoder.setBytes(&step, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setBuffer(grid, offset: 0, index: 1)
        encoder.setBuffer(before, offset: 0, index: 2)
        encoder.dispatchLinear(count: levels[0].paddedCount, pipeline: gpu.forces)
        encoder.endEncoding()

        let copy = command.makeBlitCommandEncoder()!
        func readback(_ source: MTLBuffer) -> MTLBuffer {
            let buffer = device.makeBuffer(length: source.length, options: .storageModeShared)!
            copy.copy(from: source, sourceOffset: 0, to: buffer, destinationOffset: 0, size: source.length)
            return buffer
        }
        let after = readback(faces), cells = readback(grid)
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }

        let nx = Int(step.gridRes.x), ny = Int(step.gridRes.y), stride = nx + 2
        let metric = SIMD2<Float>(step.gridRes) / step.domainSize
        let input = before.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        let output = after.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        // Shaders.metal Cell ends with the kind bitmask (water=1, ice=2, body=4).
        let data = cells.contents().assumingMemoryBound(to: UInt32.self)
        precondition(cells.length == levels[0].paddedCount * 24)
        defer { withExtendedLifetime((before, after, cells)) {} }
        func kind(_ index: Int) -> UInt32 { data[6 * index + 5] }
        func squaredDivergence(_ v: UnsafeMutablePointer<SIMD4<Float>>, _ i: Int) -> Double {
            let du = (v[i + 1].x - v[i].x) * metric.x
            let dv = (v[i + stride].y - v[i].y) * metric.y
            let div = Double(du + dv)
            return div * div
        }
        var initial = 0.0, final = 0.0
        var wet = 0, walls = 0, body = 0, air = 0
        for y in 1...ny {
            for x in 1...nx {
                let i = y * stride + x
                guard kind(i) == 1 else { continue }
                wet += 1
                initial += squaredDivergence(input, i)
                final += squaredDivergence(output, i)
                for (j, axis) in [(i-1, 0), (i+1, 0), (i-stride, 1), (i+stride, 1)] {
                    let mask = kind(j)
                    if mask == 0 { air += 1 }
                    if mask < 2 { continue }
                    let moving = mask & 4 != 0
                    if moving { body += 1 } else { walls += 1 }
                    let expected: Float = moving ? step.obstacleVel[axis] : 0
                    precondition(abs(output[max(i,j)][axis] - expected) < 1e-6, "Solid face leaked")
                }
            }
        }
        precondition(wet > 500 && air > 0 && (movingBody ? body > 0 : walls > 0), "Missing test boundary")
        let pre = sqrt(initial / Double(wet)), post = sqrt(final / Double(wet))
        print(settings.qualityMode.title, movingBody ? "moving body" : "dam", nx, ny,
              "wet", wet, "walls", walls, "body", body, "RMS divergence (1/s)", pre, "->", post)
        precondition(pre.isFinite && post.isFinite)
        if iteration == 0 {
            precondition(pre > 1 && post < pre * 0.60, "Insufficient divergence reduction")
        } else {
            precondition(post < 6, "Divergence grew during successive pressure solves")
        }
    }
}
