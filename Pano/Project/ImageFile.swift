import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ImageFileError: LocalizedError {
    case cannotEncode
    case cannotDecode(String)

    var errorDescription: String? {
        switch self {
        case .cannotEncode: return String(localized: "Couldn’t write the image.")
        case .cannotDecode(let name): return String(localized: "Couldn’t read the file \(name).")
        }
    }
}

nonisolated enum ExportFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case jpeg, heic, png
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }

    fileprivate var typeIdentifier: CFString {
        switch self {
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .heic: return UTType.heic.identifier as CFString
        case .png: return UTType.png.identifier as CFString
        }
    }
}

nonisolated enum ImageFile {

    static let resultQuality = 0.92
    static let thumbnailQuality = 0.85
    static let heicQuality = 0.9

    /// `quality` applies to lossy formats only.
    static func encode(_ image: RGBAImage, format: ExportFormat, quality: Double = resultQuality) throws -> Data {
        guard let cgImage = image.makeCGImage() else { throw ImageFileError.cannotEncode }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.typeIdentifier, 1, nil) else {
            throw ImageFileError.cannotEncode
        }
        let options = format == .png ? nil : [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, cgImage, options)
        guard CGImageDestinationFinalize(destination) else { throw ImageFileError.cannotEncode }
        return data as Data
    }

    /// Atomic: encoded in memory first, then replaces the old file in one step, so an interrupted write
    /// keeps the previous version.
    static func write(_ image: RGBAImage, to url: URL, format: ExportFormat, quality: Double = resultQuality) throws {
        try encode(image, format: format, quality: quality).write(to: url, options: .atomic)
    }

    static func read(_ url: URL) throws -> RGBAImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let image = rgbaImage(cgImage) else {
            throw ImageFileError.cannotDecode(url.lastPathComponent)
        }
        return image
    }

    /// RGBA pixels (sRGB, alpha forced to 255).
    static func rgbaImage(_ cgImage: CGImage) -> RGBAImage? {
        let w = cgImage.width, h = cgImage.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        for i in 0..<(w * h) { pixels[i * 4 + 3] = 255 }
        return RGBAImage(width: w, height: h, pixels: pixels)
    }
}
