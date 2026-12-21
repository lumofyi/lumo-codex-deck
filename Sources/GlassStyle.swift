import SwiftUI
import AppKit

/// 原生 AppKit 毛玻璃背景，用于 Popover 悬浮功能层提供系统级通透度。
struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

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

/// 面板内内容卡片材质：
/// 遵循 Apple Liquid Glass 层级规范——Popover 本体已是悬浮功能层，
/// 内部卡片使用克制的半透明中性表面 + 0.5pt 极细高光边，避免“玻璃叠玻璃”。
struct SurfaceCardModifier: ViewModifier {
    var cornerRadius: CGFloat
    var highlighted: Bool
    var tint: Color?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let baseFill: Color = colorScheme == .dark
            ? Color.white.opacity(highlighted ? 0.095 : 0.055)
            : Color.white.opacity(highlighted ? 0.82 : 0.62)
        let borderColor: Color = {
            if let tint, highlighted { return tint.opacity(colorScheme == .dark ? 0.52 : 0.42) }
            return colorScheme == .dark
                ? Color.white.opacity(highlighted ? 0.16 : 0.09)
                : Color.black.opacity(highlighted ? 0.11 : 0.065)
        }()

        content
            .background(
                ZStack {
                    shape.fill(baseFill)
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.08 : 0.055))
                    }
                }
            )
            .overlay(
                shape.strokeBorder(borderColor, lineWidth: highlighted ? 1 : 0.6)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? (highlighted ? 0.22 : 0.10) : (highlighted ? 0.065 : 0.03)),
                radius: highlighted ? 8 : 3,
                y: highlighted ? 3 : 1
            )
    }
}

/// 悬浮功能控件玻璃胶囊：仅用于顶部图标按钮、主操作等少量交互控件。
struct AppleGlassCapsuleModifier: ViewModifier {
    var tint: Color?
    var interactive: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = Capsule()
        let borderColor = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.10)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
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

    func body(content: Content) -> some View {
        let shape = Circle()
        let borderColor = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.black.opacity(0.10)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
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

    func appleGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(AppleGlassCapsuleModifier(tint: tint, interactive: interactive))
    }

    func appleGlassCircle(interactive: Bool = true) -> some View {
        modifier(AppleGlassCircleModifier(interactive: interactive))
    }

    /// 零延迟贴身悬浮气泡，解决 macOS NSPopover 中原生 `.help` tooltip 经常不触发或延迟过长的问题。
    func instantTooltip(_ text: String, placement: InstantTooltipPlacement = .topCenter, tint: Color? = nil) -> some View {
        modifier(InstantTooltipModifier(text: text, placement: placement, tint: tint))
    }
}

enum InstantTooltipPlacement {
    case topCenter
    case topLeading
    case topTrailing
    case bottomTrailing
    case bottomLeading
}

private struct InstantTooltipModifier: ViewModifier {
    let text: String
    let placement: InstantTooltipPlacement
    let tint: Color?
    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovering = hovering
                }
            }
            .overlay(alignment: overlayAlignment) {
                if isHovering {
                    Text(text)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(bubbleForeground)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(bubbleBackground)
                                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.16), radius: 6, y: 2)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(borderColor, lineWidth: 0.6)
                        )
                        .offset(y: verticalOffset)
                        .allowsHitTesting(false)
                        .zIndex(999)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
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
        switch placement {
        case .topCenter, .topLeading, .topTrailing: return -30
        case .bottomTrailing, .bottomLeading: return 32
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
