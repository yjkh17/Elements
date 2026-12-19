import MetalKit
import SwiftUI
import simd

// Run inside iOS Simulator without presenting a window. Exercise the same
// active touch positions delivered by InteractiveMTKView's UIKit callbacks.
@main @MainActor
enum WaterTouchInput {
    static func main() {
        let down = SIMD2<Float>(0, -1)
        precondition(WaterSimulationEngine.screenGravity(down, orientation: .portrait) == down)
        precondition(WaterSimulationEngine.screenGravity(-down, orientation: .portraitUpsideDown) == down)
        precondition(WaterSimulationEngine.screenGravity(SIMD2(1, 0), orientation: .landscapeLeft) == down)
        precondition(WaterSimulationEngine.screenGravity(SIMD2(-1, 0), orientation: .landscapeRight) == down)

        let engine = WaterSimulationEngine()
        precondition(engine.settings.renderMode == .liquid)
        let view = InteractiveMTKView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), device: engine.device)
        view.isPaused = true
        view.engine = engine
        engine.resizeDrawable(to: CGSize(width: 1200, height: 2400))
        precondition(abs(engine.brushRadius - 0.25) < 0.001)
        engine.settings.brushScale = 2
        precondition(abs(engine.brushRadius - 0.5) < 0.001)
        engine.settings.brushScale = 1
        view.isMultipleTouchEnabled = true
        view.excludedControls = [
            "header": CGRect(x: 12, y: 25, width: 376, height: 44),
            "inspector": CGRect(x: 66, y: 500, width: 300, height: 250)
        ]
        view.isDrawerOpen = true
        let left = CGPoint(x: 100, y: 400)
        let right = CGPoint(x: 300, y: 400)
        let header = CGPoint(x: 120, y: 45)
        let inspector = CGPoint(x: 150, y: 600)

        precondition(view.point(inside: left, with: nil) && view.canUseTool)
        precondition(!view.point(inside: header, with: nil))
        precondition(!view.point(inside: inspector, with: nil))
        precondition(view.point(inside: CGPoint(x: 20, y: 750), with: nil))
        precondition(view.point(inside: CGPoint(x: 50, y: 85), with: nil))
        view.isEditing = true
        precondition(!view.point(inside: left, with: nil) && !view.canUseTool)
        view.isEditing = false
        view.showUI = false
        precondition(view.point(inside: header, with: nil) && view.point(inside: inspector, with: nil))
        view.showUI = true

        func worldPoint(_ point: CGPoint) -> SIMD2<Float> {
            engine.waterViewport.worldPoint(view.unitPoint(point))
        }

        var toggleCount = 0
        view.onDoubleTap = { toggleCount += 1 }
        view.updateGesture([left], phase: .began)
        view.updateGesture([], phase: .ended, tapCount: 1)
        view.updateGesture([left], phase: .began)
        view.updateGesture([], phase: .ended, tapCount: 2)
        precondition(toggleCount == 1 && engine.uniforms.obstaclePos.x < 0)

        // A drag applies immediately. Adding a finger cancels the brush even
        // before the second finger moves.
        view.updateGesture([left], phase: .began)
        view.updateGesture([right], phase: .moved)
        precondition(distance(engine.uniforms.obstaclePos, worldPoint(right)) < 0.0001)
        view.updateGesture([left, right], phase: .began)
        precondition(engine.uniforms.obstaclePos.x < 0)

        let anchor = worldPoint(CGPoint(x: 200, y: 400))
        view.updateGesture([CGPoint(x: 40, y: 420), CGPoint(x: 340, y: 420)], phase: .moved)
        precondition(distance(worldPoint(CGPoint(x: 190, y: 420)), anchor) < 0.0001)
        precondition(abs(engine.settings.zoomLevel - 1.5) < 0.0001)
        view.updateGesture([CGPoint(x: 320, y: 445), CGPoint(x: 20, y: 445)], phase: .moved)
        precondition(distance(worldPoint(CGPoint(x: 170, y: 445)), anchor) < 0.0001)
        view.updateGesture([CGPoint(x: 20, y: 445)], phase: .ended)
        view.updateGesture([left], phase: .moved)
        view.updateGesture([], phase: .ended, tapCount: 2)
        precondition(toggleCount == 1 && engine.uniforms.obstaclePos.x < 0)

        // A stationary press should activate Pour, Sand and Freeze, including at zoom.
        for tool in [3, 6, 4] {
            engine.settings.interactionMode = tool
            view.updateGesture([left], phase: .began)
            let deadline = Date(timeIntervalSinceNow: 2)
            while engine.uniforms.obstaclePos.x < 0 && Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            precondition(distance(engine.uniforms.obstaclePos, worldPoint(left)) < 0.0001)
            view.updateGesture([], phase: .cancelled)
            precondition(engine.uniforms.obstaclePos.x < 0)
        }

        view.updateGesture([left], phase: .began)
        view.updateGesture([left, right], phase: .began)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        precondition(engine.uniforms.obstaclePos.x < 0)
        view.updateGesture([], phase: .ended)
        engine.isPaused = true
        view.updateGesture([left], phase: .began)
        view.updateGesture([right], phase: .moved)
        precondition(engine.uniforms.obstaclePos.x < 0)
        view.updateGesture([], phase: .ended)
        view.updateGesture([left], phase: .began)
        view.updateGesture([], phase: .ended, tapCount: 2)
        precondition(toggleCount == 2)

        engine.isPaused = false
        view.updateGesture([left], phase: .began)
        view.updateGesture([right], phase: .moved)
        precondition(engine.uniforms.obstaclePos.x > 0)
        MetalView.dismantleUIView(view, coordinator: ())
        precondition(engine.uniforms.obstaclePos.x < 0)
        print("Water touch checks passed for hit testing, double tap, drag, hold, pinch, pan, cancellation and pause.")
    }
}
