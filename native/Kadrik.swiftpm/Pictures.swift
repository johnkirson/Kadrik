import UIKit
import CoreImage
import Metal
import ImageIO

enum Pictures {
    // App playgrounds can embed resources directly or in a SwiftPM resource bundle.
    static func example(_ name: String, type: String) -> URL? {
        let nested = (Bundle.main.urls(forResourcesWithExtension: "bundle", subdirectory: nil) ?? []).compactMap { Bundle(url: $0) }
        for bundle in [Bundle.main] + nested {
            if let url = bundle.url(forResource:name, withExtension:type) ?? bundle.url(forResource:name, withExtension:type, subdirectory:"Examples") { return url }
        }
        return nil
    }
    static let missing = StudioError("Не удалось прочитать изображение. Проверь файл и свободное место.")
    static let space = CGColorSpaceCreateDeviceRGB()
    static let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    static let metal: CIContext? = MTLCreateSystemDefaultDevice().map {
        CIContext(mtlDevice: $0, options: [.cacheIntermediates: false])
    }
    static func image(_ url: URL, maxSide: Int = 1920) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw missing }
        return try read(source, side: maxSide)
    }
    static func image(_ data: Data, maxSide: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw missing }
        return try read(source, side: maxSide)
    }
    private static func read(_ source: CGImageSource, side: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let result = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw missing }
        return result
    }
    static func thumbnail(_ data: Data) throws -> Data {
        guard data.count <= 128_000_000, let jpeg = UIImage(cgImage: try image(data, maxSide: 200)).jpegData(compressionQuality: 0.76) else { throw missing }
        return jpeg
    }
    static func raster(_ image: CGImage) throws -> Raster {
        let w = image.width, h = image.height
        var rgba = [UInt8](repeating: 0, count: w*h*4)
        try rgba.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: space, bitmapInfo: info) else { throw missing }
            c.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        }
        return Raster(w: w, h: h, rgba: rgba)
    }
    static func cg(_ raster: Raster) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(raster.rgba) as CFData),
              let image = CGImage(width: raster.w, height: raster.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: raster.w*4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw missing }
        return image
    }
    static func overlay(_ mask: [UInt8], width: Int, height: Int) throws -> CGImage? {
        guard mask.contains(where: { $0 != 0 }) else { return nil }
        var rgba = [UInt8](repeating: 0, count: mask.count*4)
        for i in mask.indices where mask[i] != 0 {
            let red = mask[i] == 1
            rgba[i*4] = red ? 160 : 10
            rgba[i*4+1] = red ? 24 : 130
            rgba[i*4+2] = red ? 56 : 160
            rgba[i*4+3] = 160
        }
        return try cg(Raster(w: width,h: height,rgba: rgba))
    }
    static func stamp(_ image: CGImage, record: StrokeRecord, mask: [UInt8]) throws -> CGImage {
        let raster = try raster(image)
        let offset = record.offset
        let alpha = raster.stampMask(record.path, offset: offset, brush: record.brush, protect: mask)
        if let metal, let provider = CGDataProvider(data: Data(alpha) as CFData),
           let gray = CGImage(width: raster.w, height: raster.h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: raster.w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
            let base = CIImage(cgImage: image)
            let source = base.transformed(by: CGAffineTransform(translationX: -CGFloat(offset.x), y: CGFloat(offset.y)))
            let blend = source.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: base, kCIInputMaskImageKey: CIImage(cgImage: gray, options: [.colorSpace: NSNull()])])
            if let result = metal.createCGImage(blend, from: base.extent) { return result }
        }
        return try cg(raster.copied(alpha: alpha, offset: offset))
    }
}
