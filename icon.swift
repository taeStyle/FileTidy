// 앱 아이콘을 그린다: swiftc icon.swift 로 만든 뒤 <저장할 .iconset 폴더> 를 넘긴다.
import AppKit
@main struct Icon { static func main() throws {
    let dir = CommandLine.arguments[1]
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let n = CGFloat(pt * scale), u = n / 100
        let c = CGContext(data: nil, width: Int(n), height: Int(n), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: (CGFloat, CGFloat, CGFloat)) {
            c.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            c.addPath(CGPath(roundedRect: CGRect(x: x * u, y: y * u, width: w * u, height: h * u), cornerWidth: r * u, cornerHeight: r * u, transform: nil)); c.fillPath()
        }
        box(10, 10, 80, 80, 18, (0.16, 0.36, 0.62))
        box(24, 52, 34, 24, 4, (0.98, 0.76, 0.35)); box(33, 48, 34, 24, 4, (0.45, 0.80, 0.62)); box(42, 44, 34, 24, 4, (0.95, 0.96, 0.98))
        box(20, 24, 60, 34, 6, (0.55, 0.76, 0.95))
        try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: "\(dir)/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
    }
} }
