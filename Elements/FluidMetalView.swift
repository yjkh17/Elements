//
//  FluidMetalView.swift
//  Fluid
//
//  Created by Yousef Jawdat on 19/05/2026.
//

import MetalKit
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

#if os(macOS)
typealias FluidViewRepresentable = NSViewRepresentable
#elseif os(iOS)
typealias FluidViewRepresentable = UIViewRepresentable
#endif

struct FluidMetalView: FluidViewRepresentable {
    var gravityEnabled: Bool
    var gravityVector: SIMD3<Float>
    var viscosity: Float
    var transferMode: FluidTransferMode
    var renderMode: FluidRenderMode
    var particleDensity: Float
    var speed: Float
    var isSimulating: Bool
    var qualityMode: ParticleLabQualityMode
    var shadowsEnabled: Bool
    var ambientOcclusionEnabled: Bool
    var preset: FluidPreset
    var showObstacle: Bool
    var orbitObstacle: Bool
    var obstacleRadius: Float
    var material: ParticleLabMaterial = .fluid
    var materialFriction: Float = 0.72
    var swipePushForce: Float = 1.0
    var resetToken: UUID
    var showUI: Bool
    var isDrawerOpen: Bool
    var performanceHandler: (FluidPerformanceStats) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    #if os(macOS)
    func makeNSView(context: Context) -> InteractiveMetalView {
        makePlatformView(context: context)
    }

    func updateNSView(_ nsView: InteractiveMetalView, context: Context) {
        updatePlatformView(nsView, context: context)
    }
    #elseif os(iOS)
    func makeUIView(context: Context) -> InteractiveMetalView {
        makePlatformView(context: context)
    }

    func updateUIView(_ uiView: InteractiveMetalView, context: Context) {
        updatePlatformView(uiView, context: context)
    }
    #endif

    private func makePlatformView(context: Context) -> InteractiveMetalView {
        let metalView = InteractiveMetalView()
        metalView.showUI = showUI
        metalView.isDrawerOpen = isDrawerOpen
        metalView.device = MetalContext.shared.device
        metalView.colorPixelFormat = .bgra8Unorm
        metalView.depthStencilPixelFormat = .depth32Float
        metalView.clearColor = MTLClearColor(red: 0.93, green: 0.93, blue: 0.91, alpha: 1)
        metalView.preferredFramesPerSecond = 60
        metalView.framebufferOnly = true

        guard let device = metalView.device else {
            metalView.unsupportedMessage = "Metal is not available on this Mac."
            return metalView
        }

        let renderer = FluidRenderer(device: device, view: metalView)
        context.coordinator.performanceHandler = performanceHandler
        renderer.performanceHandler = { [weak coordinator = context.coordinator] stats in
            DispatchQueue.main.async {
                coordinator?.performanceHandler(stats)
            }
        }
        context.coordinator.renderer = renderer
        metalView.delegate = renderer
        metalView.pointerHandler = { [weak renderer, weak metalView] point in
            guard let metalView else { return }
            renderer?.setPointer(metalView.normalizedPoint(point))
        }
        metalView.dragHandler = { [weak renderer] delta in
            renderer?.handleCameraDrag(delta: SIMD2<Float>(Float(delta.x), Float(-delta.y)))
        }
        metalView.dragStateHandler = { [weak renderer] dragging in
            renderer?.setCameraDragging(dragging)
        }
        metalView.scrollHandler = { [weak renderer] delta in
            renderer?.zoomCamera(deltaY: Float(delta))
        }
        metalView.magnifyHandler = { [weak renderer] magnification in
            renderer?.pinchZoom(magnification: Float(magnification))
        }
        metalView.mouseDownHandler = { [weak renderer] norm, isSpace, isShift in
            renderer?.handleMouseDown(norm: norm, isSpace: isSpace, isShift: isShift)
        }
        metalView.mouseUpHandler = { [weak renderer] norm, isSpace, isShift in
            renderer?.handleMouseUp(norm: norm, isSpace: isSpace, isShift: isShift)
        }
        metalView.mouseMovedHandler = { [weak renderer] norm, isSpace, isShift in
            renderer?.handleMouseMoved(norm: norm, isSpace: isSpace, isShift: isShift)
        }
        metalView.mouseDraggedHandler = { [weak renderer] norm, delta, isSpace, isShift in
            renderer?.handleMouseDragged(norm: norm, delta: delta, isSpace: isSpace, isShift: isShift)
        }
        renderer.configure(
            resetToken: resetToken,
            gravityEnabled: gravityEnabled,
            gravityVector: gravityVector,
            viscosity: viscosity,
            transferMode: transferMode,
            renderMode: renderMode,
            particleDensity: particleDensity,
            speed: speed,
            isSimulating: isSimulating,
            qualityMode: qualityMode,
            shadowsEnabled: shadowsEnabled,
            ambientOcclusionEnabled: ambientOcclusionEnabled,
            preset: preset,
            showObstacle: showObstacle,
            orbitObstacle: orbitObstacle,
            obstacleRadius: obstacleRadius,
            material: material,
            materialFriction: materialFriction,
            swipePushForce: swipePushForce
        )
        return metalView
    }

    private func updatePlatformView(_ view: InteractiveMetalView, context: Context) {
        view.showUI = showUI
        view.isDrawerOpen = isDrawerOpen
        context.coordinator.performanceHandler = performanceHandler
        context.coordinator.renderer?.configure(
            resetToken: resetToken,
            gravityEnabled: gravityEnabled,
            gravityVector: gravityVector,
            viscosity: viscosity,
            transferMode: transferMode,
            renderMode: renderMode,
            particleDensity: particleDensity,
            speed: speed,
            isSimulating: isSimulating,
            qualityMode: qualityMode,
            shadowsEnabled: shadowsEnabled,
            ambientOcclusionEnabled: ambientOcclusionEnabled,
            preset: preset,
            showObstacle: showObstacle,
            orbitObstacle: orbitObstacle,
            obstacleRadius: obstacleRadius,
            material: material,
            materialFriction: materialFriction,
            swipePushForce: swipePushForce
        )
    }

    final class Coordinator {
        var renderer: FluidRenderer?
        var performanceHandler: (FluidPerformanceStats) -> Void = { _ in }
    }
}

final class InteractiveMetalView: MTKView {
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
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isDrawerOpen {
            return nil
        }
        if showUI {
            if point.y <= 100 {
                return nil
            }
            if point.y >= bounds.height - 90 {
                return nil
            }
        }
        return super.hitTest(point, with: event)
    }
    #endif

    var pointerHandler: ((CGPoint) -> Void)?
    var dragHandler: ((CGPoint) -> Void)?
    var dragStateHandler: ((Bool) -> Void)?
    var scrollHandler: ((CGFloat) -> Void)?
    var magnifyHandler: ((CGFloat) -> Void)?
    
    var mouseDownHandler: ((SIMD2<Float>, Bool, Bool) -> Void)?
    var mouseUpHandler: ((SIMD2<Float>, Bool, Bool) -> Void)?
    var mouseMovedHandler: ((SIMD2<Float>, Bool, Bool) -> Void)?
    var mouseDraggedHandler: ((SIMD2<Float>, CGPoint, Bool, Bool) -> Void)?
    
    var unsupportedMessage: String?
    #if os(macOS)
    private var trackingAreaReference: NSTrackingArea?
    #endif
    private var lastDragPoint: CGPoint?
    
    private var isSpacePressed = false
    private var isShiftPressed = false

    #if os(iOS)
    private var activeTouchCount = 0

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        configureTouchInput()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        configureTouchInput()
    }

    private func configureTouchInput() {
        isMultipleTouchEnabled = true
        let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinchGesture.cancelsTouchesInView = false
        addGestureRecognizer(pinchGesture)
    }
    #endif

    #if os(macOS)
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaReference {
            removeTrackingArea(trackingAreaReference)
        }

        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .inVisibleRect],
            owner: self
        )
        addTrackingArea(trackingArea)
        trackingAreaReference = trackingArea
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { // Space
            isSpacePressed = true
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpacePressed = false
        }
        super.keyUp(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        isShiftPressed = event.modifierFlags.contains(.shift)
        super.flagsChanged(with: event)
    }

    override func resignFirstResponder() -> Bool {
        isSpacePressed = false
        isShiftPressed = false
        return super.resignFirstResponder()
    }

    override func mouseMoved(with event: NSEvent) {
        sendPointer(event)
        let localPoint = convert(event.locationInWindow, from: nil)
        let norm = normalizedPoint(localPoint)
        mouseMovedHandler?(norm, isSpacePressed, isShiftPressed)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let localPoint = convert(event.locationInWindow, from: nil)
        lastDragPoint = localPoint
        dragStateHandler?(true)
        
        let norm = normalizedPoint(localPoint)
        mouseDownHandler?(norm, isSpacePressed, isShiftPressed)
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
        dragStateHandler?(false)
        
        let localPoint = convert(event.locationInWindow, from: nil)
        let norm = normalizedPoint(localPoint)
        mouseUpHandler?(norm, isSpacePressed, isShiftPressed)
    }

    override func mouseDragged(with event: NSEvent) {
        dragStateHandler?(true)
        sendDrag(event)
        
        let localPoint = convert(event.locationInWindow, from: nil)
        let norm = normalizedPoint(localPoint)
        let delta = lastDragPoint.map { CGPoint(x: localPoint.x - $0.x, y: localPoint.y - $0.y) } ?? .zero
        mouseDraggedHandler?(norm, delta, isSpacePressed, isShiftPressed)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let localPoint = convert(event.locationInWindow, from: nil)
        lastDragPoint = localPoint
        dragStateHandler?(true)
    }

    override func rightMouseUp(with event: NSEvent) {
        lastDragPoint = nil
        dragStateHandler?(false)
    }

    override func rightMouseDragged(with event: NSEvent) {
        dragStateHandler?(true)
        sendDrag(event)
    }

    override func scrollWheel(with event: NSEvent) {
        scrollHandler?(-event.scrollingDeltaY)
    }

    override func magnify(with event: NSEvent) {
        magnifyHandler?(event.magnification)
    }

    func normalizedPoint(_ point: CGPoint) -> SIMD2<Float> {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let drawableSize = drawableSize
        return SIMD2<Float>(
            Float((point.x * scale / max(drawableSize.width, 1)) * 2 - 1),
            Float((point.y * scale / max(drawableSize.height, 1)) * 2 - 1)
        )
    }

    private func sendPointer(_ event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        pointerHandler?(localPoint)
    }

    private func sendDrag(_ event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        defer { lastDragPoint = localPoint }
        guard let lastDragPoint else {
            self.lastDragPoint = localPoint
            return
        }
        dragHandler?(CGPoint(x: localPoint.x - lastDragPoint.x, y: localPoint.y - lastDragPoint.y))
    }
    #elseif os(iOS)
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouchCount = event?.allTouches?.count ?? touches.count
        guard let point = touches.first?.location(in: self) else { return }
        lastDragPoint = point
        pointerHandler?(point)
        mouseDownHandler?(normalizedPoint(point), false, false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouchCount = event?.allTouches?.count ?? touches.count
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)
        let previousPoint = touch.previousLocation(in: self)
        let delta = CGPoint(x: point.x - previousPoint.x, y: point.y - previousPoint.y)

        pointerHandler?(point)
        mouseDraggedHandler?(normalizedPoint(point), delta, false, false)
        lastDragPoint = point
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let point = touches.first?.location(in: self) ?? lastDragPoint ?? .zero
        mouseUpHandler?(normalizedPoint(point), false, false)
        activeTouchCount = event?.allTouches?.count ?? 0
        if activeTouchCount == 0 {
            lastDragPoint = nil
            dragStateHandler?(false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        magnifyHandler?(recognizer.scale - 1)
        recognizer.scale = 1
    }

    func normalizedPoint(_ point: CGPoint) -> SIMD2<Float> {
        let scale = contentScaleFactor
        let drawableSize = drawableSize
        return SIMD2<Float>(
            Float((point.x * scale / max(drawableSize.width, 1)) * 2 - 1),
            Float(((bounds.height - point.y) * scale / max(drawableSize.height, 1)) * 2 - 1)
        )
    }
    #endif
}
