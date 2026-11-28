// Renders Framecap's 1024×1024 app icon: dark squircle, capture-frame corners, glowing record dot.
// Usage: swift scripts/render-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "icon.png")

let space = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat((hex >> 16) & 0xFF) / 255,
                                           CGFloat((hex >> 8) & 0xFF) / 255,
                                           CGFloat(hex & 0xFF) / 255, alpha])!
}

// macOS icon grid: 824pt body centred in a 1024 canvas, ~22% corner radius.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

// Soft drop shadow.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45))
ctx.addPath(squircle)
ctx.setFillColor(color(0x15151B))
ctx.fillPath()
ctx.restoreGState()

// Background: deep graphite gradient.
ctx.saveGState()
ctx.addPath(squircle)
ctx.clip()
let bg = CGGradient(colorsSpace: space, colors: [color(0x34343F), color(0x0D0D12)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

// Faint red bloom behind the dot.
let bloom = CGGradient(colorsSpace: space, colors: [color(0xFF3B4E, 0.35), color(0xFF3B4E, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(bloom, startCenter: CGPoint(x: 512, y: 512), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 512), endRadius: 380, options: [])
ctx.restoreGState()

// Hairline highlight on the edge.
ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
ctx.setStrokeColor(color(0xFFFFFF, 0.10))
ctx.setLineWidth(3)
ctx.strokePath()

// Capture-frame corner brackets.
let inset: CGFloat = 232, arm: CGFloat = 132
let lo = inset, hi = size - inset
let corners: [(CGPoint, CGPoint, CGPoint)] = [
    (CGPoint(x: lo, y: hi - arm), CGPoint(x: lo, y: hi), CGPoint(x: lo + arm, y: hi)),   // top-left
    (CGPoint(x: hi - arm, y: hi), CGPoint(x: hi, y: hi), CGPoint(x: hi, y: hi - arm)),   // top-right
    (CGPoint(x: hi, y: lo + arm), CGPoint(x: hi, y: lo), CGPoint(x: hi - arm, y: lo)),   // bottom-right
    (CGPoint(x: lo + arm, y: lo), CGPoint(x: lo, y: lo), CGPoint(x: lo, y: lo + arm)),   // bottom-left
]
let brackets = CGMutablePath()
for (a, corner, b) in corners {
    brackets.move(to: a)
    brackets.addArc(tangent1End: corner, tangent2End: b, radius: 40)
    brackets.addLine(to: b)
}
ctx.saveGState()
ctx.addPath(brackets)
ctx.setLineWidth(46)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.replacePathWithStrokedPath()
ctx.clip()
let metal = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF), color(0xC9CAD6)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(metal, start: CGPoint(x: 0, y: hi), end: CGPoint(x: 0, y: lo),
                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// Record dot with glow.
let center = CGPoint(x: 512, y: 512), radius: CGFloat = 138
let dot = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), transform: nil)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 70, color: color(0xFF2D45, 0.85))
ctx.addPath(dot)
ctx.setFillColor(color(0xF0283F))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(dot)
ctx.clip()
let red = CGGradient(colorsSpace: space, colors: [color(0xFF7A66), color(0xF12A43), color(0xC3122E)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawRadialGradient(red, startCenter: CGPoint(x: center.x - 40, y: center.y + 60), startRadius: 0,
                       endCenter: center, endRadius: radius * 1.15, options: [.drawsAfterEndLocation])
// Specular highlight.
let shine = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.45), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(shine, start: CGPoint(x: 0, y: center.y + radius), end: CGPoint(x: 0, y: center.y + 10), options: [])
ctx.restoreGState()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: out)
print("Wrote \(out.path)")
