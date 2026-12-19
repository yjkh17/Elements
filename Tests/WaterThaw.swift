import MetalKit

// Reproduce the Mac Pool thaw under gravity. Skip drawing and keep the frame
// loop on Metal. Read back only at whole simulated seconds of interest.
@main
struct WaterThaw {
    static func main() throws {
        let args = CommandLine.arguments
        let env = ProcessInfo.processInfo.environment
        let duration = args.count > 1 ? Int(args[1]) ?? 0 : 180
        let counts = args.count > 2 ? args.dropFirst(2).map { Int($0) ?? 0 } : [16_384, 196_608]
        let speed = Int(env["WATER_SPEED"] ?? "1") ?? 0
        let quality = env["WATER_QUALITY"] ?? "auto"
        let mode = ParticleLabQualityMode.allCases.first { $0.title.lowercased() == quality }
        guard duration > 0, speed == 1 || speed == 2, quality == "auto" || mode != nil,
              counts.allSatisfy({ (ParticleCountPolicy.minimum...WaterSimulationEngine.maxParticleCount).contains($0) })
        else {
            fputs("Usage: WATER_SPEED=1|2 WATER_QUALITY=auto|fast|balanced|ultra Tests/run-water-thaw.sh [seconds] [counts...]\n", stderr)
            exit(2)
        }
        var midpoints = [Double]()
        for target in counts {
            let midpoint = try autoreleasepool {
                try run(target: target, duration: duration, speed: speed, mode: mode)
            }
            if let midpoint { midpoints.append(midpoint) }
        }
        if midpoints.count == counts.count, midpoints.count > 1 {
            let spread = midpoints.max()! - midpoints.min()!
            print(String(format: "Half-melt time spread %.2fs", spread))
            if mode == nil && counts.allSatisfy({ $0 >= 16_384 }) {
                precondition(spread < 10, "Thaw rate changed materially with particle count")
            }
        }
    }

    private static func run(target: Int, duration: Int, speed: Int, mode: ParticleLabQualityMode?) throws -> Double? {
        let engine = WaterSimulationEngine()
        engine.resizeDrawable(to: CGSize(width: 1280, height: 800))
        engine.particleCountTarget = Float(target)
        engine.settings.temperature = -30
        engine.settings.useGravity = true
        engine.settings.timeScale = Float(speed)
        if let mode { engine.setQualityMode(mode) }
        engine.resetToHexagonalPool()
        let count = Int(engine.uniforms.numParticles)
        let domain = engine.uniforms.domainSize
        let grid = engine.uniforms.gridRes
        let bytes = count * MemoryLayout<Particle>.stride
        let output = engine.device.makeBuffer(length: bytes, options: .storageModeShared)!
        print(engine.device.name, "Pool", count, "particles, target", target, "grid", grid.x, grid.y,
              engine.settings.qualityMode.title, "speed \(speed)×, −30°C for 5s, then +1°C for \(duration)s")

        func wait(_ command: MTLCommandBuffer) throws {
            command.waitUntilCompleted()
            if let error = command.error { throw error }
        }
        func stepSecond() throws {
            // At most two commands in flight. Keep the normal adaptive step
            // logic and check errors on every command, including unsampled ones.
            var previous: MTLCommandBuffer?
            for _ in 0..<(60 / speed) {
                try autoreleasepool {
                    let command = engine.commandQueue.makeCommandBuffer()!
                    engine.encodeFrame(commandBuffer: command, renderPass: nil)
                    command.commit()
                    if let previous { try wait(previous) }
                    previous = command
                }
            }
            if let previous { try wait(previous) }
        }

        func read() throws -> Sample {
            precondition(engine.uniforms.numParticles == count)
            let command = engine.commandQueue.makeCommandBuffer()!
            let blit = command.makeBlitCommandEncoder()!
            blit.copy(from: engine.particleBuffer!, sourceOffset: 0, to: output, destinationOffset: 0, size: bytes)
            blit.endEncoding()
            command.commit()
            try wait(command)
            let pointer = output.contents().bindMemory(to: Particle.self, capacity: count)
            var sample = Sample()
            for p in UnsafeBufferPointer(start: pointer, count: count) {
                let square = Double(length_squared(p.velocity))
                precondition(square.isFinite && p.heat.isFinite && p.foam.isFinite &&
                             all(p.position .>= .zero) && all(p.position .<= domain), "Invalid particle")
                sample.coldest = min(sample.coldest, p.heat)
                sample.centerX += Double(p.position.x) / Double(count)
                if p.phase == 1 {
                    sample.ice += 1
                    sample.pieces[p.foam, default: 0] += 1
                    sample.iceEnergy += square
                    sample.iceHeight += Double(p.position.y)
                } else {
                    precondition(p.phase == 0, "Unexpected vapor during thaw")
                    sample.liquidEnergy += square
                }
            }
            return sample
        }

        let origin = try read().centerX
        for _ in 0..<5 { try stepSecond() }
        let frozen = try read()
        precondition(frozen.ice == count, "Incomplete initial freeze")
        frozen.report(second: 0, count: count, origin: origin)
        engine.settings.temperature = 1
        var firstMelt: Int?
        var maxDrift = abs(frozen.centerX - origin)
        var previous = (time: 0, ice: count)
        var midpoint: Double?
        var fragmented = false
        for second in 1...duration {
            try stepSecond()
            if firstMelt != nil && second % 5 != 0 && second != duration { continue }
            let sample = try read()
            if firstMelt == nil {
                if sample.ice < count { firstMelt = second }
                else { maxDrift = max(maxDrift, abs(sample.centerX - origin)) }
            }
            // Interpolate across the five-second sampling interval. Count
            // substantial fragments while there is still a solid core.
            if midpoint == nil && sample.ice <= count / 2 {
                let step = Double(previous.ice - count / 2) / Double(previous.ice - sample.ice)
                midpoint = Double(previous.time) + step * Double(second - previous.time)
            }
            if sample.ice > count / 10 && sample.largePieces(count) >= 3 { fragmented = true }
            if count >= 16_384 && mode == nil && sample.ice > count * 9 / 10 {
                precondition(sample.pieces.values.max()! > count / 2, "Cold core shattered during gentle thaw")
            }
            previous = (second, sample.ice)
            if second == 1 || second == firstMelt || second % 5 == 0 || second == duration {
                sample.report(second: second, count: count, origin: origin)
            }
            if sample.ice == 0 { break }
        }
        print("Summary", count, "particles, first liquid sample", firstMelt.map { "\($0)s" } ?? "none",
              "peak sampled frozen drift since spawn", String(format: "%.6f", maxDrift),
              "half-melt time", midpoint.map { String(format: "%.2fs", $0) } ?? "not reached")
        if count >= 16_384 && mode == nil {
            precondition(maxDrift < 0.02, "Cold block moved sideways")
            if duration >= 120 {
                precondition(fragmented, "Ice did not shed substantial fragments as it thawed")
                precondition(previous.ice == 0, "Ice remained at the end of the thaw")
            }
        }
        return midpoint
    }

    private struct Sample {
        var ice = 0
        var pieces = [Float: Int]()
        var coldest = Float.infinity
        var centerX = 0.0, iceHeight = 0.0, iceEnergy = 0.0, liquidEnergy = 0.0

        func largePieces(_ count: Int) -> Int {
            pieces.values.filter { $0 * 1000 >= count }.count
        }

        func report(second: Int, count: Int, origin: Double) {
            // Whole-system drift avoids counting asymmetric melting as translation.
            let liquid = count - ice
            let large = largePieces(count)
            let height = ice > 0 ? String(format: "%.4f", iceHeight / Double(ice)) : "—"
            print(String(format: "%4ds  thaw %6.2f%%  ice %d  coldest %6.2f°C  dx %+.5f",
                         second, 100 * Double(liquid) / Double(count), ice, coldest, centerX - origin),
                  " ice y", height, " pieces \(pieces.count) (\(large) ≥0.1%) largest", pieces.values.max() ?? 0,
                  String(format: " RMS speed ice %.5f water %.5f", sqrt(iceEnergy / Double(max(1, ice))),
                         sqrt(liquidEnergy / Double(max(1, liquid)))))
        }
    }
}
