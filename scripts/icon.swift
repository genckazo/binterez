// Draws the app icon: swift scripts/icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.addPath(CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil))
ctx.clip()
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(srgbRed: 0.13, green: 0.12, blue: 0.14, alpha: 1).cgColor,
                                   NSColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 1).cgColor] as CFArray,
                          locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])

func card(_ rect: CGRect, angle: CGFloat, color: NSColor) {
    ctx.saveGState()
    ctx.translateBy(x: rect.midX, y: rect.midY)
    ctx.rotate(by: angle * .pi / 180)
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    let local = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
    ctx.addPath(CGPath(roundedRect: local, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.setFillColor(color.cgColor)
    ctx.fillPath()
    ctx.restoreGState()
}

card(CGRect(x: 250, y: 420, width: 290, height: 380), angle: 9, color: NSColor(srgbRed: 0.96, green: 0.80, blue: 0.47, alpha: 1))
card(CGRect(x: 500, y: 360, width: 280, height: 330), angle: -7, color: NSColor(srgbRed: 0.55, green: 0.72, blue: 0.83, alpha: 1))
card(CGRect(x: 360, y: 220, width: 300, height: 300), angle: 3, color: NSColor(srgbRed: 0.90, green: 0.0, blue: 0.14, alpha: 1))

image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
