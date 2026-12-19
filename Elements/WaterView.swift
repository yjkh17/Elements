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

    @State private var isEditing = false
    @State private var controlFrames: [String: CGRect] = [:]
    @State private var showUI = true
    @State private var isDrawerOpen = false
    @State private var spawnCount = Float(WaterSimulationEngine.defaultParticleCount)

    private var isRunning: Bool {
        !isEditing && !engine.isPaused && engine.settings.timeScale > 0
    }

    var body: some View {
        GeometryReader { geometry in
            canvas(safeArea: geometry.safeAreaInsets)
                .overlay {
                    WaterControlsView(
                        engine: engine, isRunning: isRunning, isEditing: isEditing,
                        isVisible: showUI, inspectorOpen: $isDrawerOpen, spawnCount: $spawnCount,
                        onExit: { onExit?() }, togglePlayback: togglePlayback, toggleEditing: toggleEditing,
                        toggleControls: toggleControls, loadScene: loadScene, safeArea: geometry.safeAreaInsets
                    )
                    .onPreferenceChange(WaterControlFrames.self) { controlFrames = $0 }
                }
                .ignoresSafeArea()
        }
        .onChange(of: engine.settings.useGravity) { _, enabled in
            if !enabled { engine.settings.useGyro = false }
        }
        .onChange(of: engine.settings.useGyro) { _, enabled in
            if enabled { engine.settings.useGravity = true }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { engine.isPaused = isEditing }
        .onDisappear {
            engine.hideObstacle()
            engine.isPaused = true
        }
        .simulatorShortcuts(
            onExit: {
                if !showUI {
                    toggleControls()
                    return
                }
                if isEditing && !isDrawerOpen {
                    toggleEditing()
                    return
                }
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

    private func canvas(safeArea: EdgeInsets) -> some View {
        MetalView(
            engine: engine, showUI: showUI, isDrawerOpen: isDrawerOpen, isEditing: isEditing,
            onDoubleTap: toggleControls, excludedControls: controlFrames
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if isEditing {
                GeometryReader { proxy in
                    WaterEditRegionOverlay(engine: engine, canvasSize: proxy.size, safeArea: safeArea)
                }
            }
        }
    }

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
            if !showUI { toggleControls() }
        }
    }

    // A scene load is explicit. Pausing or resuming never respawns the water.
    private func loadScene(_ load: () -> Void, fit: Bool = false) {
        if fit { engine.resetViewport() }
        spawnCount = Float(WaterSimulationEngine.particlePolicy.rounded(spawnCount))
        engine.particleCountTarget = spawnCount
        load()
    }

    private func toggleControls() {
        withAnimation(.easeOut(duration: 0.2)) { showUI.toggle() }
    }
}

struct WaterInteractionOption: Identifiable {
    let id: Int
    let title: String
    let icon: String?
    let color: Color

    static let sand = WaterInteractionOption(id: 6, title: "Sand", icon: nil, color: .waterSand)
    #if os(macOS)
    static let terrain = WaterInteractionOption(id: 7, title: "Terrain", icon: "mountain.2.fill", color: .waterTerrain)
    #endif
}

private let sharedWaterTools = [
    WaterInteractionOption(id: 0, title: "Obstacle", icon: "circle.fill", color: .orange),
    WaterInteractionOption(id: 2, title: "Push", icon: "burst.fill", color: .yellow),
    WaterInteractionOption(id: 3, title: "Pour", icon: "drop.fill", color: .cyan),
    WaterInteractionOption.sand,
    WaterInteractionOption(id: 1, title: "Swirl", icon: "tornado", color: .purple),
    WaterInteractionOption(id: 4, title: "Freeze", icon: "snowflake", color: .mint),
    WaterInteractionOption(id: 5, title: "Heat", icon: "flame.fill", color: .red)
]

#if os(macOS)
let waterInteractionOptions = sharedWaterTools + [.terrain]
#else
let waterInteractionOptions = sharedWaterTools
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
    let safeArea: EdgeInsets

    #if os(iOS)
    private let handleSize: CGFloat = 44
    #else
    private let handleSize: CGFloat = 32
    #endif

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
            .frame(width: handleSize, height: handleSize)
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
        // Keep the whole hit target reachable at the tank walls and around cutouts.
        let inset = handleSize / 2
        #if os(iOS)
        return CGPoint(x: max(safeArea.leading + inset, min(x, canvasSize.width - safeArea.trailing - inset)),
                       y: max(safeArea.top + inset, min(y, canvasSize.height - safeArea.bottom - inset)))
        #else
        return CGPoint(x: max(inset, min(x, canvasSize.width - inset)),
                       y: max(inset, min(y, canvasSize.height - inset)))
        #endif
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
