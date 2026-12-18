import Foundation
import Metal
import simd

enum ParticleLabDimension {
    case twoD
    case threeD
}

struct ParticleCountPolicy {
    static let sharedMaximum = 1_000_000
    static let minimum = 512
    static let sliderStep = 512

    let defaultCount: Int
    let maximumCount: Int

    init(defaultCount: Int, maximumCount: Int = Self.sharedMaximum) {
        self.defaultCount = Self.round(defaultCount, maximumCount: maximumCount)
        self.maximumCount = max(Self.minimum, maximumCount)
    }

    func rounded(_ value: Float) -> Int {
        Self.round(Int(value.rounded()), maximumCount: maximumCount)
    }

    static func round(_ count: Int, maximumCount: Int = sharedMaximum) -> Int {
        let limit = max(minimum, maximumCount)
        guard count < limit else { return limit }
        let clamped = max(count, minimum)
        return min(limit, Int((Float(clamped) / Float(sliderStep)).rounded()) * sliderStep)
    }
}

struct ParticleLabDescriptor {
    let dimension: ParticleLabDimension
    let particlePolicy: ParticleCountPolicy
}

struct ParticleLabResetPolicy {
    static func automaticQualityMode(forParticleCount particleCount: Int) -> ParticleLabQualityMode {
        ParticleLabQualityProfile.automaticMode(for: particleCount)
    }
}

struct ParticleLabPerformanceStats {
    var framesPerSecond: Double = 0
}

enum ParticleLabQualityMode: String, CaseIterable, Identifiable {
    case fast = "Fast"
    case balanced = "Balanced"
    case ultra = "Ultra"

    var id: Self { self }

    var title: String { rawValue }

    var icon: String {
        switch self {
        case .fast: "bolt.fill"
        case .balanced: "slider.horizontal.3"
        case .ultra: "sparkles"
        }
    }
}

struct ParticleLabQualityProfile {
    let mode: ParticleLabQualityMode
    let densityUpdateInterval: Int
    let particleSeparationPasses: Int
    let pressureIterations2D: Int
    let pressureIterations3D: Int
    let spatialSortInterval: Int

    static func profile(for mode: ParticleLabQualityMode, particleCount: Int) -> Self {
        switch mode {
        case .fast:
            ParticleLabQualityProfile(
                mode: mode,
                densityUpdateInterval: particleCount >= 200_000 ? 3 : 2,
                particleSeparationPasses: 1,
                pressureIterations2D: particleCount >= 200_000 ? 10 : 15,
                pressureIterations3D: particleCount >= 200_000 ? 24 : 30,
                spatialSortInterval: particleCount >= 200_000 ? 300 : 180
            )
        case .balanced:
            ParticleLabQualityProfile(
                mode: mode,
                densityUpdateInterval: particleCount >= 200_000 ? 2 : 1,
                particleSeparationPasses: particleCount >= 200_000 ? 1 : 2,
                pressureIterations2D: particleCount >= 200_000 ? 18 : 28,
                pressureIterations3D: particleCount >= 200_000 ? 30 : 35,
                spatialSortInterval: particleCount >= 200_000 ? 240 : 120
            )
        case .ultra:
            ParticleLabQualityProfile(
                mode: mode,
                densityUpdateInterval: 1,
                particleSeparationPasses: 3,
                pressureIterations2D: 40,
                pressureIterations3D: 40,
                spatialSortInterval: particleCount >= 200_000 ? 180 : 60
            )
        }
    }

    static func automaticMode(for particleCount: Int) -> ParticleLabQualityMode {
        if particleCount >= 250_000 { return .fast }
        if particleCount >= 80_000 { return .balanced }
        return .ultra
    }
}

struct ParticleLabRandomGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func nextFloat() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let value = UInt32(truncatingIfNeeded: state >> 32)
        return Float(value) / Float(UInt32.max)
    }

    mutating func nextFloat(in range: Range<Float>) -> Float {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextFloat()
    }

    mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextFloat()
    }
}

struct ParticleSpawnRegion2D {
    var min: SIMD2<Float>
    var max: SIMD2<Float>

    var size: SIMD2<Float> {
        max - min
    }

    var area: Float {
        let regionSize = size
        return Swift.max(regionSize.x, 0) * Swift.max(regionSize.y, 0)
    }
}

struct ParticleSpawnRegion3D {
    var min: SIMD3<Float>
    var max: SIMD3<Float>

    var volume: Float {
        let size = max - min
        return Swift.max(size.x, 0) * Swift.max(size.y, 0) * Swift.max(size.z, 0)
    }
}

struct ParticleSpawnSample3D {
    var position: SIMD3<Float>
    var direction: SIMD3<Float>
    var seed: Float
}

enum ParticleSpawn2D {
    static func hexSpacing(for area: Float, targetCount: Int, minimumSpacing: Float) -> Float {
        let hexPackingAreaScale = sqrt(Float(3.0)) / 2.0
        let target = max(Float(targetCount), 1.0)
        return sqrt(max(area, minimumSpacing * minimumSpacing) / (target * hexPackingAreaScale))
    }

    static func hexagonalPositions(in region: ParticleSpawnRegion2D, targetCount: Int, minimumSpacing: Float) -> (positions: [SIMD2<Float>], spacing: Float) {
        let spacing = hexSpacing(for: region.area, targetCount: targetCount, minimumSpacing: minimumSpacing)
        let rowSpacing = spacing * (sqrt(3.0) / 2.0)
        let regionSize = region.size
        let columns = max(Int(floor(regionSize.x / spacing)), 0)
        let rows = max(Int(floor(regionSize.y / rowSpacing)), 0)

        var positions: [SIMD2<Float>] = []
        positions.reserveCapacity(targetCount)

        for row in 0..<rows {
            for column in 0..<columns {
                if positions.count >= targetCount { break }
                let offsetX = row % 2 == 0 ? Float(0) : spacing * 0.5
                let position = SIMD2<Float>(
                    region.min.x + spacing * Float(column) + offsetX,
                    region.min.y + rowSpacing * Float(row)
                )
                guard position.x <= region.max.x, position.y <= region.max.y else { continue }
                positions.append(position)
            }
        }

        return (positions, spacing)
    }

    static func randomPositions(in region: ParticleSpawnRegion2D, targetCount: Int, seed: UInt64) -> [SIMD2<Float>] {
        var generator = ParticleLabRandomGenerator(seed: seed)
        var positions: [SIMD2<Float>] = []
        positions.reserveCapacity(targetCount)

        for _ in 0..<targetCount {
            positions.append(
                SIMD2<Float>(
                    generator.nextFloat(in: region.min.x..<region.max.x),
                    generator.nextFloat(in: region.min.y..<region.max.y)
                )
            )
        }

        return positions
    }
}

enum ParticleSpawn3D {
    static func compactSamples(in regions: [ParticleSpawnRegion3D], targetCount: Int, seed: UInt64) -> [ParticleSpawnSample3D] {
        guard targetCount > 0, !regions.isEmpty else { return [] }

        let totalVolume = regions.reduce(Float(0)) { $0 + $1.volume }
        guard totalVolume > 0 else { return [] }

        var samples: [ParticleSpawnSample3D] = []
        samples.reserveCapacity(targetCount)

        var generator = ParticleLabRandomGenerator(seed: seed)
        var created = 0
        for (regionIndex, region) in regions.enumerated() {
            let regionCount: Int
            if regionIndex == regions.count - 1 {
                regionCount = targetCount - created
            } else {
                regionCount = Int(floor(Float(targetCount) * region.volume / totalVolume))
            }
            guard regionCount > 0 else { continue }

            let size = region.max - region.min
            let cellVolume = max(region.volume / Float(regionCount), 0.000001)
            let spacing = pow(cellVolume / 0.78, 1.0 / 3.0)
            let ySpacing = spacing * 0.82
            let zSpacing = spacing * 0.88
            let columns = max(Int(floor(size.x / spacing)), 1)
            let layers = max(Int(floor(size.z / zSpacing)), 1)
            let rows = max(Int(ceil(Float(regionCount) / Float(columns * layers))), 1)
            let usedWidth = Float(columns - 1) * spacing
            let usedDepth = Float(layers - 1) * zSpacing
            let usedHeight = Float(rows - 1) * ySpacing
            let origin = SIMD3<Float>(
                region.min.x + max(size.x - usedWidth, 0) * 0.5,
                region.min.y + max(size.y - usedHeight, 0) * 0.5,
                region.min.z + max(size.z - usedDepth, 0) * 0.5
            )

            var localIndex = 0
            for row in 0..<rows {
                for layer in 0..<layers {
                    for column in 0..<columns {
                        guard localIndex < regionCount else { break }
                        let staggerX = ((row + layer).isMultiple(of: 2) ? Float(0) : spacing * 0.5)
                        let staggerZ = row.isMultiple(of: 2) ? Float(0) : zSpacing * 0.5
                        let position = SIMD3<Float>(
                            min(origin.x + Float(column) * spacing + staggerX, region.max.x),
                            min(origin.y + Float(row) * ySpacing, region.max.y),
                            min(origin.z + Float(layer) * zSpacing + staggerZ, region.max.z)
                        )
                        let seedValue = Float((created + localIndex + Int(seed % 997)) % 997) / 997.0
                        samples.append(ParticleSpawnSample3D(
                            position: position,
                            direction: randomUnitVector(generator: &generator),
                            seed: seedValue
                        ))
                        localIndex += 1
                    }
                }
            }

            created += regionCount
        }

        return samples
    }

    static func randomSamples(in regions: [ParticleSpawnRegion3D], targetCount: Int, seed: UInt64) -> [ParticleSpawnSample3D] {
        guard targetCount > 0, !regions.isEmpty else { return [] }

        let totalVolume = regions.reduce(Float(0)) { $0 + $1.volume }
        guard totalVolume > 0 else { return [] }

        var generator = ParticleLabRandomGenerator(seed: seed)
        var samples: [ParticleSpawnSample3D] = []
        samples.reserveCapacity(targetCount)

        var created = 0
        for (regionIndex, region) in regions.enumerated() {
            let regionCount: Int
            if regionIndex == regions.count - 1 {
                regionCount = targetCount - created
            } else {
                regionCount = Int(floor(Float(targetCount) * region.volume / totalVolume))
            }

            for localIndex in 0..<regionCount {
                let position = SIMD3<Float>(
                    generator.nextFloat(in: region.min.x..<region.max.x),
                    generator.nextFloat(in: region.min.y..<region.max.y),
                    generator.nextFloat(in: region.min.z..<region.max.z)
                )
                let direction = randomUnitVector(generator: &generator)
                let seedValue: Float
                if regions.count == 2 && regionIndex == 0 {
                    seedValue = Float((created + localIndex) % 499) / 1000.0
                } else if regions.count == 2 && regionIndex == 1 {
                    seedValue = 0.5 + Float((created + localIndex) % 499) / 1000.0
                } else {
                    seedValue = Float((created + localIndex) % 997) / 997.0
                }
                samples.append(ParticleSpawnSample3D(position: position, direction: direction, seed: seedValue))
            }

            created += regionCount
        }

        return samples
    }

    static func randomUnitVector(generator: inout ParticleLabRandomGenerator) -> SIMD3<Float> {
        let theta = generator.nextFloat(in: 0..<(2 * Float.pi))
        let u = generator.nextFloat(in: -1...1)
        let radius = sqrt(max(0, 1 - u * u))
        return SIMD3<Float>(radius * cos(theta), radius * sin(theta), u)
    }
}

extension MTLDevice {
    func makePrivateBuffer<T>(copying values: [T], commandQueue: MTLCommandQueue) -> MTLBuffer {
        let byteCount = values.count * MemoryLayout<T>.stride
        guard let destination = makeBuffer(length: max(byteCount, 1), options: [.storageModePrivate]) else {
            fatalError("Unable to allocate private Metal buffer.")
        }
        guard byteCount > 0 else { return destination }
        guard let staging = values.withUnsafeBytes({ rawBuffer in
            rawBuffer.baseAddress.map {
                makeBuffer(bytes: $0, length: byteCount, options: [.storageModeShared])
            } ?? nil
        }),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeBlitCommandEncoder() else {
            fatalError("Unable to upload Metal buffer.")
        }
        encoder.copy(from: staging, sourceOffset: 0, to: destination, destinationOffset: 0, size: byteCount)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return destination
    }

    func upload<T>(_ values: [T], to buffers: [MTLBuffer?], commandQueue: MTLCommandQueue) {
        let byteCount = values.count * MemoryLayout<T>.stride
        guard byteCount > 0,
              let staging = values.withUnsafeBytes({ rawBuffer in
                  rawBuffer.baseAddress.map {
                      makeBuffer(bytes: $0, length: byteCount, options: [.storageModeShared])
                  } ?? nil
              }),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeBlitCommandEncoder() else {
            return
        }

        for buffer in buffers {
            guard let buffer else { continue }
            encoder.copy(from: staging, sourceOffset: 0, to: buffer, destinationOffset: 0, size: byteCount)
        }

        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }
}

extension MTLComputeCommandEncoder {
    func dispatchLinear(count: Int, pipeline: MTLComputePipelineState, maxThreadgroupWidth: Int = 256) {
        guard count > 0 else { return }
        let width = min(max(pipeline.threadExecutionWidth, 1), maxThreadgroupWidth)
        let threadsPerThreadgroup = MTLSize(width: width, height: 1, depth: 1)
        let threadgroups = MTLSize(width: (count + width - 1) / width, height: 1, depth: 1)
        dispatchThreadgroups(threadgroups, threadsPerThreadgroup: threadsPerThreadgroup)
    }
}
