import CentroidAppModel
import CoreTransferable
import CryptoKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Reading photos without changing them. Mark positions are in the upright pixel space
/// of the original: its stored pixels with the EXIF orientation applied.
enum PhotoFile {
    private static func properties(_ data: Data) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
    }

    /// Width and height as displayed upright.
    static func uprightSize(of data: Data) -> PixelSize? {
        guard let p = properties(data),
              let w = (p[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
              let h = (p[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue else { return nil }
        let orientation = (p[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? PixelSize(width: h, height: w) : PixelSize(width: w, height: h)
    }

    /// An upright image no larger than `maxPixel` on its long side.
    static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [String: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceShouldCacheImmediately as String: true,
            kCGImageSourceThumbnailMaxPixelSize as String: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// An upright grayscale copy for the hole detector, no larger than `maxPixel` on its
    /// long side, with the number of original pixels per pixel of the copy.
    static func grayscale(_ data: Data, maxPixel: Int = 2000) -> (image: GrayImage, scale: Double)? {
        guard let size = uprightSize(of: data), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [String: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceCreateThumbnailWithTransform as String: true,
            kCGImageSourceShouldCacheImmediately as String: true,
            kCGImageSourceThumbnailMaxPixelSize as String: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn, w > 0, let image = GrayImage(width: w, height: h, bytes: bytes) else { return nil }
        return (image, size.width / Double(w))
    }

    /// When the photo was taken, from its EXIF data, if recorded.
    static func captureDate(of data: Data) -> Date? {
        guard let p = properties(data), let exif = p[kCGImagePropertyExifDictionary as String] as? [String: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        if let offset = exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String {
            f.dateFormat = "yyyy:MM:dd HH:mm:ssZZZZZ"
            if let date = f.date(from: text + offset) { return date }
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        }
        f.timeZone = .current
        return f.date(from: text)
    }

    /// A re-encoded copy for sharing, with no EXIF, GPS or camera details.
    static func strippedJPEG(_ data: Data, maxPixel: Int = 4000) -> Data? {
        downsample(data, maxPixel: maxPixel)?.jpegData(compressionQuality: 0.9)
    }
}

/// A target photo shared through the share sheet: always the stripped copy.
struct SharedPhoto: Transferable {
    let original: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { photo in
            PhotoFile.strippedJPEG(photo.original) ?? Data()
        }
        .suggestedFileName("target.jpg")
    }
}

/// Decoded previews, cached by media and size. Originals are never modified.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, UIImage>()

    func image(for media: MediaID, maxPixel: Int, store: CentroidStore) async -> UIImage? {
        let key = "\(media)-\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = try? store.mediaData(media) else { return nil }
        let image = await Task.detached(priority: .userInitiated) {
            PhotoFile.downsample(data, maxPixel: maxPixel)
        }.value
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}

enum StableID {
    /// A UUID derived from text, so the same batch of photos resumes the same import job.
    static func uuid(from text: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(text.utf8)))
        var b = Array(digest.prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
