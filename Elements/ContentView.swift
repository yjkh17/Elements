import SwiftUI

// MARK: - Simulator Type Enum
enum SimulatorType: String, CaseIterable, Identifiable {
    case water
    case gas
    case cloth
    case fluid
    case sand

    var id: String { rawValue }

    var title: String {
        switch self {
        case .water: return "Water"
        case .gas: return "Gas"
        case .cloth: return "Cloth"
        case .fluid: return "Fluid"
        case .sand: return "Sand"
        }
    }
    
    var techSubtitle: String {
        switch self {
        case .water: return "MULTI-PHASE LIQUID DYNAMICS"
        case .gas: return "VOLUMETRIC FLUID DYNAMICS"
        case .cloth: return "XPBD ELASTIC CLOTH SOLVER"
        case .fluid: return "PIC/FLIP PARTICLE SANDBOX"
        case .sand: return "GRANULAR FLOW"
        }
    }

    var subtitle: String {
        switch self {
        case .water: return "Break a dam, stir a vortex, or brush the surface to freeze water and turn it to steam."
        case .gas: return "Real-time Eulerian pressure fields, grid divergence, smoke density, and micro-vorticity."
        case .cloth: return "High-fidelity constraints-based cloth with dynamic wind vector fields, pin editing, and custom normal mapping."
        case .fluid: return "Dual-species Particle-In-Cell / Fluid-Implicit-Particle solver with real-time shadow casting and ambient occlusion."
        case .sand: return "Shape a bed of grains, drop a suspended block, or release two banks of sand. Adjust friction and push the grains with a swipe."
        }
    }

    var icon: String {
        switch self {
        case .water: return "drop.fill"
        case .gas: return "wind"
        case .cloth: return "square.grid.3x3.fill"
        case .fluid: return "bubbles.and.sparkles.fill"
        case .sand: return "circle.hexagongrid.fill"
        }
    }

    var accent: Color {
        switch self {
        case .water: return Color(red: 0.05, green: 0.65, blue: 0.95)
        case .gas: return Color(red: 0.98, green: 0.45, blue: 0.1)
        case .cloth: return Color(red: 0.58, green: 0.35, blue: 0.95)
        case .fluid: return Color(red: 0.1, green: 0.35, blue: 0.95)
        case .sand: return Color(red: 0.85, green: 0.52, blue: 0.16)
        }
    }

    var secondaryAccent: Color {
        switch self {
        case .water: return Color(red: 0.5, green: 0.9, blue: 1.0)
        case .gas: return Color(red: 1.0, green: 0.75, blue: 0.4)
        case .cloth: return Color(red: 0.95, green: 0.5, blue: 0.85)
        case .fluid: return Color(red: 0.3, green: 0.85, blue: 0.98)
        case .sand: return Color(red: 1, green: 0.82, blue: 0.46)
        }
    }

    var metrics: [String] {
        switch self {
        case .water: return ["Up to 1M particles", "2D PIC/FLIP", "Ice & vapor"]
        case .gas: return ["Eulerian Grid", "Swirl Vorticity", "SOR relaxation"]
        case .cloth: return ["XPBD Solver", "Normal Shading", "Custom Anchor Pins"]
        case .fluid: return ["PIC/FLIP Solver", "Ambient Occlusion", "60 FPS Native"]
        case .sand: return ["Compact Packing", "Grain Friction", "Swipe Force"]
        }
    }
}

// MARK: - Main Content View Coordinator
struct ContentView: View {
    @State private var selectedSimulator: SimulatorType?
    @State private var highlightedSimulator: SimulatorType = .water

    var body: some View {
        ZStack {
            if let selectedSimulator {
                simulatorView(for: selectedSimulator)
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity))
            } else {
                #if os(iOS)
                TouchStudioView(launch: launch)
                    .transition(.opacity)
                #else
                MainMenuView(highlightedSimulator: $highlightedSimulator, launch: launch)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                #endif
            }
        }
    }

    @ViewBuilder
    private func simulatorView(for simulator: SimulatorType) -> some View {
        switch simulator {
        case .water:
            WaterView(onExit: exitToMenu)
        case .gas:
            GasView(onExit: exitToMenu)
        case .cloth:
            ClothView(onExit: exitToMenu)
        case .fluid:
            FluidView(onExit: exitToMenu)
        case .sand:
            SandView(onExit: exitToMenu)
        }
    }

    private func launch(_ simulator: SimulatorType) {
        withAnimation(.spring(response: 0.46, dampingFraction: 0.85)) {
            selectedSimulator = simulator
        }
    }

    private func exitToMenu() {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) {
            selectedSimulator = nil
        }
    }
}

// MARK: - Redesigned Main Menu View
struct MainMenuView: View {
    @Binding var highlightedSimulator: SimulatorType
    let launch: (SimulatorType) -> Void

    var body: some View {
        GeometryReader { proxy in
            let isCompact = proxy.size.width < 920

            ZStack {
                // Interactive animated glowing background
                MainMenuBackground(highlightedSimulator: highlightedSimulator)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 32) {
                        // Title / Header
                        MainMenuHeader()
                            .padding(.top, 24)

                        if isCompact {
                            // Vertical stack of cards for compact sizing
                            VStack(spacing: 16) {
                                ForEach(SimulatorType.allCases) { simulator in
                                    SimulatorLaunchCard(
                                        simulator: simulator,
                                        isHighlighted: highlightedSimulator == simulator,
                                        action: { launch(simulator) }
                                    )
                                    .onHoverCompat { isHovering in
                                        if isHovering {
                                            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                                                highlightedSimulator = simulator
                                            }
                                        }
                                    }
                                }
                            }
                        } else {
                            // High-end split layout
                            HStack(alignment: .top, spacing: 28) {
                                // Left Side: Interactive Deck of Modules
                                VStack(spacing: 14) {
                                    ForEach(SimulatorType.allCases) { simulator in
                                        SimulatorLaunchCard(
                                            simulator: simulator,
                                            isHighlighted: highlightedSimulator == simulator,
                                            action: { launch(simulator) }
                                        )
                                        .onHoverCompat { isHovering in
                                            if isHovering {
                                                withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                                                    highlightedSimulator = simulator
                                                }
                                            }
                                        }
                                    }
                                }
                                .frame(width: max(320, proxy.size.width * 0.35))
                                
                                // Right Side: Glassmorphic Launcher Deck
                                SimulatorDetailPanel(simulator: highlightedSimulator) {
                                    launch(highlightedSimulator)
                                }
                                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                                .id(highlightedSimulator.id) // Forces redraw for spring animation
                            }
                        }
                    }
                    .frame(maxWidth: 1100, alignment: .leading)
                    .padding(.horizontal, isCompact ? 20 : 48)
                    .padding(.top, isCompact ? 28 : 48)
                    .padding(.bottom, 48)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Sci-Fi Studio Header
struct MainMenuHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "atom")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.cyan, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                
                Text("ELEMENTS")
                    .font(.system(size: 14, weight: .black, design: .rounded))
                    .tracking(4.0)
                    .foregroundStyle(.white.opacity(0.8))
            }

            Text("Physics Sandbox Studio")
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            Text("Explore five simulations and see how they respond to gravity, motion, and touch.")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 680, alignment: .leading)
        }
    }
}

// MARK: - Premium Glassmorphic Launch Card
struct SimulatorLaunchCard: View {
    let simulator: SimulatorType
    let isHighlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                // Neon-tinted Icon Container
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(simulator.accent.opacity(isHighlighted ? 0.28 : 0.08))
                    
                    Image(systemName: simulator.icon)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(isHighlighted ? simulator.secondaryAccent : simulator.accent)
                }
                .frame(width: 48, height: 48)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(simulator.accent.opacity(isHighlighted ? 0.5 : 0.15), lineWidth: 0.5)
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(simulator.title)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    
                    Text(simulator.techSubtitle)
                        .font(.system(size: 9, weight: .black))
                        .tracking(1.0)
                        .foregroundStyle(isHighlighted ? simulator.secondaryAccent.opacity(0.85) : .white.opacity(0.35))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isHighlighted ? simulator.secondaryAccent : Color.white.opacity(0.2))
                    .offset(x: isHighlighted ? 4 : 0)
                    .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isHighlighted)
            }
            .padding(16)
            .frame(minHeight: 80)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(isHighlighted ? .white.opacity(0.08) : .white.opacity(0.035))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isHighlighted ? simulator.accent.opacity(0.5) : Color.white.opacity(0.06), lineWidth: isHighlighted ? 1.0 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PlainButtonStyle())
        .scaleEffect(isHighlighted ? 1.015 : 1.0)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isHighlighted)
    }
}

// MARK: - Sci-Fi Detailed Simulator Control Deck
struct SimulatorDetailPanel: View {
    let simulator: SimulatorType
    let launch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Futuristic Concentric Ring Visualizer
            ZStack {
                RoundedRectangle(cornerRadius: 20)
                    .fill(
                        LinearGradient(
                            colors: [
                                simulator.accent.opacity(0.18),
                                simulator.secondaryAccent.opacity(0.04),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                
                SimulatorPreviewMark(simulator: simulator)
            }
            .frame(height: 240)
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
            )
            
            // Description & Info
            VStack(alignment: .leading, spacing: 8) {
                Text(simulator.title.uppercased())
                    .font(.system(size: 26, weight: .black, design: .rounded))
                    .tracking(1.5)
                    .foregroundStyle(.white)
                
                Text(simulator.techSubtitle)
                    .font(.system(size: 10, weight: .black))
                    .tracking(2.0)
                    .foregroundStyle(simulator.secondaryAccent)
                
                Text(simulator.subtitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineSpacing(4)
                    .padding(.top, 4)
            }
            
            // Tags/Metrics row
            HStack(spacing: 8) {
                ForEach(simulator.metrics, id: \.self) { metric in
                    Text(metric.uppercased())
                        .font(.system(size: 8, weight: .black))
                        .tracking(1.0)
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(simulator.accent.opacity(0.14))
                        )
                        .overlay(
                            Capsule()
                                .stroke(simulator.accent.opacity(0.35), lineWidth: 0.5)
                        )
                }
            }
            
            // Premium Launch Button
            Button(action: launch) {
                HStack(spacing: 8) {
                    Text("LAUNCH SANDBOX")
                        .font(.system(size: 12, weight: .black, design: .rounded))
                        .tracking(1.5)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    LinearGradient(
                        colors: [simulator.accent, simulator.secondaryAccent],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: simulator.accent.opacity(0.35), radius: 18, x: 0, y: 8)
            }
            .buttonStyle(HUDSpringButtonStyle())
            .padding(.top, 8)
        }
        .padding(24)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.35), radius: 30, x: 0, y: 15)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
        )
    }
}

// MARK: - Sci-Fi Concentric Ring Orbit Animation
struct SimulatorPreviewMark: View {
    let simulator: SimulatorType
    @State private var rotateDegree: Double = 0.0

    var body: some View {
        ZStack {
            // Concentric orbit rings
            ForEach(0..<4, id: \.self) { index in
                Circle()
                    .stroke(
                        simulator.secondaryAccent.opacity(0.08 + Double(index) * 0.05),
                        style: StrokeStyle(lineWidth: 1.0, lineCap: .round, dash: [4, 8 + CGFloat(index * 4)])
                    )
                    .frame(width: CGFloat(120 + index * 42), height: CGFloat(120 + index * 42))
                    .rotationEffect(.degrees(rotateDegree * Double(index + 1) * 0.25))
            }

            // Central Glowing Module Icon
            Image(systemName: simulator.icon)
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(
                    LinearGradient(
                        colors: [simulator.secondaryAccent, simulator.accent],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .shadow(color: simulator.accent.opacity(0.55), radius: 25, y: 5)
        }
        .onAppear {
            withAnimation(.linear(duration: 20).repeatForever(autoreverses: false)) {
                rotateDegree = 360
            }
        }
    }
}

// MARK: - Interactive Neon Mesh Background
struct MainMenuBackground: View {
    let highlightedSimulator: SimulatorType

    var body: some View {
        ZStack {
            // Dark base background
            Color(red: 0.04, green: 0.045, blue: 0.055)
                .ignoresSafeArea()

            // Morphing glowing radial ambient mesh
            RadialGradient(
                colors: [highlightedSimulator.accent.opacity(0.18), .clear],
                center: .topTrailing,
                startRadius: 50,
                endRadius: 550
            )
            .ignoresSafeArea()
            .animation(.spring(response: 0.65, dampingFraction: 0.8), value: highlightedSimulator)
            
            RadialGradient(
                colors: [highlightedSimulator.secondaryAccent.opacity(0.12), .clear],
                center: .bottomLeading,
                startRadius: 50,
                endRadius: 650
            )
            .ignoresSafeArea()
            .animation(.spring(response: 0.65, dampingFraction: 0.8), value: highlightedSimulator)

            // Technical Grid Overlay
            Canvas { context, size in
                let spacing: CGFloat = 46
                var path = Path()
                
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += spacing
                }
                
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += spacing
                }
                context.stroke(path, with: .color(.white.opacity(0.02)), lineWidth: 1)
            }
        }
    }
}
