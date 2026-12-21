import AppKit
import CoreGraphics
import CoreText

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets/redesign"
let canvas: CGFloat = 1024
let rgb = CGColorSpaceCreateDeviceRGB()

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255
    let g = CGFloat((hex >> 8) & 0xFF) / 255
    let b = CGFloat(hex & 0xFF) / 255
    return CGColor(colorSpace: rgb, components: [r, g, b, alpha])!
}

func bottomPoint(_ x: CGFloat, _ yTop: CGFloat) -> CGPoint {
    CGPoint(x: x, y: canvas - yTop)
}

func makeContext() -> CGContext {
    let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8,
                        bytesPerRow: 0, space: rgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: canvas, height: canvas))
    return ctx
}

func drawBadge(ctx: CGContext, centerTop: CGPoint, radius: CGFloat, colors: [UInt32], locations: [CGFloat], darkRim: Bool = true) {
    let center = bottomPoint(centerTop.x, centerTop.y)
    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.50))
    ctx.setFillColor(color(0x0A0D18))
    ctx.fillEllipse(in: rect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: rect)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: rgb, colors: colors.map { color($0) } as CFArray, locations: locations)!
    let start = bottomPoint(centerTop.x - radius * 0.72, centerTop.y - radius * 0.78)
    let end = bottomPoint(centerTop.x + radius * 0.72, centerTop.y + radius * 0.78)
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [])

    let glossColors = [color(0xFFFFFF, 0.42), color(0xFFFFFF, 0.08), color(0xFFFFFF, 0.0)] as CFArray
    let gloss = CGGradient(colorsSpace: rgb, colors: glossColors, locations: [0, 0.45, 1])!
    let gCenter = bottomPoint(centerTop.x - radius * 0.25, centerTop.y - radius * 0.65)
    ctx.drawRadialGradient(gloss, startCenter: gCenter, startRadius: 0,
                           endCenter: gCenter, endRadius: radius * 1.55, options: [])
    ctx.restoreGState()

    ctx.saveGState()
    if darkRim {
        ctx.setLineWidth(16)
        ctx.setStrokeColor(color(0x0B0F1C, 0.95))
        ctx.strokeEllipse(in: rect.insetBy(dx: -8, dy: -8))
        ctx.setLineWidth(4)
        ctx.setStrokeColor(color(0xFFFFFF, 0.55))
        ctx.strokeEllipse(in: rect.insetBy(dx: 2.5, dy: 2.5))
    } else {
        // No dark frame: soft indigo outer hairline + white inner light instead.
        ctx.setLineWidth(5)
        ctx.setStrokeColor(color(0x5560F2, 0.32))
        ctx.strokeEllipse(in: rect.insetBy(dx: -2.5, dy: -2.5))
        ctx.setLineWidth(4)
        ctx.setStrokeColor(color(0xFFFFFF, 0.72))
        ctx.strokeEllipse(in: rect.insetBy(dx: 2, dy: 2))
    }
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
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 14, color: color(0x1A0B00, 0.38))
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: center.x - bounds.midX, y: center.y - bounds.midY)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

func drawSwitchGlyph(ctx: CGContext, centerTop: CGPoint) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -7), blur: 12, color: color(0x0A1050, 0.40))
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(27)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let path = CGMutablePath()
    let topY = centerTop.y - 38
    path.move(to: bottomPoint(centerTop.x - 72, topY))
    path.addLine(to: bottomPoint(centerTop.x + 72, topY))
    path.move(to: bottomPoint(centerTop.x + 33, topY - 38))
    path.addLine(to: bottomPoint(centerTop.x + 72, topY))
    path.addLine(to: bottomPoint(centerTop.x + 33, topY + 38))
    let bottomY = centerTop.y + 38
    path.move(to: bottomPoint(centerTop.x + 72, bottomY))
    path.addLine(to: bottomPoint(centerTop.x - 72, bottomY))
    path.move(to: bottomPoint(centerTop.x - 33, bottomY - 38))
    path.addLine(to: bottomPoint(centerTop.x - 72, bottomY))
    path.addLine(to: bottomPoint(centerTop.x - 33, bottomY + 38))
    ctx.addPath(path)
    ctx.strokePath()
    ctx.restoreGState()
}

func save(_ ctx: CGContext, to name: String) {
    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    let data = rep.representation(using: .png, properties: [:])!
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    try! data.write(to: url)
    print("wrote", url.path)
}

let center = CGPoint(x: 770, y: 765)
let radius: CGFloat = 150

do {
    let ctx = makeContext()
    drawBadge(ctx: ctx, centerTop: center, radius: radius,
              colors: [0xFFC56E, 0xFF925A, 0xFF5E64, 0xD62F5C, 0xA91F52],
              locations: [0.0, 0.30, 0.55, 0.80, 1.0])
    drawCenteredText(ctx: ctx, centerTop: center, text: "1", size: 214)
    save(ctx, to: "badge1_layer.png")
}
do {
    let ctx = makeContext()
    drawBadge(ctx: ctx, centerTop: center, radius: radius,
              colors: [0x8CF5D0, 0x34D8B0, 0x00B49E, 0x008C96, 0x006B8A],
              locations: [0.0, 0.30, 0.55, 0.80, 1.0])
    drawCenteredText(ctx: ctx, centerTop: center, text: "2", size: 214)
    save(ctx, to: "badge2_layer.png")
}
do {
    let ctx = makeContext()
    drawBadge(ctx: ctx, centerTop: center, radius: radius,
              colors: [0xD5CCFF, 0x9B8CFF, 0x6675FF, 0x3D4BFF, 0x2A2CD6],
              locations: [0.0, 0.28, 0.52, 0.78, 1.0],
              darkRim: false)
    drawSwitchGlyph(ctx: ctx, centerTop: center)
    save(ctx, to: "badge_switch_layer.png")
}
