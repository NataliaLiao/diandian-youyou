import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A flattened, oriented JPEG. Never send the source file, its name or its metadata.
struct NoteImage: Equatable, Sendable {
  static let sourceLimit = 32 * 1024 * 1024
  static let byteLimit = 24 * 1024
  static let maxEdge = 960
  let bytes: Data
  let width: Int
  let height: Int
  var image: NSImage { NSImage(data: bytes) ?? NSImage(size: .zero) }

  enum Failure: LocalizedError {
    case size, format, failed
    var errorDescription: String? {
      switch self {
      case .size: return "图片太大，请选 32 MB 以内、像素更小的图片。"
      case .format: return "无法读取这张图片，请换一张照片或截图。"
      case .failed: return "压缩图片失败，请换一张图片。"
      }
    }
  }

  static func prepare(file: URL) throws -> Self {
    guard file.isFileURL else { throw Failure.format }
    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard info.isRegularFile == true, let size = info.fileSize, size > 0 else {
      throw Failure.format
    }
    guard size <= sourceLimit else { throw Failure.size }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    return try prepare(try handle.read(upToCount: sourceLimit + 1) ?? Data())
  }

  static func prepare(_ raw: Data) throws -> Self {
    guard raw.count <= sourceLimit else { throw Failure.size }
    guard !raw.isEmpty,
      let source = CGImageSourceCreateWithData(
        raw as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let kind = CGImageSourceGetType(source) as String?,
      [
        "public.jpeg", "public.png", "public.heic", "public.heif", "public.tiff",
        "org.webmproject.webp", "com.compuserve.gif", "com.microsoft.bmp",
      ].contains(kind),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
      let w = props[kCGImagePropertyPixelWidth as String] as? Int,
      let h = props[kCGImagePropertyPixelHeight as String] as? Int, w > 0, h > 0
    else { throw Failure.format }
    guard w <= 20000, h <= 20000, w * h <= 80_000_000 else { throw Failure.size }
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), maxEdge),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let sourceImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
    else { throw Failure.format }
    var previous = 0
    for edge in [maxEdge, 768, 608, 480, 368, 288, 224, 160] {
      let longest = max(sourceImage.width, sourceImage.height)
      let size = min(longest, edge)
      if previous == size { continue }
      previous = size
      let width = max(1, sourceImage.width * size / longest)
      let height = max(1, sourceImage.height * size / longest)
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { throw Failure.failed }
      let frame = CGRect(x: 0, y: 0, width: width, height: height)
      ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      ctx.fill(frame)
      ctx.interpolationQuality = .high
      ctx.draw(sourceImage, in: frame)
      guard let flat = ctx.makeImage() else { throw Failure.failed }
      for quality in [0.84, 0.68, 0.52, 0.40] {
        let output = NSMutableData()
        guard
          let dest = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.failed }
        CGImageDestinationAddImage(
          dest, flat, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        if CGImageDestinationFinalize(dest), output.length <= byteLimit {
          return try Self(received: output as Data)
        }
      }
    }
    throw Failure.failed
  }

  init(received: Data) throws {
    guard !received.isEmpty, received.count <= Self.byteLimit, received.starts(with: [0xff, 0xd8]),
      received.suffix(2) == Data([0xff, 0xd9]),
      let source = CGImageSourceCreateWithData(received as CFData, nil),
      CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
      CGImageSourceGetCount(source) == 1,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
      let w = props[kCGImagePropertyPixelWidth as String] as? Int,
      let h = props[kCGImagePropertyPixelHeight as String] as? Int,
      (1...Self.maxEdge).contains(w), (1...Self.maxEdge).contains(h),
      let decoded = CGImageSourceCreateImageAtIndex(
        source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
      decoded.width == w, decoded.height == h,
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw Failure.format }
    bytes = received
    width = w
    height = h
  }
}
