#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// MARK: - 图标几何参数（遵循 macOS 应用图标视觉尺寸规范）
// 画布 1024x1024，四周透明安全边距 94px（9.18%，严格处于 9%-12% 区间），可见主体 plate 836x836，圆角半径 188px。
private let canvasSize: CGFloat = 1024
private let plateInset: CGFloat = 94
private let plateSize: CGFloat = canvasSize - plateInset * 2 // 836
private let plateCornerRadius: CGFloat = 188

private func makeIconCGImage(pixelSize: Int) -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ) else {
        fatalError("无法创建 CGContext（尺寸 \(pixelSize)）")
    }

    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)

    let scale = CGFloat(pixelSize) / canvasSize
    ctx.scaleBy(x: scale, y: scale)

    // 1. 主圆角矩形 Plate（全程保持 platePath clip，保证零外阴影、零溢出像素）
    let plateRect = CGRect(x: plateInset, y: plateInset, width: plateSize, height: plateSize)
    let platePath = CGPath(
        roundedRect: plateRect,
        cornerWidth: plateCornerRadius,
        cornerHeight: plateCornerRadius,
        transform: nil
    )

    ctx.saveGState()
    ctx.addPath(platePath)
    ctx.clip()

    // 冷调雾蓝渐变板面（#38ADF6 -> #2563EB -> #18317A）
    let gradientColors = [
        CGColor(colorSpace: colorSpace, components: [0.220, 0.678, 0.965, 1.0])!, // #38ADF6
        CGColor(colorSpace: colorSpace, components: [0.145, 0.388, 0.922, 1.0])!, // #2563EB
        CGColor(colorSpace: colorSpace, components: [0.094, 0.192, 0.478, 1.0])!  // #18317A
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.52, 1.0]
    let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: locations)!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: plateRect.minX + 80, y: plateRect.maxY),
        end: CGPoint(x: plateRect.maxX - 40, y: plateRect.minY),
        options: []
    )

    // 柔和顶部径向高光（仅在 plate 内部）
    let glowColors = [
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.18])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.0])!
    ] as CFArray
    let glowGradient = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        glowGradient,
        startCenter: CGPoint(x: canvasSize * 0.38, y: plateRect.maxY - 110),
        startRadius: 0,
        endCenter: CGPoint(x: canvasSize * 0.45, y: plateRect.maxY - 160),
        endRadius: 500,
        options: []
    )

    // 极细内描边高光
    let innerStrokeRect = plateRect.insetBy(dx: 3, dy: 3)
    let innerStrokePath = CGPath(
        roundedRect: innerStrokeRect,
        cornerWidth: plateCornerRadius - 3,
        cornerHeight: plateCornerRadius - 3,
        transform: nil
    )
    ctx.addPath(innerStrokePath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.22])!)
    ctx.setLineWidth(6)
    ctx.strokePath()

    // 2. 前景符号：极简白色放大镜图标（仍在 platePath clip 保护内）
    let lensCenter = CGPoint(x: 468, y: 556)
    let lensRadius: CGFloat = 154

    // 镜片磨砂微光底色
    ctx.saveGState()
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.15])!)
    ctx.addArc(
        center: lensCenter,
        radius: lensRadius - 12,
        startAngle: 0,
        endAngle: .pi * 2,
        clockwise: false
    )
    ctx.fillPath()
    ctx.restoreGState()

    // 镜片内侧高光弧线
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.62])!)
    ctx.setLineWidth(16)
    ctx.setLineCap(.round)
    ctx.addArc(
        center: lensCenter,
        radius: 106,
        startAngle: CGFloat.pi * 0.65,
        endAngle: CGFloat.pi * 0.96,
        clockwise: false
    )
    ctx.strokePath()
    ctx.restoreGState()

    // 镜框外环
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.98])!)
    ctx.setLineWidth(44)
    ctx.addArc(
        center: lensCenter,
        radius: lensRadius,
        startAngle: 0,
        endAngle: .pi * 2,
        clockwise: false
    )
    ctx.strokePath()
    ctx.restoreGState()

    // 45° 右下角手柄
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.98])!)
    ctx.setLineWidth(52)
    ctx.setLineCap(.round)
    let handleAngle = -CGFloat.pi / 4
    let handleStart = CGPoint(
        x: lensCenter.x + cos(handleAngle) * lensRadius,
        y: lensCenter.y + sin(handleAngle) * lensRadius
    )
    let handleEnd = CGPoint(x: 712, y: 312)
    ctx.move(to: handleStart)
    ctx.addLine(to: handleEnd)
    ctx.strokePath()
    ctx.restoreGState()

    // 释放外层 plate clip
    ctx.restoreGState()

    guard let image = ctx.makeImage() else {
        fatalError("无法生成 CGImage")
    }
    return image
}

private func writePNG(_ cgImage: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: cgImage.width, height: cgImage.height)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "AnythingIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG 编码失败"])
    }
    try pngData.write(to: url)
}

// MARK: - 主流程
let scriptURL = URL(fileURLWithPath: #filePath).standardizedFileURL
let packagingDir = scriptURL.deletingLastPathComponent()
let defaultICNS = packagingDir.appendingPathComponent("Anything.icns")

let outputICNS: URL
if let customPath = CommandLine.arguments.dropFirst().first, !customPath.isEmpty {
    outputICNS = URL(fileURLWithPath: customPath).standardizedFileURL
} else {
    outputICNS = defaultICNS
}

let fileManager = FileManager.default
let tempDir = fileManager.temporaryDirectory.appendingPathComponent("AnythingIcon-\(UUID().uuidString)", isDirectory: true)
let iconsetDir = tempDir.appendingPathComponent("Anything.iconset", isDirectory: true)

defer {
    try? fileManager.removeItem(at: tempDir)
}

do {
    try fileManager.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fileManager.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

    let specs: [(name: String, pixels: Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024)
    ]

    for spec in specs {
        let image = makeIconCGImage(pixelSize: spec.pixels)
        try writePNG(image, to: iconsetDir.appendingPathComponent(spec.name))
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]

    let stderrPipe = Pipe()
    process.standardError = stderrPipe
    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8) ?? "未知错误"
        fputs("iconutil 执行失败：\(errText)\n", stderr)
        exit(1)
    }

    print("已生成图标：\(outputICNS.path)")
} catch {
    fputs("生成图标失败：\(error.localizedDescription)\n", stderr)
    exit(1)
}
