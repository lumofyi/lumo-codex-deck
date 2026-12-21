import AppKit
import CoreGraphics
import CoreText

let basePath = "/Applications/ChatGPT.app/Contents/Resources/icon-codex-dark-color.png"
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets"
let canvas: CGFloat = 1024

guard let baseImage = NSImage(contentsOfFile: basePath) else {
    fputs("Cannot load base icon at \(basePath)\n", stderr)
    exit(1)
}
var proposed = NSRect(x: 0, y: 0, width: canvas, height: canvas)
guard let baseCG = baseImage.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
    fputs("Cannot get CGImage from base icon\n", stderr)
    exit(1)
}

func bottomPoint(_ x: CGFloat, _ yTop: CGFloat) -> CGPoint {
    CGPoint(x: x, y: canvas - yTop)
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255
    let g = CGFloat((hex >> 8) & 0xFF) / 255
    let b = CGFloat(hex & 0xFF) / 255
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, alpha])!
}

let rgb = CGColorSpaceCreateDeviceRGB()

func makeContext() -> CGContext {
    let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8,
                        bytesPerRow: 0, space: rgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(baseCG, in: CGRect(x: 0, y: 0, width: canvas, height: canvas))
    return ctx
}

func drawBadge(ctx: CGContext, centerTop: CGPoint, radius: CGFloat, colors: [UInt32], locations: [CGFloat]) {
    let center = bottomPoint(centerTop.x, centerTop.y)
    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

    // Soft elevation shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 34, color: color(0x000000, 0.52))
    ctx.setFillColor(color(0x0A0D18))
    ctx.fillEllipse(in: rect)
    ctx.restoreGState()

    // Gradient fill
    ctx.saveGState()
    ctx.addEllipse(in: rect)
    ctx.clip()
    let cgColors = colors.map { color($0) } as CFArray
    let gradient = CGGradient(colorsSpace: rgb, colors: cgColors, locations: locations)!
    let start = bottomPoint(centerTop.x - radius * 0.72, centerTop.y - radius * 0.78)
    let end = bottomPoint(centerTop.x + radius * 0.72, centerTop.y + radius * 0.78)
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [])

    // Glass highlight from upper-left
    let glossColors = [color(0xFFFFFF, 0.42), color(0xFFFFFF, 0.08), color(0xFFFFFF, 0.0)] as CFArray
    let gloss = CGGradient(colorsSpace: rgb, colors: glossColors, locations: [0, 0.45, 1])!
    let gCenter = bottomPoint(centerTop.x - radius * 0.25, centerTop.y - radius * 0.65)
    ctx.drawRadialGradient(gloss, startCenter: gCenter, startRadius: 0,
                           endCenter: gCenter, endRadius: radius * 1.55, options: [])
    ctx.restoreGState()

    // Dark rim + soft inner light rim
    ctx.saveGState()
    ctx.setLineWidth(20)
    ctx.setStrokeColor(color(0x0B0F1C, 0.95))
    ctx.strokeEllipse(in: rect.insetBy(dx: -10, dy: -10))
    ctx.setLineWidth(5)
    ctx.setStrokeColor(color(0xFFFFFF, 0.55))
    ctx.strokeEllipse(in: rect.insetBy(dx: 3, dy: 3))
    ctx.restoreGState()
}

func drawCenteredText(ctx: CGContext, centerTop: CGPoint, text: String, size: CGFloat) {
    let system = NSFont.systemFont(ofSize: size, weight: .heavy)
    let descriptor = system.fontDescriptor.withDesign(.rounded) ?? system.fontDescriptor
    let font = NSFont(descriptor: descriptor, size: size) ?? system
    let ctFont = CTFontCreateWithName(font.fontName as CFString, size, nil)

    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(0xFFFFFF)
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
    let center = bottomPoint(centerTop.x, centerTop.y)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 16, color: color(0x1A0B00, 0.38))
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: center.x - bounds.midX, y: center.y - bounds.midY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func drawSwitchGlyph(ctx: CGContext, centerTop: CGPoint) {
    let center = centerTop
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 14, color: color(0x0A1050, 0.40))
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(31)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let path = CGMutablePath()
    // Top arrow, pointing right
    let topY = center.y - 44
    path.move(to: bottomPoint(center.x - 84, topY))
    path.addLine(to: bottomPoint(center.x + 84, topY))
    path.move(to: bottomPoint(center.x + 38, topY - 44))
    path.addLine(to: bottomPoint(center.x + 84, topY))
    path.addLine(to: bottomPoint(center.x + 38, topY + 44))

    // Bottom arrow, pointing left
    let bottomY = center.y + 44
    path.move(to: bottomPoint(center.x + 84, bottomY))
    path.addLine(to: bottomPoint(center.x - 84, bottomY))
    path.move(to: bottomPoint(center.x - 38, bottomY - 44))
    path.addLine(to: bottomPoint(center.x - 84, bottomY))
    path.addLine(to: bottomPoint(center.x - 38, bottomY + 44))

    ctx.addPath(path)
    ctx.strokePath()
    ctx.restoreGState()
}

func save(_ ctx: CGContext, to name: String) {
    guard let image = ctx.makeImage() else { exit(2) }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { exit(3) }
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    try! data.write(to: url)
    print("wrote", url.path)
}

// Account 1: warm coral badge with 1
do {
    let ctx = makeContext()
    let center = CGPoint(x: 804, y: 788)
    let radius: CGFloat = 172
    drawBadge(ctx: ctx, centerTop: center, radius: radius,
              colors: [0xFFC56E, 0xFF925A, 0xFF5E64, 0xD62F5C, 0xA91F52],
              locations: [0.0, 0.30, 0.55, 0.80, 1.0])
    drawCenteredText(ctx: ctx, centerTop: center, text: "1", size: 246)
    save(ctx, to: "account1.png")
}

// Account 2: emerald/teal badge with 2
do {
    let ctx = makeContext()
    let center = CGPoint(x: 804, y: 788)
    let radius: CGFloat = 172
    drawBadge(ctx: ctx, centerTop: center, radius: radius,
              colors: [0x8CF5D0, 0x34D8B0, 0x00B49E, 0x008C96, 0x006B8A],
              locations: [0.0, 0.30, 0.55, 0.80, 1.0])
    drawCenteredText(ctx: ctx, centerTop: center, text: "2", size: 246)
    save(ctx, to: "account2.png")
}

// Menu bar app: Codex-blue badge with switch arrows
do {
    let ctx = makeContext()
    let center = CGPoint(x: 804, y: 788)
    let radius: CGFloat = 172
    drawBadge(ctx: ctx, centerTop: center, radius: radius,
              colors: [0xD5CCFF, 0x9B8CFF, 0x6675FF, 0x3D4BFF, 0x2A2CD6],
              locations: [0.0, 0.28, 0.52, 0.78, 1.0])
    drawSwitchGlyph(ctx: ctx, centerTop: center)
    save(ctx, to: "app-icon.png")
}
