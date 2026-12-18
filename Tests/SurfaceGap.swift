// Compiled alongside the renderer by benchmark-fluid.sh to inspect private GPU data.
extension FluidSurfaceRenderer {
    func checkGap(queue: MTLCommandQueue, simulation: MetalFluidSimulation) throws {
        // Two 10-unit slabs separated by a 1.4-unit air gap, at dam-break density.
        let slabs = [FluidBox(min: [9.3,0,0], max: [19.3,20,20]),
                     FluidBox(min: [20.7,0,0], max: [30.7,20,20])]
        simulation.reset(boxes: slabs, density: FluidPreset.damBreak.density(forParticleCount: 1_000_000))
        let command = queue.makeCommandBuffer()!
        let clear = command.makeBlitCommandEncoder()!
        clear.fill(buffer: simulation.velocityBuffer, range: 0..<simulation.velocityBuffer.length, value: 0)
        clear.endEncoding()
        let identity = matrix_identity_float4x4
        let matrices = CameraMatrices(projection: identity, view: identity, inverseView: identity)
        let u = prepare(commandBuffer: command, simulation: simulation, qualityMode: .fast, elapsedTime: 0,
                        cameraMatrices: matrices, lightProjectionViewMatrix: identity, debugMode: false)!
        let bytes = densityBuffer.length
        let data = device.makeBuffer(length: bytes + 4, options: .storageModeShared)!
        let copy = command.makeBlitCommandEncoder()!
        copy.copy(from: densityBuffer, sourceOffset: 0, to: data, destinationOffset: 0, size: bytes)
        copy.copy(from: vertexCounterBuffer, sourceOffset: 0, to: data, destinationOffset: bytes, size: 4)
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let field = data.contents().bindMemory(to: UInt32.self, capacity: bytes / 4 + 1)
        let w = Int(surfaceResolution.x), h = Int(surfaceResolution.y), d = Int(surfaceResolution.z)
        var bridges = 0, samples = 0
        for z in 2..<(d-2) {
            for y in 2..<(h-2) {
                let row = (z*h + y)*w
                func filled(_ x: Int) -> Bool { Float(field[row+x]) >= u.isoLevel * 1024 }
                precondition(filled(w*3/8) && filled(w*5/8), "Missing slab")
                if filled(w/2-1) && filled(w/2) { bridges += 1 }
                samples += 1
            }
        }
        let vertices = Int(field[bytes/4])
        print("Mesh", w, h, d, "gap crossings", bridges, "of", samples, "vertices", vertices)
        precondition(vertices > 0 && vertices <= maxVertices)
        precondition(bridges == 0, "Mesh bridged the air gap")
    }
}

extension FluidRenderer {
    func checkGap() throws {
        try surfaceRenderer!.checkGap(queue: commandQueue, simulation: simulation)
    }
}
