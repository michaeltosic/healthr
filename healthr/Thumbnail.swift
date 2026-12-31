import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo made small enough for a widget, which is allowed little memory.
func thumbnail(of file: URL, side: Int = 240) -> Data? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: side,
          ] as CFDictionary) else { return nil }
    let data = NSMutableData()
    guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(out, image, nil)
    return CGImageDestinationFinalize(out) ? data as Data : nil
}
