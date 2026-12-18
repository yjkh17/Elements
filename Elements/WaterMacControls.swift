#if os(macOS)
import SwiftUI

// Measure the chrome in the same coordinates as the underlying MTKView.
struct WaterControlFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private let ice = Color(red: 0.53, green: 0.92, blue: 1)
private let ink = Color(red: 0.025, green: 0.09, blue: 0.15)

private extension View {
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
                    colors: [Color(red: 0.095, green: 0.155, blue: 0.215).opacity(0.87), ink.opacity(0.88)],
                    startPoint: .top, endPoint: .bottom)))
                .overlay(shape.strokeBorder(.white.opacity(0.19), lineWidth: 0.8))
                .shadow(color: .black.opacity(0.25), radius: 16, y: 7)
        }
    }
}

private struct WaterButtonStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = 12
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? ice : Color.white.opacity(hovered ? 1 : 0.88))
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(selected ? ice.opacity(hovered ? 0.24 : 0.15) : .white.opacity(hovered ? 0.09 : 0))
            }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.62 : 1)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

private enum WaterScene: String, CaseIterable {
    case pool = "Pool"
    case dam = "Dam break"
    case splash = "Splash"
    case random = "Random"

    func reset(_ engine: WaterSimulationEngine) {
        switch self {
        case .pool: engine.resetToHexagonalPool()
        case .dam: engine.resetToDamBreak()
        case .splash: engine.resetToCenterSplash()
        case .random: engine.resetToRandom()
        }
    }
}

// Small, deterministic illustrations of the initial water distributions.
private struct WaterScenePreview: View {
    let scene: WaterScene

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let water = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [ice, Color(red: 0.1, green: 0.65, blue: 1), Color(red: 0.06, green: 0.31, blue: 0.9)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h))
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
            context.stroke(path, with: .color(ice), lineWidth: 1.6)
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

private enum InspectorPage: String, CaseIterable {
    case water = "Water"
    case display = "Display"
    case solver = "Solver"
}

private extension WaterInteractionOption {
    var shortcut: KeyEquivalent {
        switch id {
        case 0: "o"
        case 1: "s"
        case 2: "p"
        case 3: "w"
        case 4: "f"
        default: "t"
        }
    }
}

struct WaterMacControls: View {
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

    @State private var scene = WaterScene.pool
    @State private var page = InspectorPage.water
    @State private var pageHeight: CGFloat = 500
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 960
            let showHeader = !isEditing || inspectorOpen
            VStack(spacing: 14) {
                ZStack {
                    HStack {
                        title(compact: compact)
                        Spacer()
                        options(compact: compact)
                    }
                    scenes(compact: compact)
                }
                .frame(height: 68)
                // Leave the upper corner handles unobstructed for a full tank.
                .opacity(showHeader ? 1 : 0)
                .allowsHitTesting(showHeader)
                .accessibilityHidden(!showHeader)

                if inspectorOpen {
                    inspector
                        .frame(width: min(322, proxy.size.width * 0.4))
                        .glassPanel(22)
                        .waterControl("inspector")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.opacity.combined(with: .offset(x: reduceMotion ? 0 : 12)))
                }
                Spacer(minLength: 0)
                if isEditing {
                    editBar
                } else {
                    dock(compact: compact)
                }
            }
            .padding(.horizontal, compact ? 12 : 22)
            .padding(.top, 28)
            .padding(.bottom, 22)
            .background(alignment: .topLeading) {
                RadialGradient(colors: [.black.opacity(0.56), .clear], center: .leading,
                               startRadius: 75, endRadius: 305)
                    .frame(width: 310, height: 132)
                    .opacity(showHeader ? 1 : 0)
                    .mask(LinearGradient(colors: [.black, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
        }
        .coordinateSpace(name: "WaterHUD")
        .foregroundStyle(.white)
        .font(.system(size: 13, weight: .medium))
        .tint(ice)
        .background { shortcuts }
    }

    private var status: String {
        if isEditing { return "Editing" }
        if !isRunning { return "Paused" }
        if engine.framesPerSecond > 0 { return "\(Int(engine.framesPerSecond.rounded())) fps" }
        return "Running"
    }

    private func title(compact: Bool) -> some View {
        HStack(spacing: 12) {
            Button(action: onExit) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(WaterButtonStyle(radius: 19))
            .background(ink.opacity(0.85), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.8))
            .waterControl("back")
            .accessibilityLabel("Back to studio")
            .help("Back to studio  (Esc)")
            VStack(alignment: .leading, spacing: 3) {
                Text("Water").font(.system(size: 22, weight: .semibold))
                HStack(spacing: 6) {
                    Circle().fill(isRunning ? .mint : .orange).frame(width: 6, height: 6)
                    Text(status)
                    if !compact {
                        Text("·")
                        Text("\(Int(engine.uniforms.numParticles).formatted()) particles")
                    }
                }
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.77))
            }
            .shadow(color: .black, radius: 4)
            .allowsHitTesting(false)
        }
        .fixedSize()
    }

    private func scenes(compact: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(WaterScene.allCases.enumerated()), id: \.element) { index, item in
                Button {
                    scene = item
                    loadScene({ item.reset(engine) }, true)
                } label: {
                    VStack(spacing: 4) {
                        WaterScenePreview(scene: item)
                        Text(item.rawValue).font(.system(size: 11.5, weight: .semibold))
                    }
                    .frame(width: compact ? 74 : 86, height: 55)
                }
                .buttonStyle(WaterButtonStyle(selected: scene == item, radius: 13))
                .accessibilityAddTraits(scene == item ? .isSelected : [])
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .help("Load \(item.rawValue)  (⌘\(index + 1))")
            }
        }
        .padding(5)
        .glassPanel(18)
        .waterControl("scenes")
    }

    private func showInspector(_ requestedPage: InspectorPage? = nil) {
        let open = requestedPage != nil || !inspectorOpen || !isVisible
        if !isVisible { toggleControls() }
        if let requestedPage { page = requestedPage }
        withAnimation(.easeOut(duration: 0.16)) { inspectorOpen = open }
    }

    private func options(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Menu {
                Picker("Render mode", selection: $engine.settings.renderMode) {
                    ForEach(RenderMode.allCases) { mode in
                        Label(mode.name.capitalized, systemImage: mode.icon).tag(mode)
                    }
                }
                Divider()
                Button("Display settings…") { showInspector(.display) }
                Button("Hide controls") { toggleControls() }
            } label: {
                if compact {
                    Image(systemName: engine.settings.renderMode.icon)
                } else {
                    Label(engine.settings.renderMode.name.capitalized, systemImage: engine.settings.renderMode.icon)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .padding(.horizontal, 7)
            .accessibilityLabel("Render mode")
            .help("Render mode and display settings  (L)")
            Divider().frame(height: 20)
            Button { showInspector() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "slider.horizontal.3")
                    if !compact { Text("Controls") }
                }
                .padding(.horizontal, 11).frame(height: 36)
            }
            .buttonStyle(WaterButtonStyle(selected: inspectorOpen))
            .accessibilityLabel("Water controls")
            .help("Toggle controls  (I)")
        }
        .padding(5)
        .glassPanel(16)
        .waterControl("options")
        .overlay(alignment: .topTrailing) {
            if engine.settings.zoomLevel > 1.001 && !inspectorOpen {
                Button(action: engine.resetViewport) {
                    Label(String(format: "%.2f×", engine.settings.zoomLevel), systemImage: "viewfinder")
                        .monospacedDigit()
                        .padding(.horizontal, 12).frame(height: 34)
                }
                .buttonStyle(WaterButtonStyle())
                .glassPanel(12)
                .help("Reset zoom  (0)")
                .waterControl("zoom")
                .offset(y: 56)
            }
        }
    }

    private var playButton: some View {
        Button(action: togglePlayback) {
            Image(systemName: isRunning ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(ink)
                .offset(x: isRunning ? 0 : 1)
                .frame(width: 42, height: 42)
                .background(LinearGradient(colors: [.white, ice], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRunning ? "Pause" : "Play")
        .help(isRunning ? "Pause  (Space)" : "Play  (Space)")
    }

    private func dock(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 5) {
            playButton.padding(.horizontal, 5)
            Button { loadScene(engine.resetSimulation, false) } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 38)
            }
            .buttonStyle(WaterButtonStyle())
            .accessibilityLabel("Restart scene")
            .help("Restart scene  (R)")
            Menu {
                let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.5, 2]
                Picker("Speed", selection: $engine.settings.timeScale) {
                    if !speeds.contains(engine.settings.timeScale) {
                        Text(String(format: "%.2f×", engine.settings.timeScale)).tag(engine.settings.timeScale)
                    }
                    ForEach(speeds, id: \.self) { speed in
                        Text(String(format: "%.2g×", speed)).tag(speed)
                    }
                }
            } label: {
                Text(String(format: "%.3g×", (engine.settings.timeScale * 100).rounded() / 100)).monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .frame(minWidth: 64)
            .accessibilityLabel("Playback speed")
            .help("Playback speed")
            Divider().frame(height: 34).padding(.horizontal, 5)
            ForEach(waterInteractionOptions) { tool in
                let selected = engine.settings.interactionMode == tool.id
                Button { selectTool(tool) } label: {
                    dockLabel(tool.title, icon: tool.icon, compact: compact)
                }
                .buttonStyle(WaterButtonStyle(selected: selected, radius: 14))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("\(tool.title)  (\(String(tool.shortcut.character).uppercased()))")
            }
            Divider().frame(height: 34).padding(.horizontal, 5)
            Button(action: toggleEditing) { dockLabel("Edit", icon: "square.dashed", compact: compact) }
                .buttonStyle(WaterButtonStyle())
                .help("Restart and edit the starting area  (E)")
        }
        .padding(8)
        .glassPanel(22)
        .waterControl("dock")
    }

    private func dockLabel(_ title: String, icon: String, compact: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(height: 20)
            Text(title).font(.system(size: 11.5, weight: .semibold))
        }
        .frame(width: compact ? 58 : 66, height: 54)
    }

    private var editBar: some View {
        HStack(spacing: 12) {
            playButton
            VStack(alignment: .leading, spacing: 3) {
                Text("Edit starting area · \(scene.rawValue)").font(.headline)
                Text("Drag the water to move it or a corner to resize.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Button("Done", action: toggleEditing)
                .buttonStyle(.bordered).controlSize(.large).padding(.leading, 8)
                .help("Finish editing and stay paused  (E)")
        }
        .padding(12)
        .glassPanel(22)
        .waterControl("dock")
    }

    private func selectTool(_ tool: WaterInteractionOption) {
        engine.hideObstacle()
        engine.settings.interactionMode = tool.id
    }

    private func adjustBrush(by delta: Float) {
        guard engine.settings.interactionMode != 3 else { return }
        let range = SettingsState.brushRange
        engine.settings.brushScale = min(range.upperBound, max(range.lowerBound, engine.settings.brushScale + delta))
    }

    // Stay available in focus mode, including the shortcut that brings the UI back.
    private var shortcuts: some View {
        Group {
            Button("Controls") { showInspector() }.keyboardShortcut("i", modifiers: [])
            Button("Display") { showInspector(.display) }.keyboardShortcut("l", modifiers: [])
            Button("Solver") { showInspector(.solver) }.keyboardShortcut("k", modifiers: [])
            Button("Edit", action: toggleEditing).keyboardShortcut("e", modifiers: [])
            Button("Toggle controls", action: toggleControls).keyboardShortcut("h", modifiers: [])
            Button("Reset zoom", action: engine.resetViewport).keyboardShortcut("0", modifiers: [])
            Button("Smaller brush") { adjustBrush(by: -0.1) }.keyboardShortcut("[", modifiers: [])
            Button("Larger brush") { adjustBrush(by: 0.1) }.keyboardShortcut("]", modifiers: [])
            ForEach(waterInteractionOptions) { tool in
                Button(tool.title) { selectTool(tool) }.keyboardShortcut(tool.shortcut, modifiers: [])
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Inspector

    private var inspector: some View {
        VStack(spacing: 14) {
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
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
            }
            .id(page)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: pageHeight)
        }
        .controlSize(.small)
    }

    @ViewBuilder private var waterSettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Preset")
            Picker("Preset", selection: Binding(get: { engine.settings.preset }, set: engine.applyPreset)) {
                ForEach(WaterPreset.allCases) { preset in Text(preset.rawValue).tag(preset) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.regular).frame(maxWidth: .infinity)
        }

        adjustment("Speed", $engine.settings.timeScale, in: 0...2, format: "%.2f×")
        adjustment("Temperature", $engine.settings.temperature, in: -30...110, format: "%.1f °C")
        if let tool = waterInteractionOptions.first(where: { $0.id == engine.settings.interactionMode }) {
            HStack(spacing: 18) {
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
        HStack {
            Toggle("Gravity", isOn: $engine.settings.useGravity).help("Toggle gravity  (G)")
            Spacer()
            Toggle("Arrow keys", isOn: $engine.settings.useGyro)
                .help("Use the arrow keys to steer gravity")
        }
        .toggleStyle(.switch)
        .fixedSize(horizontal: false, vertical: true)

        Button(action: engine.applyShakeImpulse) {
            Label("Shake water", systemImage: "waveform.path.ecg")
                .frame(maxWidth: .infinity, minHeight: 22)
        }
        .controlSize(.large).disabled(!isRunning)
        Divider()
        HStack(spacing: 18) {
            adjustment("Tension", $engine.settings.surfaceTension, in: 0...2).help("Surface tension")
            adjustment("Expansion", $engine.settings.volumeExpansion, in: 1...4, format: "%.2f×").help("Volume expansion")
        }
        switchRow("Hydrogen bonding", $engine.settings.useHydrogenMod)
        if engine.settings.useHydrogenMod {
            adjustment("Bond strength", $engine.settings.hydrogenStrength, in: 0.2...1.8)
        }
    }

    @ViewBuilder private var displaySettings: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Render mode")
            Picker("Render mode", selection: $engine.settings.renderMode) {
                ForEach(RenderMode.allCases) { mode in Text(mode.name.capitalized).tag(mode) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.regular).frame(maxWidth: .infinity)
        }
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
            Text(String(format: "%.2f×", engine.settings.zoomLevel)).monospacedDigit().foregroundStyle(ice)
            Button("Reset", action: engine.resetViewport).help("Reset zoom  (0)")
        }
        Text("Pinch or use the mouse wheel to zoom. Scroll or right-drag to pan.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        VStack(spacing: 6) {
            readout("Play or pause", value: "Space")
            readout("Restart / Edit", value: "R / E")
            readout("Hide controls", value: "H or double-click")
            readout("Change preset", value: "1 / 2 / 3")
            readout("Load scene", value: "⌘1 – ⌘4")
            readout("Brush size", value: "[  or  ]")
        }
        .font(.callout)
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
                Text(count.formatted()).monospacedDigit().foregroundStyle(ice)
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

    private func switchRow(_ title: String, _ binding: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: binding).labelsHidden().toggleStyle(.switch)
        }
        .accessibilityElement(children: .combine)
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
                            format: String = "%.2f") -> some View {
        let formatted = String(format: format, value.wrappedValue)
        return VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted).monospacedDigit().foregroundStyle(ice)
            }
            Slider(value: value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(formatted)
        }
    }
}
#endif
