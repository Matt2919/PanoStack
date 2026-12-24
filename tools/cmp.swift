import CoreGraphics
import ImageIO
import Foundation
func load(_ p: String) -> (Int, Int, [UInt8]) {
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let w = img.width, h = img.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (w, h, buf)
}
let a = load(CommandLine.arguments[1]), b = load(CommandLine.arguments[2])
guard a.0 == b.0 && a.1 == b.1 else { print("size differs \(a.0)x\(a.1) vs \(b.0)x\(b.1)"); exit(1) }
var sum = 0.0, mx = 0
for i in 0..<a.2.count where i % 4 != 3 { let d = abs(Int(a.2[i]) - Int(b.2[i])); sum += Double(d); mx = max(mx, d) }
print(String(format: "mean abs diff %.3f, max %d", sum / Double(a.2.count * 3 / 4), mx))
var worst = (0, 0.0)
for y in 0..<a.1 {
    var s = 0.0
    for x in 0..<a.0 { for c in 0..<3 { let i = (y * a.0 + x) * 4 + c; s += Double(abs(Int(a.2[i]) - Int(b.2[i]))) } }
    s /= Double(a.0 * 3)
    if s > worst.1 { worst = (y, s) }
}
print(String(format: "worst row %d: mean diff %.2f", worst.0, worst.1))
