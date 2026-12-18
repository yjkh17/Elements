import SwiftUI
import MetalKit

// MARK: - Tensile Sheet Lab Simulator View
struct ClothView: View {
    @StateObject var engine = ClothSimulationEngine()
    var onExit: (() -> Void)?
    
    @State private var isDragging = false
    @State private var showUI = true
    @State private var isDrawerOpen = false
    @State private var revealTimer: Timer?
    @State private var lastDragLocation: CGPoint = .zero
    @State private var baseCameraDistance: Float = 1.3  // Match engine's initial cameraDistance
    
    private let accentColor = Color(red: 0.58, green: 0.35, blue: 0.95) // Scientific Indigo Theme
    
    var body: some View {
        GeometryReader { geometry in
            SimulationHUDContainer(
                title: "Cloth",
                subtitle: "XPBD elastic cloth solver",
                accentColor: accentColor,
                statusItems: clothStatusItems,
                isPaused: engine.isPaused,
                showUI: $showUI,
                isDrawerOpen: $isDrawerOpen,
                onExit: { onExit?() }
            ) {
                // Background simulation layer
                ClothMetalView(engine: engine, showUI: showUI, isDrawerOpen: isDrawerOpen)
                    .ignoresSafeArea()
                    #if os(iOS)
                    .overlay(
                        MultiTouchControlView(engine: engine) {
                            cancelRevealTimer()
                            if showUI {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showUI = false
                                }
                            }
                        }
                    )
                    #else
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                cancelRevealTimer()
                                if showUI {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showUI = false
                                    }
                                }
                                
                                if !isDragging {
                                    isDragging = true
                                    lastDragLocation = value.startLocation
                                    // Decide mode: grab cloth or rotate camera
                                    if engine.isNearCloth(screenPoint: value.startLocation, viewSize: geometry.size) {
                                        engine.interactionMode = .grabbing
                                        engine.startGrab(at: value.startLocation, viewSize: geometry.size)
                                    } else {
                                        engine.interactionMode = .rotating
                                    }
                                }
                                
                                // Continue based on mode
                                switch engine.interactionMode {
                                case .grabbing:
                                    engine.moveGrab(to: value.location)
                                case .rotating:
                                    let deltaX = Float(value.location.x - lastDragLocation.x)
                                    let deltaY = Float(value.location.y - lastDragLocation.y)
                                    engine.rotateCamera(deltaX: deltaX, deltaY: -deltaY)
                                case .none:
                                    break
                                }
                                lastDragLocation = value.location
                            }
                            .onEnded { _ in
                                if engine.interactionMode == .grabbing {
                                    engine.endGrab()
                                }
                                engine.interactionMode = .none
                                isDragging = false
                                scheduleRevealAfterInteraction()
                            }
                    )
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { value in
                                let scale = Float(value)
                                let newDistance = baseCameraDistance / scale
                                engine.cameraDistance = max(0.5, min(5.0, newDistance))
                            }
                            .onEnded { _ in
                                baseCameraDistance = engine.cameraDistance
                            }
                    )
                    #endif
                    .simultaneousGesture(
                        TapGesture(count: 2)
                            .onEnded {
                                cancelRevealTimer()
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                    showUI.toggle()
                                }
                            }
                    )
            } bottomContent: {
                // Bottom floating dock: Play/Pause, Reset, Wireframe Toggle, Camera Reset, Settings Drawer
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
                        engine.resetSimulation()
                        engine.isPaused = true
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
                    
                    // Edges Wireframe Toggle
                    Button(action: {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            engine.showWireframe.toggle()
                        }
                    }) {
                        Image(systemName: engine.showWireframe ? "square.grid.2x2.fill" : "square.grid.2x2")
                            .font(.system(size: 13, weight: .bold))
                            .frame(width: 38, height: 38)
                            .background(engine.showWireframe ? accentColor.opacity(0.24) : Color.white.opacity(0.08))
                            .foregroundColor(engine.showWireframe ? accentColor : .white)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(engine.showWireframe ? accentColor.opacity(0.4) : Color.white.opacity(0.12), lineWidth: 0.5))
                    }
                    .buttonStyle(HUDSpringButtonStyle())
                    .help("Toggle wireframe mesh lines")
                    
                    // Recenter Camera View
                    Button(action: {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            engine.cameraYaw = 0
                            engine.cameraPitch = 0.3
                            engine.cameraDistance = 1.3
                        }
                    }) {
                        Image(systemName: "camera.metering.center.weighted")
                            .font(.system(size: 13, weight: .bold))
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.08))
                            .foregroundColor(.white)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                    }
                    .buttonStyle(HUDSpringButtonStyle())
                    .help("Center camera view")
                    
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
                    // Section 1: FABRIC PHYSICS
                    HUDControlSection(title: "Elastic Dynamics", icon: "square.grid.3x3.fill") {
                        VStack(spacing: 12) {
                            HUDSliderItem(label: "Bending Compliance", icon: "hand.tap.fill", value: $engine.compliance, range: 0...10.0, format: "%.1f", accentColor: accentColor)
                        }
                    }
                    
                    // Section 2: CAMERA VIEWPORT
                    HUDControlSection(title: "Camera & Optics", icon: "camera.fill") {
                        VStack(spacing: 12) {
                            HUDSliderItem(label: "Camera Distance", icon: "arrow.up.and.down.and.arrow.left.and.right", value: $engine.cameraDistance, range: 0.5...5.0, accentColor: accentColor)
                            HUDSliderItem(label: "Camera Pitch", icon: "arrow.up.and.down", value: $engine.cameraPitch, range: -1.0...1.5, accentColor: accentColor)
                            HUDSliderItem(label: "Camera Yaw", icon: "arrow.left.and.right", value: $engine.cameraYaw, range: -3.14...3.14, accentColor: accentColor)
                        }
                    }
                    
                    // Section 3: VISUAL MODE
                    HUDControlSection(title: "Rendering Mode", icon: "eye.fill") {
                        VStack(spacing: 14) {
                            HUDIconToggle(isOn: $engine.showWireframe, icon: "square.grid.2x2.fill", label: "Wireframe Mesh", accentColor: accentColor)
                        }
                    }
                    
                    // Section 4: RESET SYSTEM
                    HUDControlSection(title: "Fabric Calibration", icon: "gearshape") {
                        Button(action: {
                            engine.resetSimulation()
                            engine.isPaused = true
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
    }
    
    // MARK: - Tensile Sheet Status Metrics Map
    private var clothStatusItems: [LabStatusItem] {
        [
            LabStatusItem(title: "Nodes", value: "\(engine.particles.count)"),
            LabStatusItem(title: "Substeps", value: "\(engine.numSubsteps)"),
            LabStatusItem(title: "Zoom", value: String(format: "%.2fx", engine.cameraDistance))
        ]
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

// MARK: - OS Specific View Representable Helper
#if os(macOS)
typealias ClothViewRepresentable = NSViewRepresentable
#else
typealias ClothViewRepresentable = UIViewRepresentable
#endif

class InteractiveClothMTKView: MTKView {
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

// MARK: - Cloth Metal View Representable
struct ClothMetalView: ClothViewRepresentable {
    @ObservedObject var engine: ClothSimulationEngine
    var showUI: Bool
    var isDrawerOpen: Bool
    
    #if os(macOS)
    func makeNSView(context: Context) -> InteractiveClothMTKView { setupView() }
    func updateNSView(_ view: InteractiveClothMTKView, context: Context) {
        view.showUI = showUI
        view.isDrawerOpen = isDrawerOpen
    }
    #else
    func makeUIView(context: Context) -> InteractiveClothMTKView { setupView() }
    func updateUIView(_ view: InteractiveClothMTKView, context: Context) {
        view.showUI = showUI
        view.isDrawerOpen = isDrawerOpen
    }
    #endif
    
    private func setupView() -> InteractiveClothMTKView {
        let mtkView = InteractiveClothMTKView()
        mtkView.showUI = showUI
        mtkView.isDrawerOpen = isDrawerOpen
        mtkView.device = engine.device
        mtkView.delegate = engine
        mtkView.depthStencilPixelFormat = .depth32Float
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.preferredFramesPerSecond = 60
        mtkView.clearColor = MTLClearColor(red: 0.1, green: 0.1, blue: 0.15, alpha: 1.0)
        mtkView.clearDepth = 1.0
        mtkView.isPaused = false
        mtkView.enableSetNeedsDisplay = false
        return mtkView
    }
}
