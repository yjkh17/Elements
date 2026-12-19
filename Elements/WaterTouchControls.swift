#if os(iOS)
import SwiftUI

extension WaterControlsView {
    // The Metal canvas fills the window. Apply safe areas to the controls only,
    // so opening the inspector never changes the tank or the camera.
    var touchLayout: some View {
        GeometryReader { proxy in
            let width = proxy.size.width - safeArea.leading - safeArea.trailing
            let height = proxy.size.height - safeArea.top - safeArea.bottom
            let short = height < 500
            let horizontal = width >= 660 || (short && width >= 560)
            let inset: CGFloat = width < 370 ? 8 : (width > 800 ? 22 : 14)
            let contentWidth = max(1, width - 2 * inset)
            // Leave the floor visible for pouring and stirring the sediment.
            // Only the HUD moves. The tank, camera and touch mapping stay put.
            let exposeBed = isSandSelected || engine.sandCount > 0
            ZStack {
                if isEditing {
                    editor(width: contentWidth)
                        .frame(maxHeight: .infinity, alignment: editorAlignment(height: proxy.size.height))
                } else {
                    VStack(spacing: 10) {
                        if !inspectorOpen || !short {
                            header(width: contentWidth, horizontal: horizontal)
                            if !horizontal && !inspectorOpen {
                                sceneStrip
                            }
                        }
                        if inspectorOpen {
                            // Keep the lower pool exposed on portrait phones. In
                            // landscape, leave the full left side free for brushing.
                            inspector
                                .frame(width: min(contentWidth, horizontal ? 354 : 470))
                                .frame(maxHeight: horizontal ? 660 : max(240, height * 0.56))
                                .glassPanel(26)
                                .waterControl("inspector")
                                .frame(maxWidth: .infinity, alignment: horizontal ? .trailing : .center)
                                .transition(.opacity.combined(with: .offset(
                                    x: !reduceMotion && horizontal ? 12 : 0,
                                    y: !reduceMotion && !horizontal ? -12 : 0)))
                        }
                        if !exposeBed {
                            zoomBadge
                            Spacer(minLength: 0)
                        }
                        if !inspectorOpen || (horizontal && !short) {
                            touchDock(wide: horizontal, width: contentWidth)
                        }
                        if exposeBed {
                            zoomBadge
                            Spacer(minLength: 0)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: exposeBed)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, inset)
            .padding(.vertical, short ? 8 : 10)
            .padding(safeArea)
            .background(alignment: .top) {
                if !isEditing {
                    LinearGradient(colors: [.black.opacity(0.48), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: safeArea.top + 130).allowsHitTesting(false)
                }
            }
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
        }
        .coordinateSpace(name: "WaterHUD")
        .foregroundStyle(.white)
        .tint(Color.waterIce)
        .font(.system(size: 15, weight: .semibold))
        .sensoryFeedback(.selection, trigger: engine.settings.interactionMode)
        .sensoryFeedback(.selection, trigger: scene)
        .accessibilityAction(.escape) {
            if !isVisible { toggleControls() }
            else if inspectorOpen { showInspector() }
            else if isEditing { toggleEditing() }
            else { onExit() }
        }
    }

    private func header(width: CGFloat, horizontal: Bool) -> some View {
        let expanded = width >= 850
        let labelMode = horizontal ? expanded : width >= 350
        let showCount = horizontal ? width >= 935 : width >= 360
        return HStack(spacing: 8) {
            HStack(spacing: 10) {
                Button(action: onExit) {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(WaterButtonStyle(radius: 22))
                .glassPanel(22)
                .waterControl("back")
                .accessibilityLabel("Back to Elements")
                .accessibilityIdentifier("water.back")

                VStack(alignment: .leading, spacing: 3) {
                    Text("Water").font(.system(size: 23, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle().fill(isRunning ? .mint : .orange).frame(width: 6, height: 6)
                        Text(status)
                        if showCount {
                            Image(systemName: "circle.hexagongrid.fill")
                                .font(.system(size: 11)).padding(.leading, 3)
                                .accessibilityHidden(true)
                            Text(Int(engine.uniforms.numParticles).formatted(.number.notation(.compactName)))
                                .accessibilityLabel("\(engine.uniforms.numParticles) particles")
                        }
                    }
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                }
                .fixedSize()
                .shadow(color: .black, radius: 4)
                .allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            if horizontal {
                sceneStrip.frame(maxWidth: expanded ? 380 : 322)
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                Menu {
                    Picker("Render mode", selection: $engine.settings.renderMode) {
                        ForEach(RenderMode.allCases) { mode in
                            Label(mode.name.capitalized, systemImage: mode.icon).tag(mode)
                        }
                    }
                    Divider()
                    Button("Display settings", systemImage: "eye") { showInspector(.display) }
                    Button("Hide controls", systemImage: "rectangle.dashed") { toggleControls() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: engine.settings.renderMode.icon).foregroundStyle(Color.waterIce)
                        if labelMode {
                            Text(engine.settings.renderMode.name.capitalized)
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                        }
                    }
                    .padding(.horizontal, labelMode ? 10 : 0)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Render mode")
                .accessibilityValue(engine.settings.renderMode.name.capitalized)
                .accessibilityIdentifier("water.render")
                separator
                Button { showInspector() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 18, weight: .semibold))
                        if expanded { Text("Controls") }
                    }
                    .padding(.horizontal, expanded ? 10 : 0)
                    .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(WaterButtonStyle(selected: inspectorOpen, radius: 18))
                .accessibilityLabel("Water controls")
                .accessibilityIdentifier("water.controls")
            }
            .padding(3)
            .glassPanel(21)
            .waterControl("options")
        }
    }

    @ViewBuilder private var zoomBadge: some View {
        if engine.settings.zoomLevel > 1.001 && !inspectorOpen {
            Button(action: engine.resetViewport) {
                Label(String(format: "%.2f×", engine.settings.zoomLevel), systemImage: "viewfinder")
                    .monospacedDigit().padding(.horizontal, 12).frame(height: 44)
            }
            .buttonStyle(WaterButtonStyle(radius: 22))
            .glassPanel(22)
            .accessibilityLabel("Reset zoom")
            .accessibilityIdentifier("water.zoom")
            .waterControl("zoom")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var sceneStrip: some View {
        HStack(spacing: 2) {
            ForEach(WaterScene.allCases, id: \.self) { item in
                Button {
                    scene = item
                    loadScene({ item.reset(engine) }, true)
                } label: {
                    VStack(spacing: 5) {
                        WaterScenePreview(scene: item)
                        Text(item.rawValue).font(.system(size: 12, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(WaterButtonStyle(selected: item == scene, radius: 15))
                .accessibilityAddTraits(item == scene ? .isSelected : [])
                .accessibilityHint("Restart with this scene")
                .accessibilityIdentifier("water.scene.\(item.rawValue)")
            }
        }
        .padding(5)
        .frame(maxWidth: 450)
        .glassPanel(20)
        .waterControl("scenes")
    }

    private var play: some View {
        Button(action: togglePlayback) {
            Image(systemName: isRunning ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .bold))
                .offset(x: isRunning ? 0 : 1)
                .foregroundStyle(Color.waterInk)
                .frame(width: 44, height: 44)
                .background(LinearGradient(colors: [.white, Color.waterIce], startPoint: .topLeading,
                                           endPoint: .bottomTrailing), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRunning ? "Pause" : "Play")
        .accessibilityIdentifier("water.play")
    }

    private var separator: some View {
        Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 23).padding(.horizontal, 3)
    }

    private var playback: some View {
        HStack(spacing: 3) {
            play
            Button { loadScene(engine.resetSimulation, false) } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(WaterButtonStyle())
            .accessibilityLabel("Restart scene")
            .accessibilityIdentifier("water.restart")

            Menu {
                ForEach([Float(0.25), 0.5, 0.75, 1, 1.5, 2], id: \.self) { speed in
                    Button {
                        engine.settings.timeScale = speed
                    } label: {
                        let name = String(format: "%.2g×", speed)
                        if engine.settings.timeScale == speed {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(String(format: "%.3g×", (engine.settings.timeScale * 100).rounded() / 100)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(Color.waterIce)
                .frame(minWidth: 54, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Speed")
            .accessibilityValue(String(format: "%.2f×", engine.settings.timeScale))
        }
    }

    private var tools: some View {
        ViewThatFits(in: .horizontal) {
            toolRow
            ScrollView(.horizontal, showsIndicators: false) { toolRow }
        }
        .frame(height: 55)
    }

    private var toolRow: some View {
        HStack(spacing: 1) {
            ForEach(waterInteractionOptions) { tool in
                let selected = engine.settings.interactionMode == tool.id
                let sand = tool.id == WaterInteractionOption.sand.id
                Button {
                    if selected && sand { showInspector(.water) }
                    else { selectTool(tool) }
                } label: {
                    VStack(spacing: 5) {
                        tool.symbol.font(.system(size: 19, weight: .medium)).frame(height: 22)
                        Text(tool.id == 0 ? "Block" : tool.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 55)
                }
                .buttonStyle(WaterButtonStyle(selected: selected, radius: 15, accent: tool.selectionColor))
                .accessibilityLabel(tool.title)
                .accessibilityHint(sand ? "Hold or drag in the tank to pour sand. Tap again for settings." : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("water.tool.\(tool.id)")
            }
        }
    }

    private var sandCountButton: some View {
        Button { showInspector(.water) } label: {
            VStack(spacing: 1) {
                let empty = engine.sandCount == 0
                Text(empty ? (isRunning ? "Hold" : "Play") : engine.sandCount.formatted())
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(empty ? "to pour" : (engine.sandCount >= engine.sandLimit ? "at limit" : "grains"))
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Color.waterSand)
            .frame(width: 52, height: 44)
        }
        .buttonStyle(WaterButtonStyle())
        .accessibilityLabel("Sand settings")
        .accessibilityValue("\(engine.sandCount) of \(engine.sandLimit) grains")
        .accessibilityIdentifier("water.sand.settings")
    }

    private func editButton(wide: Bool) -> some View {
        Button(action: toggleEditing) {
            if wide {
                VStack(spacing: 5) {
                    Image(systemName: "square.dashed").font(.system(size: 19, weight: .medium)).frame(height: 22)
                    Text("Edit").font(.system(size: 11.5, weight: .semibold))
                }
                .frame(width: 50, height: 55)
            } else {
                Label("Edit", systemImage: "square.dashed")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 7).frame(height: 44)
            }
        }
        .buttonStyle(WaterButtonStyle())
        .accessibilityHint("Restart and edit the starting area")
        .accessibilityIdentifier("water.edit")
    }

    private func touchDock(wide: Bool, width: CGFloat) -> some View {
        Group {
            if wide {
                HStack(spacing: 7) {
                    playback
                    separator
                    tools
                    separator
                    editButton(wide: true)
                }
                .padding(8)
                .frame(maxWidth: 730)
            } else {
                VStack(spacing: 5) {
                    HStack(spacing: 3) {
                        playback
                        Spacer(minLength: 0)
                        if isSandSelected && width >= 374 {
                            sandCountButton
                            Spacer(minLength: 0)
                        }
                        Button { engine.settings.useGravity.toggle() } label: {
                            Image(systemName: engine.settings.useGravity ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .font(.system(size: 21, weight: .medium)).frame(width: 44, height: 44)
                                .foregroundStyle(engine.settings.useGravity ? Color.waterIce : .white.opacity(0.6))
                        }
                        .buttonStyle(WaterButtonStyle())
                        .accessibilityLabel("Gravity")
                        .accessibilityValue(engine.settings.useGravity ? "On" : "Off")
                        .accessibilityIdentifier("water.gravity")
                        if width >= 320 { separator }
                        editButton(wide: false)
                    }
                    .padding(.horizontal, 5)
                    Divider()
                    tools
                }
                .padding(7)
                .frame(maxWidth: 450)
            }
        }
        .glassPanel(24)
        .waterControl("dock")
    }

    var touchInspectorHeader: some View {
        HStack(spacing: 5) {
            play
            HStack(spacing: 0) {
                ForEach(InspectorPage.allCases, id: \.self) { item in
                    Button { page = item } label: {
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .minimumScaleFactor(0.85).lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(WaterButtonStyle(selected: page == item, radius: 14))
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                    .accessibilityIdentifier("water.page.\(item.rawValue)")
                }
            }
            .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 14))
            Button { showInspector() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(WaterButtonStyle(radius: 22))
            .accessibilityLabel("Close controls")
            .accessibilityIdentifier("water.close")
        }
        .padding(.horizontal, 12).padding(.top, 12)
    }

    private func editorAlignment(height: CGFloat) -> Alignment {
        // Avoid covering the falling drop and leave the active corners free
        // when moving a smaller region up against the title or home indicator.
        let region = engine.editableSpawnRegion
        let top = CGFloat(engine.waterViewport.unitPoint(region.max).y) * height
        let bottom = CGFloat(engine.waterViewport.unitPoint(region.min).y) * height
        if top >= safeArea.top + 94 { return .top }
        if bottom <= height - safeArea.bottom - 94 || scene == .splash { return .bottom }
        return .center
    }

    private func editor(width: CGFloat) -> some View {
        HStack(spacing: 8) {
            play
            VStack(alignment: .leading, spacing: 3) {
                Text("Edit \(scene.rawValue)").font(.system(size: 15, weight: .semibold))
                Text("Drag to move or resize").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            Button(action: toggleEditing) {
                Text("Done").frame(minWidth: 48, minHeight: 44)
            }
                .accessibilityHint("Finish editing and stay paused")
                .accessibilityIdentifier("water.done")
        }
        .frame(maxWidth: max(170, min(316, width - 88)))
        .padding(8)
        .glassPanel(23)
        .waterControl("dock")
    }
}
#endif
