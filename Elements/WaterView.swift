import SwiftUI
import simd

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct WaterView: View {
    @StateObject private var engine = WaterSimulationEngine()
    var onExit: (() -> Void)? = nil

    #if os(macOS)
    @State private var isEditing = false
    @State private var controlFrames: [String: CGRect] = [:]
    #else
    @State private var isEditing = true
    @State private var revealTask: Task<Void, Never>?
    #endif
    @State private var showUI = true
    @State private var controlsHidden = false
    @State private var isDrawerOpen = false
    @State private var spawnCount = Float(WaterSimulationEngine.defaultParticleCount)

    private var isRunning: Bool {
        !isEditing && !engine.isPaused && engine.settings.timeScale > 0
    }

    var body: some View {
        Group {
            #if os(macOS)
            canvas
                .overlay {
                    WaterMacControls(
                        engine: engine, isRunning: isRunning, isEditing: isEditing,
                        isVisible: showUI, inspectorOpen: $isDrawerOpen, spawnCount: $spawnCount,
                        onExit: { onExit?() }, togglePlayback: togglePlayback, toggleEditing: toggleEditing,
                        toggleControls: toggleControls, loadScene: loadScene
                    )
                    .onPreferenceChange(WaterControlFrames.self) { controlFrames = $0 }
                }
                .ignoresSafeArea()
                .onChange(of: engine.settings.useGravity) { _, enabled in
                    if !enabled { engine.settings.useGyro = false }
                }
                .onChange(of: engine.settings.useGyro) { _, enabled in
                    if enabled { engine.settings.useGravity = true }
                }
            #else
            SimulationHUDContainer(
                title: "Water",
                subtitle: isEditing ? "Move the water or drag a corner to resize" : "2D PIC/FLIP · \(engine.settings.preset.rawValue)",
                accentColor: .cyan,
                statusItems: waterStatusItems,
                isPaused: !isRunning,
                showUI: $showUI,
                isDrawerOpen: $isDrawerOpen,
                onExit: { onExit?() }
            ) {
                canvas.ignoresSafeArea()
            } bottomContent: {
                dock
            } drawerContent: {
                controls
            }
            #endif
        }
        .environment(\.colorScheme, .dark)
        .onAppear { engine.isPaused = isEditing }
        .onDisappear {
            #if os(iOS)
            revealTask?.cancel()
            #endif
            engine.hideObstacle()
            engine.isPaused = true
        }
        .simulatorShortcuts(
            onExit: {
                #if os(macOS)
                if controlsHidden {
                    toggleControls()
                    return
                }
                if isEditing && !isDrawerOpen {
                    toggleEditing()
                    return
                }
                #endif
                if isDrawerOpen { isDrawerOpen = false }
                else { onExit?() }
            },
            onPlayPause: togglePlayback,
            onReset: { loadScene(engine.resetSimulation) },
            onToggleGravity: { engine.settings.useGravity.toggle() },
            onSelectPreset: { index in
                let presets = WaterPreset.allCases
                if presets.indices.contains(index) { engine.applyPreset(presets[index]) }
            }
        )
    }

    private var canvas: some View {
        #if os(macOS)
        let view = MetalView(
            engine: engine, showUI: showUI, isDrawerOpen: isDrawerOpen, isEditing: isEditing,
            onDoubleTap: toggleControls, excludedControls: controlFrames
        )
        #else
        let view = MetalView(
            engine: engine, showUI: showUI, isDrawerOpen: isDrawerOpen, isEditing: isEditing,
            onInteractionStart: hideDuringInteraction, onInteractionEnd: revealAfterInteraction,
            onDoubleTap: toggleControls
        )
        #endif
        return view
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isEditing {
                    GeometryReader { proxy in
                        WaterEditRegionOverlay(engine: engine, canvasSize: proxy.size)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                #if os(iOS)
                if showUI && isRunning {
                    Text("\(Int(engine.framesPerSecond.rounded())) FPS")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 58)
                        .padding(.trailing, 12)
                        .allowsHitTesting(false)
                }
                #endif
            }
    }

    #if os(iOS)
    private var waterStatusItems: [LabStatusItem] {
        let grid = engine.uniforms.gridRes
        return [
            LabStatusItem(title: "View", value: engine.settings.renderMode.name),
            LabStatusItem(title: "Particles", value: Int(engine.uniforms.numParticles).formatted()),
            LabStatusItem(title: "Grid", value: "\(grid.x)×\(grid.y)"),
            LabStatusItem(title: "Quality", value: engine.settings.qualityMode.title),
            LabStatusItem(title: "Temp", value: String(format: "%.1f°C", engine.settings.temperature)),
            LabStatusItem(title: "Zoom", value: String(format: "%.2f×", engine.settings.zoomLevel)),
            LabStatusItem(title: "FPS", value: isRunning && engine.framesPerSecond > 0 ? String(format: "%.1f", engine.framesPerSecond) : "—")
        ]
    }

    private var dock: some View {
        HStack(spacing: 10) {
            dockButton(
                icon: isRunning ? "pause.fill" : "play.fill",
                label: isRunning ? "Pause (Space)" : "Play (Space)",
                color: isRunning ? .white : .green,
                action: togglePlayback
            )
            dockButton(icon: "arrow.counterclockwise", label: "Restart scene (R)") {
                loadScene(engine.resetSimulation)
            }
            dockButton(
                icon: "square.dashed",
                label: isEditing ? "Finish editing (E)" : "Reset and edit spawn area (E)",
                color: isEditing ? .cyan : .white,
                action: toggleEditing
            )
            .keyboardShortcut("e", modifiers: [])

            Divider().frame(height: 24)
            WaterToolPicker(selection: $engine.settings.interactionMode)
            Divider().frame(height: 24)

            Button {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                    isDrawerOpen.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(height: 38)
                .padding(.horizontal, 12)
                .background(isDrawerOpen ? Color.cyan.opacity(0.25) : Color.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 0.5))
            }
            .buttonStyle(HUDSpringButtonStyle())
            .accessibilityLabel("Water controls")
        }
    }

    private func dockButton(icon: String, label: String, color: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 38, height: 38)
                .foregroundStyle(color)
                .background(color.opacity(color == .white ? 0.08 : 0.20), in: Circle())
                .overlay(Circle().stroke(color.opacity(0.18), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(HUDSpringButtonStyle())
        .accessibilityLabel(label)
        .help(label)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 18) {
            HUDControlSection(title: "Scene", icon: "water.waves") {
                HStack(spacing: 8) {
                    CommandTile(title: "Pool", icon: "water.waves") { loadScene(engine.resetToHexagonalPool, fit: true) }
                    CommandTile(title: "Dam break", icon: "square.split.2x1.fill") { loadScene(engine.resetToDamBreak, fit: true) }
                }
                HStack(spacing: 8) {
                    CommandTile(title: "Splash", icon: "drop.fill") { loadScene(engine.resetToCenterSplash, fit: true) }
                    CommandTile(title: "Random", icon: "dice.fill") { loadScene(engine.resetToRandom, fit: true) }
                }
                particleControl
            }

            HUDControlSection(title: "Water", icon: "drop.fill") {
                WaterPresetStrip(selectedPreset: engine.settings.preset, onSelect: engine.applyPreset)
                HUDSliderItem(label: "Time scale", icon: "clock.fill", value: $engine.settings.timeScale, range: 0...2, format: "%.2f×", accentColor: .cyan)
                HUDSliderItem(label: "Temperature", icon: "thermometer.medium", value: $engine.settings.temperature, range: -30...110, format: "%.1f°C", accentColor: .cyan)
                if let tool = waterInteractionOptions.first(where: { $0.id == engine.settings.interactionMode }), tool.id != 0 {
                    HUDSliderItem(label: "\(tool.title) strength", icon: tool.icon, value: $engine.settings.interactionStrength, range: 0.1...3, accentColor: tool.color)
                }
                HStack(spacing: 8) {
                    CommandTile(title: "Reset zoom", icon: "viewfinder", action: engine.resetViewport)
                        .keyboardShortcut("0", modifiers: [])
                    CommandTile(title: "Shake", icon: "waveform.path.ecg", action: engine.applyShakeImpulse)
                        .disabled(!isRunning)
                        .opacity(isRunning ? 1 : 0.45)
                }
            }

            HUDControlSection(title: "Display", icon: "eye.fill") {
                RenderModeSwitcher(selectedMode: $engine.settings.renderMode)
                if engine.settings.renderMode == .liquid {
                    HUDSliderItem(label: "Refraction", icon: "aqi.medium", value: $engine.settings.refractStrength, range: 0...0.1, format: "%.3f", accentColor: .cyan)
                    HUDSliderItem(label: "Surface glow", icon: "sun.max.fill", value: $engine.settings.sssIntensity, range: 0...2, accentColor: .cyan)
                } else if engine.settings.renderMode == .pixels {
                    HUDSliderItem(label: "Pixel size", icon: "square.grid.2x2", value: $engine.settings.pixelSize, range: 1...10, accentColor: .cyan)
                }
            }

            HUDControlSection(title: "Physics", icon: "atom") {
                HStack(spacing: 8) {
                    HUDIconToggle(isOn: $engine.settings.useGravity, icon: "arrow.down", label: "Gravity", accentColor: .cyan)
                        .onChange(of: engine.settings.useGravity) { _, enabled in
                            if !enabled { engine.settings.useGyro = false }
                        }
                    HUDIconToggle(isOn: $engine.settings.useGyro, icon: "iphone.gen3", label: "Tilt steer", accentColor: .cyan)
                    HUDIconToggle(isOn: $engine.settings.useHydrogenMod, icon: "hexagon.fill", label: "H-Bonding", accentColor: .cyan)
                }
                .onChange(of: engine.settings.useGyro) { _, enabled in
                    if enabled { engine.settings.useGravity = true }
                }
                if engine.settings.useHydrogenMod {
                    HUDSliderItem(label: "Bond strength", icon: "hexagon.fill", value: $engine.settings.hydrogenStrength, range: 0.2...1.8, accentColor: .cyan)
                }
                HUDSliderItem(label: "Volume expansion", icon: "arrow.up.left.and.arrow.down.right", value: $engine.settings.volumeExpansion, range: 1...4, format: "%.2f×", accentColor: .cyan)
                HUDSliderItem(label: "Surface tension", icon: "app.dashed", value: $engine.settings.surfaceTension, range: 0...2, accentColor: .cyan)
            }

            HUDControlSection(title: "Solver quality", icon: "slider.horizontal.3") {
                Picker("Solver quality", selection: Binding<ParticleLabQualityMode?>(
                    get: { engine.automaticQualityEnabled ? nil : engine.settings.qualityMode },
                    set: { mode in
                        if let mode { engine.setQualityMode(mode) }
                        else { engine.setAutomaticQuality() }
                    }
                )) {
                    Text("Auto").tag(nil as ParticleLabQualityMode?)
                    ForEach(ParticleLabQualityMode.allCases) { mode in
                        Text(mode.title).tag(Optional(mode))
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .tint(.cyan)
                HStack(spacing: 8) {
                    HUDIconToggle(isOn: $engine.settings.compensateDrift, icon: "arrow.left.and.right", label: "Correct drift", accentColor: .cyan)
                        .help("Correct density drift in compressed water")
                    HUDIconToggle(isOn: $engine.settings.separateParticles, icon: "circle.hexagongrid", label: "Separation", accentColor: .cyan)
                        .help("Keep particles from overlapping")
                    HUDIconToggle(isOn: $engine.settings.showGrid, icon: "grid", label: "Show grid", accentColor: .cyan)
                }
            }

            CommandTile(title: "Restore defaults", icon: "arrow.counterclockwise") {
                spawnCount = Float(WaterSimulationEngine.defaultParticleCount)
                loadScene(engine.resetSystem)
            }
        }
    }

    private var particleControl: some View {
        let count = WaterSimulationEngine.particlePolicy.rounded(spawnCount)
        return VStack(spacing: 6) {
            HStack {
                Label("Spawn particles", systemImage: "circle.hexagongrid.fill")
                    .foregroundStyle(.secondary)
                Spacer()
                if count != engine.selectedParticleCount {
                    Button("Restart to apply") { loadScene(engine.resetSimulation) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.cyan)
                }
                Text(count.formatted()).monospacedDigit()
            }
            .font(.system(size: 11, weight: .semibold))

            // More travel at low counts while retaining the exact 1,000,000 endpoint.
            Slider(
                value: Binding(get: { sqrt(spawnCount) }, set: { spawnCount = $0 * $0 }),
                in: sqrt(Float(ParticleCountPolicy.minimum))...sqrt(Float(engine.particleCountLimit))
            )
            .tint(.cyan)
            .accessibilityLabel("Spawn particles")
            .accessibilityValue(count.formatted())
        }
    }

    #endif

    private func togglePlayback() {
        engine.hideObstacle()
        let pause = isRunning
        if !pause && engine.settings.timeScale == 0 { engine.settings.timeScale = 1 }
        isEditing = false
        engine.isPaused = pause
    }

    private func toggleEditing() {
        if isEditing {
            isEditing = false
        } else {
            engine.isPaused = true
            isDrawerOpen = false
            loadScene(engine.resetSimulation, fit: true)
            isEditing = true
            if controlsHidden { toggleControls() }
        }
    }

    // A scene load is explicit. Pausing or resuming never respawns the water.
    private func loadScene(_ load: () -> Void, fit: Bool = false) {
        if fit { engine.resetViewport() }
        spawnCount = Float(WaterSimulationEngine.particlePolicy.rounded(spawnCount))
        engine.particleCountTarget = spawnCount
        load()
        #if os(iOS)
        isDrawerOpen = false
        #endif
    }

    private func toggleControls() {
        #if os(iOS)
        revealTask?.cancel()
        #endif
        controlsHidden.toggle()
        withAnimation(.easeOut(duration: 0.2)) { showUI = !controlsHidden }
    }

    #if os(iOS)
    private func hideDuringInteraction() {
        revealTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) { showUI = false }
    }

    private func revealAfterInteraction() {
        revealTask?.cancel()
        guard !controlsHidden else { return }
        revealTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) { showUI = true }
        }
    }
    #endif
}

struct WaterInteractionOption: Identifiable {
    let id: Int
    let title: String
    let icon: String
    let color: Color
}

let waterInteractionOptions = [
    WaterInteractionOption(id: 0, title: "Obstacle", icon: "circle.fill", color: .orange),
    WaterInteractionOption(id: 2, title: "Push", icon: "burst.fill", color: .yellow),
    WaterInteractionOption(id: 3, title: "Pour", icon: "drop.fill", color: .cyan),
    WaterInteractionOption(id: 1, title: "Swirl", icon: "tornado", color: .purple),
    WaterInteractionOption(id: 4, title: "Freeze", icon: "snowflake", color: .mint),
    WaterInteractionOption(id: 5, title: "Heat", icon: "flame.fill", color: .red)
]

#if os(iOS)
private struct WaterToolPicker: View {
    @Binding var selection: Int

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                ForEach(waterInteractionOptions) { option in
                    let selected = selection == option.id
                    Button { selection = option.id } label: {
                        Image(systemName: option.icon)
                            .font(.system(size: 13, weight: .bold))
                            .frame(width: 36, height: 36)
                            .foregroundStyle(selected ? option.color : .white.opacity(0.62))
                            .background(selected ? option.color.opacity(0.22) : .white.opacity(0.04), in: Circle())
                            .overlay(Circle().stroke(selected ? option.color.opacity(0.5) : .white.opacity(0.08), lineWidth: 0.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(HUDSpringButtonStyle())
                    .help(option.title)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .fixedSize()
            Menu {
                Picker("Tool", selection: $selection) {
                    ForEach(waterInteractionOptions) { option in
                        Label(option.title, systemImage: option.icon).tag(option.id)
                    }
                }
            } label: {
                if let tool = waterInteractionOptions.first(where: { $0.id == selection }) {
                    Label(tool.title, systemImage: tool.icon)
                        .font(.caption.bold())
                        .foregroundStyle(tool.color)
                        .lineLimit(1)
                }
            }
        }
    }
}

// MARK: - Render Mode Switcher Capsule Grid
struct RenderModeSwitcher: View {
    @Binding var selectedMode: RenderMode

    var body: some View {
        HStack(spacing: 8) {
            ForEach(RenderMode.allCases) { mode in
                Button(action: {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        selectedMode = mode
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 11, weight: .bold))

                        Text(mode.name.uppercased())
                            .font(.system(size: 8, weight: .black))
                            .tracking(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(selectedMode == mode ? Color.cyan.opacity(0.24) : Color.white.opacity(0.04))
                    .foregroundColor(selectedMode == mode ? .white : .white.opacity(0.45))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(selectedMode == mode ? Color.cyan.opacity(0.45) : Color.white.opacity(0.06), lineWidth: 0.5)
                    )
                }
                .buttonStyle(HUDSpringButtonStyle())
            }
        }
    }
}

// MARK: - Water Presets Strip Switcher
struct WaterPresetStrip: View {
    let selectedPreset: WaterPreset
    let onSelect: (WaterPreset) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(WaterPreset.allCases) { preset in
                Button(action: { onSelect(preset) }) {
                    Text(preset.rawValue.uppercased())
                        .font(.system(size: 9, weight: .black))
                        .tracking(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(selectedPreset == preset ? Color.cyan.opacity(0.28) : Color.white.opacity(0.04))
                        .foregroundStyle(selectedPreset == preset ? .white : .white.opacity(0.6))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(selectedPreset == preset ? Color.cyan.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 0.5)
                        )
                }
                .buttonStyle(HUDSpringButtonStyle())
            }
        }
    }
}

// MARK: - Subcomponent: Command Tile
struct CommandTile: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 16)
                Text(title.uppercased())
                    .font(.system(size: 8, weight: .black))
                    .tracking(0.8)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .padding(.horizontal, 10)
            .background(Color.white.opacity(0.04))
            .foregroundColor(.white)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
            )
        }
        .buttonStyle(HUDSpringButtonStyle())
    }
}

#endif

// Platform-Agnostic Visual Effect View
#if os(macOS)
typealias ViewRepresentable = NSViewRepresentable
#elseif os(iOS)
typealias ViewRepresentable = UIViewRepresentable
#endif

struct VisualEffectView: ViewRepresentable {
    #if os(macOS)
    let material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
    #else
    let material: UIBlurEffect.Style
    func makeUIView(context: Context) -> UIVisualEffectView {
        UIVisualEffectView(effect: UIBlurEffect(style: material))
    }
    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {}
    #endif
}

#if os(macOS)
extension NSVisualEffectView.Material {
    static var glassMaterial: NSVisualEffectView.Material { .headerView }
}
#else
extension UIBlurEffect.Style {
    static var glassMaterial: UIBlurEffect.Style { .systemUltraThinMaterial }
}
#endif

private enum WaterEditHandle: CaseIterable, Hashable {
    case lowerLeft
    case lowerRight
    case upperLeft
    case upperRight
}

private struct WaterEditRegionOverlay: View {
    @ObservedObject var engine: WaterSimulationEngine
    let canvasSize: CGSize

    @State private var dragStartRegion: ParticleSpawnRegion2D?
    @State private var lastCanvasSize: CGSize?

    var body: some View {
        let region = engine.editableSpawnRegion
        let rect = screenRect(for: region)

        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.cyan.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.cyan.opacity(0.85), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                )
                .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                .contentShape(Rectangle())
                .gesture(dragGesture(handle: nil))
                .position(x: rect.midX, y: rect.midY)

            HStack(spacing: 5) {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                if rect.width > 110 {
                    Text("Move water")
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.45), in: Capsule())
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)

            ForEach(WaterEditHandle.allCases, id: \.self) { handle in
                handleView(for: handle, in: rect)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(name: "WaterSpawn")
        .task(id: canvasSize) {
            // Rebuild the lattice at the final aspect ratio while editing.
            // A live or paused simulation never mounts this overlay.
            let initial = lastCanvasSize == nil
            lastCanvasSize = canvasSize
            guard !initial else { return }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, dragStartRegion == nil else { return }
            engine.resetSimulation()
        }
        .allowsHitTesting(canvasSize.width > 0 && canvasSize.height > 0)
    }

    private func dragGesture(handle: WaterEditHandle?) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("WaterSpawn"))
            .onChanged { value in
                if dragStartRegion == nil {
                    dragStartRegion = engine.editableSpawnRegion
                }
                guard let start = dragStartRegion else { return }
                let delta = worldDelta(for: value.translation)
                var minPoint = start.min
                var maxPoint = start.max

                switch handle {
                case nil:
                    // Stop the full box at a wall, preserving its size.
                    let margin = max(engine.uniforms.particleRadius, 0.005)
                    let movement = simd_clamp(delta, margin - start.min, engine.uniforms.domainSize - margin - start.max)
                    minPoint += movement
                    maxPoint += movement
                case .lowerLeft:
                    minPoint += delta
                case .lowerRight:
                    minPoint.y += delta.y
                    maxPoint.x += delta.x
                case .upperLeft:
                    minPoint.x += delta.x
                    maxPoint.y += delta.y
                case .upperRight:
                    maxPoint += delta
                }

                engine.setEditableRegion(min: minPoint, max: maxPoint)
            }
            .onEnded { _ in
                // Commit the preview once, even when editing a million particles.
                let end = engine.editableSpawnRegion
                if let start = dragStartRegion, start.min != end.min || start.max != end.max {
                    engine.resetSimulation()
                }
                dragStartRegion = nil
            }
    }

    private func handleView(for handle: WaterEditHandle, in rect: CGRect) -> some View {
        Circle()
            .fill(Color.cyan.opacity(0.95))
            .frame(width: 18, height: 18)
            .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
            .shadow(color: Color.cyan.opacity(0.35), radius: 8, x: 0, y: 0)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
            .gesture(dragGesture(handle: handle))
            .position(handlePosition(handle, in: rect))
    }

    private func screenRect(for region: ParticleSpawnRegion2D) -> CGRect {
        let lowerLeft = worldToScreen(region.min)
        let upperRight = worldToScreen(region.max)
        return CGRect(
            x: min(lowerLeft.x, upperRight.x),
            y: min(lowerLeft.y, upperRight.y),
            width: abs(upperRight.x - lowerLeft.x),
            height: abs(upperRight.y - lowerLeft.y)
        )
    }

    private func handlePosition(_ handle: WaterEditHandle, in rect: CGRect) -> CGPoint {
        let left = handle == .lowerLeft || handle == .upperLeft
        let lower = handle == .lowerLeft || handle == .lowerRight
        let x = left ? rect.minX : rect.maxX
        let y = lower ? rect.maxY : rect.minY
        // Keep the whole 32-point hit target reachable near the tank walls.
        return CGPoint(x: max(16, min(x, canvasSize.width - 16)),
                       y: max(16, min(y, canvasSize.height - 16)))
    }

    private func worldToScreen(_ point: SIMD2<Float>) -> CGPoint {
        let unit = engine.waterViewport.unitPoint(point)
        return CGPoint(x: CGFloat(unit.x) * canvasSize.width, y: CGFloat(unit.y) * canvasSize.height)
    }

    private func worldDelta(for translation: CGSize) -> SIMD2<Float> {
        guard canvasSize.width > 0 && canvasSize.height > 0 else { return .zero }
        return engine.waterViewport.worldDelta(SIMD2(
            Float(translation.width / canvasSize.width), Float(translation.height / canvasSize.height)
        ))
    }
}
