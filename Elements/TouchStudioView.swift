#if os(iOS)
import SwiftUI

struct TouchStudioView: View {
    let launch: (SimulatorType) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 640 && proxy.size.width > proxy.size.height && !textSize.isAccessibilitySize
            let inset: CGFloat = proxy.size.width > 720 ? 30 : 18
            let width = min(1100, proxy.size.width - inset * 2)
            let height = min(560, max(244, proxy.size.height - 106))
            ScrollView {
                VStack(alignment: .leading, spacing: wide ? 16 : 22) {
                    HStack(spacing: 11) {
                        if !textSize.isAccessibilitySize {
                            Image(systemName: "atom")
                                .foregroundStyle(LinearGradient(colors: [.white, SimulatorType.water.secondaryAccent],
                                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                                .accessibilityHidden(true)
                        }
                        Text("Elements")
                            .font(.largeTitle.weight(.semibold))
                            .minimumScaleFactor(0.66)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                    }
                    .font(.largeTitle)
                    if wide {
                        HStack(spacing: 16) {
                            hero(minHeight: height)
                            gallery(tileHeight: (height - 12) / 2)
                        }
                    } else {
                        hero(minHeight: min(450, max(235, min(width * 0.86, proxy.size.height * 0.39))))
                        VStack(alignment: .leading, spacing: 14) {
                            Text("More simulations")
                                .font(.title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            gallery(tileHeight: min(232, max(116, min(width * 0.43, proxy.size.height * 0.184))))
                        }
                    }
                }
                .frame(maxWidth: wide ? 1100 : 760)
                .padding(.horizontal, inset)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(.white)
        .background {
            LinearGradient(colors: [Color(red: 0.042, green: 0.093, blue: 0.144),
                                    Color(red: 0.012, green: 0.034, blue: 0.068)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }

    private func hero(minHeight: CGFloat) -> some View {
        Button { launch(.water) } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    waterTitle
                    Spacer()
                    play
                }
                VStack(alignment: .leading, spacing: 12) {
                    waterTitle
                    play
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 88)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .bottomLeading)
            .background { StudioIllustration(simulator: .water) }
            .studioFrame(radius: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Water")
        .accessibilityHint("Open the water simulation")
        .accessibilityIdentifier("studio.water")
    }

    private var waterTitle: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Water").font(.largeTitle.bold())
            Text("Waves, ice and steam")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.84))
        }
        .shadow(color: .black.opacity(0.4), radius: 5)
    }

    private var play: some View {
        Label("Play", systemImage: "play.fill")
            .font(.headline)
            .foregroundStyle(Color(red: 0.025, green: 0.09, blue: 0.15))
            .padding(.horizontal, 19)
            .frame(minHeight: 46)
            .padding(.vertical, textSize.isAccessibilitySize ? 8 : 0)
            .background(LinearGradient(colors: [.white, SimulatorType.water.secondaryAccent],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
    }

    private func gallery(tileHeight: CGFloat) -> some View {
        let column = GridItem(.flexible(), spacing: 12)
        return LazyVGrid(columns: textSize.isAccessibilitySize ? [column] : [column, column], spacing: 12) {
            ForEach(SimulatorType.allCases.filter { $0 != .water }) { simulator in
                Button { launch(simulator) } label: {
                    HStack(spacing: 6) {
                        Text(simulator.title)
                            .font(.title3.weight(.semibold))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.7))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 15)
                    .padding(.top, 68)
                    .frame(maxWidth: .infinity, minHeight: tileHeight, alignment: .bottom)
                    .background { StudioIllustration(simulator: simulator) }
                    .studioFrame(radius: 22)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("studio.\(simulator.id)")
            }
        }
    }
}

private extension View {
    func studioFrame(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .contentShape(shape)
    }
}

// The gallery is static. Opening a simulation is the only action that starts a render loop.
private struct StudioIllustration: View {
    let simulator: SimulatorType

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let tint = simulator.accent
            context.fill(Path(bounds), with: .color(Color(red: 0.031, green: 0.067, blue: 0.115)))
            context.fill(Path(bounds), with: .radialGradient(
                Gradient(colors: [tint.opacity(0.37), tint.opacity(0.035)]),
                center: CGPoint(x: size.width * 0.64, y: size.height * 0.28),
                startRadius: 0, endRadius: size.width * 0.8))
            context.drawLayer { layer in
                layer.scaleBy(x: size.width / 400, y: size.height / 300)
                switch simulator {
                case .water: drawWave(&layer)
                case .gas: drawSmoke(&layer)
                case .cloth: drawCloth(&layer)
                case .fluid: drawBubbles(&layer, aspect: size.width / size.height)
                case .sand: drawDunes(&layer)
                }
            }
            context.fill(Path(bounds), with: .linearGradient(
                Gradient(colors: [.clear, Color(red: 0.008, green: 0.027, blue: 0.055).opacity(0.94)]),
                startPoint: CGPoint(x: 0, y: size.height * 0.43), endPoint: CGPoint(x: 0, y: size.height * 0.96)))
        }
        .accessibilityHidden(true)
    }

    private func drawWave(_ context: inout GraphicsContext) {
        let cyan = simulator.secondaryAccent
        let blue = Color(red: 0.015, green: 0.25, blue: 0.8)
        var water = Path()
        water.move(to: CGPoint(x: 0, y: 176))
        water.addCurve(to: CGPoint(x: 216, y: 121), control1: CGPoint(x: 85, y: 124), control2: CGPoint(x: 179, y: 241))
        water.addCurve(to: CGPoint(x: 140, y: 105), control1: CGPoint(x: 230, y: 76), control2: CGPoint(x: 173, y: 57))
        water.addCurve(to: CGPoint(x: 400, y: 82), control1: CGPoint(x: 198, y: -9), control2: CGPoint(x: 301, y: 72))
        water.addLine(to: CGPoint(x: 400, y: 300))
        water.addLine(to: CGPoint(x: 0, y: 300))
        water.closeSubpath()
        context.fill(water, with: .linearGradient(
            Gradient(colors: [cyan, simulator.accent, blue, Color(red: 0.018, green: 0.09, blue: 0.33)]),
            startPoint: CGPoint(x: 130, y: 41), endPoint: CGPoint(x: 235, y: 258)))
        context.drawLayer { layer in
            layer.clip(to: water)
            for index in 0...85 {
                let t = CGFloat(index) / 85
                var line = Path()
                line.move(to: CGPoint(x: 127, y: 116 - 62 * t))
                let bend = CGPoint(x: 214 + 207 * t, y: 122 + t * 20)
                let tangent = CGVector(dx: -14 + 4 * t, dy: 51 + 74 * t)
                line.addCurve(to: bend, control1: CGPoint(x: 161, y: 49 * (1 - t)),
                              control2: CGPoint(x: bend.x - tangent.dx, y: bend.y - tangent.dy))
                line.addCurve(to: CGPoint(x: -80 + 315 * t, y: 180 + t * 151),
                              control1: CGPoint(x: bend.x + tangent.dx * 2.2, y: bend.y + tangent.dy * 2.2),
                              control2: CGPoint(x: 19 + 341 * t, y: 82 + t * 196))
                let streak = index.isMultiple(of: 7)
                layer.stroke(line, with: .color(streak ? cyan.opacity(0.31) : blue.opacity(0.15)),
                             lineWidth: streak ? 1.1 : 3.2)
            }
        }
        var spray = StudioNoise()
        // Batch the specks by opacity so the gallery needs only a handful of fills.
        var foam = Array(repeating: Path(), count: 5)
        for _ in 0..<1500 {
            let t = spray.next()
            let crest = pointOnCurve(t, CGPoint(x: 140, y: 105), CGPoint(x: 198, y: -9),
                                     CGPoint(x: 301, y: 72), CGPoint(x: 400, y: 82))
            let spread = (1 - t) * 24 + 3
            let scatter = pow(spray.next(), 3) * spread
            let x = crest.x - scatter * 2 + spray.next() * 6
            let y = crest.y + (spray.next() - 0.6) * (scatter * 3 + 5)
            let radius = 0.35 + spray.next() * 2.3
            let dot = CGRect(x: x, y: y, width: radius, height: radius)
            foam[Int((spray.next() * 4).rounded())].addEllipse(in: dot)
        }
        for (index, path) in foam.enumerated() {
            context.fill(path, with: .color(.white.opacity(0.32 + 0.16 * Double(index))))
        }
    }

    private func pointOnCurve(_ t: CGFloat, _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u*u*u*a.x + 3*u*u*t*b.x + 3*u*t*t*c.x + t*t*t*d.x,
                       y: u*u*u*a.y + 3*u*u*t*b.y + 3*u*t*t*c.y + t*t*t*d.y)
    }

    private func drawSmoke(_ context: inout GraphicsContext) {
        for index in 0..<64 {
            let t = CGFloat(index) / 64
            var path = Path()
            path.move(to: CGPoint(x: -40, y: 151 + 76 * t))
            let midpoint = CGPoint(x: 201 + 47 * t, y: 132 - 54 * t)
            let curl = CGVector(dx: 34 + t * 77, dy: -116 + 81 * t)
            path.addCurve(to: midpoint, control1: CGPoint(x: 110 - 71 * t, y: -137 + 254 * t),
                          control2: CGPoint(x: midpoint.x - curl.dx, y: midpoint.y - curl.dy))
            path.addCurve(to: CGPoint(x: 468, y: 55 + 121 * t),
                          control1: CGPoint(x: midpoint.x + curl.dx, y: midpoint.y + curl.dy),
                          control2: CGPoint(x: 315 + 113 * t, y: 21 + 21 * t))
            context.stroke(path, with: .linearGradient(
                Gradient(colors: [simulator.accent, simulator.secondaryAccent, .orange, .pink]),
                startPoint: .zero, endPoint: CGPoint(x: 400, y: 0)),
                lineWidth: index.isMultiple(of: 8) ? 2.5 : 0.65)
        }
    }

    private func drawCloth(_ context: inout GraphicsContext) {
        func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            let y = 102 + 98 * v + 40 * sin(6.6 * u - 1.7 * v) - 56 * u
            return CGPoint(x: 53 + 286 * u + 74 * (u - 0.5) * v, y: y)
        }
        for row in 0...18 {
            var edge = Path()
            let v = CGFloat(row) / 18
            edge.move(to: point(0, v))
            for column in 1...36 { edge.addLine(to: point(CGFloat(column) / 36, v)) }
            context.stroke(edge, with: .color(simulator.secondaryAccent.opacity(0.87)), lineWidth: 2)
        }
        for column in 0...30 {
            var edge = Path()
            let u = CGFloat(column) / 30
            edge.move(to: point(u, 0))
            for row in 1...18 { edge.addLine(to: point(u, CGFloat(row) / 18)) }
            context.stroke(edge, with: .color(simulator.accent), lineWidth: 1.8)
        }
    }

    private func drawBubbles(_ context: inout GraphicsContext, aspect: CGFloat) {
        let bubbles: [(CGFloat, CGFloat, CGFloat)] = [
            (85, 87, 39), (202, 116, 78), (289, 54, 24), (317, 149, 47),
            (107, 177, 24), (52, 157, 11), (359, 89, 8), (137, 43, 9), (294, 204, 6)
        ]
        for (x, y, size) in bubbles {
            let r = min(size, size * 1.44 / aspect)
            let ry = r * aspect * 0.75
            let circle = Path(ellipseIn: CGRect(x: x - r, y: y - ry, width: 2 * r, height: 2 * ry))
            context.fill(circle, with: .radialGradient(
                Gradient(colors: [.white, simulator.secondaryAccent, simulator.accent.opacity(0.25), simulator.accent, simulator.secondaryAccent]),
                center: CGPoint(x: x - r * 0.35, y: y - ry * 0.45), startRadius: 0, endRadius: r * 1.5))
            context.stroke(circle, with: .color(simulator.secondaryAccent.opacity(0.83)), lineWidth: 2.1)
        }
    }

    private func drawDunes(_ context: inout GraphicsContext) {
        var noise = StudioNoise()
        for index in 0..<3 {
            let offset = CGFloat(index)
            var ridge = Path()
            ridge.move(to: CGPoint(x: 0, y: 163 + offset * 38))
            ridge.addCurve(to: CGPoint(x: 400, y: 97 + offset * 60),
                           control1: CGPoint(x: 103, y: 229 - offset * 195),
                           control2: CGPoint(x: 218, y: -83 + offset * 212))
            ridge.addLine(to: CGPoint(x: 400, y: 300))
            ridge.addLine(to: CGPoint(x: 0, y: 300))
            ridge.closeSubpath()
            context.fill(ridge, with: .linearGradient(Gradient(colors: [simulator.secondaryAccent, simulator.accent, .brown]),
                                                    startPoint: CGPoint(x: 0, y: 39 + offset * 42),
                                                    endPoint: CGPoint(x: 0, y: 187 + offset * 51)))
        }
        var grains = Array(repeating: Path(), count: 4)
        for _ in 0..<500 {
            let x = noise.next() * 400
            let y = 92 + noise.next() * 98 + 32 * sin(x / 62)
            let r = 1 + 3 * noise.next()
            grains[Int((noise.next() * 3).rounded())].addEllipse(in: CGRect(x: x, y: y, width: r, height: r))
        }
        for (index, path) in grains.enumerated() {
            context.fill(path, with: .color(simulator.secondaryAccent.opacity(0.16 + Double(index) * 0.24)))
        }
    }
}

private struct StudioNoise {
    private var seed: UInt64 = 42

    mutating func next() -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1
        return CGFloat(seed >> 32) / CGFloat(UInt32.max)
    }
}
#endif
