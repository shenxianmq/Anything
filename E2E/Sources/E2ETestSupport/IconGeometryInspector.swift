import AppKit
import Foundation

public struct IconInspectionReport: Sendable {
    public let repCount: Int
    public let iconsetFileDimensions: [String: (width: Int, height: Int)]
    public let width: Int
    public let height: Int
    public let hasAlpha: Bool
    public let leftInset: Int
    public let rightInset: Int
    public let topInset: Int
    public let bottomInset: Int
    public let visibleWidth: Int
    public let visibleHeight: Int
    public let cornerMaxAlpha: Int
    public let perimeterMaxAlpha: Int
    public let outerMarginMaxAlpha: Int
    public let distinctCenterColors: Int
}

public enum IconGeometryInspector {
    private struct CacheKey: Hashable, Sendable {
        let path: String
        let size: UInt64
        let modifiedAt: TimeInterval
    }

    private static let reportCache = LockedBox<[CacheKey: IconInspectionReport]>([:])

    public static let requiredIconsetFilenames: [String: (Int, Int)] = [
        "icon_16x16.png": (16, 16),
        "icon_16x16@2x.png": (32, 32),
        "icon_32x32.png": (32, 32),
        "icon_32x32@2x.png": (64, 64),
        "icon_128x128.png": (128, 128),
        "icon_128x128@2x.png": (256, 256),
        "icon_256x256.png": (256, 256),
        "icon_256x256@2x.png": (512, 512),
        "icon_512x512.png": (512, 512),
        "icon_512x512@2x.png": (1024, 1024)
    ]

    public static func inspect(icnsURL: URL) throws -> IconInspectionReport {
        let standardized = icnsURL.standardizedFileURL
        let attrs = try? FileManager.default.attributesOfItem(atPath: standardized.path)
        let cacheKey: CacheKey? = {
            guard let size = (attrs?[.size] as? NSNumber)?.uint64Value,
                  let modDate = attrs?[.modificationDate] as? Date else {
                return nil
            }
            return CacheKey(path: standardized.path, size: size, modifiedAt: modDate.timeIntervalSinceReferenceDate)
        }()
        if let cacheKey, let cached = reportCache.withLock({ $0[cacheKey] }) {
            return cached
        }

        let baseTmp = FixtureWorkspace.e2eTempBaseURL()
        try FileManager.default.createDirectory(at: baseTmp, withIntermediateDirectories: true)
        let workDir = baseTmp.appendingPathComponent("iconset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let iconsetDir = workDir.appendingPathComponent("Anything.iconset", isDirectory: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        process.arguments = ["-c", "iconset", icnsURL.path, "-o", iconsetDir.path]
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "IconGeometryInspector",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "iconutil failed: \(errText)"]
            )
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: iconsetDir.path)
        var dimensions: [String: (width: Int, height: Int)] = [:]
        for file in files where file.hasSuffix(".png") {
            let fileURL = iconsetDir.appendingPathComponent(file)
            if let rep = loadBitmapRep(at: fileURL) {
                dimensions[file] = (rep.pixelsWide, rep.pixelsHigh)
            }
        }

        let largestURL = iconsetDir.appendingPathComponent("icon_512x512@2x.png")
        guard let bitmap = loadBitmapRep(at: largestURL) else {
            throw NSError(
                domain: "IconGeometryInspector",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Missing icon_512x512@2x.png in extracted iconset"]
            )
        }

        let w = bitmap.pixelsWide
        let h = bitmap.pixelsHigh

        var minX = w
        var maxX = -1
        var minY = h
        var maxY = -1
        var perimeterMaxAlpha = 0
        var outerMarginMaxAlpha = 0
        var centerColorBuckets = Set<Int>()
        var cornerMaxAlpha = 0

        if let rgba = extractSRGBABytes(from: bitmap, width: w, height: h) {
            rgba.withUnsafeBufferPointer { buf in
                let rowStride = w * 4
                for y in 0..<h {
                    let rowBase = y * rowStride
                    let isPerimeterY = (y < 10 || y >= h - 10)
                    let isOuterMarginY = (y < 90 || y >= h - 90)
                    let isCenterY = (y >= 256 && y < 768 && (y % 8 == 0))

                    for x in 0..<w {
                        let offset = rowBase + x * 4
                        let a = Int(buf[offset + 3])

                        if isPerimeterY || x < 10 || x >= w - 10 {
                            if a > perimeterMaxAlpha { perimeterMaxAlpha = a }
                        }
                        if isOuterMarginY || x < 90 || x >= w - 90 {
                            if a > outerMarginMaxAlpha { outerMarginMaxAlpha = a }
                        }

                        if a > 16 {
                            if x < minX { minX = x }
                            if x > maxX { maxX = x }
                            if y < minY { minY = y }
                            if y > maxY { maxY = y }
                        }

                        if isCenterY && x >= 256 && x < 768 && (x % 8 == 0) && a > 128 {
                            let r = min(255, Int(buf[offset]) * 255 / a) / 16
                            let g = min(255, Int(buf[offset + 1]) * 255 / a) / 16
                            let b = min(255, Int(buf[offset + 2]) * 255 / a) / 16
                            centerColorBuckets.insert((r << 8) | (g << 4) | b)
                        }
                    }
                }
                let corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
                for (cx, cy) in corners {
                    let a = Int(buf[cy * rowStride + cx * 4 + 3])
                    if a > cornerMaxAlpha { cornerMaxAlpha = a }
                }
            }
        } else {
            for y in 0..<h {
                for x in 0..<w {
                    let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                    let a = Int(((color?.alphaComponent ?? 0) * 255.0).rounded())

                    if x < 10 || x >= w - 10 || y < 10 || y >= h - 10 {
                        perimeterMaxAlpha = max(perimeterMaxAlpha, a)
                    }
                    if x < 90 || x >= w - 90 || y < 90 || y >= h - 90 {
                        outerMarginMaxAlpha = max(outerMarginMaxAlpha, a)
                    }

                    if a > 16 {
                        minX = min(minX, x)
                        maxX = max(maxX, x)
                        minY = min(minY, y)
                        maxY = max(maxY, y)
                    }

                    if x >= 256 && x < 768 && y >= 256 && y < 768 && (x % 8 == 0) && (y % 8 == 0),
                       let c = color, a > 128 {
                        let r = Int((c.redComponent * 255.0).rounded()) / 16
                        let g = Int((c.greenComponent * 255.0).rounded()) / 16
                        let b = Int((c.blueComponent * 255.0).rounded()) / 16
                        centerColorBuckets.insert((r << 8) | (g << 4) | b)
                    }
                }
            }

            let corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
            for (cx, cy) in corners {
                let a = Int(((bitmap.colorAt(x: cx, y: cy)?.usingColorSpace(.sRGB)?.alphaComponent ?? 0) * 255.0).rounded())
                cornerMaxAlpha = max(cornerMaxAlpha, a)
            }
        }

        let leftInset = maxX >= minX ? minX : w
        let rightInset = maxX >= minX ? (w - 1 - maxX) : w
        let topInset = maxY >= minY ? minY : h
        let bottomInset = maxY >= minY ? (h - 1 - maxY) : h
        let visW = maxX >= minX ? (maxX - minX + 1) : 0
        let visH = maxY >= minY ? (maxY - minY + 1) : 0

        let report = IconInspectionReport(
            repCount: dimensions.count,
            iconsetFileDimensions: dimensions,
            width: w,
            height: h,
            hasAlpha: bitmap.hasAlpha,
            leftInset: leftInset,
            rightInset: rightInset,
            topInset: topInset,
            bottomInset: bottomInset,
            visibleWidth: visW,
            visibleHeight: visH,
            cornerMaxAlpha: cornerMaxAlpha,
            perimeterMaxAlpha: perimeterMaxAlpha,
            outerMarginMaxAlpha: outerMarginMaxAlpha,
            distinctCenterColors: centerColorBuckets.count
        )
        if let cacheKey {
            reportCache.withLock { $0[cacheKey] = report }
        }
        return report
    }

    private static func extractSRGBABytes(from bitmap: NSBitmapImageRep, width: Int, height: Int) -> [UInt8]? {
        if !bitmap.isPlanar,
           bitmap.bitsPerSample == 8,
           bitmap.samplesPerPixel == 4,
           !bitmap.bitmapFormat.contains(.floatingPointSamples),
           !bitmap.bitmapFormat.contains(.alphaFirst),
           !bitmap.bitmapFormat.contains(.alphaNonpremultiplied),
           bitmap.bytesPerRow == width * 4,
           let rawPtr = bitmap.bitmapData,
           bitmap.colorSpaceName == .calibratedRGB || bitmap.colorSpaceName == .deviceRGB || bitmap.colorSpace.cgColorSpace?.name == CGColorSpace.sRGB {
            let count = width * height * 4
            return Array(UnsafeBufferPointer(start: rawPtr, count: count))
        }

        guard let cgImage = bitmap.cgImage,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { ptr -> Bool in
            guard let baseAddress = ptr.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? buffer : nil
    }

    public static func loadBitmapRep(at pngURL: URL) -> NSBitmapImageRep? {
        guard let data = try? Data(contentsOf: pngURL) else { return nil }
        return NSBitmapImageRep(data: data)
    }
}
