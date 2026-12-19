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

    mutating func magnify(by factor: Float, around anchor: SIMD2<Float>, movingTo destination: SIMD2<Float>? = nil) {
        let fixedPoint = worldPoint(anchor)
        zoom = min(max(zoom * factor, 1), 10)
        offset += fixedPoint - worldPoint(destination ?? anchor)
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
    var onDoubleTap: () -> Void
    var excludedControls: [String: CGRect] = [:]

    #if os(macOS)
    func makeNSView(context: Context) -> InteractiveMTKView {
        setupView()
    }

    func updateNSView(_ view: InteractiveMTKView, context: Context) {
        configure(view)
    }
    #elseif os(iOS)
    func makeUIView(context: Context) -> InteractiveMTKView {
        let view = setupView()
        view.isMultipleTouchEnabled = true
        return view
    }

    func updateUIView(_ view: InteractiveMTKView, context: Context) {
        configure(view)
        view.validateStroke()
    }

    static func dismantleUIView(_ view: InteractiveMTKView, coordinator: ()) {
        view.cancelStroke()
    }
    #endif

    private func configure(_ view: InteractiveMTKView) {
        view.engine = engine
        view.showUI = showUI
        view.isDrawerOpen = isDrawerOpen
        view.isEditing = isEditing
        view.onDoubleTap = onDoubleTap
        view.excludedControls = excludedControls
        #if os(macOS)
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
    var excludedControls: [String: CGRect] = [:]
    var onDoubleTap: (() -> Void)?

    var canUseTool: Bool {
        guard let engine, !isEditing else { return false }
        #if os(macOS)
        if engine.settings.interactionMode == WaterInteractionOption.terrain.id { return true }
        #endif
        return !engine.isPaused && engine.settings.timeScale > 0
    }

    func unitPoint(_ point: CGPoint) -> SIMD2<Float> {
        SIMD2(Float(point.x / max(bounds.width, 1)), Float(point.y / max(bounds.height, 1)))
    }

    func useTool(at unit: SIMD2<Float>, reset: Bool) {
        guard let engine else { return }
        let world = engine.waterViewport.worldPoint(simd_clamp(unit, .zero, .one))
        #if os(macOS)
        engine.setObstacle(x: world.x, y: world.y, reset: reset, invertTerrain: optionHeld)
        #else
        engine.setObstacle(x: world.x, y: world.y, reset: reset)
        #endif
    }

    #if os(macOS)
    private var usingTool = false
    private var optionHeld = false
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
        optionHeld = event.modifierFlags.contains(.option)
        hoverPoint = convert(event.locationInWindow, from: nil)
        refreshBrushPreview()
    }

    override func flagsChanged(with event: NSEvent) {
        optionHeld = event.modifierFlags.contains(.option)
        refreshBrushPreview()
        super.flagsChanged(with: event)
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
        let carving = tool?.id == WaterInteractionOption.terrain.id && (engine.settings.terrainCarve != optionHeld)
        let color = carving ? Color.waterCarve : (tool?.color ?? .white)
        previewRing.borderColor = NSColor(color).withAlphaComponent(0.78).cgColor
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
        optionHeld = event.modifierFlags.contains(.option)
        refreshBrushPreview()
        useTool(at: pointer(event), reset: true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard usingTool, canUseTool else { return }
        optionHeld = event.modifierFlags.contains(.option)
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
    private enum Stroke {
        case idle
        case waiting(CGPoint)
        case drawing(Int)
    }

    private var stroke: Stroke = .idle
    private var holdTask: Task<Void, Never>?
    private var previousPair: (center: SIMD2<Float>, span: CGFloat)?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard !isEditing else { return false }
        if showUI && excludedControls.values.contains(where: { $0.contains(point) }) { return false }
        return super.point(inside: point, with: event)
    }

    // Read the whole contact set so a second finger ends a stroke immediately,
    // even before either finger travels far enough to recognize a pinch.
    private func canvasPoints(_ touches: Set<UITouch>, _ event: UIEvent?) -> [CGPoint] {
        (event?.touches(for: self) ?? touches).compactMap { touch in
            guard touch.phase != .ended && touch.phase != .cancelled else { return nil }
            return touch.location(in: self)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        updateGesture(canvasPoints(touches, event), phase: .began)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        updateGesture(canvasPoints(touches, event), phase: .moved)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        updateGesture(canvasPoints(touches, event), phase: .ended, tapCount: touches.first?.tapCount ?? 0)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        updateGesture([], phase: .cancelled)
    }

    func updateGesture(_ points: [CGPoint], phase: UITouch.Phase, tapCount: Int = 0) {
        guard !isEditing, phase != .cancelled else {
            previousPair = nil
            cancelStroke()
            return
        }
        if points.count == 2 {
            cancelStroke()
            let a = points[0], b = points[1]
            let center = unitPoint(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
            let span = max(8, hypot(a.x - b.x, a.y - b.y))
            if phase == .moved, let old = previousPair {
                // Apply pan and zoom together, preserving the water under the midpoint.
                engine?.waterViewport.magnify(by: Float(span / old.span), around: old.center, movingTo: center)
            }
            previousPair = (center, span)
            return
        }

        previousPair = nil
        if phase == .ended || points.count != 1 {
            if phase == .ended, points.isEmpty, tapCount == 2, case .waiting = stroke {
                onDoubleTap?()
            }
            cancelStroke()
            return
        }

        let point = points[0]
        if phase == .began {
            stroke = .waiting(point)
            // Let quick taps pass through without pouring water or pushing it.
            holdTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let self, case .waiting = self.stroke else { return }
                self.beginStroke(at: point)
            }
        } else if case let .waiting(origin) = stroke {
            if hypot(point.x - origin.x, point.y - origin.y) >= 5 { beginStroke(at: point) }
        } else if case .drawing = stroke, canUseTool {
            useTool(at: unitPoint(point), reset: false)
        }
        // An idle finger left behind by a pinch never becomes a brush.
    }

    private func beginStroke(at point: CGPoint) {
        guard let engine, canUseTool else { return }
        stroke = .drawing(engine.settings.interactionMode)
        useTool(at: unitPoint(point), reset: true)
    }

    fileprivate func validateStroke() {
        if case let .drawing(mode) = stroke, !canUseTool || mode != engine?.settings.interactionMode {
            cancelStroke()
        }
    }

    fileprivate func cancelStroke() {
        holdTask?.cancel()
        holdTask = nil
        if case .drawing = stroke { engine?.hideObstacle() }
        stroke = .idle
    }
    #endif
}
