import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageScaling {
    static let maxSide = 1568

    /// A PNG or JPEG no longer than `maxSide` on its long side; nil when the data isn't a picture.
    static func prepare(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxSide,
              ] as CFDictionary) else { return nil }
        // PNG keeps text in screenshots sharp; photos and anything large go as JPEG.
        let type = CGImageSourceGetType(source) as String?
        let keepsPNG = type == UTType.png.identifier || type == UTType.tiff.identifier
        if keepsPNG, let png = encode(image, .png), png.count <= 2_000_000 { return png }
        return encode(image, .jpeg)
    }

    private static func encode(_ image: CGImage, _ type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
