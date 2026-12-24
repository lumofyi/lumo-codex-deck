import SwiftUI
import AppKit

struct LoginFlowView: View {
    @ObservedObject var model: AppModel
    let kind: LoginKind

    private let brandBlue = Color(red: 0.30, green: 0.43, blue: 0.98)
    private let brandLilac = Color(red: 0.61, green: 0.47, blue: 0.98)
    private let mint = Color(red: 0.00, green: 0.66, blue: 0.60)

    private var accent: AccountAccent {
        AccountAccent.forNumber(kind.accentNumber, alias: kind.accentAlias)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            backdrop

            VStack(alignment: .leading, spacing: 10) {
                header
                guideCard
                codeCard
                statusArea
                Spacer(minLength: 0)
                footer
            }
            .padding(14)
        }
        .frame(width: 368, height: 446, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background(VisualEffectBlur(material: .popover, blendingMode: .behindWindow))
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [brandBlue.opacity(0.11), Color.clear, brandLilac.opacity(0.08)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle()
                .fill(brandLilac.opacity(0.17))
                .frame(width: 210, height: 210)
                .blur(radius: 46)
                .offset(x: 228, y: -104)
            Circle()
                .fill(brandBlue.opacity(0.11))
                .frame(width: 190, height: 190)
                .blur(radius: 52)
                .offset(x: -96, y: 340)
        }
        .frame(width: 368, height: 446)
        .allowsHitTesting(false)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 11) {
            headerIcon

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(kind.title)
                        .font(.system(size: 16, weight: .bold))
                    Text(kind.isAdd ? "新绑定" : "重新验证")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.4)
                        .foregroundStyle(brandBlue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(brandBlue.opacity(0.11)))
                        .overlay(Capsule().strokeBorder(brandBlue.opacity(0.20), lineWidth: 0.8))
                }
                Text(kind.subtitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(action: { model.cancelLogin() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(model.loginStage == .finishing)
            .help("取消登录")
        }
        .frame(height: 48)
    }

    private var headerIcon: some View {
        ZStack(alignment: .bottomTrailing) {
            if kind.isAdd {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44)
                    .shadow(color: Color.black.opacity(0.14), radius: 4, y: 2)
            } else {
                ZStack {
                    Circle().fill(accent.gradient)
                    Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 1.4)
                    Text(kind.badgeText)
                        .font(.system(size: 19, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: Color.black.opacity(0.18), radius: 1, y: 1)
                }
                .frame(width: 40, height: 40)
                .shadow(color: accent.deep.opacity(0.24), radius: 4, y: 2)
            }

            ZStack {
                Circle().fill(LinearGradient(colors: [brandBlue, brandLilac],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: kind.isAdd ? "plus" : "arrow.clockwise")
                    .font(.system(size: 8.5, weight: .heavy))
                    .foregroundStyle(.white)
            }
            .frame(width: 18, height: 18)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.88), lineWidth: 1.5))
            .shadow(color: brandBlue.opacity(0.30), radius: 2, y: 1)
            .offset(x: 2, y: 2)
        }
        .frame(width: 48, height: 48)
    }

    // MARK: - Guide steps

    private var guideCard: some View {
        VStack(spacing: 0) {
            guideRow(step: "01",
                     icon: "safari.fill",
                     tint: brandBlue,
                     title: "打开授权页",
                     subtitle: "确认浏览器中是目标账号\nauth.openai.com/codex/device",
                     trailing: AnyView(openLinkButton))

            Divider()
                .overlay(Color.primary.opacity(0.07))
                .padding(.leading, 37)
                .padding(.vertical, 8)

            guideRow(step: "02",
                     icon: "checkmark.shield.fill",
                     tint: mint,
                     title: "确认设备代码登录已开启",
                     subtitle: "ChatGPT → 设置 → 安全与登录 → 页面最底部打开「为 Codex、Excel、PowerPoint 和 Word 启用设备代码登录」",
                     trailing: nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func guideRow(step: String, icon: String, tint: Color, title: String, subtitle: String, trailing: AnyView?) -> some View {
        HStack(alignment: .top, spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(0.12))
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(step)
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundStyle(tint.opacity(0.85))
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                }
                Text(subtitle)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let trailing {
                Spacer(minLength: 4)
                trailing
            }
        }
    }

    private var openLinkButton: some View {
        Button(action: { model.openLoginPage() }) {
            HStack(spacing: 4) {
                Text("打开")
                    .font(.system(size: 11, weight: .semibold))
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .foregroundStyle(brandBlue)
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .background(Capsule().fill(brandBlue.opacity(0.11)))
            .overlay(Capsule().strokeBorder(brandBlue.opacity(0.22), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
        .help("打开 auth.openai.com/codex/device")
    }

    // MARK: - Code card

    private var codeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("03")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundStyle(brandBlue)
                Text("输入一次性设备码")
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    Image(systemName: "timer")
                        .font(.system(size: 9, weight: .semibold))
                    Text("15 分钟内有效")
                        .font(.system(size: 9.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                if let code = model.loginCode {
                    Text(code)
                        .font(.system(size: 30, weight: .heavy, design: .monospaced))
                        .tracking(1.5)
                        .foregroundStyle(LinearGradient(colors: [Color.primary, brandBlue],
                                                        startPoint: .leading, endPoint: .trailing))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .textSelection(.enabled)

                    Spacer(minLength: 2)

                    Button(action: { model.copyLoginCode() }) {
                        HStack(spacing: 4) {
                            Image(systemName: model.loginCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(model.loginCopied ? "已复制" : "复制")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(model.loginCopied ? Color.green : brandBlue)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Capsule().fill((model.loginCopied ? Color.green : brandBlue).opacity(0.12)))
                        .overlay(Capsule().strokeBorder((model.loginCopied ? Color.green : brandBlue).opacity(0.24), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .help("复制设备码")
                } else if model.loginStage == .failed {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.red)
                    Text("设备码生成失败，请重试")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.red)
                    Spacer(minLength: 0)
                } else {
                    ProgressView().controlSize(.small)
                    Text("正在生成一次性设备码…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 42)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [brandBlue.opacity(0.14), brandLilac.opacity(0.10), Color.clear],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.025))
        })
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(LinearGradient(colors: [brandBlue.opacity(0.42), brandLilac.opacity(0.24)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing),
                          lineWidth: 1))
    }

    // MARK: - Status

    private var statusArea: some View {
        Group {
            if model.loginStage == .failed, let error = model.loginError {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("登录失败：\(error)")
                        .font(.system(size: 11.5, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.red)
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.red.opacity(0.09)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.16), lineWidth: 1))
            } else {
                HStack(spacing: 9) {
                    ZStack {
                        Circle().fill(statusTint.opacity(0.13))
                        if model.loginStage == .starting || model.loginStage == .finishing {
                            ProgressView().controlSize(.small).scaleEffect(0.72)
                        } else {
                            PulsingDot(color: statusTint)
                        }
                    }
                    .frame(width: 26, height: 26)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(statusTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(statusTint)
                        Text(statusSubtitle)
                            .font(.system(size: 10, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    if model.loginStage == .waitingApproval {
                        Text("请勿关闭")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.055)))
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(statusTint.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(statusTint.opacity(0.16), lineWidth: 1))
            }
        }
        .frame(height: 46)
    }

    private var statusTint: Color {
        switch model.loginStage {
        case .finishing: return mint
        case .failed: return .red
        default: return brandBlue
        }
    }

    private var statusTitle: String {
        switch model.loginStage {
        case .starting: return "正在生成一次性设备码"
        case .waitingApproval: return "等待浏览器中确认授权"
        case .finishing: return "授权成功，正在保存账号档案"
        case .failed: return "登录未完成"
        }
    }

    private var statusSubtitle: String {
        switch model.loginStage {
        case .starting: return "正在启动官方设备码登录…"
        case .waitingApproval: return "授权成功后面板会自动继续"
        case .finishing: return "马上就好"
        case .failed: return "请查看上方错误信息并重试"
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("成功后保存为本地档案并设为当前账号；若开启自动重启，会自动重新打开 ChatGPT。")
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(action: { model.cancelLogin() }) {
                    Label("取消", systemImage: "xmark")
                }
                .buttonStyle(PillButtonStyle(tint: .primary, emphasized: false))
                .disabled(model.loginStage == .finishing)

                if model.loginStage == .failed {
                    Button(action: { model.retryLogin() }) {
                        Label("重新生成设备码", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PillButtonStyle(tint: brandBlue, emphasized: false))
                }

                Spacer(minLength: 0)

                if model.loginStage == .waitingApproval {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("设备码仅在本机显示")
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(height: 32)
        }
    }
}
