import SwiftUI
import AppKit

private struct LumoSnapshotModeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var lumoSnapshotMode: Bool {
        get { self[LumoSnapshotModeKey.self] }
        set { self[LumoSnapshotModeKey.self] = newValue }
    }
}

/// 原生 AppKit 毛玻璃背景，用于 Popover 悬浮功能层提供系统级通透度。
struct VisualEffectBlur: View {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if snapshotMode {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(colorScheme == .dark
                      ? Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.86)
                      : Color.white.opacity(0.76))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.65), lineWidth: 1)
                )
        } else {
            VisualEffectRepresentable(material: material, blendingMode: blendingMode, state: state)
        }
    }
}

private struct VisualEffectRepresentable: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

/// 面板内内容卡片材质（3.0 Liquid Cockpit 精雕版）：
/// - 在柔和液态氛围画布上浮起清晰高对比度磨砂白/深蓝玻璃面；
/// - 顶部 1px 折光高光边（Specular Top Rim）+ 柔和景深双层投影，彻底告别平面灰框。
struct SurfaceCardModifier: ViewModifier {
    var cornerRadius: CGFloat
    var highlighted: Bool
    var tint: Color?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let baseFill: Color = colorScheme == .dark
            ? Color(red: 0.11, green: 0.13, blue: 0.20).opacity(highlighted ? 0.86 : 0.72)
            : Color.white.opacity(highlighted ? 0.96 : 0.88)
        let topRim: Color = {
            if let tint, highlighted { return tint.opacity(colorScheme == .dark ? 0.72 : 0.52) }
            return colorScheme == .dark ? Color.white.opacity(0.22) : Color.white.opacity(1.0)
        }()
        let bottomEdge: Color = {
            if let tint, highlighted { return tint.opacity(colorScheme == .dark ? 0.36 : 0.24) }
            return colorScheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.085)
        }()

        content
            .background(
                ZStack {
                    shape.fill(baseFill)
                    if let tint {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    tint.opacity(colorScheme == .dark ? (highlighted ? 0.20 : 0.10) : (highlighted ? 0.11 : 0.055)),
                                    tint.opacity(colorScheme == .dark ? 0.04 : 0.015)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [topRim, bottomEdge], startPoint: .top, endPoint: .bottom),
                    lineWidth: highlighted ? 1.15 : 0.85
                )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? (highlighted ? 0.34 : 0.20) : (highlighted ? 0.095 : 0.052)),
                radius: highlighted ? 16 : 8,
                y: highlighted ? 6 : 3
            )
    }
}

/// 3.0 动效系统弹簧曲线常数（全部遵循 Apple HIG Motion：简短、真实、可中断）
enum LumoSpring {
    static let nav = Animation.spring(response: 0.34, dampingFraction: 0.78)
    static let card = Animation.spring(response: 0.26, dampingFraction: 0.82)
    static let gauge = Animation.spring(response: 0.72, dampingFraction: 0.84)
    static let stagger = Animation.spring(response: 0.38, dampingFraction: 0.86)
}

/// 卡片交错入场动效（按 40ms 节拍轻盈上浮淡入；snapshotMode / 减弱动态模式下直接静止显示）
struct StaggerAppearModifier: ViewModifier {
    let index: Int
    @State private var appeared = false
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shown = snapshotMode || reduceMotion || appeared
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .scaleEffect(shown ? 1 : 0.988)
            .onAppear {
                guard !snapshotMode, !reduceMotion, !appeared else { return }
                let delay = min(0.32, Double(max(0, index)) * 0.042)
                withAnimation(LumoSpring.stagger.delay(delay)) {
                    appeared = true
                }
            }
    }
}

/// 交互卡片悬浮微抬升 + 边框高光反馈（克制 2pt 浮起，绝不晃眼）
struct InteractiveCardLiftModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var tint: Color = .accentColor
    @State private var isHovered = false
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let active = !snapshotMode && isHovered
        content
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(tint.opacity(active ? (colorScheme == .dark ? 0.42 : 0.32) : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .offset(y: (active && !reduceMotion) ? -2 : 0)
            .shadow(
                color: tint.opacity(active ? (colorScheme == .dark ? 0.16 : 0.10) : 0),
                radius: active ? 14 : 0,
                y: active ? 6 : 0
            )
            .animation(reduceMotion ? .none : LumoSpring.card, value: isHovered)
            .onHover { hovering in
                guard !snapshotMode else { return }
                isHovered = hovering
            }
    }
}

/// 数字平滑翻滚过渡（macOS 14+ 启用原生 `.contentTransition(.numericText())`，旧版自动降级）
struct NumericRollModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}

/// 柔和脉冲呼吸状态点（用于无感通道守护灯与活跃运行态）
struct PulseStatusDot: View {
    let color: Color
    var size: CGFloat = 7
    var animated: Bool = true
    @State private var pulse = false
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if animated && !snapshotMode && !reduceMotion {
                Circle()
                    .fill(color.opacity(pulse ? 0.0 : 0.55))
                    .frame(width: size, height: size)
                    .scaleEffect(pulse ? 2.4 : 0.95)
                    .animation(.easeOut(duration: 2.0).repeatForever(autoreverses: false), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size + 4, height: size + 4)
        .onAppear {
            if animated && !snapshotMode && !reduceMotion { pulse = true }
        }
    }
}

/// 3.0 驾驶舱核心视觉主角：弧形/圆环电量能量仪（带渐变轨道、圆角笔端、切号充能动效与翻滚大数字）
struct CockpitEnergyRing: View {
    let percentage: Int // 0...100
    let label: String
    let accent: Color
    let secondaryAccent: Color
    var size: CGFloat = 94
    var lineWidth: CGFloat = 7.5
    var pulseToken: String = ""

    @State private var animatedProgress: CGFloat = 0
    @State private var rippleScale: CGFloat = 0.85
    @State private var rippleOpacity: Double = 0
    @State private var lastPulseToken: String = ""
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var targetProgress: CGFloat {
        CGFloat(max(0, min(100, percentage))) / 100.0
    }

    private var ringColor: LinearGradient {
        if percentage <= 10 {
            return LinearGradient(colors: [Color.red, Color.orange], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        if percentage <= 25 {
            return LinearGradient(colors: [Color.orange, Color.yellow], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: [accent, secondaryAccent], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        let displayProgress = (snapshotMode || reduceMotion) ? targetProgress : animatedProgress
        ZStack {
            // 切号波纹脉冲光环
            if !snapshotMode && !reduceMotion && rippleOpacity > 0.01 {
                Circle()
                    .stroke(accent.opacity(rippleOpacity), lineWidth: 2)
                    .frame(width: size, height: size)
                    .scaleEffect(rippleScale)
            }

            // 底层背景轨
            Circle()
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.075), lineWidth: lineWidth)
                .frame(width: size, height: size)

            // 能量主弧线
            Circle()
                .trim(from: 0, to: max(0.02, displayProgress))
                .stroke(ringColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: size, height: size)
                .shadow(color: accent.opacity(colorScheme == .dark ? 0.38 : 0.22), radius: 6, y: 2)

            // 中心大字号能量百分比
            VStack(spacing: 1) {
                Text("\(percentage)%")
                    .font(.system(size: size * 0.27, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lumoNumericRoll()
                    .foregroundStyle(.primary)
                Text(label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size + 8, height: size + 8)
        .task(id: percentage) {
            if snapshotMode || reduceMotion {
                animatedProgress = targetProgress
            } else {
                withAnimation(LumoSpring.gauge) {
                    animatedProgress = targetProgress
                }
            }
        }
        .task(id: pulseToken) {
            guard !snapshotMode, !reduceMotion, !pulseToken.isEmpty else { return }
            if lastPulseToken.isEmpty {
                lastPulseToken = pulseToken
                return
            }
            guard pulseToken != lastPulseToken else { return }
            lastPulseToken = pulseToken
            rippleScale = 0.88
            rippleOpacity = 0.55
            withAnimation(.easeOut(duration: 0.65)) {
                rippleScale = 1.28
                rippleOpacity = 0
            }
        }
    }
}

/// 体检页外圈旋转雷达扫描光环
struct RadarSweepRing: View {
    let color: Color
    var size: CGFloat = 68
    @State private var angle: Double = 0
    @Environment(\.lumoSnapshotMode) private var snapshotMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .stroke(color.opacity(0.28), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(angle))
            .onAppear {
                guard !snapshotMode, !reduceMotion else { return }
                withAnimation(.linear(duration: 8.0).repeatForever(autoreverses: false)) {
                    angle = 360
                }
            }
    }
}

/// 方案 A 悬浮内嵌圆角毛玻璃侧栏浮岛材质（四边独立圆角悬浮 + 顶部折光亮边 + 景深浮起投影）
struct InsetSidebarSurfaceModifier: ViewModifier {
    let skin: SkinPackage
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let baseFill: Color = colorScheme == .dark
            ? Color(red: 0.095, green: 0.115, blue: 0.185).opacity(0.84)
            : Color.white.opacity(0.86)
        let topRim: Color = colorScheme == .dark ? Color.white.opacity(0.22) : Color.white.opacity(1.0)
        let bottomEdge: Color = colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.095)

        content
            .background(
                ZStack {
                    shape.fill(baseFill)
                    shape.fill(
                        LinearGradient(
                            colors: [
                                skin.accentColor.opacity(colorScheme == .dark ? 0.08 : 0.045),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    if skin.id != "classic" && skin.sidebarOpacity > 0.01 {
                        shape.fill(skin.sidebarTintColor.opacity(min(0.32, skin.sidebarOpacity)))
                    }
                }
            )
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [topRim, bottomEdge], startPoint: .top, endPoint: .bottom),
                    lineWidth: 1.0
                )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.085),
                radius: 18,
                y: 6
            )
    }
}

/// 悬浮功能控件玻璃胶囊：仅用于顶部图标按钮、主操作等少量交互控件。
struct AppleGlassCapsuleModifier: ViewModifier {
    var tint: Color?
    var interactive: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    func body(content: Content) -> some View {
        let shape = Capsule()
        let borderColor = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.10)
        #if compiler(>=6.2)
        if !snapshotMode, #available(macOS 26.0, *) {
            content
                .glassEffect(glassStyle, in: shape)
                .overlay(shape.strokeBorder(borderColor, lineWidth: 0.6))
        } else {
            fallback(content: content, shape: shape, borderColor: borderColor)
        }
        #else
        fallback(content: content, shape: shape, borderColor: borderColor)
        #endif
    }

    @ViewBuilder
    private func fallback(content: Content, shape: Capsule, borderColor: Color) -> some View {
        content
            .background(
                ZStack {
                    shape.fill(.thinMaterial)
                    if let tint {
                        shape.fill(tint.opacity(0.14))
                    }
                }
            )
            .overlay(
                shape.strokeBorder(borderColor, lineWidth: 0.65)
            )
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private var glassStyle: Glass {
        var base: Glass = .regular
        if let tint {
            base = base.tint(tint.opacity(0.24))
        }
        if interactive {
            base = base.interactive()
        }
        return base
    }
    #endif
}

/// 悬浮圆形玻璃图标按钮（用于顶部 `+`、设置、返回等）。
struct AppleGlassCircleModifier: ViewModifier {
    var interactive: Bool = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lumoSnapshotMode) private var snapshotMode

    func body(content: Content) -> some View {
        let shape = Circle()
        let borderColor = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.10)
        #if compiler(>=6.2)
        if !snapshotMode, #available(macOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                .overlay(shape.strokeBorder(borderColor, lineWidth: 0.6))
        } else {
            fallback(content: content, shape: shape, borderColor: borderColor)
        }
        #else
        fallback(content: content, shape: shape, borderColor: borderColor)
        #endif
    }

    @ViewBuilder
    private func fallback(content: Content, shape: Circle, borderColor: Color) -> some View {
        content
            .background(shape.fill(.thinMaterial))
            .overlay(shape.strokeBorder(borderColor, lineWidth: 0.65))
    }
}

extension View {
    func surfaceCard(cornerRadius: CGFloat = 14, highlighted: Bool = false, tint: Color? = nil) -> some View {
        modifier(SurfaceCardModifier(cornerRadius: cornerRadius, highlighted: highlighted, tint: tint))
    }

    func lumoStagger(index: Int) -> some View {
        modifier(StaggerAppearModifier(index: index))
    }

    func lumoCardHover(cornerRadius: CGFloat = 14, tint: Color = .accentColor) -> some View {
        modifier(InteractiveCardLiftModifier(cornerRadius: cornerRadius, tint: tint))
    }

    func lumoNumericRoll() -> some View {
        modifier(NumericRollModifier())
    }

    func lumoInsetSidebar(skin: SkinPackage) -> some View {
        modifier(InsetSidebarSurfaceModifier(skin: skin))
    }

    func appleGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(AppleGlassCapsuleModifier(tint: tint, interactive: interactive))
    }

    func appleGlassCircle(interactive: Bool = true) -> some View {
        modifier(AppleGlassCircleModifier(interactive: interactive))
    }

    /// 零延迟贴身悬浮气泡，支持多行自动折行与防越界定位，解决 macOS NSPopover 中原生 `.help` tooltip 经常不触发或长文本被裁切的问题。
    func instantTooltip(_ text: String,
                        placement: InstantTooltipPlacement = .topCenter,
                        tint: Color? = nil,
                        maxWidth: CGFloat = 210) -> some View {
        modifier(InstantTooltipModifier(text: text, placement: placement, tint: tint, maxWidth: maxWidth))
    }
}

enum InstantTooltipPlacement {
    case topCenter
    case topLeading
    case topTrailing
    case bottomTrailing
    case bottomLeading
}

private struct TooltipHostSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct TooltipBubbleSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct InstantTooltipModifier: ViewModifier {
    let text: String
    let placement: InstantTooltipPlacement
    let tint: Color?
    let maxWidth: CGFloat
    @State private var isHovering = false
    @State private var bubbleSize: CGSize = .zero
    @State private var hostSize: CGSize = .zero
    @Environment(\.colorScheme) private var colorScheme

    /// 使用 AppKit 字体精确测算单行宽度，避免 `.overlay` 被窄按钮（如 26pt 图标）挤压成竖排，
    /// 同时保证长文案在 `maxWidth` 内自然多行折行、完整显示不裁切。
    private var measuredContentWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let lines = text.components(separatedBy: "\n")
        let maxLineW = lines.map { line -> CGFloat in
            (line as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return min(maxWidth, ceil(maxLineW) + 2)
    }

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: TooltipHostSizeKey.self, value: geo.size)
                }
            )
            .onPreferenceChange(TooltipHostSizeKey.self) { size in
                if size != .zero { hostSize = size }
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovering = hovering
                }
            }
            .overlay(alignment: overlayAlignment) {
                if isHovering && !text.isEmpty {
                    let contentW = measuredContentWidth
                    let isSingleLine = !text.contains("\n") && contentW < maxWidth
                    let cornerRadius: CGFloat = isSingleLine ? 12 : 9
                    Text(text)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineSpacing(2)
                        .multilineTextAlignment(isSingleLine ? .center : .leading)
                        .foregroundStyle(bubbleForeground)
                        .frame(width: contentW, alignment: isSingleLine ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            GeometryReader { geo in
                                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                    .fill(bubbleBackground)
                                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.18), radius: 7, y: 2.5)
                                    .preference(key: TooltipBubbleSizeKey.self, value: geo.size)
                            }
                        )
                        .onPreferenceChange(TooltipBubbleSizeKey.self) { size in
                            if size != .zero { bubbleSize = size }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(borderColor, lineWidth: 0.6)
                        )
                        .offset(y: verticalOffset)
                        .allowsHitTesting(false)
                        .zIndex(999)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .zIndex(isHovering ? 100 : 0)
    }

    private var overlayAlignment: Alignment {
        switch placement {
        case .topCenter: return .top
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomTrailing: return .bottomTrailing
        case .bottomLeading: return .bottomLeading
        }
    }

    private var verticalOffset: CGFloat {
        let gap: CGFloat = 6
        switch placement {
        case .topCenter, .topLeading, .topTrailing:
            let h = bubbleSize.height > 0 ? bubbleSize.height : 24
            return -(h + gap)
        case .bottomTrailing, .bottomLeading:
            let h = hostSize.height > 0 ? hostSize.height : 26
            return h + gap
        }
    }

    private var bubbleBackground: Color {
        if let tint { return tint.opacity(0.95) }
        return colorScheme == .dark
            ? Color(white: 0.20).opacity(0.96)
            : Color(white: 0.14).opacity(0.94)
    }

    private var bubbleForeground: Color {
        .white
    }

    private var borderColor: Color {
        Color.white.opacity(tint == nil ? 0.14 : 0.25)
    }
}
