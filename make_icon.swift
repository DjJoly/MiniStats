import AppKit

let iconset = "/tmp/MiniStats_build.iconset"
try? FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)

// 精确像素尺寸绘制（避免 Retina 2x 放大）
func drawE(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)

    // 标准 80%：留 10% 透明边距，符合 Apple App Icon 规范，Finder/启动台视觉大小与其他 App 一致
    let inset = s * 0.10
    let scale = (s - inset * 2) / s
    NSGraphicsContext.current?.cgContext.translateBy(x: inset, y: inset)
    NSGraphicsContext.current?.cgContext.scaleBy(x: scale, y: scale)

    let bg = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: s, height: s),
                          xRadius: s*0.225, yRadius: s*0.225)
    let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed:0.20,green:0.28,blue:0.42,alpha:1),
        NSColor(calibratedRed:0.10,green:0.13,blue:0.20,alpha:1)])!
    bgGrad.draw(in: bg, angle: 270)

    // 三根带高光的发光柱
    let barW = s*0.135, gap = s*0.058, total = barW*3+gap*2
    let x0 = (s-total)/2, base = s*0.24
    let hs = [s*0.30, s*0.47, s*0.38]
    let top = [NSColor(calibratedRed:1.0,green:0.78,blue:0.42,alpha:1),
               NSColor(calibratedRed:0.55,green:0.82,blue:1.0,alpha:1),
               NSColor(calibratedRed:0.52,green:0.95,blue:0.82,alpha:1)]
    let bot = [NSColor(calibratedRed:0.95,green:0.48,blue:0.20,alpha:1),
               NSColor(calibratedRed:0.25,green:0.50,blue:0.92,alpha:1),
               NSColor(calibratedRed:0.16,green:0.72,blue:0.60,alpha:1)]
    for i in 0..<3 {
        let r = NSRect(x: x0+CGFloat(i)*(barW+gap), y: base, width: barW, height: hs[i])
        let p = NSBezierPath(roundedRect: r, xRadius: barW*0.38, yRadius: barW*0.38)
        NSGradient(colors: [top[i], bot[i]])!.draw(in: p, angle: 270)
        let hl = NSBezierPath(roundedRect: NSRect(x: r.minX+barW*0.18, y: r.maxY-barW*0.55,
                                                   width: barW*0.22, height: barW*0.38),
                              xRadius: barW*0.11, yRadius: barW*0.11)
        NSColor(calibratedWhite:1, alpha:0.35).setFill(); hl.fill()
    }
    let l = NSBezierPath(); l.lineWidth = s*0.038; l.lineCapStyle = .round
    l.move(to: NSPoint(x: s*0.20, y: s*0.205)); l.line(to: NSPoint(x: s*0.80, y: s*0.205))
    NSColor(calibratedWhite:0.45, alpha:1).setStroke(); l.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

// 完整槽位：@2x 高精度图是 Retina 屏 Finder/启动台清晰显示必需的，不能省
let specs: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]
for (px, name) in specs {
    let png = drawE(px).representation(using: .png, properties: [.compressionFactor: 0.85])!
    try? png.write(to: URL(fileURLWithPath: iconset).appendingPathComponent(name))
}
print("final iconset generated")
