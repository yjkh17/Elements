import SwiftUI
import MetalKit

class InteractiveGasMTKView: MTKView {
    var showUI = true
    var isDrawerOpen = false
    
    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
        if isDrawerOpen {
            return nil
        }
        if showUI {
            if point.y >= self.bounds.height - 100 {
                return nil
            }
            if point.y <= 75 {
                return nil
            }
        }
        return super.hitTest(point)
    }
    #elseif os(iOS)
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if isDrawerOpen {
            return false
        }
        if showUI {
            if point.y <= 100 {
                return false
            }
            if point.y >= self.bounds.height - 85 {
                return false
            }
        }
        return super.point(inside: point, with: event)
    }
    #endif
}

// MARK: - Gas Simulator Metal View Representable
struct GasMetalView: ViewRepresentable {
    @ObservedObject var engine: GasSimulationEngine
    var showUI: Bool
    var isDrawerOpen: Bool
    
    #if os(macOS)
    func makeNSView(context: Context) -> InteractiveGasMTKView { setupView() }
    func updateNSView(_ nsView: InteractiveGasMTKView, context: Context) {
        nsView.showUI = showUI
        nsView.isDrawerOpen = isDrawerOpen
    }
    #elseif os(iOS)
    func makeUIView(context: Context) -> InteractiveGasMTKView { setupView() }
    func updateUIView(_ uiView: InteractiveGasMTKView, context: Context) {
        uiView.showUI = showUI
        uiView.isDrawerOpen = isDrawerOpen
    }
    #endif
    
    private func setupView() -> InteractiveGasMTKView {
        let mtkView = InteractiveGasMTKView()
        mtkView.showUI = showUI
        mtkView.isDrawerOpen = isDrawerOpen
        mtkView.device = engine.device
        mtkView.delegate = engine
        mtkView.isPaused = false
        mtkView.enableSetNeedsDisplay = false
        mtkView.preferredFramesPerSecond = 60
        return mtkView
    }
}

// MARK: - Atmosphere Lab Simulator View
struct GasView: View {
    @StateObject private var engine = GasSimulationEngine()
    var onExit: (() -> Void)? = nil
    
    @State private var canvasSize: CGSize = .zero
    @State private var showUI = true
    @State private var isDrawerOpen = false
    @State private var revealTimer: Timer?
    
    private let accentColor = Color(red: 0.98, green: 0.45, blue: 0.1) // Scientific Orange Theme
    
    var body: some View {
        SimulationHUDContainer(
            title: "Gas",
            subtitle: "Volumetric pressure & gas dynamics",
            accentColor: accentColor,
            statusItems: gasStatusItems,
            isPaused: engine.isPaused,
            showUI: $showUI,
            isDrawerOpen: $isDrawerOpen,
            onExit: { onExit?() }
        ) {
            // Background simulation layer
            GasMetalView(engine: engine, showUI: showUI, isDrawerOpen: isDrawerOpen)
                .ignoresSafeArea()
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            cancelRevealTimer()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showUI = false
                            }
                            
                            let width = Float(canvasSize.width)
                            let height = Float(canvasSize.height)
                            guard width > 1, height > 1 else { return }
                            let x: Float
                            let y: Float
                            
                            if engine.isVertical {
                                x = (1.0 - Float(value.location.y) / height) * Float(engine.gridRes.x)
                                y = (Float(value.location.x) / width) * Float(engine.gridRes.y)
                            } else {
                                x = Float(value.location.x) / width * Float(engine.gridRes.x)
                                y = (Float(value.location.y) / height) * Float(engine.gridRes.y)
                            }
                            
                            engine.moveMainObstacle(x: x, y: y)
                        }
                        .onEnded { _ in
                            scheduleRevealAfterInteraction()
                        }
                )
                .simultaneousGesture(
                    TapGesture(count: 2)
                        .onEnded {
                            cancelRevealTimer()
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                showUI.toggle()
                            }
                        }
                )
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { 
                                canvasSize = geo.size
                                engine.updateResolution(to: geo.size)
                            }
                            .onChange(of: geo.size) { _, newValue in
                                canvasSize = newValue
                                engine.updateResolution(to: newValue)
                            }
                    }
                )
        } bottomContent: {
            // Bottom floating dock: Play/Pause, Reset, Obstacle Centering, Volumetric Toggle, Settings Trigger
            HStack(spacing: 12) {
                // Play / Pause Toggle
                Button(action: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        engine.isPaused.toggle()
                    }
                }) {
                    Image(systemName: engine.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(engine.isPaused ? Color.green.opacity(0.24) : Color.white.opacity(0.08))
                        .foregroundColor(engine.isPaused ? .green : .white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(engine.isPaused ? Color.green.opacity(0.4) : Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
                .help(engine.isPaused ? "Resume simulation" : "Pause simulation")
                
                // Reset Button
                Button(action: {
                    engine.reset()
                }) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
                .help("Reset simulation")
                
                // Center Obstacle Quick Button
                Button(action: {
                    engine.moveMainObstacle(
                        x: Float(engine.gridRes.x) * 0.4,
                        y: Float(engine.gridRes.y) * 0.5
                    )
                }) {
                    Image(systemName: "scope")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
                .help("Center interaction obstacle")
                
                // Dark Volume Render Toggle Quick Action
                Button(action: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        engine.darkVolumeRender.toggle()
                    }
                }) {
                    Image(systemName: engine.darkVolumeRender ? "moon.stars.fill" : "sun.max")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(engine.darkVolumeRender ? accentColor.opacity(0.24) : Color.white.opacity(0.08))
                        .foregroundColor(engine.darkVolumeRender ? accentColor : .white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(engine.darkVolumeRender ? accentColor.opacity(0.4) : Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
                .help("Toggle volume render shading")
                
                Divider()
                    .frame(height: 24)
                    .background(Color.white.opacity(0.15))
                
                // Control Drawer Trigger
                Button(action: {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                        isDrawerOpen.toggle()
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .bold))
                        Text("CONTROLS")
                            .font(.system(size: 9, weight: .black))
                            .tracking(1)
                    }
                    .foregroundColor(.white)
                    .frame(height: 38)
                    .padding(.horizontal, 14)
                    .background(isDrawerOpen ? accentColor.opacity(0.25) : Color.white.opacity(0.08))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(isDrawerOpen ? accentColor.opacity(0.5) : Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
            }
        } drawerContent: {
            VStack(alignment: .leading, spacing: 22) {
                // Section 1: SCENARIOS
                HUDControlSection(title: "Pressure Scenarios", icon: "map.fill") {
                    VStack(spacing: 8) {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(GasScenario.allCases, id: \.self) { scenario in
                                let isSelected = engine.currentScenario == scenario
                                Button {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                        engine.currentScenario = scenario
                                        engine.reset()
                                    }
                                } label: {
                                    VStack(spacing: 5) {
                                        Image(systemName: scenarioIcon(for: scenario))
                                            .font(.system(size: 13, weight: .bold))
                                        Text(scenarioName(for: scenario).uppercased())
                                            .font(.system(size: 8, weight: .black))
                                            .tracking(0.5)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 52)
                                    .background(isSelected ? accentColor.opacity(0.24) : Color.white.opacity(0.04))
                                    .foregroundColor(isSelected ? accentColor : .white.opacity(0.5))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12)
                                            .stroke(isSelected ? accentColor.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(HUDSpringButtonStyle())
                            }
                        }
                    }
                }
                
                // Section 2: PHYSICS DYNAMICS
                HUDControlSection(title: "Atmosphere Physics", icon: "wind") {
                    VStack(spacing: 12) {
                        HUDSliderItem(label: "Wind Speed", icon: "gauge.with.dots.needle.bottom.50percent", value: $engine.windSpeed, range: 0...12.0, accentColor: accentColor)
                        HUDSliderItem(label: "Thermal Buoyancy", icon: "arrow.up.circle", value: $engine.buoyancyStrength, range: -1.0...1.0, accentColor: accentColor)
                        HUDSliderItem(label: "Micro Vorticity", icon: "vortex", value: $engine.vorticityStrength, range: 0...1.2, accentColor: accentColor)
                        HUDSliderItem(label: "Pressure Solver Iterations", icon: "sum", value: $engine.solverIterations, range: 20...140, format: "%.0f", accentColor: accentColor)
                    }
                }
                
                // Section 3: VISUAL OVERLAYS & RENDERING
                HUDControlSection(title: "Volumetric Visuals", icon: "eye.fill") {
                    VStack(spacing: 14) {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            HUDIconToggle(isOn: $engine.darkVolumeRender, icon: "moon.stars.fill", label: "Volume Shading", accentColor: accentColor)
                            HUDIconToggle(isOn: $engine.showSmoke, icon: "smoke.fill", label: "Smoke density", accentColor: accentColor)
                            HUDIconToggle(isOn: $engine.showPressure, icon: "p.circle.fill", label: "Pressure map", accentColor: accentColor)
                            HUDIconToggle(isOn: $engine.showVelocity, icon: "speedometer", label: "Velocity map", accentColor: accentColor)
                            HUDIconToggle(isOn: $engine.showVorticity, icon: "tornado", label: "Vorticity field", accentColor: accentColor)
                            HUDIconToggle(isOn: $engine.showStreamlines, icon: "wave.3.forward", label: "Streamlines", accentColor: accentColor)
                            HUDIconToggle(isOn: $engine.overrelax, icon: "bolt.fill", label: "SOR Solver", accentColor: accentColor)
                        }
                        
                        VStack(spacing: 12) {
                            HUDSliderItem(label: "Smoke Density Factor", icon: "circle.hexagongrid.fill", value: $engine.smokeDensity, range: 0.4...3.0, accentColor: accentColor)
                            HUDSliderItem(label: "Pressure Glow", icon: "thermometer.medium", value: $engine.pressureIntensity, range: 0...1.2, accentColor: accentColor)
                            HUDSliderItem(label: "Vorticity Intensity", icon: "sparkles", value: $engine.vorticityIntensity, range: 0...1.0, accentColor: accentColor)
                        }
                    }
                }
                
                // Section 4: RESET SYSTEM
                HUDControlSection(title: "Sandbox Calibration", icon: "gearshape") {
                    Button(action: {
                        engine.reset()
                    }) {
                        Label("CRITICAL SYSTEM RESET", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 9, weight: .black))
                            .tracking(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(Color.red.opacity(0.14))
                            .foregroundColor(.red)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.red.opacity(0.35), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(HUDSpringButtonStyle())
                }
            }
        }
        .simulatorShortcuts(
            onExit: { onExit?() },
            onPlayPause: { engine.isPaused.toggle() },
            onReset: { engine.reset() },
            onSelectPreset: { index in
                let scenarios = GasScenario.allCases
                if index < scenarios.count {
                    engine.currentScenario = scenarios[index]
                    engine.reset()
                }
            }
        )
    }
    
    // MARK: - Atmosphere Status Metrics Map
    private var gasStatusItems: [LabStatusItem] {
        [
            LabStatusItem(title: "Scenario", value: engine.currentScenario.rawValue),
            LabStatusItem(title: "Grid", value: "\(engine.gridRes.x)x\(engine.gridRes.y)"),
            LabStatusItem(title: "Wind", value: String(format: "%.1f", engine.windSpeed)),
            LabStatusItem(title: "Swirl", value: String(format: "%.2f", engine.vorticityStrength))
        ]
    }
    
    // MARK: - Scenario Helper Mappings
    private func scenarioIcon(for scenario: GasScenario) -> String {
        switch scenario {
        case .windTunnel: return "wind"
        case .hiresTunnel: return "wind.snow"
        case .tank: return "square.stack.3d.down.right.fill"
        case .paint: return "paintpalette.fill"
        }
    }
    
    private func scenarioName(for scenario: GasScenario) -> String {
        switch scenario {
        case .windTunnel: return "Wind Tunnel"
        case .hiresTunnel: return "Hires Tunnel"
        case .tank: return "Gas Tank"
        case .paint: return "Paint"
        }
    }
    
    // MARK: - Autohide Timer Methods
    private func scheduleRevealAfterInteraction() {
        revealTimer?.invalidate()
        revealTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: false) { _ in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                showUI = true
            }
        }
    }
    
    private func cancelRevealTimer() {
        revealTimer?.invalidate()
        revealTimer = nil
    }
}
