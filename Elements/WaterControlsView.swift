import SwiftUI

// Measure the chrome in the same coordinates as the underlying MTKView.
struct WaterControlFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension Color {
    static let waterIce = Color(red: 0.53, green: 0.92, blue: 1)
    static let waterInk = Color(red: 0.025, green: 0.09, blue: 0.15)
    static let waterSand = Color(red: 1, green: 0.78, blue: 0.43)
    #if os(macOS)
    static let waterTerrain = Color(red: 0.88, green: 0.66, blue: 0.4)
    static let waterCarve = Color(red: 1, green: 0.49, blue: 0.34)
    #endif
}

private struct SandPile: Shape {
    func path(in rect: CGRect) -> Path {
        let pitch = min(rect.width, rect.height) / 4
        let radius = pitch * 0.41
        var path = Path()
        for row in 0...3 {
            let y = rect.midY + (CGFloat(row) - 1.5) * pitch * 0.88
            for column in 0...row {
                let x = rect.midX + (CGFloat(column) - CGFloat(row) / 2) * pitch
                path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
            }
        }
        return path
    }
}

extension WaterInteractionOption {
    var selectionColor: Color {
        #if os(macOS)
        if id == Self.terrain.id { return .waterTerrain }
        #endif
        return id == Self.sand.id ? .waterSand : .waterIce
    }

    @ViewBuilder var symbol: some View {
        if let icon {
            Image(systemName: icon)
        } else {
            SandPile().fill(color).frame(width: 21, height: 21)
        }
    }
}

extension View {
    func waterControl(_ name: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: WaterControlFrames.self, value: [name: proxy.frame(in: .named("WaterHUD"))])
            }
            .allowsHitTesting(false)
        }
    }

    func glassPanel(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(LinearGradient(
                    colors: [Color(red: 0.095, green: 0.155, blue: 0.215).opacity(0.87), Color.waterInk.opacity(0.88)],
                    startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(.white.opacity(0.19), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.25), radius: 16, y: 7)
        }
    }
}

struct WaterButtonStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = 12
    var accent: Color = .waterIce
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? accent : Color.white.opacity(hovered ? 1 : 0.88))
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(selected ? accent.opacity(hovered ? 0.24 : 0.15) : .white.opacity(hovered ? 0.09 : 0))
            }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.62 : 1)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

enum WaterScene: String, CaseIterable {
    case pool = "Pool"
    case dam = "Dam break"
    case splash = "Splash"
    case random = "Random"
    #if os(macOS)
    case river = "River"
    #endif

    func reset(_ engine: WaterSimulationEngine) {
        switch self {
        case .pool: engine.resetToHexagonalPool()
        case .dam: engine.resetToDamBreak()
        case .splash: engine.resetToCenterSplash()
        case .random: engine.resetToRandom()
        #if os(macOS)
        case .river: engine.resetToRiver()
        #endif
        }
    }
}

// Small, deterministic illustrations of the initial water distributions.
struct WaterScenePreview: View {
    let scene: WaterScene

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let water = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color.waterIce, Color(red: 0.1, green: 0.65, blue: 1), Color(red: 0.06, green: 0.31, blue: 0.9)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h))
            #if os(macOS)
            if scene == .river {
                var bed = Path()
                bed.move(to: CGPoint(x: 0, y: h * 0.48))
                bed.addCurve(to: CGPoint(x: w, y: h * 0.82),
                             control1: CGPoint(x: w * 0.56, y: h * 0.34),
                             control2: CGPoint(x: w * 0.45, y: h * 1.04))
                bed.addLine(to: CGPoint(x: w, y: h))
                bed.addLine(to: CGPoint(x: 0, y: h))
                bed.closeSubpath()
                var stream = Path()
                stream.move(to: CGPoint(x: 0, y: h * 0.13))
                stream.addCurve(to: CGPoint(x: w, y: h * 0.65),
                                control1: CGPoint(x: w * 0.63, y: h * 0.06),
                                control2: CGPoint(x: w * 0.26, y: h * 0.8))
                context.stroke(stream, with: .color(Color.waterIce), lineWidth: 1.4)
                stream.addLine(to: CGPoint(x: w, y: h))
                stream.addLine(to: CGPoint(x: 0, y: h))
                context.fill(stream, with: water)
                context.fill(bed, with: .linearGradient(Gradient(colors: [.waterTerrain, .brown]),
                                                       startPoint: CGPoint(x: 0, y: h / 2),
                                                       endPoint: CGPoint(x: 0, y: h)))
                return
            }
            #endif
            if scene == .random {
                for i in 0..<38 {
                    let x = CGFloat((i * 19 + 7) % 41) / 41
                    let y = CGFloat((i * i * 3 + 7 * i) % 43) / 43
                    let r = CGFloat(i % 3) * 0.6 + 1.5
                    let dot = CGRect(x: x * (w - 5) + 1, y: y * (h - 5) + 1, width: r, height: r)
                    context.fill(Path(ellipseIn: dot), with: water)
                }
                return
            }

            let level = h * (scene == .splash ? 0.76 : 0.48)
            var path = Path()
            if scene == .dam {
                path.move(to: CGPoint(x: 0, y: h * 0.17))
                path.addCurve(to: CGPoint(x: w, y: h * 0.88),
                              control1: CGPoint(x: w * 0.84, y: -h * 0.05),
                              control2: CGPoint(x: w * 0.12, y: h))
            } else {
                path.move(to: CGPoint(x: 0, y: level))
                path.addCurve(to: CGPoint(x: w, y: level),
                              control1: CGPoint(x: w * 0.36, y: level - 6),
                              control2: CGPoint(x: w * 0.62, y: level + 6))
            }
            context.stroke(path, with: .color(Color.waterIce), lineWidth: 1.6)
            path.addLine(to: CGPoint(x: w, y: h))
            path.addLine(to: CGPoint(x: 0, y: h))
            path.closeSubpath()
            context.fill(path, with: water)
            if scene == .splash {
                let drop = CGRect(x: w / 2 - 5.5, y: 2, width: 11, height: 11)
                context.fill(Path(ellipseIn: drop), with: water)
            }
        }
        .frame(width: 40, height: 24)
        .background(.black.opacity(0.26))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.13), lineWidth: 0.7))
        .accessibilityHidden(true)
    }
}

enum InspectorPage: String, CaseIterable {
    case water = "Water"
    case display = "Display"
    case solver = "Solver"
}

#if os(macOS)
private struct WaterTemperatureLegend: View {
    // Match the Metal palette. Both the gradient and its labels use a
    // linear Celsius scale so the shorter 0–20 °C interval stays accurate.
    private static let palette: [(degrees: Int, color: Color)] = [
        (-30, Color(red: 117/255, green: 154/255, blue: 1)),
        (0, Color(red: 72/255, green: 230/255, blue: 1)),
        (20, Color(red: 22/255, green: 149/255, blue: 189/255)),
        (65, Color(red: 1, green: 211/255, blue: 110/255)),
        (100, Color(red: 1, green: 86/255, blue: 58/255))
    ]

    var body: some View {
        Canvas { context, size in
            let stops = Self.palette.map {
                Gradient.Stop(color: $0.color, location: CGFloat($0.degrees + 30) / 130)
            }
            let bar = CGRect(x: 0, y: 0, width: size.width, height: 7)
            context.fill(Path(roundedRect: bar, cornerRadius: 3.5),
                         with: .linearGradient(Gradient(stops: stops), startPoint: .zero,
                                               endPoint: CGPoint(x: size.width, y: 0)))
            for (sample, stop) in zip(Self.palette, stops) {
                let x = stop.location * size.width
                let anchor: UnitPoint = stop.location == 0 ? .topLeading : stop.location == 1 ? .topTrailing : .top
                if stop.location > 0 && stop.location < 1 {
                    context.fill(Path(CGRect(x: x - 0.5, y: 5, width: 1, height: 5)), with: .color(.white.opacity(0.8)))
                }
                let label = sample.degrees == 100 ? "100 °C" : "\(sample.degrees)°"
                context.draw(Text(verbatim: label).font(.system(size: 11, weight: .medium).monospacedDigit()),
                             at: CGPoint(x: x, y: 12), anchor: anchor)
            }
        }
        .frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Temperature scale in degrees Celsius")
        .accessibilityValue("Blue at minus 30, cyan at 0, teal at 20, yellow at 65, red at 100")
    }
}
#endif

struct WaterControlsView: View {
    @ObservedObject var engine: WaterSimulationEngine
    var isRunning: Bool
    var isEditing: Bool
    var isVisible: Bool
    @Binding var inspectorOpen: Bool
    @Binding var spawnCount: Float
    var onExit: () -> Void
    var togglePlayback: () -> Void
    var toggleEditing: () -> Void
    var toggleControls: () -> Void
    var loadScene: (() -> Void, Bool) -> Void

    var safeArea: EdgeInsets

    @State var scene = WaterScene.pool
    @State var page = InspectorPage.water
    @State private var pageHeight: CGFloat = 500
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        #if os(macOS)
        macLayout
        #else
        touchLayout
        #endif
    }

    var status: String {
        if isEditing { return "Editing" }
        if !isRunning { return "Paused" }
        if engine.framesPerSecond > 0 { return "\(Int(engine.framesPerSecond.rounded())) fps" }
        return "Running"
    }

    func showInspector(_ requestedPage: InspectorPage? = nil) {
        let open = requestedPage != nil || !inspectorOpen || !isVisible
        if !isVisible { toggleControls() }
        if let requestedPage {
            page = requestedPage
        } else if open && isTerrainSelected {
            page = .water
        }
        withAnimation(.easeOut(duration: 0.16)) { inspectorOpen = open }
    }

    func selectTool(_ tool: WaterInteractionOption) {
        engine.hideObstacle()
        engine.settings.interactionMode = tool.id
        if isSandSelected || isTerrainSelected { page = .water }
    }

    var isSandSelected: Bool { engine.settings.interactionMode == WaterInteractionOption.sand.id }
    var isTerrainSelected: Bool {
        #if os(macOS)
        engine.settings.interactionMode == WaterInteractionOption.terrain.id
        #else
        false
        #endif
    }

    // MARK: - Inspector

    var inspector: some View {
        VStack(spacing: 14) {
            #if os(macOS)
            HStack {
                Text("Controls").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button { showInspector() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(WaterButtonStyle(radius: 13))
                .accessibilityLabel("Close controls")
                .help("Close controls  (Esc)")
            }
            .padding(.horizontal, 18).padding(.top, 16)
            HStack(spacing: 3) {
                ForEach(InspectorPage.allCases, id: \.self) { item in
                    Button { page = item } label: {
                        Text(item.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 29)
                    }
                    .buttonStyle(WaterButtonStyle(selected: page == item, radius: 9))
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                    .help(item == .display ? "Display  (L)" : item == .solver ? "Solver  (K)" : "Water settings")
                }
            }
            .padding(3)
            .background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 15)
            #else
            touchInspectorHeader
            #endif

            ScrollView {
                VStack(alignment: .leading, spacing: page == .solver ? 16 : 10) {
                    switch page {
                    case .water: waterSettings
                    case .display: displaySettings
                    case .solver: solverSettings
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 19).padding(.top, 2).padding(.bottom, 18)
                #if os(iOS)
                .padding(.bottom, 14)
                #endif
                #if os(macOS)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
                #endif
            }
            .id(isTerrainSelected && page == .water ? "Terrain" : page.rawValue)
            .scrollBounceBehavior(.basedOnSize)
            #if os(macOS)
            .frame(maxHeight: pageHeight)
            #else
            .scrollIndicators(.visible)
            .mask {
                LinearGradient(stops: [
                    .init(color: .black, location: 0.95),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            #endif
        }
        #if os(macOS)
        .controlSize(.small)
        #else
        .font(.subheadline.weight(.medium))
        .buttonStyle(.bordered)
        #endif
    }

    @ViewBuilder private var waterSettings: some View {
        #if os(macOS)
        if isTerrainSelected {
            terrainSettings
            Divider()
        }
        #endif
        if isSandSelected {
            sandSettings
            Divider()
        }
        VStack(alignment: .leading, spacing: 7) {
            Text("Preset")
            Picker("Preset", selection: Binding(get: { engine.settings.preset }, set: engine.applyPreset)) {
                ForEach(WaterPreset.allCases) { preset in Text(preset.rawValue).tag(preset) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.regular).frame(maxWidth: .infinity)
        }

        adjustment("Speed", $engine.settings.timeScale, in: 0...2, format: "%.2f×")
        adjustment("Temperature", $engine.settings.temperature, in: -30...110, format: "%.1f °C")
        if !isSandSelected, !isTerrainSelected,
           let tool = waterInteractionOptions.first(where: { $0.id == engine.settings.interactionMode }) {
            pairedSliders {
                if tool.id != 3 {
                    adjustment(tool.id == 0 ? "Obstacle size" : "Brush size", $engine.settings.brushScale,
                               in: SettingsState.brushRange, format: "%.2f×")
                        .help("Adjust the tool size with [ and ]")
                }
                if tool.id != 0 {
                    adjustment(tool.id == 3 ? "Pour speed" : "Strength", $engine.settings.interactionStrength, in: 0.1...3)
                        .help("\(tool.title) strength")
                }
            }
        }
        Divider()
        #if os(macOS)
        HStack {
            Toggle("Gravity", isOn: $engine.settings.useGravity).help("Toggle gravity  (G)")
            Spacer()
            Toggle("Arrow keys", isOn: $engine.settings.useGyro)
                .help("Use the arrow keys to steer gravity")
        }
        .toggleStyle(.switch)
        .fixedSize(horizontal: false, vertical: true)
        #else
        switchRow("Gravity", $engine.settings.useGravity)
        switchRow("Tilt to steer", $engine.settings.useGyro)
        #endif

        Button(action: engine.applyShakeImpulse) {
            Label("Shake water", systemImage: "waveform.path.ecg")
                .frame(maxWidth: .infinity, minHeight: 22)
        }
        .controlSize(.large).disabled(!isRunning)
        Divider()
        pairedSliders {
            adjustment("Tension", $engine.settings.surfaceTension, in: 0...2).help("Surface tension")
            adjustment("Expansion", $engine.settings.volumeExpansion, in: 1...4, format: "%.2f×").help("Volume expansion")
        }
        switchRow("Hydrogen bonding", $engine.settings.useHydrogenMod)
        if engine.settings.useHydrogenMod {
            adjustment("Bond strength", $engine.settings.hydrogenStrength, in: 0.2...1.8)
        }
    }

    #if os(macOS)
    @ViewBuilder private var terrainSettings: some View {
        let carve = engine.settings.terrainCarve
        let tint = carve ? Color.waterCarve : .waterTerrain
        HStack {
            Label("Terrain", systemImage: "mountain.2.fill").foregroundStyle(tint)
            Spacer()
            Picker("Terrain brush", selection: $engine.settings.terrainCarve) {
                Text("Raise").tag(false)
                Text("Carve").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.regular)
            .accessibilityIdentifier("water.terrain.brush")
        }
        Text(carve ? "Drag to carve down to the pointer. Hold ⌥ to raise." :
                "Drag to raise the bed to the pointer. Hold ⌥ to carve.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        adjustment("Brush size", $engine.settings.brushScale, in: SettingsState.brushRange, format: "%.2f×", accent: tint)
            .help("Adjust the terrain brush with [ and ]")
        adjustment("Erosion rate", $engine.settings.erosionRate, in: 0...3, format: "%.2f×", accent: .waterTerrain)
            .help("How quickly currents wear away the riverbed")
            .accessibilityIdentifier("water.terrain.erosion")
        Button(action: engine.clearTerrain) {
            Label("Clear terrain", systemImage: "eraser")
                .frame(maxWidth: .infinity, minHeight: 22)
        }
        .controlSize(.large)
        .disabled(engine.uniforms.terrainCount == 0)
        .help("Remove the bed without restarting the water")
        .accessibilityIdentifier("water.terrain.clear")
    }
    #endif

    @ViewBuilder private var sandSettings: some View {
        HStack(spacing: 6) {
            SandPile().fill(Color.waterSand).frame(width: 18, height: 18)
            Text("Sand grains")
            Spacer(minLength: 0)
            Text("\(engine.sandCount.formatted()) / \(engine.sandLimit.formatted())")
                .monospacedDigit().foregroundStyle(Color.waterSand)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(engine.sandCount) of \(engine.sandLimit)")
        .accessibilityIdentifier("water.sand.count")
        if engine.sandCount >= engine.sandLimit {
            Text("Grain limit reached. Clear sand to pour more.")
                .font(.callout).foregroundStyle(Color.waterSand)
                .fixedSize(horizontal: false, vertical: true)
        }
        pairedSliders {
            adjustment("Pour rate", $engine.settings.sandRate, in: 0.25...3, format: "%.2f×", accent: .waterSand)
                .accessibilityIdentifier("water.sand.rate")
            adjustment("Friction", $engine.settings.sandFriction, in: 0...1, accent: .waterSand)
                .accessibilityIdentifier("water.sand.friction")
        }
        Button(action: engine.clearSand) {
            Label("Clear sand", systemImage: "eraser")
                .frame(maxWidth: .infinity, minHeight: 22)
        }
        .controlSize(.large)
        .tint(Color.waterSand)
        .disabled(engine.sandCount == 0)
        .accessibilityHint("Remove the grains without restarting the water")
        .accessibilityIdentifier("water.sand.clear")
    }

    @ViewBuilder private var displaySettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Render mode")
            Picker("Render mode", selection: $engine.settings.renderMode) {
                ForEach(RenderMode.allCases) { mode in Text(mode.name.capitalized).tag(mode) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.regular).frame(maxWidth: .infinity)
        }
        #if os(macOS)
        switchRow("Temperature map", $engine.settings.showTemperature)
            .help("Color the water by local temperature  (M)")
            .accessibilityIdentifier("water.display.temperature")
        if engine.settings.showTemperature {
            WaterTemperatureLegend()
        }
        #endif
        if engine.settings.renderMode == .liquid {
            adjustment("Refraction", $engine.settings.refractStrength, in: 0...0.1, format: "%.3f")
            adjustment("Surface glow", $engine.settings.sssIntensity, in: 0...2)
        } else if engine.settings.renderMode == .pixels {
            adjustment("Pixel size", $engine.settings.pixelSize, in: 1...10, format: "%.1f")
        }
        switchRow("Show grid", $engine.settings.showGrid)
        Divider()
        HStack {
            Label("Zoom", systemImage: "magnifyingglass")
            Spacer()
            Text(String(format: "%.2f×", engine.settings.zoomLevel)).monospacedDigit().foregroundStyle(Color.waterIce)
            Button("Reset", action: engine.resetViewport).help("Reset zoom  (0)")
        }
        #if os(macOS)
        Text("Pinch or use the mouse wheel to zoom. Scroll or right-drag to pan.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        VStack(spacing: 6) {
            readout("Play or pause", value: "Space")
            readout("Restart / Edit", value: "R / E")
            readout("Hide controls", value: "H or double-click")
            readout("Change preset", value: "1 / 2 / 3")
            readout("Load scene", value: "⌘1 – ⌘5")
            readout("Terrain / Reverse brush", value: "B / Hold ⌥")
            readout("Brush size", value: "[  or  ]")
        }
        .font(.callout)
        #else
        Divider()
        VStack(spacing: 12) {
            readout("Use tool", value: "Hold or drag")
            readout("Zoom", value: "Pinch")
            readout("Pan", value: "Two-finger drag")
            readout("Hide or show controls", value: "Double-tap")
        }
        #endif
    }

    @ViewBuilder private var solverSettings: some View {
        let quality = Binding<ParticleLabQualityMode?>(
            get: { engine.automaticQualityEnabled ? nil : engine.settings.qualityMode },
            set: { mode in
                if let mode { engine.setQualityMode(mode) } else { engine.setAutomaticQuality() }
            })
        let grid = engine.uniforms.gridRes
        let count = WaterSimulationEngine.particlePolicy.rounded(spawnCount)
        VStack(alignment: .leading, spacing: 7) {
            Text("Solver quality")
            Picker("Solver quality", selection: quality) {
                Text("Auto").tag(nil as ParticleLabQualityMode?)
                ForEach(ParticleLabQualityMode.allCases) { mode in Text(mode.title).tag(Optional(mode)) }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.regular)
        }
        VStack(spacing: 9) {
            readout("Current quality", value: engine.settings.qualityMode.title)
            readout("Physics grid", value: "\(grid.x) × \(grid.y)")
            readout("Live particles", value: Int(engine.uniforms.numParticles).formatted())
        }
        .monospacedDigit()
        Divider()
        // More slider travel at low particle counts. Restart to apply the staged value.
        VStack(spacing: 5) {
            HStack {
                Text("Starting particles")
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundStyle(Color.waterIce)
            }
            Slider(value: Binding(get: { sqrt(spawnCount) }, set: { spawnCount = $0 * $0 }),
                   in: sqrt(Float(ParticleCountPolicy.minimum))...sqrt(Float(engine.particleCountLimit)))
                .accessibilityLabel("Starting particles")
                .accessibilityValue(count.formatted())
        }
        if count != engine.selectedParticleCount {
            Button { loadScene(engine.resetSimulation, false) } label: {
                Label("Restart to apply", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
        switchRow("Correct density drift", $engine.settings.compensateDrift)
        switchRow("Separate particles", $engine.settings.separateParticles)
        Divider()
        Button {
            spawnCount = Float(WaterSimulationEngine.defaultParticleCount)
            scene = .pool
            loadScene(engine.resetSystem, true)
        } label: {
            Label("Restore all defaults", systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .help("Restore the default water, display and solver settings and restart the pool")
    }

    @ViewBuilder private func pairedSliders<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(macOS)
        HStack(spacing: 18, content: content)
        #else
        content()
        #endif
    }

    private func switchRow(_ title: String, _ binding: Binding<Bool>) -> some View {
        #if os(macOS)
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: binding).labelsHidden().toggleStyle(.switch)
        }
        .accessibilityElement(children: .combine)
        #else
        Toggle(title, isOn: binding).frame(minHeight: 44).tint(.teal)
        #endif
    }

    private func readout(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }

    private func adjustment(_ title: String, _ value: Binding<Float>, in range: ClosedRange<Float>,
                            format: String = "%.2f", accent: Color = .waterIce) -> some View {
        let formatted = String(format: format, value.wrappedValue)
        return VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted).monospacedDigit().foregroundStyle(accent)
            }
            Slider(value: value, in: range)
                .tint(accent)
                .accessibilityLabel(title)
                .accessibilityValue(formatted)
        }
    }
}
