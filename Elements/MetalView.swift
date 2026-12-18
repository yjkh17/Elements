import SwiftUI
import MetalKit
import simd

// The camera uses a top-left origin and unit coordinates on every platform.
// Keep input and the spawn editor in the same space, independent of Retina scale.
struct WaterViewport {
    let domain: SIMD2<Float>
    var zoom: Float
    var offset: SIMD2<Float>

    func worldDelta(_ unitDelta: SIMD2<Float>) -> SIMD2<Float> {
        unitDelta * SIMD2(1, -1) * domain / zoom
    }

    func worldPoint(_ unitPoint: SIMD2<Float>) -> SIMD2<Float> {
        domain * 0.5 + offset + worldDelta(unitPoint - 0.5)
    }

    func unitPoint(_ worldPoint: SIMD2<Float>) -> SIMD2<Float> {
        (worldPoint - domain * 0.5 - offset) * zoom / domain * SIMD2(1, -1) + 0.5
    }

    mutating func magnify(by factor: Float, around anchor: SIMD2<Float>) {
        let fixedPoint = worldPoint(anchor)
        zoom = min(max(zoom * factor, 1), 10)
        offset += fixedPoint - worldPoint(anchor)
        constrain()
    }

    mutating func pan(by translation: SIMD2<Float>) {
        offset -= worldDelta(translation)
        constrain()
    }

    private mutating func constrain() {
        let limit = domain * (0.5 - 0.5 / zoom)
        offset = simd_clamp(offset, -limit, limit)
    }
}

extension WaterSimulationEngine {
    var waterViewport: WaterViewport {
        get { WaterViewport(domain: uniforms.domainSize, zoom: settings.zoomLevel, offset: settings.zoomOffset) }
        set {
            guard settings.zoomLevel != newValue.zoom || settings.zoomOffset != newValue.offset else { return }
            var updated = settings
            updated.zoomLevel = newValue.zoom
            updated.zoomOffset = newValue.offset
            settings = updated
        }
    }
}

struct MetalView: ViewRepresentable {
    @ObservedObject var engine: WaterSimulationEngine
    var showUI: Bool
    var isDrawerOpen: Bool
    var isEditing: Bool
    #if os(iOS)
    var onInteractionStart: () -> Void
    var onInteractionEnd: () -> Void
    #endif
    var onDoubleTap: () -> Void

    #if os(macOS)
    var excludedControls: [String: CGRect] = [:]

    func makeNSView(context: Context) -> InteractiveMTKView {
        setupView()
    }

    func updateNSView(_ view: InteractiveMTKView, context: Context) {
        configure(view)
    }
    #elseif os(iOS)
    func makeUIView(context: Context) -> InteractiveMTKView {
        let view = setupView()
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 2
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = context.coordinator
        view.addGestureRecognizer(pinch)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
        return view
    }

    func updateUIView(_ view: InteractiveMTKView, context: Context) {
        configure(view)
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: MetalView
        private var usingTool = false

        init(parent: MetalView) {
            self.parent = parent
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            parent.onDoubleTap()
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let view = gesture.view as? InteractiveMTKView else { return }
            if gesture.state == .began {
                endTool()
                parent.onInteractionStart()
            }
            if gesture.state == .began || gesture.state == .changed {
                let point = view.unitPoint(gesture.location(in: view))
                parent.engine.waterViewport.magnify(by: Float(gesture.scale), around: point)
                gesture.scale = 1
            } else {
                parent.onInteractionEnd()
            }
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? InteractiveMTKView else { return }
            guard gesture.state == .began || gesture.state == .changed else {
                endTool()
                return
            }
            let translation = gesture.translation(in: view)
            gesture.setTranslation(.zero, in: view)
            if gesture.numberOfTouches == 2 {
                endTool()
                parent.engine.waterViewport.pan(by: view.unitPoint(translation))
            } else if view.canUseTool && (gesture.state == .began || usingTool) {
                if !usingTool { parent.onInteractionStart() }
                view.useTool(at: view.unitPoint(gesture.location(in: view)), reset: !usingTool)
                usingTool = true
            }
        }

        private func endTool() {
            guard usingTool else { return }
            usingTool = false
            parent.engine.hideObstacle()
            parent.onInteractionEnd()
        }
    }
    #endif

    private func configure(_ view: InteractiveMTKView) {
        view.engine = engine
        view.showUI = showUI
        view.isDrawerOpen = isDrawerOpen
        view.isEditing = isEditing
        #if os(macOS)
        view.onDoubleTap = onDoubleTap
        view.excludedControls = excludedControls
        view.enableSteering(engine.settings.useGyro && !isEditing)
        view.refreshBrushPreview()
        #endif
    }

    private func setupView() -> InteractiveMTKView {
        let view = InteractiveMTKView(frame: .zero, device: engine.device)
        configure(view)
        view.delegate = engine
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 8.0 / 255, green: 19.0 / 255, blue: 33.0 / 255, alpha: 1)
        return view
    }
}

final class InteractiveMTKView: MTKView {
    weak var engine: WaterSimulationEngine?
    var showUI = true
    var isDrawerOpen = false
    var isEditing = false

    var canUseTool: Bool {
        guard let engine else { return false }
        #if os(iOS)
        guard !isDrawerOpen else { return false }
        #endif
        return !isEditing && !engine.isPaused && engine.settings.timeScale > 0
    }

    func unitPoint(_ point: CGPoint) -> SIMD2<Float> {
        SIMD2(Float(point.x / max(bounds.width, 1)), Float(point.y / max(bounds.height, 1)))
    }

    func useTool(at unit: SIMD2<Float>, reset: Bool) {
        guard let engine else { return }
        let world = engine.waterViewport.worldPoint(simd_clamp(unit, .zero, .one))
        engine.setObstacle(x: world.x, y: world.y, reset: reset)
    }

    #if os(macOS)
    var excludedControls: [String: CGRect] = [:]
    var onDoubleTap: (() -> Void)?
    private var usingTool = false
    private var lastPan: SIMD2<Float>?
    private var steering = false
    private var tracking: NSTrackingArea?
    private var hoverPoint: CGPoint?
    private let previewRing = CALayer()

    override var acceptsFirstResponder: Bool { true }

    func enableSteering(_ enabled: Bool) {
        guard steering != enabled else { return }
        steering = enabled
        if enabled { window?.makeFirstResponder(self) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if steering { window?.makeFirstResponder(self) }
    }

    private func topLeft(_ point: CGPoint) -> CGPoint {
        isFlipped ? point : CGPoint(x: point.x, y: bounds.height - point.y)
    }

    private func overControls(_ point: CGPoint) -> Bool {
        showUI && excludedControls.values.contains { $0.contains(topLeft(point)) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isEditing, !overControls(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        hoverPoint = convert(event.locationInWindow, from: nil)
        refreshBrushPreview()
    }

    override func mouseExited(with event: NSEvent) {
        hoverPoint = nil
        refreshBrushPreview()
    }

    // A lightweight layer follows the cursor without changing the solver's
    // contact point or publishing a SwiftUI update for every mouse movement.
    func refreshBrushPreview() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let engine, let point = hoverPoint, showUI, canUseTool,
              !usingTool, lastPan == nil, bounds.contains(point), !overControls(point) else {
            previewRing.isHidden = true
            return
        }
        if previewRing.superlayer == nil {
            previewRing.name = "Water brush preview"
            previewRing.borderWidth = 1.25
            previewRing.shadowColor = NSColor.black.cgColor
            previewRing.shadowOpacity = 0.7
            previewRing.shadowRadius = 2
            previewRing.shadowOffset = .zero
            layer?.addSublayer(previewRing)
        }
        let tool = waterInteractionOptions.first { $0.id == engine.settings.interactionMode }
        let camera = engine.waterViewport
        let radius = bounds.height * CGFloat(engine.brushRadius * camera.zoom / camera.domain.y)
        let world = camera.worldPoint(unitPoint(topLeft(point)))
        let center = camera.unitPoint(engine.brushCenter(world))
        previewRing.position = topLeft(CGPoint(x: CGFloat(center.x) * bounds.width, y: CGFloat(center.y) * bounds.height))
        previewRing.bounds = CGRect(x: 0, y: 0, width: 2 * radius, height: 2 * radius)
        previewRing.cornerRadius = radius
        previewRing.borderColor = NSColor(tool?.color ?? .white).withAlphaComponent(0.78).cgColor
        previewRing.isHidden = false
    }

    private func pointer(_ event: NSEvent) -> SIMD2<Float> {
        unitPoint(topLeft(convert(event.locationInWindow, from: nil)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            onDoubleTap?()
            return
        }
        guard canUseTool else { return }
        usingTool = true
        refreshBrushPreview()
        useTool(at: pointer(event), reset: true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard usingTool, canUseTool else { return }
        useTool(at: pointer(event), reset: false)
    }

    override func mouseUp(with event: NSEvent) {
        endTool()
        mouseMoved(with: event)
    }

    private func endTool() {
        guard usingTool else { return }
        usingTool = false
        engine?.hideObstacle()
    }

    override func resignFirstResponder() -> Bool {
        endTool()
        lastPan = nil
        return super.resignFirstResponder()
    }

    override func rightMouseDown(with event: NSEvent) {
        lastPan = pointer(event)
        refreshBrushPreview()
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard let previous = lastPan else { return }
        let point = pointer(event)
        engine?.waterViewport.pan(by: point - previous)
        lastPan = point
    }

    override func rightMouseUp(with event: NSEvent) {
        lastPan = nil
        mouseMoved(with: event)
    }

    override func magnify(with event: NSEvent) {
        engine?.waterViewport.magnify(by: 1 + Float(event.magnification), around: pointer(event))
    }

    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            let rate: Float = event.hasPreciseScrollingDeltas ? 0.01 : 0.12
            let amount = min(max(Float(event.scrollingDeltaY) * rate, -0.6), 0.6)
            engine?.waterViewport.magnify(by: exp(amount), around: pointer(event))
        } else {
            let delta = CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY)
            engine?.waterViewport.pan(by: unitPoint(delta))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let engine, steering, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        var gravity = engine.macOSKeyGravity
        switch event.keyCode {
        case 123: gravity.x -= 0.8
        case 124: gravity.x += 0.8
        case 125: gravity.y -= 0.8
        case 126: gravity.y += 0.8
        default:
            super.keyDown(with: event)
            return
        }
        engine.macOSKeyGravity = gravity * (25 / max(length(gravity), 25))
    }
    #elseif os(iOS)
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if isDrawerOpen || isEditing { return false }
        if showUI && (point.y <= 100 || point.y >= bounds.height - 85) { return false }
        return super.point(inside: point, with: event)
    }
    #endif
}
