import SwiftUI

struct SimulatorShortcutsModifier: ViewModifier {
    var onExit: () -> Void
    var onPlayPause: () -> Void
    var onReset: () -> Void
    var onToggleGravity: (() -> Void)? = nil
    var onSelectPreset: ((Int) -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .background(
                Group {
                    // Escape to Exit
                    Button(action: onExit) { Text("") }
                        .keyboardShortcut(.escape, modifiers: [])
                    
                    // Space to Play/Pause
                    Button(action: onPlayPause) { Text("") }
                        .keyboardShortcut(.space, modifiers: [])
                    
                    // 'R' to Reset
                    Button(action: onReset) { Text("") }
                        .keyboardShortcut("r", modifiers: [])
                    
                    // 'G' to Toggle Gravity (Optional)
                    if let onToggleGravity = onToggleGravity {
                        Button(action: onToggleGravity) { Text("") }
                            .keyboardShortcut("g", modifiers: [])
                    }
                    
                    // '1' through '5' for Presets (Optional)
                    if let onSelectPreset = onSelectPreset {
                        Button(action: { onSelectPreset(0) }) { Text("") }
                            .keyboardShortcut("1", modifiers: [])
                        Button(action: { onSelectPreset(1) }) { Text("") }
                            .keyboardShortcut("2", modifiers: [])
                        Button(action: { onSelectPreset(2) }) { Text("") }
                            .keyboardShortcut("3", modifiers: [])
                        Button(action: { onSelectPreset(3) }) { Text("") }
                            .keyboardShortcut("4", modifiers: [])
                        Button(action: { onSelectPreset(4) }) { Text("") }
                            .keyboardShortcut("5", modifiers: [])
                    }
                }
                .opacity(0)
                .allowsHitTesting(false)
            )
    }
}

extension View {
    func simulatorShortcuts(
        onExit: @escaping () -> Void,
        onPlayPause: @escaping () -> Void,
        onReset: @escaping () -> Void,
        onToggleGravity: (() -> Void)? = nil,
        onSelectPreset: ((Int) -> Void)? = nil
    ) -> some View {
        self.modifier(SimulatorShortcutsModifier(
            onExit: onExit,
            onPlayPause: onPlayPause,
            onReset: onReset,
            onToggleGravity: onToggleGravity,
            onSelectPreset: onSelectPreset
        ))
    }
}
