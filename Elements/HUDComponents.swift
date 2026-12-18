import SwiftUI

// MARK: - Lab Status Item Model
public struct LabStatusItem: Identifiable, Equatable {
    public let id = UUID()
    public let title: String
    public let value: String
    
    public init(title: String, value: String) {
        self.title = title
        self.value = value
    }
}

// MARK: - Glass Panel Style
public struct HUDGlassCard<Content: View>: View {
    let cornerRadius: CGFloat
    let padding: CGFloat
    let content: Content
    
    public init(cornerRadius: CGFloat = 10, padding: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content()
    }
    
    public var body: some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(.ultraThinMaterial)
                    .shadow(color: .black.opacity(0.14), radius: 14, x: 0, y: 6)
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(.white.opacity(0.14), lineWidth: 0.5)
            )
    }
}

// MARK: - Reusable Sliders
public struct HUDSliderItem: View {
    let label: String
    let icon: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var format: String = "%.2f"
    var accentColor: Color = .blue
    
    public init(label: String, icon: String, value: Binding<Float>, range: ClosedRange<Float>, format: String = "%.2f", accentColor: Color = .blue) {
        self.label = label
        self.icon = icon
        self._value = value
        self.range = range
        self.format = format
        self.accentColor = accentColor
    }
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label {
                    Text(label.uppercased())
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.7)
                } icon: {
                    Image(systemName: icon)
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundColor(.white.opacity(0.58))
                
                Spacer()
                
                Text(String(format: format, value))
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundColor(.white.opacity(0.48))
            }
            
            Slider(value: $value, in: range)
                .accentColor(accentColor)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Floating Control Sections
public struct HUDControlSection<Content: View>: View {
    let title: String
    let icon: String
    let content: Content
    
    public init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label {
                Text(title.uppercased())
                    .font(.system(size: 8, weight: .black))
                    .tracking(1.1)
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundColor(.white.opacity(0.46))
            
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .padding(.bottom, 2)

            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 0.5)
        }
    }
}

// MARK: - Sleek Springy Action Button Style
public struct HUDSpringButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .animation(.spring(response: 0.28, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

// MARK: - Icon Toggle Button
public struct HUDIconToggle: View {
    @Binding var isOn: Bool
    let icon: String
    let label: String
    let subtitle: String?
    var accentColor: Color = .blue
    
    public init(isOn: Binding<Bool>, icon: String, label: String, subtitle: String? = nil, accentColor: Color = .blue) {
        self._isOn = isOn
        self.icon = icon
        self.label = label
        self.subtitle = subtitle
        self.accentColor = accentColor
    }
    
    public var body: some View {
        Button(action: {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.72)) {
                isOn.toggle()
            }
        }) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                Text(label.uppercased())
                    .font(.system(size: 7, weight: .bold))
                    .tracking(0.35)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let subtitle {
                    Text(subtitle.uppercased())
                        .font(.system(size: 7, weight: .bold))
                        .tracking(0.35)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundColor((isOn ? accentColor : .white).opacity(0.62))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: subtitle == nil ? 40 : 48)
            .background(isOn ? accentColor.opacity(0.16) : Color.white.opacity(0.035))
            .foregroundColor(isOn ? accentColor : .white.opacity(0.56))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isOn ? accentColor.opacity(0.34) : Color.white.opacity(0.08), lineWidth: 0.5)
            )
        }
        .buttonStyle(HUDSpringButtonStyle())
    }
}

// MARK: - Status Pill Indicators
public struct HUDStatePill: View {
    let text: String
    let color: Color
    
    public init(text: String, color: Color) {
        self.text = text
        self.color = color
    }
    
    public var body: some View {
        Text(text.uppercased())
            .font(.system(size: 7, weight: .black))
            .tracking(0.8)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundColor(color)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(color.opacity(0.28), lineWidth: 0.5)
            )
    }
}

// MARK: - Shared Simulator Container
public struct SimulationHUDContainer<Background: View, BottomContent: View, DrawerContent: View>: View {
    let title: String
    let subtitle: String
    let accentColor: Color
    let statusItems: [LabStatusItem]
    let isPaused: Bool
    
    @Binding var showUI: Bool
    @Binding var isDrawerOpen: Bool
    let onExit: () -> Void
    
    let background: Background
    let bottomContent: BottomContent
    let drawerContent: DrawerContent
    
    public init(
        title: String,
        subtitle: String,
        accentColor: Color,
        statusItems: [LabStatusItem],
        isPaused: Bool,
        showUI: Binding<Bool>,
        isDrawerOpen: Binding<Bool>,
        onExit: @escaping () -> Void,
        @ViewBuilder background: () -> Background,
        @ViewBuilder bottomContent: () -> BottomContent,
        @ViewBuilder drawerContent: () -> DrawerContent
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accentColor = accentColor
        self.statusItems = statusItems
        self.isPaused = isPaused
        self._showUI = showUI
        self._isDrawerOpen = isDrawerOpen
        self.onExit = onExit
        self.background = background()
        self.bottomContent = bottomContent()
        self.drawerContent = drawerContent()
    }
    
    public var body: some View {
        GeometryReader { proxy in
            let safeArea = proxy.safeAreaInsets
            let isCompact = proxy.size.width < 768
            let isPhoneLayout = isCompact && proxy.size.height > proxy.size.width
            
            ZStack(alignment: .top) {
                // 1. Simulation Layer
                background
                    .ignoresSafeArea()
                    .zIndex(0)
                
                // 2. HUD Layers (Always in hierarchy to prevent AppKit Z-order hijacking, controlled via opacity)
                // TOP BAR
                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: isPhoneLayout ? 9 : 14) {
                        // Back Button
                        Button(action: onExit) {
                            if isPhoneLayout {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 30, height: 30)
                                    .background(Color.white.opacity(0.07))
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(.white.opacity(0.1), lineWidth: 0.5))
                            } else {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("STUDIO")
                                        .font(.system(size: 9, weight: .black))
                                        .tracking(1)
                                }
                                .foregroundColor(.white)
                                .frame(height: 30)
                                .padding(.horizontal, 10)
                                .background(Color.white.opacity(0.07))
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: 0.5))
                            }
                        }
                        .buttonStyle(HUDSpringButtonStyle())
                        
                        // Title & State Pill
                        HStack(spacing: isPhoneLayout ? 7 : 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title.uppercased())
                                    .font(.system(size: isPhoneLayout ? 10 : 13, weight: .bold, design: .rounded))
                                    .tracking(isPhoneLayout ? 0.4 : 1.0)
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                                    .frame(maxWidth: isPhoneLayout ? 150 : .infinity, alignment: .leading)
                                
                                if !isPhoneLayout {
                                    Text(subtitle)
                                        .font(.system(size: 8, weight: .medium))
                                        .foregroundColor(.white.opacity(0.5))
                                        .lineLimit(1)
                                }
                            }
                                
                            HUDStatePill(
                                text: isPaused ? "PAUSED" : "ACTIVE",
                                color: isPaused ? .orange : .green
                            )
                        }
                        
                        Spacer()
                        
                        // Top Right Status Indicators
                        if !isCompact {
                            HStack(spacing: 8) {
                                ForEach(statusItems) { item in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title.uppercased())
                                            .font(.system(size: 7, weight: .black))
                                            .tracking(0.6)
                                            .foregroundColor(.white.opacity(0.5))
                                        Text(item.value)
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundColor(.white)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.045))
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.07), lineWidth: 0.5))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, isPhoneLayout ? 9 : 11)
                    .padding(.vertical, isPhoneLayout ? 7 : 8)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: isPhoneLayout ? 16 : 18))
                    .overlay(
                        RoundedRectangle(cornerRadius: isPhoneLayout ? 16 : 18)
                            .stroke(.white.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 16, x: 0, y: 7)
                    .padding(.horizontal, isPhoneLayout ? 10 : 16)
                    .padding(.top, max(safeArea.top + (isPhoneLayout ? 4 : 8), 10))
                    
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
                .opacity(showUI ? 1 : 0)
                .allowsHitTesting(showUI)
                
                // BOTTOM FLOATING DOCK
                VStack {
                    Spacer()
                    
                    bottomContent
                        .padding(.horizontal, isPhoneLayout ? 8 : 12)
                        .padding(.vertical, isPhoneLayout ? 6 : 7)
                        .background {
                            RoundedRectangle(cornerRadius: isPhoneLayout ? 18 : 20)
                                .fill(.ultraThinMaterial)
                                .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 8)
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: isPhoneLayout ? 18 : 20)
                                .stroke(.white.opacity(0.13), lineWidth: 0.5)
                        )
                        .padding(.bottom, max(safeArea.bottom + (isPhoneLayout ? 4 : 8), isPhoneLayout ? 8 : 14))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .frame(maxWidth: .infinity)
                .zIndex(30)
                .opacity(showUI ? 1 : 0)
                .allowsHitTesting(showUI)

                
                // 3. RIGHT FLOATING DRAWER (Always in hierarchy to prevent AppKit Z-order hijacking, controlled via offset & opacity)
                // Tap-to-dismiss background overlay
                Color.black.opacity(isDrawerOpen ? 0.06 : 0)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                            isDrawerOpen = false
                        }
                    }
                    .allowsHitTesting(isDrawerOpen)
                    .zIndex(40)
                
                // The sliding drawer panel
                HStack(alignment: .center) {
                    Spacer()
                    
                    VStack(alignment: .leading, spacing: 0) {
                        // Header
                        HStack {
                            Label {
                                Text("TOOLS")
                                    .font(.system(size: 11, weight: .black))
                                    .tracking(1.2)
                                    .foregroundColor(.white)
                            } icon: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(accentColor)
                            }
                            
                            Spacer()
                            
                            Button(action: {
                                withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                                    isDrawerOpen = false
                                }
                            }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.62))
                                    .frame(width: 26, height: 26)
                                    .background(Color.white.opacity(0.055))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                        .padding(.top, isPhoneLayout ? 12 : 14)
                        .padding(.horizontal, isPhoneLayout ? 14 : 16)
                        .padding(.bottom, isPhoneLayout ? 8 : 10)
                        
                        Divider()
                            .background(Color.white.opacity(0.08))
                        
                        // Scrollable settings
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 20) {
                                drawerContent
                            }
                            .padding(.horizontal, isPhoneLayout ? 14 : 16)
                            .padding(.vertical, isPhoneLayout ? 12 : 16)
                        }
                    }
                    .frame(width: isPhoneLayout ? min(312, proxy.size.width - 24) : min(330, proxy.size.width - 64))
                    .frame(maxHeight: max(220, proxy.size.height - safeArea.top - safeArea.bottom - (isPhoneLayout ? 132 : 126)))
                    .background(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(.white.opacity(0.13), lineWidth: 0.5)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .shadow(color: .black.opacity(0.22), radius: 22, x: -8, y: 8)
                    .padding(.trailing, isPhoneLayout ? 10 : 16)
                    .padding(.top, safeArea.top + (isPhoneLayout ? 54 : 62))
                    .padding(.bottom, safeArea.bottom + (isPhoneLayout ? 66 : 76))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(x: isDrawerOpen ? 0 : ((isPhoneLayout ? min(312, proxy.size.width - 24) : min(330, proxy.size.width - 64)) + 40))
                .animation(.spring(response: 0.42, dampingFraction: 0.85), value: isDrawerOpen)
                .allowsHitTesting(isDrawerOpen)
                .zIndex(50)
            }
        }
    }
}

// MARK: - Cross-Platform Hover Compatibility Helper
extension View {
    @ViewBuilder
    public func onHoverCompat(perform action: @escaping (Bool) -> Void) -> some View {
        #if os(macOS)
        self.onHover(perform: action)
        #elseif os(iOS)
        if #available(iOS 13.4, *) {
            self.onHover(perform: action)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
