// Makes the iOS app icon from the Mac icon design.
//
//   swift ../scripts/icon.swift /tmp/mac-icon.png          (the shared design)
//   swift scripts/make-icon.swift /tmp/mac-icon.png App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
//
// The Mac icon is a rounded plate with transparent margins. iOS wants an opaque,
// full-bleed square (the system applies its own mask), so the plate is scaled up
// to fill the square and laid over the same gradient, which fills the corners.
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let source = NSImage(contentsOfFile: args[1]),
      let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <mac-icon.png> <out.png>\n".utf8))
    exit(1)
}

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!       // no alpha channel at all

let gradient = CGGradient(colorsSpace: space,
                          colors: [CGColor(srgbRed: 0.13, green: 0.12, blue: 0.14, alpha: 1),
                                   CGColor(srgbRed: 0.05, green: 0.05, blue: 0.06, alpha: 1)] as CFArray,
                          locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size), end: .zero, options: [])

// The plate spans 100…924 of 1024 in the Mac icon: scale it to the full square.
let scale = 1024.0 / 824.0
let drawn = 1024.0 * scale
ctx.interpolationQuality = .high
ctx.draw(cg, in: CGRect(x: (1024 - drawn) / 2, y: (1024 - drawn) / 2, width: drawn, height: drawn))

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
