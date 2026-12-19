import AppKit
import MetalKit
import SwiftUI
import simd

// Exercise the real Mac keyboard shortcuts and MTKView event handlers without
// ordering a window onto the desktop. The separate water benchmark covers Metal.
@main
@MainActor
struct WaterControls {
    static func main() {
        checkCamera()

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let host = NSHostingView(rootView: WaterView())
        host.frame = NSRect(x: 0, y: 0, width: 1024, height: 760)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let metal = findCanvas(in: host), let engine = metal.engine else {
            fatalError("Water did not create a Metal canvas")
        }
        metal.isPaused = true // Keep the display link stopped during input checks.
        func settle(until ready: () -> Bool = { true }) {
            let deadline = Date(timeIntervalSinceNow: 1)
            repeat {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
                host.layoutSubtreeIfNeeded()
            } while !ready() && Date() < deadline
            precondition(!window.isVisible)
            precondition(ready(), "Timed out waiting for Water controls: \(metal.excludedControls)")
        }
        let hudNames = ["back", "scenes", "options", "dock"]
        func hasHUD() -> Bool {
            hudNames.allSatisfy { metal.excludedControls[$0] != nil }
        }
        settle(until: hasHUD)
        precondition(metal.canUseTool && engine.settings.renderMode == .liquid)

        func key(_ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                             context: nil, characters: text, charactersIgnoringModifiers: text,
                             isARepeat: false, keyCode: code)!
        }
        func press(_ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
            precondition(window.performKeyEquivalent(with: key(text, code, modifiers)), "Shortcut \(text) was not handled")
            settle()
        }
        func mouse(_ type: NSEvent.EventType, at point: CGPoint, count: Int = 1,
                   modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
        }

        // The five scenes and eight brush tools must fit the compact HUD too.
        for width: CGFloat in [800, 1024] {
            window.setContentSize(CGSize(width: width, height: 760))
            settle { metal.bounds.width == width && hasHUD() && hudNames.allSatisfy {
                metal.bounds.insetBy(dx: -1, dy: -1).contains(metal.excludedControls[$0]!)
            } }
            let scenes = metal.excludedControls["scenes"]!
            precondition(!scenes.intersects(metal.excludedControls["options"]!))
            precondition(!scenes.intersects(metal.excludedControls["back"]!))
        }

        let quarter = CGPoint(x: metal.bounds.width / 4, y: metal.bounds.height / 4)
        let center = CGPoint(x: metal.bounds.midX, y: metal.bounds.midY)
        func reachesCanvas(_ point: CGPoint) -> Bool {
            host.hitTest(metal.convert(point, to: host.superview)) === metal
        }
        func checkControl(_ name: String) -> CGPoint {
            guard let rect = metal.excludedControls[name], !rect.isEmpty else {
                fatalError("Missing control bounds for \(name)")
            }
            // SwiftUI reports top-left positions. NSView.hitTest takes superview coordinates.
            let point = CGPoint(x: rect.midX, y: metal.isFlipped ? rect.midY : metal.bounds.height - rect.midY)
            precondition(metal.bounds.contains(point), "\(name) is outside the canvas")
            precondition(metal.hitTest(metal.convert(point, to: metal.superview)) == nil, "\(name) passes clicks to Water")
            return point
        }

        let controls = hudNames.map(checkControl)
        press("h", 4)
        settle { controls.allSatisfy(reachesCanvas) }
        precondition(!metal.showUI)
        press("h", 4)
        settle(until: hasHUD)
        precondition(metal.showUI)
        for name in hudNames { _ = checkControl(name) }

        // Loading a scene fits the camera and resets the clock, even on repeat.
        var loadedPool: ParticleSpawnRegion2D?
        for (scene, code) in [("5", UInt16(23)), ("2", 19), ("3", 20), ("4", 21), ("1", 18), ("1", 18)] {
            engine.uniforms.time = 10
            engine.waterViewport.magnify(by: 2, around: SIMD2(0.5, 0.5))
            press(scene, code, .command)
            precondition(engine.settings.zoomLevel == 1 && engine.uniforms.time == 0)
            let region = engine.editableSpawnRegion
            let fraction = (region.max - region.min) / engine.uniforms.domainSize
            switch scene {
            case "2": precondition(fraction.x < 0.4 && fraction.y > 0.8)
            case "3": precondition(fraction.x > 0.9 && fraction.y > 0.9)
            case "4": precondition(distance(fraction, SIMD2(repeating: 0.54)) < 0.01)
            case "5": precondition(engine.uniforms.terrainCount > 0 && engine.settings.interactionMode == 7)
            default:
                // The initial drawable scales the provisional domain. An explicit
                // Pool load rebuilds the fixed wall margin at the current aspect.
                precondition(distance(fraction, SIMD2(0.66, 0.495)) < 0.01)
                if let pool = loadedPool { precondition(region.min == pool.min && region.max == pool.max) }
                loadedPool = region
            }
        }

        // I toggles the inspector. L and K open Display and Solver.
        for (shortcut, code) in [("i", UInt16(34)), ("l", 37), ("k", 40)] {
            press(shortcut, code)
            settle { metal.excludedControls["inspector"] != nil }
            precondition(metal.isDrawerOpen && metal.canUseTool && reachesCanvas(center))
            let panel = checkControl("inspector")
            if shortcut == "l" {
                precondition(!engine.settings.showTemperature)
                press("m", 46)
                precondition(engine.settings.showTemperature && engine.settings.renderMode == .liquid)
            }
            press("i", 34)
            settle { metal.excludedControls["inspector"] == nil && reachesCanvas(panel) }
            precondition(!metal.isDrawerOpen)
            if shortcut == "l" {
                press("m", 46)
                precondition(!engine.settings.showTemperature && !metal.isDrawerOpen)
            }
        }

        let tools: [(String, UInt16, Int)] = [
            ("w", 13, 3), ("a", 0, 6), ("b", 11, 7), ("p", 35, 2), ("s", 1, 1),
            ("f", 3, 4), ("t", 17, 5), ("o", 31, 0)
        ]
        for (shortcut, code, mode) in tools {
            press(shortcut, code)
            precondition(engine.settings.interactionMode == mode, "Wrong tool for \(shortcut)")
        }

        // Hover is visual only. The active obstacle and its preview use the
        // same radius, including after a shortcut or camera change.
        metal.mouseMoved(with: mouse(.mouseMoved, at: quarter))
        guard let ring = metal.layer?.sublayers?.first(where: { $0.name == "Water brush preview" }) else {
            fatalError("No brush preview on the canvas")
        }
        precondition(!ring.isHidden && engine.uniforms.obstaclePos.x < 0)
        let original = ring.bounds.width
        precondition(abs(original - metal.bounds.height * 0.1) < 0.01)
        press("]", 30)
        precondition(abs(ring.bounds.width - original * 1.1) < 0.01)
        engine.waterViewport.magnify(by: 2, around: SIMD2(0.5, 0.5))
        settle()
        precondition(abs(ring.bounds.width - original * 2.2) < 0.01)
        press("0", 29)
        metal.mouseMoved(with: mouse(.mouseMoved, at: checkControl("dock")))
        precondition(ring.isHidden)
        metal.mouseMoved(with: mouse(.mouseMoved, at: quarter))
        metal.mouseDown(with: mouse(.leftMouseDown, at: quarter))
        precondition(ring.isHidden && abs(engine.uniforms.obstacleRadius - 0.165) < 0.0001)
        precondition(distance(engine.uniforms.obstaclePos, engine.uniforms.domainSize / 4) < 0.00001)
        metal.mouseDragged(with: mouse(.leftMouseDragged, at: center))
        precondition(distance(engine.uniforms.obstaclePos, engine.uniforms.domainSize / 2) < 0.00001)
        metal.mouseUp(with: mouse(.leftMouseUp, at: center))
        precondition(engine.uniforms.obstaclePos.x < 0 && !ring.isHidden)
        press("[", 33)
        precondition(abs(engine.brushRadius - 0.15) < 0.0001)
        for visible in [false, true] {
            metal.mouseDown(with: mouse(.leftMouseDown, at: center, count: 2))
            settle()
            precondition(metal.showUI == visible && ring.isHidden != visible)
        }

        engine.settings.useGyro = true
        settle()
        precondition(window.firstResponder === metal)
        metal.keyDown(with: key("", 124))
        precondition(engine.macOSKeyGravity.x > 0)
        press("g", 5)
        precondition(!engine.settings.useGyro && !engine.settings.useGravity)

        // Use a nonzero clock to distinguish resuming from resetting.
        engine.uniforms.time = 7.5
        press(" ", 49)
        precondition(engine.isPaused && !metal.isEditing && !metal.canUseTool)
        // A paused user can draw the bed and temporarily reverse the brush.
        press("b", 11)
        precondition(metal.canUseTool && !engine.settings.terrainCarve)
        press("b", 11)
        settle { metal.excludedControls["inspector"] != nil }
        _ = checkControl("inspector")
        press("i", 34)
        settle { metal.excludedControls["inspector"] == nil }
        let terrainRadius = engine.brushRadius
        press("]", 30)
        precondition(abs(engine.brushRadius - terrainRadius * 1.1) < 0.0001)
        press("[", 33)
        engine.clearTerrain()
        metal.mouseMoved(with: mouse(.mouseMoved, at: quarter))
        precondition(!ring.isHidden)
        let raiseColor = ring.borderColor
        metal.mouseDown(with: mouse(.leftMouseDown, at: quarter))
        metal.mouseDragged(with: mouse(.leftMouseDragged, at: center))
        precondition(engine.uniforms.terrainCarve == 0)
        metal.mouseUp(with: mouse(.leftMouseUp, at: center))
        precondition(engine.uniforms.terrainCount > 0)
        metal.mouseMoved(with: mouse(.mouseMoved, at: center, modifiers: .option))
        precondition(!ring.isHidden && ring.borderColor != raiseColor)
        metal.mouseDown(with: mouse(.leftMouseDown, at: center, modifiers: .option))
        metal.mouseDragged(with: mouse(.leftMouseDragged, at: quarter, modifiers: .option))
        precondition(engine.uniforms.terrainCarve == 1)
        metal.mouseUp(with: mouse(.leftMouseUp, at: quarter))
        precondition(!engine.settings.terrainCarve && ring.borderColor == raiseColor)
        precondition(engine.isPaused && engine.uniforms.time == 7.5 && engine.uniforms.obstaclePos.x < 0)
        press("o", 31)
        precondition(!metal.canUseTool)
        press(" ", 49)
        precondition(!engine.isPaused && !metal.isEditing && engine.uniforms.time == 7.5)
        press("e", 14)
        precondition(engine.isPaused && metal.isEditing && engine.uniforms.time == 0 && !reachesCanvas(center))
        press(" ", 49)
        precondition(!engine.isPaused && !metal.isEditing)

        engine.waterViewport.magnify(by: 3, around: SIMD2(0.5, 0.5))
        metal.rightMouseDown(with: mouse(.rightMouseDown, at: center))
        metal.rightMouseDragged(with: mouse(.rightMouseDragged, at: quarter))
        metal.rightMouseUp(with: mouse(.rightMouseUp, at: quarter))
        precondition(engine.settings.zoomOffset.x > 0 && engine.settings.zoomOffset.y > 0)
        press("0", 29)
        precondition(engine.settings.zoomLevel == 1 && engine.settings.zoomOffset == .zero)
        engine.uniforms.time = 2
        press("r", 15)
        precondition(engine.uniforms.time == 0)
        print("Water controls passed: camera, scenes, pointer, brush preview, steering, tools, pause, edit, restart, HUD and inspector")
    }

    private static func findCanvas(in view: NSView) -> InteractiveMTKView? {
        if let canvas = view as? InteractiveMTKView { return canvas }
        for child in view.subviews {
            if let canvas = findCanvas(in: child) { return canvas }
        }
        return nil
    }

    private static func checkCamera() {
        for domain: SIMD2<Float> in [SIMD2(4.5, 3), SIMD2(16, 9), SIMD2(1, 5), SIMD2(1.2, 1.1)] {
            for i in 0...100 {
                for j in 0...100 {
                    let p = SIMD2(Float(i) / 100, Float(j) / 100)
                    var camera = WaterViewport(domain: domain, zoom: 1, offset: .zero)
                    let fixed = camera.worldPoint(p)
                    camera.magnify(by: Float(i * j % 110) * 0.1, around: p)
                    precondition((1...10).contains(camera.zoom))
                    precondition(distance(fixed, camera.worldPoint(p)) < 0.00001)
                    precondition(distance(camera.unitPoint(camera.worldPoint(p)), p) < 0.00001)
                    camera.pan(by: SIMD2(-123, 123))
                    precondition(distance(camera.worldPoint(SIMD2(1, 0)), domain) < 0.00001)
                    camera.pan(by: SIMD2(123, -123))
                    precondition(distance(camera.worldPoint(SIMD2(0, 1)), .zero) < 0.00001)
                    camera.magnify(by: 0, around: p)
                    precondition(camera.zoom == 1 && camera.offset == .zero)
                }
            }
        }
    }
}
