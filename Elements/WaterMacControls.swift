#if os(macOS)
import SwiftUI

private extension WaterInteractionOption {
    var shortcut: KeyEquivalent {
        switch id {
        case 0: "o"
        case 1: "s"
        case 2: "p"
        case 3: "w"
        case 4: "f"
        case 6: "a"
        case 7: "b"
        default: "t"
        }
    }

    var toolHelp: String {
        if id == Self.terrain.id {
            return "Terrain  (B)\nDrag to shape the riverbed, even while paused. Hold Option to reverse. Select again for settings."
        }
        return "\(title)  (\(String(shortcut.character).uppercased()))"
    }
}

extension WaterControlsView {
    var macLayout: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 1024
            let showHeader = !isEditing || inspectorOpen
            VStack(spacing: 14) {
                ZStack {
                    HStack {
                        title(compact: compact)
                        Spacer()
                        options(compact: compact)
                    }
                    scenes(compact: compact)
                }
                .frame(height: 68)
                // Leave the upper corner handles unobstructed for a full tank.
                .opacity(showHeader ? 1 : 0)
                .allowsHitTesting(showHeader)
                .accessibilityHidden(!showHeader)

                if inspectorOpen {
                    inspector
                        .frame(width: min(322, proxy.size.width * 0.4))
                        .glassPanel(22)
                        .waterControl("inspector")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.opacity.combined(with: .offset(x: reduceMotion ? 0 : 12)))
                }
                Spacer(minLength: 0)
                if isEditing {
                    editBar
                } else {
                    dock(compact: compact)
                }
            }
            .padding(.horizontal, compact ? 12 : 22)
            .padding(.top, 28)
            .padding(.bottom, 22)
            .background(alignment: .topLeading) {
                RadialGradient(colors: [.black.opacity(0.56), .clear], center: .leading,
                               startRadius: 75, endRadius: 305)
                    .frame(width: 310, height: 132)
                    .opacity(showHeader ? 1 : 0)
                    .mask(LinearGradient(colors: [.black, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
        }
        .coordinateSpace(name: "WaterHUD")
        .foregroundStyle(.white)
        .font(.system(size: 13, weight: .medium))
        .tint(Color.waterIce)
        .background { shortcuts }
    }

    private func title(compact: Bool) -> some View {
        HStack(spacing: 12) {
            Button(action: onExit) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 38, height: 38)
            }
            .buttonStyle(WaterButtonStyle(radius: 19))
            .background(Color.waterInk.opacity(0.85), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 0.8))
            .waterControl("back")
            .accessibilityLabel("Back to studio")
            .help("Back to studio  (Esc)")
            VStack(alignment: .leading, spacing: 3) {
                Text("Water").font(.system(size: 22, weight: .semibold))
                HStack(spacing: 6) {
                    Circle().fill(isRunning ? .mint : .orange).frame(width: 6, height: 6)
                    Text(status)
                    if !compact {
                        Text("·")
                        Text("\(Int(engine.uniforms.numParticles).formatted()) particles")
                    }
                }
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.77))
            }
            .shadow(color: .black, radius: 4)
            .allowsHitTesting(false)
        }
        .fixedSize()
    }

    private func scenes(compact: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(WaterScene.allCases.enumerated()), id: \.element) { index, item in
                Button {
                    scene = item
                    loadScene({ item.reset(engine) }, true)
                    if item == .river { selectTool(.terrain) }
                } label: {
                    VStack(spacing: 4) {
                        WaterScenePreview(scene: item)
                        Text(item.rawValue).font(.system(size: 11.5, weight: .semibold))
                    }
                    .frame(width: compact ? 70 : 82, height: 55)
                }
                .buttonStyle(WaterButtonStyle(selected: scene == item, radius: 13))
                .accessibilityAddTraits(scene == item ? .isSelected : [])
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .help("Load \(item.rawValue)  (⌘\(index + 1))")
            }
        }
        .padding(5)
        .glassPanel(18)
        .waterControl("scenes")
    }

    private func options(compact: Bool) -> some View {
        HStack(spacing: 6) {
            Menu {
                Picker("Render mode", selection: $engine.settings.renderMode) {
                    ForEach(RenderMode.allCases) { mode in
                        Label(mode.name.capitalized, systemImage: mode.icon).tag(mode)
                    }
                }
                Divider()
                Toggle("Temperature map", isOn: $engine.settings.showTemperature)
                Button("Display settings…") { showInspector(.display) }
                Button("Hide controls") { toggleControls() }
            } label: {
                if compact {
                    Image(systemName: engine.settings.renderMode.icon)
                } else {
                    Label(engine.settings.renderMode.name.capitalized, systemImage: engine.settings.renderMode.icon)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .padding(.horizontal, 7)
            .accessibilityLabel("Render mode")
            .help("Render mode and display settings  (L)")
            Divider().frame(height: 20)
            Button { showInspector() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "slider.horizontal.3")
                    if !compact { Text(isTerrainSelected && !inspectorOpen ? "Terrain" : "Controls") }
                }
                .padding(.horizontal, 11).frame(height: 36)
            }
            .buttonStyle(WaterButtonStyle(selected: inspectorOpen))
            .accessibilityLabel("Water controls")
            .help(isTerrainSelected ? "Terrain controls  (I)" : "Toggle controls  (I)")
        }
        .padding(5)
        .glassPanel(16)
        .waterControl("options")
        .overlay(alignment: .topTrailing) {
            if engine.settings.zoomLevel > 1.001 && !inspectorOpen {
                Button(action: engine.resetViewport) {
                    Label(String(format: "%.2f×", engine.settings.zoomLevel), systemImage: "viewfinder")
                        .monospacedDigit()
                        .padding(.horizontal, 12).frame(height: 34)
                }
                .buttonStyle(WaterButtonStyle())
                .glassPanel(12)
                .help("Reset zoom  (0)")
                .waterControl("zoom")
                .offset(y: 56)
            }
        }
    }

    private var playButton: some View {
        Button(action: togglePlayback) {
            Image(systemName: isRunning ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color.waterInk)
                .offset(x: isRunning ? 0 : 1)
                .frame(width: 42, height: 42)
                .background(LinearGradient(colors: [.white, Color.waterIce], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRunning ? "Pause" : "Play")
        .help(isRunning ? "Pause  (Space)" : "Play  (Space)")
    }

    private func dock(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 5) {
            playButton.padding(.horizontal, 5)
            Button { loadScene(engine.resetSimulation, false) } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 34, height: 38)
            }
            .buttonStyle(WaterButtonStyle())
            .accessibilityLabel("Restart scene")
            .help("Restart scene  (R)")
            Menu {
                let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.5, 2]
                Picker("Speed", selection: $engine.settings.timeScale) {
                    if !speeds.contains(engine.settings.timeScale) {
                        Text(String(format: "%.2f×", engine.settings.timeScale)).tag(engine.settings.timeScale)
                    }
                    ForEach(speeds, id: \.self) { speed in
                        Text(String(format: "%.2g×", speed)).tag(speed)
                    }
                }
            } label: {
                Text(String(format: "%.3g×", (engine.settings.timeScale * 100).rounded() / 100)).monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .frame(minWidth: 64)
            .accessibilityLabel("Playback speed")
            .help("Playback speed")
            Divider().frame(height: 34).padding(.horizontal, 5)
            ForEach(waterInteractionOptions) { tool in
                let selected = engine.settings.interactionMode == tool.id
                Button { activateTool(tool) } label: {
                    dockLabel(tool.title, compact: compact) { tool.symbol }
                }
                .buttonStyle(WaterButtonStyle(selected: selected, radius: 14, accent: tool.selectionColor))
                .accessibilityLabel(tool.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(tool.toolHelp)
            }
            Divider().frame(height: 34).padding(.horizontal, 5)
            Button(action: toggleEditing) {
                dockLabel("Edit", compact: compact) { Image(systemName: "square.dashed") }
            }
            .buttonStyle(WaterButtonStyle())
            .help("Restart and edit the starting area  (E)")
        }
        .padding(8)
        .glassPanel(22)
        .waterControl("dock")
    }

    private func dockLabel<Icon: View>(_ title: String, compact: Bool, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 5) {
            icon().font(.system(size: 17, weight: .medium)).frame(height: 20)
            Text(title).font(.system(size: 11.5, weight: .semibold))
        }
        .frame(width: compact ? 54 : 66, height: 54)
    }

    private var editBar: some View {
        HStack(spacing: 12) {
            playButton
            VStack(alignment: .leading, spacing: 3) {
                Text("Edit starting area · \(scene.rawValue)").font(.headline)
                Text("Drag the water to move it or a corner to resize.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Button("Done", action: toggleEditing)
                .buttonStyle(.bordered).controlSize(.large).padding(.leading, 8)
                .help("Finish editing and stay paused  (E)")
        }
        .padding(12)
        .glassPanel(22)
        .waterControl("dock")
    }

    private func adjustBrush(by delta: Float) {
        guard engine.settings.interactionMode != 3, !isSandSelected else { return }
        let range = SettingsState.brushRange
        engine.settings.brushScale = min(range.upperBound, max(range.lowerBound, engine.settings.brushScale + delta))
    }

    private func activateTool(_ tool: WaterInteractionOption) {
        if tool.id == WaterInteractionOption.terrain.id && isTerrainSelected {
            showInspector(.water)
        } else {
            selectTool(tool)
        }
    }

    // Stay available in focus mode, including the shortcut that brings the UI back.
    private var shortcuts: some View {
        Group {
            Button("Controls") { showInspector() }.keyboardShortcut("i", modifiers: [])
            Button("Display") { showInspector(.display) }.keyboardShortcut("l", modifiers: [])
            Button("Temperature map") { engine.settings.showTemperature.toggle() }.keyboardShortcut("m", modifiers: [])
            Button("Solver") { showInspector(.solver) }.keyboardShortcut("k", modifiers: [])
            Button("Edit", action: toggleEditing).keyboardShortcut("e", modifiers: [])
            Button("Toggle controls", action: toggleControls).keyboardShortcut("h", modifiers: [])
            Button("Reset zoom", action: engine.resetViewport).keyboardShortcut("0", modifiers: [])
            Button("Smaller brush") { adjustBrush(by: -0.1) }.keyboardShortcut("[", modifiers: [])
            Button("Larger brush") { adjustBrush(by: 0.1) }.keyboardShortcut("]", modifiers: [])
            ForEach(waterInteractionOptions) { tool in
                Button(tool.title) { activateTool(tool) }.keyboardShortcut(tool.shortcut, modifiers: [])
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
