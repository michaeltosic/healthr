import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The orange of the Grab button, with a plate and the h of healthr.
// swift scripts/make_icon.swift healthr/Assets.xcassets/AppIcon.appiconset/icon.png
let side = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
context.setFillColor(CGColor(colorSpace: space, components: [1, 0.66, 0.25, 1])!)
context.fill(CGRect(x: 0, y: 0, width: side, height: side))
context.setStrokeColor(CGColor(colorSpace: space, components: [0.08, 0.07, 0.06, 1])!)
context.setLineWidth(44)
context.strokeEllipse(in: CGRect(x: 162, y: 162, width: 700, height: 700))
let base = CTFontCreateUIFontForLanguage(.system, 500, nil)!
let attributes: [NSAttributedString.Key: Any] = [
    .init(kCTFontAttributeName as String): base,
    .init(kCTForegroundColorAttributeName as String): CGColor(colorSpace: space, components: [0.08, 0.07, 0.06, 1])!,
]
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "h", attributes: attributes))
let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
context.textPosition = CGPoint(x: 512 - bounds.midX, y: 512 - bounds.midY)
CTLineDraw(line, context)
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(out, context.makeImage()!, nil)
precondition(CGImageDestinationFinalize(out))
