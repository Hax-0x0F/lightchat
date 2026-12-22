import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes small pictures of photos and decodes them, off the main thread. ImageIO reads a large
/// JPEG at a reduced size, so the full photo is never decoded to make a thumbnail.
nonisolated enum PhotoScaler {
    /// The long side of a thumbnail in pixels.
    static let thumbnailSide = 640
    /// What claims to be larger is not read at all: a small file can unpack to gigabytes.
    private static let mostPixels = 64_000_000

    struct Thumbnail: Sendable, Equatable {
        var data: Data
        var width: Int
        var height: Int

        var longSide: Int { max(width, height) }
    }

    /// A JPEG of `photo` at most 640 pixels long; `photo` itself when it is one already. Nil when
    /// it is no picture.
    @concurrent
    static func thumbnail(of photo: Data) async -> Thumbnail? {
        guard let source = source(photo), let (width, height, isUpright) = size(of: source) else { return nil }
        if max(width, height) <= thumbnailSide, isUpright, CGImageSourceGetType(source) as String? == UTType.jpeg.identifier {
            return Thumbnail(data: photo, width: width, height: height)
        }
        guard let image = scaled(source, to: thumbnailSide).flatMap(withoutAlpha), let data = jpeg(image) else { return nil }
        return Thumbnail(data: data, width: image.width, height: image.height)
    }

    /// Decodes a picture, no larger than `side` pixels, into memory the screen can use as it is.
    @concurrent
    static func picture(_ data: Data, side: Int = thumbnailSide) async -> CGImage? {
        guard let source = source(data), size(of: source) != nil else { return nil }
        return scaled(source, to: side)
    }

    private static func source(_ data: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    /// From the header, without decoding anything.
    private static func size(of source: CGImageSource) -> (width: Int, height: Int, isUpright: Bool)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0,
              width <= mostPixels / height else { return nil }
        return (width, height, properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
    }

    private static func scaled(_ source: CGImageSource, to side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // as the camera was held
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    /// JPEG has no transparency; without this it would come out black.
    private static func withoutAlpha(_ image: CGImage) -> CGImage? {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(.white)
        context.fill(frame)
        context.draw(image, in: frame)
        return context.makeImage()
    }

    static func jpeg(_ image: CGImage, quality: Double = 0.75) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// What kind of picture `data` is.
    static func type(of data: Data) -> UTType? {
        (source(data).flatMap(CGImageSourceGetType) as String?).flatMap { UTType($0) }
    }
}
