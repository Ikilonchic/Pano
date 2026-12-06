import Foundation
import CoreGraphics
import ImageIO

nonisolated enum PhotoImport {

    enum ImportError: LocalizedError {
        case notEnoughPhotos
        case cannotRead(Int)
        case differentSizes

        var errorDescription: String? {
            switch self {
            case .notEnoughPhotos: return String(localized: "Choose at least two photos.")
            case .cannotRead(let index): return String(localized: "Couldn’t read photo \(index + 1).")
            case .differentSizes: return String(localized: "Photos must have the same size and orientation.")
            }
        }
    }

    /// 35 mm film frame diagonal, mm.
    private static let fullFrameDiagonal: Float = 43.27
    /// 35 mm-equivalent focal length of most phones' main camera, used when EXIF lacks it.
    static let defaultEquivalentFocalLength: Float = 26
    /// Allowed relative difference in aspect ratio; the extra columns are cropped away.
    private static let aspectTolerance: Float = 0.02
    /// Largest number of photos offered by the picker.
    static let maxPhotos = 16

    /// Frames in selection order; `yaw` is nil because the turn angle is unknown (no gyroscope).
    /// The stitcher needs equal frame sizes, so every photo is scaled down to the smallest height and
    /// cropped around the centre to the narrowest width.
    static func frames(from photos: [Data], maxPixelSize: Int) throws -> [CapturedFrame] {
        guard photos.count >= 2 else { throw ImportError.notEnoughPhotos }
        var images: [(image: RGBAImage, equivalentFocal: Float)] = []
        for (index, data) in photos.enumerated() {
            guard let decoded = decode(data, maxPixelSize: maxPixelSize) else { throw ImportError.cannotRead(index) }
            images.append(decoded)
        }
        let targetAspect = Float(images[0].image.width) / Float(images[0].image.height)
        let targetHeight = images.map(\.image.height).min() ?? 0
        let scaled = try images.map { item -> (image: RGBAImage, focalLength: Float) in
            let aspect = Float(item.image.width) / Float(item.image.height)
            guard abs(aspect - targetAspect) <= aspectTolerance * targetAspect else { throw ImportError.differentSizes }
            let image = ImageOps.resized(item.image, height: targetHeight)
            // f_px = f₃₅ / 43.27 mm · frame diagonal in pixels; taken before cropping, which doesn't change it.
            let diagonal = Float(image.width * image.width + image.height * image.height).squareRoot()
            return (image, item.equivalentFocal / fullFrameDiagonal * diagonal)
        }
        let targetWidth = scaled.map(\.image.width).min() ?? 0
        return scaled.map {
            CapturedFrame(image: centreCropped($0.image, width: targetWidth), focalLength: $0.focalLength, yaw: nil)
        }
    }

    private static func centreCropped(_ image: RGBAImage, width: Int) -> RGBAImage {
        guard image.width > width, width > 0 else { return image }
        let left = (image.width - width) / 2
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * image.height * 4)
        for y in 0..<image.height {
            let start = (y * image.width + left) * 4
            pixels.append(contentsOf: image.pixels[start..<(start + width * 4)])
        }
        return RGBAImage(width: width, height: image.height, pixels: pixels)
    }

    /// The codec applies EXIF orientation and downscaling while decoding; focal length is the EXIF
    /// 35 mm equivalent.
    private static func decode(_ data: Data, maxPixelSize: Int) -> (image: RGBAImage, equivalentFocal: Float)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let image = ImageFile.rgbaImage(cgImage) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let focal = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.floatValue
        return (image, focal.flatMap { $0 > 0 ? $0 : nil } ?? defaultEquivalentFocalLength)
    }
}
