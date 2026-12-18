import SwiftUI
import MetalKit
import simd
#if os(iOS)
import Combine
import CoreMotion
#endif

// MARK: - Fluid Simulation State Enum
enum FluidSimState: String {
    case editing = "Editing"
    case simulating = "Simulating"
}

#if os(iOS)
final class FluidMotionController: ObservableObject {
    private let motionManager = CMMotionManager()
    private let smoothingFactor: Float = 0.14
    private var calibrationOffset = SIMD2<Float>(0, 0)
    private var smoothedTilt = SIMD2<Float>(0, 0)
    private var lastRawTilt = SIMD2<Float>(0, 0)
    @Published var gravityVector = SIMD3<Float>(0, -1, 0)

    func setEnabled(_ enabled: Bool) {
        enabled ? start() : stopAndReset()
    }

    func calibrate() {
        calibrationOffset = lastRawTilt
        smoothedTilt = .zero
        gravityVector = SIMD3<Float>(0, -1, 0)
    }

    private func start() {
        guard !motionManager.isDeviceMotionActive else { return }
        guard motionManager.isDeviceMotionAvailable else {
            gravityVector = SIMD3<Float>(0, -1, 0)
            return
        }

        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let gravity = motion?.gravity else { return }
            let rawTilt = SIMD2<Float>(Float(gravity.x), Float(-gravity.y))
            self.lastRawTilt = rawTilt
            let calibratedTilt = rawTilt - self.calibrationOffset
            self.smoothedTilt += (calibratedTilt - self.smoothedTilt) * self.smoothingFactor

            let tiltedGravity = SIMD3<Float>(self.smoothedTilt.x, -0.25, self.smoothedTilt.y)
            let vectorLength = simd_length(tiltedGravity)
            self.gravityVector = vectorLength > 0.001 ? tiltedGravity / vectorLength : SIMD3<Float>(0, -1, 0)
        }
    }

    private func stopAndReset() {
        motionManager.stopDeviceMotionUpdates()
        smoothedTilt = .zero
        gravityVector = SIMD3<Float>(0, -1, 0)
    }

    deinit {
        motionManager.stopDeviceMotionUpdates()
    }
}

private struct FluidGravityIndicator: View {
    let vector: SIMD3<Float>
    let isActive: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 0.5))

            Circle()
                .stroke(.white.opacity(0.18), lineWidth: 1)
                .frame(width: 34, height: 34)

            Circle()
                .fill(isActive ? Color.green : Color.white.opacity(0.45))
                .frame(width: 7, height: 7)
                .offset(indicatorOffset)

            Image(systemName: "arrow.up")
                .font(.system(size: 10, weight: .black))
                .foregroundColor(isActive ? .green : .white.opacity(0.45))
                .rotationEffect(.radians(indicatorAngle))
        }
        .frame(width: 50, height: 50)
        .shadow(color: .black.opacity(0.2), radius: 10, x: 0, y: 4)
        .opacity(isActive ? 1 : 0.55)
    }

    private var indicatorOffset: CGSize {
        CGSize(width: CGFloat(vector.x) * 14, height: CGFloat(vector.z) * 14)
    }

    private var indicatorAngle: Double {
        Double(atan2(vector.x, -vector.z))
    }
}
#endif

// MARK: - Quantum Fluid Lab Simulator View
struct FluidView: View {
    var onExit: (() -> Void)? = nil
    var labTitle: String = "Fluid"
    var material: ParticleLabMaterial = .fluid

    @State private var gravityEnabled = true
    @State private var coreMotionGravityEnabled = false
    @State private var viscosity: Float = 0.99
    @State private var transferMode: FluidTransferMode = .hybrid
    @State private var renderMode: FluidRenderMode = .surfaceMesh
    @State private var sandFriction: Float = 0.72
    @State private var sandSwipePushForce: Float = 1.0
    @State private var particleCountTarget: Float = Float(FluidPreset.damBreak.estimatedParticleCount(density: MetalFluidSimulation.defaultDensity))
    @State private var appliedParticleCountTarget: Float = Float(FluidPreset.damBreak.estimatedParticleCount(density: MetalFluidSimulation.defaultDensity))
    @State private var speed: Float = 1.0 / 60.0
    @State private var state = FluidSimState.editing
    @State private var qualityMode: ParticleLabQualityMode = .balanced
    @State private var automaticQualityEnabled = true
    @State private var shadowsEnabled = true
    @State private var ambientOcclusionEnabled = true
    @State private var preset = FluidPreset.damBreak
    @State private var resetToken = UUID()
    @State private var runningParticleCount: Int?
    @State private var fps: Double = 0.0
    
    @State private var showUI = true
    @State private var isDrawerOpen = false
    #if os(iOS)
    @StateObject private var motionController = FluidMotionController()
    #endif
    
    private let accentColor = Color(red: 0.15, green: 0.55, blue: 0.95) // Scientific Sapphire Blue Theme

    var body: some View {
        SimulationHUDContainer(
            title: labTitle,
            subtitle: "PIC/FLIP particle solver",
            accentColor: accentColor,
            statusItems: fluidStatusItems,
            isPaused: state == .editing,
            showUI: $showUI,
            isDrawerOpen: $isDrawerOpen,
            onExit: { onExit?() }
        ) {
            // Background Metal Simulation View
            FluidMetalView(
                gravityEnabled: gravityEnabled,
                gravityVector: gravityVector,
                viscosity: viscosity,
                transferMode: transferMode,
                renderMode: material == .fluid ? renderMode : .particleSpheres,
                particleDensity: particleDensity,
                speed: speed,
                isSimulating: state == .simulating,
                qualityMode: qualityMode,
                shadowsEnabled: shadowsEnabled,
                ambientOcclusionEnabled: ambientOcclusionEnabled,
                preset: preset,
                showObstacle: false,
                orbitObstacle: false,
                obstacleRadius: 3.5,
                material: material,
                materialFriction: material == .sand ? sandFriction : 0,
                swipePushForce: material == .sand ? sandSwipePushForce : 1.0,
                resetToken: resetToken,
                showUI: showUI,
                isDrawerOpen: isDrawerOpen,
                performanceHandler: { stats in
                    fps = stats.framesPerSecond
                    runningParticleCount = stats.particleCount
                }
            )
            .background(Color(red: 0.93, green: 0.93, blue: 0.91))
            .ignoresSafeArea()
            .simultaneousGesture(
                TapGesture(count: 2)
                    .onEnded {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            showUI.toggle()
                        }
                    }
            )
            #if os(iOS)
            .overlay(alignment: .topTrailing) {
                Text("\(Int(fps.rounded())) FPS")
                    .font(.system(size: 11, weight: .black, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 10, x: 0, y: 4)
                    .padding(.top, 58)
                    .padding(.trailing, 12)
                    .opacity(showUI ? 1 : 0)
            }
            .overlay(alignment: .topLeading) {
                FluidGravityIndicator(vector: gravityVector, isActive: coreMotionGravityEnabled)
                    .padding(.top, 54)
                    .padding(.leading, 12)
                    .opacity(showUI ? 1 : 0)
            }
            #endif
        } bottomContent: {
            // Bottom floating dock: Play/Pause, Reset, Gravity Toggle, settings drawer trigger
            HStack(spacing: 10) {
                // Play / Pause Toggle (Simulating vs Editing)
                Button(action: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        state = state == .simulating ? .editing : .simulating
                        if state == .simulating {
                            applyPendingParticleSetupAndReset()
                        }
                    }
                }) {
                    Image(systemName: state == .simulating ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 42, height: 42)
                        .background(state == .simulating ? Color.green.opacity(0.24) : Color.white.opacity(0.08))
                        .foregroundColor(state == .simulating ? .green : .white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(state == .simulating ? Color.green.opacity(0.4) : Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
                .help(state == .simulating ? "Switch to Edit mode" : "Start \(labTitle) simulation")
                
                // Reset Button
                Button(action: {
                    applyPendingParticleSetupAndReset()
                }) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 42, height: 42)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
                .help("Reset \(labTitle) boxes")
                
                // Gravity Toggle Button
                Button(action: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        setGravityEnabled(!gravityEnabled)
                    }
                }) {
                    Image(systemName: gravityEnabled ? "arrow.down" : "arrow.up.and.down")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 42, height: 42)
                        .background(gravityEnabled ? accentColor.opacity(0.24) : Color.white.opacity(0.08))
                        .foregroundColor(gravityEnabled ? accentColor : .white)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(gravityEnabled ? accentColor.opacity(0.4) : Color.white.opacity(0.12), lineWidth: 0.5))
                }
                .buttonStyle(HUDSpringButtonStyle())
                .help("Toggle simulation gravity")
                
                Divider()
                    .frame(height: 24)
                    .background(Color.white.opacity(0.15))
                
                // Control Drawer Trigger
                Button(action: {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                        isDrawerOpen.toggle()
                    }
                }) {
                    #if os(iOS)
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 42, height: 42)
                        .background(isDrawerOpen ? accentColor.opacity(0.25) : Color.white.opacity(0.08))
                        .clipShape(Circle())
                        .overlay(Circle().stroke(isDrawerOpen ? accentColor.opacity(0.5) : Color.white.opacity(0.12), lineWidth: 0.5))
                    #else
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
                    #endif
                }
                .buttonStyle(HUDSpringButtonStyle())
            }
        } drawerContent: {
            VStack(alignment: .leading, spacing: 22) {
                // Section 1: PRESETS / SCENARIOS
                HUDControlSection(title: "Quantum Presets", icon: "square.fill.on.square.fill") {
                    VStack(spacing: 8) {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(FluidPreset.allCases) { item in
                                let isSelected = preset == item
                                Button(action: {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                                        preset = item
                                        applyPendingParticleSetupAndReset()
                                    }
                                }) {
                                    VStack(spacing: 5) {
                                        Image(systemName: presetIcon(for: item))
                                            .font(.system(size: 13, weight: .bold))
                                        Text(item.title.uppercased())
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
                
                // Section 2: PHYSICS ENGINE OPTIONS
                HUDControlSection(title: "Solver Physics", icon: "slider.horizontal.3") {
                    VStack(spacing: 12) {
                        HUDIconToggle(isOn: $gravityEnabled, icon: "arrow.down", label: "Gravity Force", accentColor: accentColor)
                            .onChange(of: gravityEnabled) { _, enabled in
                                if !enabled {
                                    disableCoreMotionGravity()
                                }
                            }

                        #if os(iOS)
                        HUDIconToggle(isOn: $coreMotionGravityEnabled, icon: "gyroscope", label: "Core Motion", accentColor: .green)
                            .onChange(of: coreMotionGravityEnabled) { _, enabled in
                                if enabled {
                                    gravityEnabled = true
                                }
                                motionController.setEnabled(enabled)
                            }
                        #endif

                        HStack(spacing: 8) {
                            ForEach(ParticleLabQualityMode.allCases) { mode in
                                let isSelected = qualityMode == mode
                                Button {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                                        qualityMode = mode
                                        automaticQualityEnabled = false
                                    }
                                } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: mode.icon)
                                            .font(.system(size: 11, weight: .bold))
                                        Text(mode.title.uppercased())
                                            .font(.system(size: 7, weight: .black))
                                            .tracking(0.4)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.75)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 38)
                                    .background(isSelected ? accentColor.opacity(0.18) : Color.white.opacity(0.035))
                                    .foregroundColor(isSelected ? accentColor : .white.opacity(0.56))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(isSelected ? accentColor.opacity(0.36) : Color.white.opacity(0.08), lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(HUDSpringButtonStyle())
                                .help("\(mode.title) quality")
                            }
                        }
                        
                        if state == .editing {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label {
                                        Text("PARTICLE COUNT")
                                            .font(.system(size: 9, weight: .black))
                                            .tracking(1.2)
                                    } icon: {
                                        Image(systemName: "circle.hexagongrid.fill")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                    .foregroundColor(.white.opacity(0.55))
                                    
                                    Spacer()
                                    
                                    Text(formatParticleCount(pendingParticleCount))
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.52))
                                }
                                
                                Slider(
                                    value: $particleCountTarget,
                                    in: Float(ParticleCountPolicy.minimum)...Float(MetalFluidSimulation.maxParticleCount)
                                )
                                    .accentColor(accentColor)
                            }
                            .padding(.vertical, 4)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Label {
                                    Text("TRANSFER")
                                        .font(.system(size: 9, weight: .black))
                                        .tracking(1.2)
                                } icon: {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .foregroundColor(.white.opacity(0.55))

                                HStack(spacing: 8) {
                                    ForEach(FluidTransferMode.allCases) { mode in
                                        Button {
                                            transferMode = mode
                                        } label: {
                                            Text(mode.title)
                                                .font(.system(size: 10, weight: .black, design: .rounded))
                                                .tracking(1.0)
                                                .foregroundColor(transferMode == mode ? .white : .white.opacity(0.58))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 9)
                                                .background(
                                                    Capsule()
                                                        .fill(transferMode == mode ? accentColor.opacity(0.78) : Color.white.opacity(0.08))
                                                )
                                        }
                                        .buttonStyle(HUDSpringButtonStyle())
                                        .help(mode.title)
                                    }
                                }
                            }
                            .padding(.vertical, 4)

                            if material == .sand {
                                HUDSliderItem(label: "Grain Friction", icon: "circle.hexagongrid.fill", value: $sandFriction, range: 0.0...1.0, accentColor: accentColor)
                                HUDSliderItem(label: "Swipe Push Force", icon: "hand.draw.fill", value: $sandSwipePushForce, range: 0.0...4.0, accentColor: accentColor)
                            } else {
                                HUDSliderItem(label: "Viscosity (Fluidity)", icon: "drop.fill", value: $viscosity, range: 0.5...0.99, accentColor: accentColor)
                            }
                            HUDSliderItem(label: "Time scale speed", icon: "clock.fill", value: $speed, range: 0.0...0.02, accentColor: accentColor)
                        }
                    }
                }
                
                // Section 3: RENDERING PIPELINE
                HUDControlSection(title: "Render Pipeline", icon: "eye.fill") {
                    VStack(spacing: 12) {
                        if material == .fluid {
                            VStack(alignment: .leading, spacing: 8) {
                                Label {
                                    Text("FLUID SKIN")
                                        .font(.system(size: 9, weight: .black))
                                        .tracking(1.2)
                                } icon: {
                                    Image(systemName: "water.waves")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                .foregroundColor(.white.opacity(0.55))

                                HStack(spacing: 8) {
                                    ForEach(FluidRenderMode.allCases) { mode in
                                        Button {
                                            renderMode = mode
                                        } label: {
                                            Text(mode.title)
                                                .font(.system(size: 9, weight: .black, design: .rounded))
                                                .tracking(0.8)
                                                .foregroundColor(renderMode == mode ? .white : .white.opacity(0.58))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.7)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 9)
                                                .background(
                                                    Capsule()
                                                        .fill(renderMode == mode ? accentColor.opacity(0.78) : Color.white.opacity(0.08))
                                                )
                                        }
                                        .buttonStyle(HUDSpringButtonStyle())
                                        .help(mode.title)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        HUDIconToggle(isOn: $shadowsEnabled, icon: "shadow", label: "Shadow Mapping", accentColor: accentColor)
                        HUDIconToggle(isOn: $ambientOcclusionEnabled, icon: "circle.lefthalf.striped.horizontal", label: "Ambient Occlusion", accentColor: accentColor)
                    }
                }

                // Section 4: RESET SYSTEM
                HUDControlSection(title: "Fluid Calibration", icon: "gearshape") {
                    VStack(spacing: 10) {
                        #if os(iOS)
                        Button(action: {
                            motionController.calibrate()
                        }) {
                            Label("CALIBRATE MOTION", systemImage: "scope")
                                .font(.system(size: 9, weight: .black))
                                .tracking(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 42)
                                .background(coreMotionGravityEnabled ? Color.green.opacity(0.16) : Color.white.opacity(0.04))
                                .foregroundColor(coreMotionGravityEnabled ? .green : .white.opacity(0.55))
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(coreMotionGravityEnabled ? Color.green.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(HUDSpringButtonStyle())
                        .disabled(!coreMotionGravityEnabled)
                        #endif

                        Button(action: {
                            applyPendingParticleSetupAndReset()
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
        }
        .simulatorShortcuts(
            onExit: { onExit?() },
            onPlayPause: {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    state = state == .simulating ? .editing : .simulating
                    if state == .simulating {
                        applyPendingParticleSetupAndReset()
                    }
                }
            },
            onReset: { applyPendingParticleSetupAndReset() },
            onToggleGravity: { setGravityEnabled(!gravityEnabled) },
            onSelectPreset: { index in
                let presets = FluidPreset.allCases
                if index < presets.count {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                        preset = presets[index]
                        applyPendingParticleSetupAndReset()
                    }
                }
            }
        )
    }

    // MARK: - Fluid Status Metrics Map
    private var fluidStatusItems: [LabStatusItem] {
        [
            LabStatusItem(title: "Preset", value: preset.title.uppercased()),
            LabStatusItem(title: "Particles", value: formatParticleCount(actualParticleCount)),
            LabStatusItem(title: "Quality", value: qualityMode.title.uppercased()),
            LabStatusItem(title: "FPS", value: String(format: "%.1f", fps)),
            LabStatusItem(title: "State", value: state == .simulating ? "RUNNING" : "SETUP")
        ]
    }

    private var particleDensity: Float {
        preset.density(forParticleCount: Int(appliedParticleCountTarget.rounded()), material: material)
    }

    private var actualParticleCount: Int {
        runningParticleCount ?? preset.estimatedParticleCount(density: particleDensity, material: material)
    }

    private var pendingParticleCount: Int {
        MetalFluidSimulation.particlePolicy.rounded(particleCountTarget)
    }

    private func applyPendingParticleSetupAndReset() {
        appliedParticleCountTarget = Float(pendingParticleCount)
        if automaticQualityEnabled {
            qualityMode = ParticleLabResetPolicy.automaticQualityMode(forParticleCount: pendingParticleCount)
        }
        resetToken = UUID()
    }

    private var gravityVector: SIMD3<Float> {
        #if os(iOS)
        coreMotionGravityEnabled ? motionController.gravityVector : SIMD3<Float>(0, -1, 0)
        #else
        SIMD3<Float>(0, -1, 0)
        #endif
    }

    private func setGravityEnabled(_ enabled: Bool) {
        gravityEnabled = enabled
        if !enabled {
            disableCoreMotionGravity()
        }
    }

    private func disableCoreMotionGravity() {
        #if os(iOS)
        coreMotionGravityEnabled = false
        motionController.setEnabled(false)
        #endif
    }

    private func formatParticleCount(_ count: Int) -> String {
        count.formatted(.number.grouping(.automatic))
    }
    
    // MARK: - Preset Icon Mappings
    private func presetIcon(for item: FluidPreset) -> String {
        switch item {
        case .damBreak: return "water.waves"
        case .blockDrop: return "square.stack.3d.down.forward.fill"
        case .doubleSplash: return "drop.triangle.fill"
        }
    }
}
