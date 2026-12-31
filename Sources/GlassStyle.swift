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

/// OpenAI Codex Desktop 原生同源设计令牌（严格对齐 Stitch `DESIGN.md` 浅色画廊白 & 深色丝绒炭黑双态规范）
enum CodexPalette {
    static func canvasBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.094, green: 0.094, blue: 0.094) : Color.white // #181818 / #FFFFFF
    }
    static func sidebarBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.078, green: 0.078, blue: 0.078) : Color(red: 0.969, green: 0.969, blue: 0.969) // #141414 / #F7F7F7
    }
    static func sidebarSelectedBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.141, green: 0.141, blue: 0.141) : Color(red: 0.918, green: 0.918, blue: 0.918) // #242424 / #EAEAEA
    }
    static func cardBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.141, green: 0.141, blue: 0.141) : Color.white // #242424 / #FFFFFF
    }
    static func insetBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.118, green: 0.118, blue: 0.118) : Color(red: 0.961, green: 0.961, blue: 0.961) // #1E1E1E / #F5F5F5
    }
    static func border(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.085)
    }
    static func primaryInk(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white : Color(red: 0.051, green: 0.051, blue: 0.051) // #FFFFFF / #0D0D0D
    }
    static func onPrimary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.051, green: 0.051, blue: 0.051) : Color.white // #0D0D0D / #FFFFFF
    }
    static func mutedText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.62, green: 0.62, blue: 0.62) : Color(red: 0.365, green: 0.365, blue: 0.365) // #9E9E9E / #5D5D5D
    }
    static func subtleText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.45, green: 0.45, blue: 0.45) : Color(red: 0.56, green: 0.56, blue: 0.56)
    }
    static func emerald(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.251, green: 0.788, blue: 0.467) : Color(red: 0.000, green: 0.635, blue: 0.251) // #40C977 / #00A240
    }
    static func emeraldBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.251, green: 0.788, blue: 0.467).opacity(0.14) : Color(red: 0.910, green: 0.969, blue: 0.933) // #E8F7EE
    }
    static func crimson(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.980, green: 0.259, blue: 0.243) : Color(red: 0.729, green: 0.149, blue: 0.137) // #FA423E / #BA2623
    }
    static func crimsonBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.980, green: 0.259, blue: 0.243).opacity(0.15) : Color(red: 0.992, green: 0.925, blue: 0.925) // #FDECEC
    }
    static func skillViolet(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.678, green: 0.482, blue: 0.976) : Color(red: 0.573, green: 0.310, blue: 0.969) // #AD7BF9 / #924FF7
    }
    static func skillVioletBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.678, green: 0.482, blue: 0.976).opacity(0.16) : Color(red: 0.953, green: 0.925, blue: 0.996) // #F3ECFE
    }
    static let skyLink = Color(red: 0.200, green: 0.612, blue: 1.000) // #339CFF
}

/// 面板内内容卡片材质（Codex 原生同源极简发丝线卡片）：
/// - 浅色纯净画廊白 `#FFFFFF` + 1px 极淡中性发丝线 `rgba(0,0,0,0.085)`，零厚重阴影；
/// - 深色中性丝绒炭黑 `#242424` + 1px `rgba(255,255,255,0.09)`，无蓝紫赛博偏色；
/// - 选中态采用极简 `1.35pt` 主墨色描边（或极淡语义色边），克制干脆。
struct SurfaceCardModifier: ViewModifier {
    var cornerRadius: CGFloat
    var highlighted: Bool
    var tint: Color?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let baseFill = CodexPalette.cardBg(colorScheme)
        let borderColor: Color = {
            if highlighted {
                if let tint { return tint.opacity(colorScheme == .dark ? 0.55 : 0.45) }
                return CodexPalette.primaryInk(colorScheme).opacity(colorScheme == .dark ? 0.85 : 0.82)
            }
            return CodexPalette.border(colorScheme)
        }()

        content
            .background(
                ZStack {
                    shape.fill(baseFill)
                    if let tint, highlighted {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.08 : 0.04))
                    }
                }
            )
            .overlay(
                shape.strokeBorder(borderColor, lineWidth: highlighted ? 1.25 : 0.85)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? (highlighted ? 0.22 : 0.0) : (highlighted ? 0.04 : 0.015)),
                radius: highlighted ? 8 : 3,
                y: highlighted ? 2 : 1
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

/// Codex 原生同源极简侧栏材质（浅色 `#F7F7F7` / 深色 `#141414` 贴边全高 + 右侧 1px 发丝线）
struct InsetSidebarSurfaceModifier: ViewModifier {
    let skin: SkinPackage
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    CodexPalette.sidebarBg(colorScheme)
                    if skin.id != "classic" && skin.sidebarOpacity > 0.01 {
                        skin.sidebarTintColor.opacity(min(0.26, skin.sidebarOpacity))
                    }
                }
            )
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(CodexPalette.border(colorScheme))
                    .frame(width: 1)
            }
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
